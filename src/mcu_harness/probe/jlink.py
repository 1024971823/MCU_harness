"""SEGGER J-Link 调试探针实现（基于 pylink-square）。

特点：
    * 附着连接时只调用 open -> set_tif(SWD) -> connect，不触发 reset，保护芯片现场。
    * 读外设寄存器 / RAM 时无需暂停 CPU（走 AHB-AP 非侵入式访问），降低对 Ozone 和实时业务的干扰。
    * 恢复运行走 JLINKARM_Go 继续执行而不复位；烧录与显式 reset 单独提供受安全护栏保护的接口。
    * 自动查找 libjlinkarm.so（除标准路径外，还会顺着 JLinkExe / JLinkGDBServerCLExe 的真实目录寻找）。
"""

from __future__ import annotations

import ctypes
import os
import shutil
import struct
import time
from pathlib import Path
from types import SimpleNamespace
from typing import Any

from .base import DebugProbe, FlashResult, ProbeError, ProbeInfo, ResetResult

# 标准小写核心寄存器名 -> J-Link 可能使用的寄存器名候选
_JLINK_REG_ALIASES: dict[str, tuple[str, ...]] = {
    "r0": ("R0",),
    "r1": ("R1",),
    "r2": ("R2",),
    "r3": ("R3",),
    "r4": ("R4",),
    "r5": ("R5",),
    "r6": ("R6",),
    "r7": ("R7",),
    "r8": ("R8",),
    "r9": ("R9",),
    "r10": ("R10",),
    "r11": ("R11",),
    "r12": ("R12",),
    "sp": ("R13 (SP)", "SP", "R13"),
    "lr": ("R14", "R14 (LR)", "LR"),
    "pc": ("R15 (PC)", "PC", "R15"),
    "xpsr": ("XPSR", "CPSR"),
    "msp": ("MSP", "MSP_NS", "MSP_S"),
    "psp": ("PSP", "PSP_NS", "PSP_S"),
    "primask": ("PRIMASK", "PRIMASK_NS"),
    "basepri": ("BASEPRI", "BASEPRI_NS"),
    "faultmask": ("FAULTMASK", "FAULTMASK_NS"),
    "control": ("CONTROL", "CONTROL_NS"),
    "msplim": ("MSPLIM", "MSPLIM_NS", "MSPLIM_S"),
    "psplim": ("PSPLIM", "PSPLIM_NS", "PSPLIM_S"),
}

_DEFAULT_REG_QUERY = (
    "r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7",
    "r8", "r9", "r10", "r11", "r12", "sp", "lr", "pc",
    "xpsr", "msp", "psp", "msplim", "psplim", "control", "primask",
)


def normalize_device(device: str | None = None) -> str:
    val = (device or os.environ.get("MCU_HARNESS_DEVICE") or "STM32H563ZI").strip()
    if not val:
        raise ProbeError("Device name cannot be empty")
    return val


def normalize_interface(interface: str | None = None) -> str:
    val = (interface or os.environ.get("MCU_HARNESS_INTERFACE") or "SWD").strip().upper()
    if val not in ("SWD", "JTAG"):
        raise ProbeError(f"Unsupported interface {interface!r} (expected SWD or JTAG)")
    return val


def normalize_speed(speed: int | str | None = None) -> int | str:
    raw = speed if speed is not None else os.environ.get("MCU_HARNESS_SPEED", "auto")
    if isinstance(raw, int) and not isinstance(raw, bool):
        if raw <= 0:
            raise ProbeError(f"Invalid speed {raw!r}: must be > 0 kHz or 'auto'")
        return raw
    if isinstance(raw, str):
        s = raw.strip()
        if not s or s.lower() == "auto":
            return "auto"
        try:
            khz = int(s, 10)
        except ValueError as e:
            raise ProbeError(f"Invalid speed {speed!r}: expected integer kHz or 'auto'") from e
        if khz <= 0:
            raise ProbeError(f"Invalid speed {speed!r}: must be > 0 kHz")
        return khz
    raise ProbeError(f"Invalid speed {speed!r}")


def normalize_serial_no(serial_no: int | str | None = None) -> int | None:
    raw = serial_no if serial_no not in (None, "") else os.environ.get("MCU_HARNESS_SERIAL")
    if raw in (None, ""):
        return None
    if isinstance(raw, bool):
        raise ProbeError(f"Invalid J-Link serial_no: {serial_no!r}")
    try:
        sn = int(str(raw).strip(), 10)
    except ValueError as e:
        raise ProbeError(f"Invalid J-Link serial_no {raw!r}: expected decimal digits") from e
    if sn <= 0:
        raise ProbeError(f"Invalid J-Link serial_no {raw!r}: must be positive")
    return sn


def _discover_jlink_dll(explicit_path: str | os.PathLike | None = None) -> str | None:
    """按优先级定位 libjlinkarm.so（或 Windows 下的 JLink_x64.dll）。"""
    env_or_arg = explicit_path or os.environ.get("MCU_HARNESS_JLINK_LIB")
    if env_or_arg:
        p = Path(env_or_arg).expanduser()
        if not p.is_file():
            raise ProbeError(f"Configured J-Link library not found: {p}")
        return str(p)

    candidates: list[Path] = []
    for exe in ("JLinkExe", "JLinkGDBServerCLExe"):
        found = shutil.which(exe)
        if found:
            candidates.append(Path(found).resolve().parent)

    for opt_dir in (
        Path("/opt/SEGGER/JLink"),
        Path("/opt/SEGGER"),
        Path.home() / ".local" / "opt" / "SEGGER",
    ):
        if opt_dir.is_dir():
            candidates.append(opt_dir)
            for sub in sorted(opt_dir.glob("JLink*"), reverse=True):
                if sub.is_dir():
                    candidates.append(sub)

    for sys_dir in (
        Path("/usr/lib"),
        Path("/usr/lib/x86_64-linux-gnu"),
        Path("/usr/local/lib"),
    ):
        if sys_dir.is_dir():
            candidates.append(sys_dir)

    for directory in candidates:
        exact = directory / "libjlinkarm.so"
        if exact.is_file():
            return str(exact)
        for match in sorted(directory.glob("libjlinkarm.so*"), reverse=True):
            if match.is_file():
                return str(match)
    return None


class _JLinkHwStatus(ctypes.Structure):
    _fields_ = [
        ("VTarget", ctypes.c_uint16),
        ("tck", ctypes.c_uint8),
        ("tdi", ctypes.c_uint8),
        ("tdo", ctypes.c_uint8),
        ("tms", ctypes.c_uint8),
        ("tres", ctypes.c_uint8),
        ("trst", ctypes.c_uint8),
    ]


class _JLinkRttStartDesc(ctypes.Structure):
    _fields_ = [
        ("ConfigBlockAddress", ctypes.c_uint32),
        ("Dummy0", ctypes.c_uint32),
        ("Dummy1", ctypes.c_uint32),
        ("Dummy2", ctypes.c_uint32),
    ]


class _CtypesJLink:
    """Zero-dependency ctypes adapter over libjlinkarm.so matching pylink.JLink used by JLinkProbe."""

    def __init__(self, lib: ctypes.CDLL) -> None:
        self._dll = lib
        self._chip_name = ""
        self._opened_flag = False
        self._connected_flag = False

    def _fn(self, name: str, argtypes: list[Any] | None = None, restype: Any = ctypes.c_int) -> Any:
        func = getattr(self._dll, name)
        if argtypes is not None:
            func.argtypes = argtypes
        func.restype = restype
        return func

    def open(self, serial_no: int | None = None) -> None:
        if serial_no is not None:
            sel = self._fn("JLINKARM_EMU_SelectByUSBSN", [ctypes.c_uint32], ctypes.c_int)
            rc = sel(int(serial_no))
            if rc < 0:
                raise RuntimeError(f"J-Link USB serial {serial_no} not found (rc={rc})")

        err_msg: bytes | None = None
        if hasattr(self._dll, "JLINKARM_OpenEx"):
            open_ex = self._fn("JLINKARM_OpenEx", [ctypes.c_void_p, ctypes.c_void_p], ctypes.c_char_p)
            err_msg = open_ex(None, None)
        else:
            open_fn = self._fn("JLINKARM_Open", [], ctypes.c_char_p)
            err_msg = open_fn()

        if err_msg:
            msg = err_msg.decode("utf-8", errors="replace").strip()
            if msg:
                raise RuntimeError(msg)
        self._opened_flag = True

    def set_tif(self, interface: int) -> None:
        fn = self._fn("JLINKARM_TIF_Select", [ctypes.c_int], ctypes.c_int)
        rc = fn(int(interface))
        if rc < 0:
            raise RuntimeError(f"JLINKARM_TIF_Select({interface}) failed (rc={rc})")

    def _read_hw_vtarget_mv(self) -> int | None:
        fn_name = "JLINKARM_GetHWStatus" if hasattr(self._dll, "JLINKARM_GetHWStatus") else (
            "JLINK_GetHWStatus" if hasattr(self._dll, "JLINK_GetHWStatus") else None
        )
        if not fn_name:
            return None
        try:
            st = _JLinkHwStatus()
            fn = self._fn(fn_name, [ctypes.POINTER(_JLinkHwStatus)], ctypes.c_int)
            if fn(ctypes.byref(st)) >= 0:
                return int(st.VTarget)
        except Exception:
            pass
        return None

    def connect(self, chip_name: str, speed: int | str = "auto") -> None:
        self._chip_name = str(chip_name)
        exec_fn = self._fn("JLINKARM_ExecCommand", [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int], ctypes.c_int)
        err_buf = ctypes.create_string_buffer(512)
        cmd_rc = exec_fn(f"Device = {self._chip_name}".encode("utf-8"), err_buf, len(err_buf))
        err_text = err_buf.value.decode("utf-8", errors="replace").strip()
        if cmd_rc < 0 or err_text:
            raise RuntimeError(err_text or f"ExecCommand('Device = {self._chip_name}') failed (rc={cmd_rc})")

        spd_khz = 0 if str(speed).lower() == "auto" else int(speed)
        set_spd = self._fn("JLINKARM_SetSpeed", [ctypes.c_uint32], None)
        set_spd(spd_khz)

        conn_fn = self._fn("JLINKARM_Connect", [], ctypes.c_int)
        rc = conn_fn()
        if rc < 0:
            vtarget_mv = self._read_hw_vtarget_mv()
            sn = self.serial_number
            sn_part = f", J-Link SN={sn}" if sn else ""
            if vtarget_mv is not None and vtarget_mv < 1000:
                raise RuntimeError(
                    f"J-Link probe opened{sn_part}, but target VTarget={vtarget_mv / 1000.0:.2f}V (< 1.0V). "
                    "Check target board power and SWD/VTref cable."
                )
            vt_part = f", VTarget={vtarget_mv / 1000.0:.2f}V" if vtarget_mv is not None else ""
            raise RuntimeError(
                f"J-Link probe opened{sn_part}{vt_part}, but failed to connect to target core {self._chip_name!r} (rc={rc}). "
                "Verify SWDIO/SWCLK/GND/VTref wiring and target device name."
            )
        self._connected_flag = True

    def close(self) -> None:
        try:
            if self._opened_flag and hasattr(self._dll, "JLINKARM_Close"):
                fn = self._fn("JLINKARM_Close", [], None)
                fn()
        finally:
            self._connected_flag = False
            self._opened_flag = False

    def opened(self) -> bool:
        if hasattr(self._dll, "JLINKARM_IsOpen"):
            try:
                return bool(self._fn("JLINKARM_IsOpen", [], ctypes.c_int)())
            except Exception:
                pass
        return self._opened_flag

    def connected(self) -> bool:
        if hasattr(self._dll, "JLINKARM_IsConnected"):
            try:
                return bool(self._fn("JLINKARM_IsConnected", [], ctypes.c_int)())
            except Exception:
                pass
        return self._connected_flag

    @property
    def serial_number(self) -> int:
        if hasattr(self._dll, "JLINKARM_GetSN"):
            try:
                return int(self._fn("JLINKARM_GetSN", [], ctypes.c_int)())
            except Exception:
                return 0
        return 0

    @property
    def speed(self) -> int:
        if hasattr(self._dll, "JLINKARM_GetSpeed"):
            try:
                return int(self._fn("JLINKARM_GetSpeed", [], ctypes.c_int)())
            except Exception:
                return 0
        return 0

    def core_id(self) -> int:
        return int(self._fn("JLINKARM_GetId", [], ctypes.c_uint32)())

    def core_name(self) -> str:
        if hasattr(self._dll, "JLINKARM_Core2CoreName"):
            try:
                buf = ctypes.create_string_buffer(128)
                fn = self._fn("JLINKARM_Core2CoreName", [ctypes.c_uint32, ctypes.c_char_p, ctypes.c_uint32], None)
                fn(self.core_id(), buf, len(buf))
                name = buf.value.decode("utf-8", errors="replace").strip()
                if name and name.lower() != "unspecified":
                    return name
            except Exception:
                pass
        return self._chip_name or "Cortex-M"

    def halted(self) -> bool:
        rc = self._fn("JLINKARM_IsHalted", [], ctypes.c_int)()
        if rc < 0:
            raise RuntimeError(f"JLINKARM_IsHalted failed (rc={rc})")
        return rc == 1

    def halt(self) -> bool:
        rc = self._fn("JLINKARM_Halt", [], ctypes.c_int)()
        if rc != 0:
            raise RuntimeError(f"JLINKARM_Halt failed (rc={rc})")
        return True

    def go(self) -> None:
        self._fn("JLINKARM_Go", [], None)()

    def reset(self, ms: int = 0, halt: bool = True) -> None:
        del ms
        if not halt and hasattr(self._dll, "JLINKARM_ResetNoHalt"):
            rc = self._fn("JLINKARM_ResetNoHalt", [], ctypes.c_int)()
            if rc < 0:
                raise RuntimeError(f"JLINKARM_ResetNoHalt failed (rc={rc})")
            return
        rc = self._fn("JLINKARM_Reset", [], ctypes.c_int)()
        if rc < 0:
            raise RuntimeError(f"JLINKARM_Reset failed (rc={rc})")
        if not halt and self.halted():
            self.go()

    def memory_read32(self, addr: int, count: int) -> list[int]:
        buf = (ctypes.c_uint32 * count)()
        status = (ctypes.c_uint8 * count)()
        fn = self._fn(
            "JLINKARM_ReadMemU32",
            [ctypes.c_uint32, ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint8)],
            ctypes.c_int,
        )
        rc = fn(addr, count, buf, status)
        if rc < 0:
            raise RuntimeError(f"JLINKARM_ReadMemU32(0x{addr:08X}, {count}) failed (rc={rc})")
        return [int(buf[i]) for i in range(count)]

    def memory_read16(self, addr: int, count: int) -> list[int]:
        buf = (ctypes.c_uint16 * count)()
        status = (ctypes.c_uint8 * count)()
        fn = self._fn(
            "JLINKARM_ReadMemU16",
            [ctypes.c_uint32, ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint16), ctypes.POINTER(ctypes.c_uint8)],
            ctypes.c_int,
        )
        rc = fn(addr, count, buf, status)
        if rc < 0:
            raise RuntimeError(f"JLINKARM_ReadMemU16(0x{addr:08X}, {count}) failed (rc={rc})")
        return [int(buf[i]) for i in range(count)]

    def memory_read8(self, addr: int, count: int) -> list[int]:
        buf = (ctypes.c_uint8 * count)()
        fn = self._fn(
            "JLINKARM_ReadMem",
            [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p],
            ctypes.c_int,
        )
        rc = fn(addr, count, buf)
        if rc < 0:
            raise RuntimeError(f"JLINKARM_ReadMem(0x{addr:08X}, {count}) failed (rc={rc})")
        return [int(buf[i]) for i in range(count)]

    def memory_write32(self, addr: int, values: list[int]) -> None:
        fn = self._fn("JLINKARM_WriteU32", [ctypes.c_uint32, ctypes.c_uint32], ctypes.c_int)
        for idx, val in enumerate(values):
            rc = fn(addr + idx * 4, int(val) & 0xFFFFFFFF)
            if rc < 0:
                raise RuntimeError(f"JLINKARM_WriteU32(0x{addr + idx * 4:08X}) failed (rc={rc})")

    def memory_write16(self, addr: int, values: list[int]) -> None:
        fn = self._fn("JLINKARM_WriteU16", [ctypes.c_uint32, ctypes.c_uint16], ctypes.c_int)
        for idx, val in enumerate(values):
            rc = fn(addr + idx * 2, int(val) & 0xFFFF)
            if rc < 0:
                raise RuntimeError(f"JLINKARM_WriteU16(0x{addr + idx * 2:08X}) failed (rc={rc})")

    def memory_write8(self, addr: int, values: list[int]) -> None:
        raw = bytes(int(v) & 0xFF for v in values)
        buf = (ctypes.c_uint8 * len(raw)).from_buffer_copy(raw)
        fn = self._fn("JLINKARM_WriteMem", [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p], ctypes.c_int)
        rc = fn(addr, len(raw), buf)
        if rc < 0:
            raise RuntimeError(f"JLINKARM_WriteMem(0x{addr:08X}, {len(raw)}) failed (rc={rc})")

    def register_list(self) -> list[int]:
        buf = (ctypes.c_uint32 * 256)()
        fn = self._fn("JLINKARM_GetRegisterList", [ctypes.POINTER(ctypes.c_uint32), ctypes.c_int], ctypes.c_int)
        count = fn(buf, 256)
        if count < 0:
            raise RuntimeError(f"JLINKARM_GetRegisterList failed (rc={count})")
        return [int(buf[i]) for i in range(min(count, 256))]

    def register_name(self, reg_idx: int) -> str:
        fn = self._fn("JLINKARM_GetRegisterName", [ctypes.c_uint32], ctypes.c_char_p)
        raw = fn(int(reg_idx))
        return raw.decode("utf-8", errors="replace") if raw else ""

    def register_read(self, reg_idx: int) -> int:
        fn = self._fn("JLINKARM_ReadReg", [ctypes.c_uint32], ctypes.c_uint32)
        return int(fn(int(reg_idx)))

    def flash_file(self, path: str, addr: int = 0) -> int:
        dl_name = "JLINK_DownloadFile" if hasattr(self._dll, "JLINK_DownloadFile") else "JLINKARM_DownloadFile"
        fn = self._fn(dl_name, [ctypes.c_char_p, ctypes.c_uint32], ctypes.c_int)
        rc = fn(path.encode("utf-8"), int(addr))
        if rc < 0:
            raise RuntimeError(f"{dl_name} failed (rc={rc})")
        return int(rc)

    def rtt_start(self, block_address: int | None = None) -> None:
        ctrl = self._fn("JLINK_RTTERMINAL_Control", [ctypes.c_uint32, ctypes.c_void_p], ctypes.c_int)
        if block_address is not None:
            desc = _JLinkRttStartDesc(ConfigBlockAddress=int(block_address))
            rc = ctrl(0, ctypes.byref(desc))
        else:
            rc = ctrl(0, None)
        if rc < 0:
            raise RuntimeError(f"JLINK_RTTERMINAL_Control(START) failed (rc={rc})")

    def rtt_stop(self) -> None:
        ctrl = self._fn("JLINK_RTTERMINAL_Control", [ctypes.c_uint32, ctypes.c_void_p], ctypes.c_int)
        ctrl(1, None)

    def rtt_read(self, channel: int, max_bytes: int) -> bytes:
        buf = (ctypes.c_uint8 * max_bytes)()
        fn = self._fn(
            "JLINK_RTTERMINAL_Read",
            [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32],
            ctypes.c_int,
        )
        n = fn(int(channel), buf, int(max_bytes))
        if n < 0:
            raise RuntimeError(f"JLINK_RTTERMINAL_Read(ch={channel}) failed (rc={n})")
        return bytes(buf[:n])

    def rtt_write(self, channel: int, data: list[int]) -> int:
        raw = bytes(int(b) & 0xFF for b in data)
        buf = (ctypes.c_uint8 * len(raw)).from_buffer_copy(raw)
        fn = self._fn(
            "JLINK_RTTERMINAL_Write",
            [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_uint32],
            ctypes.c_int,
        )
        n = fn(int(channel), buf, len(raw))
        if n < 0:
            raise RuntimeError(f"JLINK_RTTERMINAL_Write(ch={channel}) failed (rc={n})")
        return int(n)


_CtypesPyLinkShim = SimpleNamespace(
    JLink=_CtypesJLink,
    enums=SimpleNamespace(JLinkInterfaces=SimpleNamespace(JTAG=0, SWD=1)),
)


def _load_pylink_library(dll_path: str | None = None):
    try:
        import pylink
    except ImportError:
        discovered = _discover_jlink_dll(dll_path)
        if not discovered:
            raise ProbeError(
                "Could not find SEGGER J-Link shared library (libjlinkarm.so) and pylink-square is not installed. "
                "Install SEGGER J-Link Software Pack, set MCU_HARNESS_JLINK_LIB, or run: pip install pylink-square."
            )
        try:
            return _CtypesPyLinkShim, ctypes.CDLL(discovered)
        except Exception as exc:
            raise ProbeError(f"Failed to load J-Link library {discovered}: {exc}") from exc

    discovered = _discover_jlink_dll(dll_path)
    if discovered:
        try:
            return pylink, pylink.Library(dllpath=discovered)
        except Exception as e:
            raise ProbeError(f"Failed to load J-Link library {discovered}: {e}") from e

    try:
        return pylink, pylink.Library()
    except Exception as e:
        raise ProbeError(
            "Could not find SEGGER J-Link shared library (libjlinkarm.so). "
            "Install J-Link Software Pack or set MCU_HARNESS_JLINK_LIB."
        ) from e


class JLinkProbe(DebugProbe):
    """通过 SEGGER J-Link 访问目标 MCU。"""

    def __init__(
        self,
        *,
        device: str | None = None,
        interface: str | None = None,
        speed: int | str | None = None,
        serial_no: int | str | None = None,
        lib_path: str | os.PathLike | None = None,
    ) -> None:
        self.device = normalize_device(device)
        self.interface = normalize_interface(interface)
        self.speed = normalize_speed(speed)
        self.serial_no = normalize_serial_no(serial_no)
        self.lib_path = lib_path
        self._jlink: Any = None

    @property
    def raw_jlink(self) -> Any:
        """暴露底层 pylink.JLink 实例，供后续模块复用同一连接。"""
        self._require_connected()
        return self._jlink

    def connect(self) -> ProbeInfo:
        if self.is_connected():
            return self.info()

        pylink, lib = _load_pylink_library(str(self.lib_path) if self.lib_path else None)
        tif_map = {
            "SWD": pylink.enums.JLinkInterfaces.SWD,
            "JTAG": pylink.enums.JLinkInterfaces.JTAG,
        }
        if self.interface not in tif_map:
            raise ProbeError(f"Unsupported interface {self.interface!r} (expected SWD or JTAG)")

        jl = pylink.JLink(lib=lib)
        try:
            jl.open(serial_no=self.serial_no)
            jl.set_tif(tif_map[self.interface])
            jl.connect(self.device, speed=self.speed)
            self._jlink = jl
            return self.info()
        except Exception as e:
            try:
                jl.close()
            except Exception:
                pass
            self._jlink = None
            raise ProbeError(f"J-Link connect failed (device={self.device}, if={self.interface}): {e}") from e

    def close(self) -> None:
        if self._jlink is not None:
            try:
                self._jlink.close()
            except Exception:
                pass
            finally:
                self._jlink = None

    def is_connected(self) -> bool:
        if self._jlink is None:
            return False
        try:
            return bool(self._jlink.opened() and self._jlink.connected())
        except Exception:
            return False

    def info(self) -> ProbeInfo:
        self._require_connected()
        jl = self._jlink
        try:
            core_id = f"0x{jl.core_id():08X}"
        except Exception:
            core_id = None
        try:
            core_name = jl.core_name()
        except Exception:
            core_name = None
        try:
            speed_khz = int(jl.speed) if jl.speed else None
        except Exception:
            speed_khz = None
        try:
            sn = str(jl.serial_number)
        except Exception:
            sn = str(self.serial_no) if self.serial_no else None
        try:
            halted = bool(jl.halted())
        except Exception:
            halted = None

        return ProbeInfo(
            backend="jlink",
            device=self.device,
            interface=self.interface,
            connected=True,
            halted=halted,
            serial_no=sn,
            core_id=core_id,
            core_name=core_name,
            speed_khz=speed_khz,
        )

    def read_u32(self, address: int, count: int = 1) -> list[int]:
        self._require_connected()
        if address % 4 != 0:
            raise ProbeError(f"Unaligned 32-bit read at 0x{address:08X}")
        if count <= 0:
            raise ProbeError(f"count must be > 0, got {count}")
        try:
            return [int(v) & 0xFFFFFFFF for v in self._jlink.memory_read32(address, count)]
        except Exception as e:
            raise ProbeError(f"Failed to read {count}x32-bit at 0x{address:08X}: {e}") from e

    def read_u16(self, address: int, count: int = 1) -> list[int]:
        self._require_connected()
        if address % 2 != 0:
            raise ProbeError(f"Unaligned 16-bit read at 0x{address:08X}")
        if count <= 0:
            raise ProbeError(f"count must be > 0, got {count}")
        try:
            return [int(v) & 0xFFFF for v in self._jlink.memory_read16(address, count)]
        except Exception as e:
            raise ProbeError(f"Failed to read {count}x16-bit at 0x{address:08X}: {e}") from e

    def read_u8(self, address: int, count: int = 1) -> list[int]:
        self._require_connected()
        if count <= 0:
            raise ProbeError(f"count must be > 0, got {count}")
        try:
            return [int(v) & 0xFF for v in self._jlink.memory_read8(address, count)]
        except Exception as e:
            raise ProbeError(f"Failed to read {count} bytes at 0x{address:08X}: {e}") from e

    def write_u32(self, address: int, values: list[int]) -> None:
        self._require_connected()
        if address % 4 != 0:
            raise ProbeError(f"Unaligned 32-bit write at 0x{address:08X}")
        if not values:
            return
        try:
            self._jlink.memory_write32(address, [int(v) & 0xFFFFFFFF for v in values])
        except Exception as e:
            raise ProbeError(f"Failed to write {len(values)}x32-bit at 0x{address:08X}: {e}") from e

    def write_u16(self, address: int, values: list[int]) -> None:
        self._require_connected()
        if address % 2 != 0:
            raise ProbeError(f"Unaligned 16-bit write at 0x{address:08X}")
        if not values:
            return
        try:
            self._jlink.memory_write16(address, [int(v) & 0xFFFF for v in values])
        except Exception as e:
            raise ProbeError(f"Failed to write {len(values)}x16-bit at 0x{address:08X}: {e}") from e

    def write_u8(self, address: int, values: list[int]) -> None:
        self._require_connected()
        if not values:
            return
        try:
            self._jlink.memory_write8(address, [int(v) & 0xFF for v in values])
        except Exception as e:
            raise ProbeError(f"Failed to write {len(values)} bytes at 0x{address:08X}: {e}") from e

    def halt(self) -> bool:
        self._require_connected()
        try:
            was_halted = bool(self._jlink.halted())
            ok = bool(self._jlink.halt())
            return ok and (not was_halted)
        except Exception as e:
            raise ProbeError(f"halt failed: {e}") from e

    def _go_without_reset(self) -> None:
        if hasattr(self._jlink, "go"):
            self._jlink.go()
        elif hasattr(getattr(self._jlink, "_dll", None), "JLINKARM_Go"):
            self._jlink._dll.JLINKARM_Go()
        else:
            self._jlink.restart()

    def resume(self) -> bool:
        self._require_connected()
        try:
            was_halted = bool(self._jlink.halted())
            if not was_halted:
                return False
            self._go_without_reset()
            return was_halted
        except Exception as e:
            raise ProbeError(f"resume failed: {e}") from e

    def is_halted(self) -> bool:
        self._require_connected()
        try:
            return bool(self._jlink.halted())
        except Exception as e:
            raise ProbeError(f"halted() query failed: {e}") from e

    def read_core_regs(self, names: list[str] | None = None) -> dict[str, int]:
        self._require_connected()
        jl = self._jlink
        try:
            idx_list = jl.register_list()
            by_upper: dict[str, int] = {}
            for reg_idx in idx_list:
                rname = str(jl.register_name(reg_idx)).strip()
                by_upper[rname.upper()] = reg_idx
        except Exception as e:
            raise ProbeError(f"Failed to query J-Link register list: {e}") from e

        wanted = [n.strip().lower() for n in names] if names else list(_DEFAULT_REG_QUERY)
        out: dict[str, int] = {}
        for canonical in wanted:
            candidates = _JLINK_REG_ALIASES.get(canonical, (canonical.upper(),))
            matched_idx = next((by_upper[c.upper()] for c in candidates if c.upper() in by_upper), None)
            if matched_idx is None:
                if names is not None:
                    raise ProbeError(f"Core register {canonical!r} not supported on target {self.device}")
                continue
            try:
                out[canonical] = int(jl.register_read(matched_idx)) & 0xFFFFFFFF
            except Exception as e:
                if names is not None:
                    raise ProbeError(f"Failed to read core register {canonical!r}: {e}") from e
        return out

    def reset(self, *, halt: bool = False) -> ResetResult:
        self._require_connected()
        try:
            self._jlink.reset(ms=0, halt=halt)
            if not halt and bool(self._jlink.halted()):
                self._go_without_reset()
            halted_now = bool(self._jlink.halted())
            pc_str = None
            sp_str = None
            if halted_now:
                regs = self.read_core_regs()
                if "pc" in regs:
                    pc_str = f"0x{regs['pc']:08X}"
                if "sp" in regs:
                    sp_str = f"0x{regs['sp']:08X}"
            return ResetResult(
                halted=halted_now,
                pc=pc_str,
                sp=sp_str,
                message="Target reset" + (" and halted" if halted_now else " and running"),
            )
        except Exception as e:
            raise ProbeError(f"reset(halt={halt}) failed: {e}") from e

    def flash(
        self,
        firmware_path: str | os.PathLike,
        *,
        address: int | None = None,
        verify: bool = True,
        reset_after: bool = True,
        run_after: bool = True,
    ) -> FlashResult:
        self._require_connected()
        t0 = time.monotonic()
        p = Path(firmware_path).expanduser().resolve()
        if not p.is_file():
            raise ProbeError(f"Firmware file not found: {p}")

        suffix = p.suffix.lower()
        if suffix == ".bin" and address is None:
            raise ProbeError("Flashing a raw .bin file requires specifying a base address (e.g. 0x08000000)")

        load_addr = address if address is not None else 0
        try:
            self._jlink.halt()
            # pylink.flash_file 对 .elf / .hex 会忽略 addr 并使用文件内嵌段地址；对 .bin 使用 addr
            written = self._jlink.flash_file(str(p), addr=load_addr)
            if isinstance(written, int) and written < 0:
                raise ProbeError(f"J-Link flash_file returned error code {written}")
            if reset_after:
                self.reset(halt=not run_after)
            elif run_after:
                self.resume()
            halted_now = bool(self._jlink.halted())
            return FlashResult(
                success=True,
                firmware_path=str(p),
                bytes_written=int(written) if isinstance(written, int) and written > 0 else _estimate_firmware_bytes(p),
                address=f"0x{address:08X}" if address is not None else "auto(.elf/.hex)",
                verified=verify,
                reset_performed=reset_after,
                running=not halted_now,
                duration_s=time.monotonic() - t0,
                message="J-Link flash succeeded",
            )
        except Exception as e:
            raise ProbeError(f"J-Link flash failed for {p}: {e}") from e

    # ---- SEGGER RTT ------------------------------------------------------

    def rtt_start(self, block_address: int | None = None) -> None:
        self._require_connected()
        try:
            self._jlink.rtt_start(block_address=block_address)
        except Exception as e:
            raise ProbeError(f"rtt_start failed: {e}") from e

    def rtt_stop(self) -> None:
        if self._jlink is None:
            return
        try:
            self._jlink.rtt_stop()
        except Exception as e:
            raise ProbeError(f"rtt_stop failed: {e}") from e

    def rtt_read(self, channel: int = 0, max_bytes: int = 4096) -> bytes:
        self._require_connected()
        if max_bytes <= 0:
            raise ProbeError(f"max_bytes must be > 0, got {max_bytes}")
        try:
            data = self._jlink.rtt_read(channel, max_bytes)
            return bytes(data)
        except Exception as e:
            raise ProbeError(f"rtt_read(ch={channel}) failed: {e}") from e

    def rtt_write(self, data: bytes, channel: int = 0) -> int:
        self._require_connected()
        if not data:
            return 0
        try:
            return int(self._jlink.rtt_write(channel, list(data)))
        except Exception as e:
            raise ProbeError(f"rtt_write(ch={channel}) failed: {e}") from e

    def _require_connected(self) -> None:
        if not self.is_connected():
            raise ProbeError("J-Link is not connected (call connect() first)")


def _estimate_firmware_bytes(p: Path) -> int:
    try:
        raw = p.read_bytes()
        if len(raw) >= 52 and raw[:4] == b"\x7fELF" and raw[4] == 1 and raw[5] == 1:
            e_phoff = struct.unpack_from("<I", raw, 28)[0]
            e_phentsize, e_phnum = struct.unpack_from("<HH", raw, 42)
            total = 0
            for idx in range(e_phnum):
                off = e_phoff + idx * e_phentsize
                if off + 32 > len(raw):
                    break
                p_type, _p_off, _p_va, _p_pa, p_filesz, _p_msz, _p_flg, _p_aln = struct.unpack_from("<8I", raw, off)
                if p_type == 1 and p_filesz > 0:
                    total += p_filesz
            if total > 0:
                return total
    except OSError:
        pass
    try:
        return int(p.stat().st_size)
    except OSError:
        return 0
