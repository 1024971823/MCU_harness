"""多探针 USB 与 SEGGER J-Link 枚举发现模块（纯标准库 + 可选 pylink）。"""

from __future__ import annotations

from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any

# (vendor_id, product_id) -> (backend, default_vendor, default_product, openocd_interface)
_KNOWN_USB_PROBES: dict[tuple[str, str], tuple[str, str, str, str]] = {
    ("0483", "3748"): ("openocd", "STMicroelectronics", "ST-LINK/V2", "interface/stlink.cfg"),
    ("0483", "374b"): ("openocd", "STMicroelectronics", "ST-LINK/V2-1", "interface/stlink.cfg"),
    ("0483", "374d"): ("openocd", "STMicroelectronics", "STLINK-V3", "interface/stlink.cfg"),
    ("0483", "374e"): ("openocd", "STMicroelectronics", "STLINK-V3", "interface/stlink.cfg"),
    ("0483", "374f"): ("openocd", "STMicroelectronics", "STLINK-V3", "interface/stlink.cfg"),
    ("0483", "3753"): ("openocd", "STMicroelectronics", "STLINK-V3", "interface/stlink.cfg"),
    ("0483", "3754"): ("openocd", "STMicroelectronics", "STLINK-V3", "interface/stlink.cfg"),
    ("0483", "3755"): ("openocd", "ARM", "CMSIS-DAP", "interface/cmsis-dap.cfg"),
    ("0d28", "0204"): ("openocd", "ARM", "CMSIS-DAP", "interface/cmsis-dap.cfg"),
    ("1fc9", "0143"): ("openocd", "NXP", "MCU-Link CMSIS-DAP", "interface/cmsis-dap.cfg"),
    ("2e8a", "000c"): ("openocd", "Raspberry Pi", "Picoprobe CMSIS-DAP", "interface/cmsis-dap.cfg"),
}


@dataclass(frozen=True)
class DiscoveredProbe:
    """已发现的硬件调试探针描述。"""

    backend: str
    vendor: str
    product: str
    serial_no: str
    vid_pid: str
    interface_hint: str = "SWD"
    openocd_interface: str = ""
    source: str = "sysfs_usb"

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def _read_sysfs_text(path: Path) -> str:
    try:
        if path.is_file():
            return path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        pass
    return ""


def discover_jlink_probes() -> list[DiscoveredProbe]:
    """若已安装 `pylink-square`，通过其官方枚举接口读取本机连接的全部 J-Link 序列号。"""
    results: list[DiscoveredProbe] = []
    try:
        import pylink  # type: ignore[import-not-found]
    except Exception:
        return results

    try:
        jl = pylink.JLink()
        emulators = jl.connected_emulators() or []
        for emu in emulators:
            sn = str(getattr(emu, "SerialNumber", "") or "").strip()
            if not sn or sn == "0":
                continue
            raw_prod = getattr(emu, "acProduct", b"")
            if isinstance(raw_prod, bytes):
                prod = raw_prod.split(b"\x00", 1)[0].decode("utf-8", errors="replace").strip()
            else:
                prod = str(raw_prod or "").strip()
            pid_int = int(getattr(emu, "ProductId", 0) or 0)
            results.append(
                DiscoveredProbe(
                    backend="jlink",
                    vendor="SEGGER",
                    product=prod or "J-Link",
                    serial_no=sn,
                    vid_pid=f"1366:{pid_int:04x}" if pid_int else "1366:*",
                    interface_hint="SWD",
                    openocd_interface="",
                    source="pylink",
                )
            )
    except Exception:
        pass
    return results


def discover_usb_probes(sysfs_root: str | Path = "/sys/bus/usb/devices") -> list[DiscoveredProbe]:
    """扫描 Linux USB sysfs 中的 SEGGER J-Link、ST-LINK 与 CMSIS-DAP 调试探针。"""
    root = Path(sysfs_root)
    if not root.is_dir():
        return []

    found: list[DiscoveredProbe] = []
    for dev_dir in sorted(root.iterdir()):
        if not dev_dir.is_dir():
            continue
        vid = _read_sysfs_text(dev_dir / "idVendor").lower()
        pid = _read_sysfs_text(dev_dir / "idProduct").lower()
        if not vid or not pid:
            continue

        if vid == "1366":
            backend, def_vendor, def_product, ocd_if = ("jlink", "SEGGER", "J-Link", "")
        elif (vid, pid) in _KNOWN_USB_PROBES:
            backend, def_vendor, def_product, ocd_if = _KNOWN_USB_PROBES[(vid, pid)]
        else:
            continue

        serial_no = _read_sysfs_text(dev_dir / "serial")
        product = _read_sysfs_text(dev_dir / "product") or def_product
        manufacturer = _read_sysfs_text(dev_dir / "manufacturer") or def_vendor
        found.append(
            DiscoveredProbe(
                backend=backend,
                vendor=manufacturer,
                product=product,
                serial_no=serial_no,
                vid_pid=f"{vid}:{pid}",
                interface_hint="SWD",
                openocd_interface=ocd_if,
                source="sysfs_usb",
            )
        )
    return found


def discover_probes(sysfs_root: str | Path = "/sys/bus/usb/devices") -> list[DiscoveredProbe]:
    """合并 J-Link 序列号枚举与 USB sysfs 枚举并去重，返回按序列号/厂商排序的探针列表。"""
    merged: list[DiscoveredProbe] = []
    seen: set[tuple[str, str]] = set()

    for item in [*discover_jlink_probes(), *discover_usb_probes(sysfs_root=sysfs_root)]:
        key = (item.backend, item.serial_no or item.vid_pid)
        if key in seen:
            continue
        seen.add(key)
        merged.append(item)

    merged.sort(key=lambda p: (0 if p.backend == "jlink" else 1, p.product, p.serial_no))
    return merged
