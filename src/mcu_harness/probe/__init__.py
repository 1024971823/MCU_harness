"""调试探针模块：DebugProbe 抽象 + SEGGER J-Link + OpenOCD + 模拟探针 + 外设现场解码。"""

from .base import DebugProbe, FlashResult, ProbeError, ProbeInfo, ResetResult, normalize_core_reg_names
from .discovery import DiscoveredProbe, discover_probes
from .jlink import JLinkProbe
from .manager import ProbeManager, default_probe_manager
from .mock import MockProbe
from .openocd import OpenOCDProbe
from .peripheral import PeripheralSnapshot, inspect_peripheral_registers

__all__ = [
    "DebugProbe",
    "DiscoveredProbe",
    "FlashResult",
    "JLinkProbe",
    "MockProbe",
    "OpenOCDProbe",
    "PeripheralSnapshot",
    "ProbeError",
    "ProbeInfo",
    "ProbeManager",
    "ResetResult",
    "default_probe_manager",
    "discover_probes",
    "inspect_peripheral_registers",
    "normalize_core_reg_names",
]
