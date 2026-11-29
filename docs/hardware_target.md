# 目标硬件与技术决策记录

> 本文件会随开发推进持续更新，记录“为什么这么选”，方便以后回顾。

## 1. 目标硬件与通用扩展覆盖

| 项目 | 首发参考硬件 | 现已扩展支持的通用范围 |
|---|---|---|
| MCU | **STM32H563**（Cortex-M33，Armv8-M Mainline） | **ARM Cortex-M 全系**（M0/M0+/M23/M3/M4/M7/M33/M55/M85），自动按 `.ioc` / 编译宏识别 STM32/GD32/AT32/RP2040/nRF52 等 |
| 调试器 | **SEGGER J-Link** | **J-Link**（`pylink-square`）+ **OpenOCD TCL RPC**（兼容 ST-Link、CMSIS-DAP / DAPLink）+ **MockProbe** |
| 人工调试 IDE | **Ozone** | Ozone 给人看，Harness / MCU Harness Studio 给 AI 与工程师联调使用，两者非侵入共存 |
| 主机 / 桌面端 | Arch Linux | Linux 跨发行版通用（`.deb` / `AppImage`），并配有 Windows MSVC + Inno Setup 发布 CI（CMake / Ninja / Make + GCC / OpenOCD / J-Link / Qt 6） |

## 2. 调试后端选型

| 方案 | 适合做什么 | 当前实现状态 |
|---|---|---|
| **pylink-square**（调用 `libjlinkarm.so` / `JLinkARM.dll`） | 读写内存、暂停/恢复、读核心寄存器、烧录、**内置 RTT 读写** | **已落地**：`JLinkProbe` 负责免复位附着、AHB-AP 免停机读、`JLINKARM_Go` 与实时 RTT |
| **OpenOCD TCL RPC** | 兼容 ST-Link、CMSIS-DAP / DAPLink 与多厂商目标板 | **已落地**：`OpenOCDProbe` 支持内存、内核寄存器与烧录校验 |
| **纯 Python ELF/DWARF + `addr2line`** | `.symtab` 解析、DWARF v2~v5 Live Watch、`diagnose_crash` 源码行号还原 | **已落地**（`JLinkGDBServerCLExe + pygdbmi` 仅在需要源码级断点时可选扩展） |
| **MockProbe + MockLlmProvider** | 无硬件故障注入、离线 UI/单元测试与流式 `--mock-llm` 演示 | **已落地**：支持离线单元测试与 Studio 桌面端零硬件体验 |
| Ozone | 人工图形化调试 | 不由 AI 控制；AI 给出 `file:line`，人在 Ozone 中复核 |

架构上抽象出统一的 `DebugProbe` 接口（read_memory / halt / resume / read_core_regs / rtt_read ...），
上层工具不关心底下是 pylink 还是 GDB，以后换 probe-rs / OpenOCD 也只需新增一个实现。

> [!NOTE] 待实机验证
> J-Link DLL 支持多个应用同时连接同一个探针（例如 Ozone 调试时再开 RTT Viewer）。
> 需要实测：Ozone 打开时，Harness 通过 pylink 读内存 / RTT 是否稳定；以及 AI 暂停内核时 Ozone 的表现。

## 3. TrustZone 注意事项

* STM32H563 的外设有 **非安全别名（0x4xxx_xxxx）** 与 **安全别名（0x5xxx_xxxx）**，SVD 中通常同时包含 `SEC_` 前缀的外设。
* 若开启了 `TZEN`，调试器访问权限与当前安全状态相关，读安全别名可能失败。
* `inspect_peripheral` 需要支持选择别名，并在访问失败时给出明确提示，而不是返回一个错误的 0。

## 4. Cortex-M 全系死机诊断要点（已落地）

[`cortex_m.py`](../src/mcu_harness/crash/cortex_m.py) 已全面支持 **Armv6-M（M0/M0+）、Armv7-M（M3/M4/M7）与 Armv8-M（M23/M33/M55/M85）** 死机自动尸检，针对 M33 额外处理：

* **SFSR / SFAR**（SecureFault，0xE000EDE4 / 0xE000EDE8）
* **CFSR.UFSR.STKOF**：栈溢出（MSPLIM / PSPLIM 栈限制寄存器触发），M33 上非常常见
* **EXC_RETURN** 新位域：`S`（安全状态）、`DCRS`、`FType`（是否带 FPU 扩展栈帧）、`Mode`、`SPSEL`、`ES`
* 栈帧选择：MSP_S / PSP_S / MSP_NS / PSP_NS 四个栈指针与 `.elf` / `addr2line` 行号还原

## 5. 不可绕过安全护栏（HITL `SafetyGuard` + `HarnessInterlock`，已落地）

STM32H5 用 **Product State** 取代了 F4 的 RDP Level：

| Product State | 风险 |
|---|---|
| Open | 正常开发状态 |
| Provisioning / iROT-Provisioned / TZ-Closed / Closed | 调试受限，回退需要 Debug Authentication |
| **Locked** | **不可逆**，芯片永久锁死调试 |

当前实现策略（在工具 Schema 中物理移除 `confirm` 参数，由宿主 [`HarnessInterlock`](../src/mcu_harness/agent/interlock.py) 与 [`SafetyGuard`](../src/mcu_harness/safety/guard.py) 强制执行）：

| 操作 | 策略 |
|---|---|
| 写 STM32 Option Bytes / `Product State` / RDP 防砖区间 | **默认硬拒绝**（不调用人工确认弹窗，直接拦截） |
| Mass Erase / `flash_firmware` / `run_hil_tests` | **每次强制 HITL 人工确认**（禁用“本会话允许”缓存，附带 CMSIS-SVD 位域解码预览） |
| 写普通外设控制寄存器 / 工作区文件写入 | 生成 **SVD 位域变更预览** 或 **Unified Diff 预览**，交由 TUI 或 Studio 审批弹窗确认 |
| 读内存、读寄存器、DWARF Live Watch、RTOS 透视、RTT / UART 日志 | 自动放行（0 审批摩擦）并记入审计轨迹 |

## 6. 主机软件与构建依赖

```bash
# 交叉工具链（以 Linux 为例）
sudo apt install gcc-arm-none-eabi gdb-multiarch cmake ninja-build   # Debian/Ubuntu
# 或 sudo pacman -S arm-none-eabi-gcc arm-none-eabi-newlib arm-none-eabi-gdb cmake ninja

# 桌面端 GUI 构建依赖（MCU Harness Studio v2）
# Qt 6 (>= 6.8，推荐 6.11，含 Quick / QuickControls2 / Svg / Network / LinguistTools / Test) + C++20 编译器

# J-Link / OpenOCD 软件包（按实际调试器选装）
#   SEGGER J-Link（含 libjlinkarm.so、JLinkGDBServerCLExe、udev 规则）或 OpenOCD

# Python 依赖（Agent 核心引擎仅用标准库；pylink-square / fastmcp / pyserial 按需安装）
pip install -e .
```

SVD 文件来源：ST 官网 STM32H5 SVD 包、`STM32H5xx_DFP` 或 `cmsis-svd-data` 仓库（解析层 [`mcu_harness.svd`](../src/mcu_harness/svd/parser.py) 已内置纯 Python 实现，无需额外 `cmsis-svd` 第三方包）。

## 7. 已确认的项目上下文与落地状态

- [x] 固件工程支持：**CMake（Ninja/Make）与传统 Makefile** 双引擎构建及零 `bear` 生成 `compile_commands.json`
- [x] TrustZone（TZEN）与安全策略：支持 STM32H5 单地址空间及 Option Bytes / `Product State` 硬拒绝防砖护栏
- [x] 调试器兼容：`SEGGER J-Link V9.46`（非侵入读写 + RTT）与 `OpenOCD` / `MockProbe` 多后端切换
- [x] 日志与遥测通道：**SEGGER RTT + POSIX/pyserial 串口 UART** 双模非阻塞环形日志，已统一接入终端 TUI 与 **MCU Harness Studio v2** `Serial Console` 插件
