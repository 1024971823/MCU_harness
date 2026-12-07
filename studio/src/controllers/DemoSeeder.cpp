#include "controllers/DemoSeeder.h"
#include "controllers/WorkbenchController.h"
#include "core/DiagnosticsService.h"
#include "core/UpdateManager.h"
#include "models/AuditModel.h"
#include "models/ConversationModel.h"
#include "models/LogModel.h"
#include "models/RtosTaskModel.h"
#include "models/SessionModel.h"
#include "models/WatchModel.h"

#include <QDateTime>
#include <QJsonArray>
#include <QJsonObject>

void DemoSeeder::seed(WorkbenchController *wb,
                      UpdateManager *updater,
                      DiagnosticsService *diagnostics,
                      const QString &state) {
    if (!wb) {
        return;
    }

    wb->setEngineReadyDemo(QStringLiteral("deepseek"),
                           QStringLiteral("deepseek-chat"),
                           QStringLiteral("interactive"),
                           QStringLiteral("sess-20261126-foc"),
                           state != QStringLiteral("ai-unconfigured") && state != QStringLiteral("ai-connect-dialog"),
                           (state == QStringLiteral("ai-unconfigured") || state == QStringLiteral("ai-connect-dialog"))
                               ? QStringLiteral("Missing API key for provider 'openai'")
                               : QString());
    wb->setTokenUsageText(QStringLiteral("tokens: 3,420 (2,680 in / 740 out)"));

    QVariantMap target;
    target.insert(QStringLiteral("projectDir"), QStringLiteral("/workspace/stm32h563_foc_drive"));
    target.insert(QStringLiteral("device"), QStringLiteral("STM32H563VIT6"));
    target.insert(QStringLiteral("core"), QStringLiteral("Cortex-M33"));
    target.insert(QStringLiteral("buildSystem"), QStringLiteral("cmake"));
    target.insert(QStringLiteral("elfPath"), QStringLiteral("/workspace/stm32h563_foc_drive/build/Release/motor_foc.elf"));
    target.insert(QStringLiteral("elfExists"), true);
    target.insert(QStringLiteral("svdPath"), QStringLiteral("/workspace/stm32h563_foc_drive/svd/STM32H563.svd"));
    target.insert(QStringLiteral("svdExists"), true);
    target.insert(QStringLiteral("iocPath"), QStringLiteral("/workspace/stm32h563_foc_drive/motor_foc.ioc"));
    target.insert(QStringLiteral("iocExists"), true);
    wb->setTargetMap(target);

    QVariantMap probe;
    probe.insert(QStringLiteral("connected"), true);
    probe.insert(QStringLiteral("halted"), false);
    probe.insert(QStringLiteral("device"), QStringLiteral("STM32H563VIT6"));
    probe.insert(QStringLiteral("backend"), QStringLiteral("jlink"));
    probe.insert(QStringLiteral("interface"), QStringLiteral("SWD"));
    probe.insert(QStringLiteral("serialNo"), QStringLiteral("601029481"));
    const bool faultDemo = (state == QStringLiteral("plugin-probe") || state == QStringLiteral("plugin-peripherals"));
    probe.insert(QStringLiteral("faultActive"), faultDemo);
    probe.insert(QStringLiteral("ipsr"), faultDemo ? 3 : 0);
    probe.insert(QStringLiteral("exceptionName"), faultDemo ? QStringLiteral("HardFault") : QStringLiteral("Thread Mode"));
    wb->setProbeMap(probe);

    QVariantMap rtt;
    rtt.insert(QStringLiteral("running"), true);
    rtt.insert(QStringLiteral("channel"), 0);
    rtt.insert(QStringLiteral("bufferedLines"), 6);
    rtt.insert(QStringLiteral("bytesReceived"), 412);
    wb->setRttMap(rtt);

    QVariantMap uart;
    uart.insert(QStringLiteral("running"), true);
    uart.insert(QStringLiteral("port"), QStringLiteral("/dev/ttyACM0"));
    uart.insert(QStringLiteral("baudrate"), 115200);
    uart.insert(QStringLiteral("bufferedLines"), 3);
    uart.insert(QStringLiteral("bytesReceived"), 188);
    wb->setUartMap(uart);

    wb->setStatusCardText(QStringLiteral(
        "### Hardware & Project Status\n"
        "- **Project**: `/workspace/stm32h563_foc_drive`\n"
        "- **Target**: `STM32H563VIT6` | Core: `Cortex-M33` | Build: `cmake`\n"
        "- **Artifacts**: ELF: OK (`motor_foc.elf`) | SVD: OK (`STM32H563.svd`) | IOC: OK (`motor_foc.ioc`)\n"
        "- **Probe**: `connected` (running) | backend=`jlink` | device=`STM32H563VIT6`\n"
        "- **Debug Logs**: RTT=`running` (6 lines, 412B) | UART=`running` (`/dev/ttyACM0`, 3 lines, 188B)"));

    // RTT / UART / Engine logs
    const double baseTs = 1764142600.0;
    wb->rttLogs()->clear();
    wb->rttLogs()->appendEntries({
        {1, baseTs + 0.10, QString(), QStringLiteral("[BOOT] STM32H563VIT6 SYSCLK=250MHz HSE=24MHz"), QStringLiteral("info"), QString()},
        {2, baseTs + 0.25, QString(), QStringLiteral("[FOC] TIM1 center-aligned PWM 20kHz armed"), QStringLiteral("info"), QString()},
        {3, baseTs + 0.42, QString(), QStringLiteral("[RTOS] ControlTask high-water warning: 360B free"), QStringLiteral("warn"), QString()},
        {4, baseTs + 0.70, QString(), QStringLiteral("[FAULT] UsageFault/BusFault caught at usart.c:145 (CFSR=0x00008200)"), QStringLiteral("error"), QString()},
        {5, baseTs + 0.95, QString(), QStringLiteral("[FOC] Iq_ref=1200mA Iq_meas=1185mA Vbus=24.1V"), QStringLiteral("info"), QString()},
    });

    wb->uartLogs()->clear();
    wb->uartLogs()->appendEntries({
        {1, baseTs + 0.15, QString(), QStringLiteral("UART3 DMA RX initialized @ 115200 8N1"), QStringLiteral("info"), QString()},
        {2, baseTs + 0.60, QString(), QStringLiteral("CMD> status -> MOTOR_RUN_CLOSED_LOOP"), QStringLiteral("info"), QString()},
    });

    wb->engineLogs()->clear();
    wb->engineLogs()->appendEntries({
        {1, baseTs + 0.01, QString(), QStringLiteral("[rpc] Ready: session=sess-20261126-foc backend=jlink"), QStringLiteral("info"), QString()},
        {2, baseTs + 0.50, QString(), QStringLiteral("[interlock] mode=interactive, hard_deny ranges loaded (STM32H563)"), QStringLiteral("info"), QString()},
    });

    // Live Watch
    const QStringList watchExprs = {
        QStringLiteral("g_foc_iq_ma"),
        QStringLiteral("g_pwm_duty_pct"),
        QStringLiteral("g_vbus_mv"),
        QStringLiteral("g_fault_flags"),
    };
    struct WatchSample {
        int iq;
        const char *iqHex;
        const char *pwm;
        const char *pwmHex;
        int vbus;
        const char *vbusHex;
    };
    const WatchSample samples[] = {
        {1142, "0x00000476", "41.4", "0x4225999A", 24070, "0x00005E06"},
        {1165, "0x0000048D", "41.9", "0x4227999A", 24095, "0x00005E1F"},
        {1192, "0x000004A8", "42.5", "0x422A0000", 24130, "0x00005E42"},
        {1221, "0x000004C5", "43.3", "0x422D3333", 24155, "0x00005E5B"},
        {1208, "0x000004B8", "42.8", "0x422B3333", 24140, "0x00005E4C"},
        {1176, "0x00000498", "42.0", "0x42280000", 24100, "0x00005E24"},
        {1150, "0x0000047E", "41.3", "0x42253333", 24065, "0x00005E01"},
        {1184, "0x000004A0", "42.1", "0x42286666", 24105, "0x00005E29"},
        {1215, "0x000004BF", "43.1", "0x422C6666", 24145, "0x00005E51"},
        {1204, "0x000004B4", "42.6", "0x422A6666", 24120, "0x00005E38"},
    };
    for (const WatchSample &s : samples) {
        QJsonObject frame;
        frame.insert(QStringLiteral("g_foc_iq_ma"), QJsonObject{
            {QStringLiteral("address_hex"), QStringLiteral("0x20000410")},
            {QStringLiteral("type_name"), QStringLiteral("int32_t")},
            {QStringLiteral("kind"), QStringLiteral("int")},
            {QStringLiteral("display"), QString::number(s.iq)},
            {QStringLiteral("hex"), QString::fromLatin1(s.iqHex)},
        });
        frame.insert(QStringLiteral("g_pwm_duty_pct"), QJsonObject{
            {QStringLiteral("address_hex"), QStringLiteral("0x20000418")},
            {QStringLiteral("type_name"), QStringLiteral("float")},
            {QStringLiteral("kind"), QStringLiteral("float")},
            {QStringLiteral("display"), QString::fromLatin1(s.pwm)},
            {QStringLiteral("hex"), QString::fromLatin1(s.pwmHex)},
        });
        frame.insert(QStringLiteral("g_vbus_mv"), QJsonObject{
            {QStringLiteral("address_hex"), QStringLiteral("0x20000420")},
            {QStringLiteral("type_name"), QStringLiteral("uint32_t")},
            {QStringLiteral("kind"), QStringLiteral("int")},
            {QStringLiteral("display"), QString::number(s.vbus)},
            {QStringLiteral("hex"), QString::fromLatin1(s.vbusHex)},
        });
        frame.insert(QStringLiteral("g_fault_flags"), QJsonObject{
            {QStringLiteral("address_hex"), QStringLiteral("0x20000428")},
            {QStringLiteral("type_name"), QStringLiteral("uint16_t")},
            {QStringLiteral("kind"), QStringLiteral("int")},
            {QStringLiteral("display"), QStringLiteral("0")},
            {QStringLiteral("hex"), QStringLiteral("0x0000")},
        });
        wb->watch()->updateFromSnapshot(frame, watchExprs);
    }

    // RTOS
    QVariantMap rtosMap;
    rtosMap.insert(QStringLiteral("rtos"), QStringLiteral("freertos"));
    rtosMap.insert(QStringLiteral("elfPath"), QStringLiteral("/workspace/stm32h563_foc_drive/build/Release/motor_foc.elf"));
    rtosMap.insert(QStringLiteral("tickCount"), 184920);
    rtosMap.insert(QStringLiteral("schedulerRunning"), true);
    rtosMap.insert(QStringLiteral("currentTask"), QStringLiteral("ControlTask"));
    wb->setRtosMap(rtosMap);

    QJsonArray tasksArr{
        QJsonObject{
            {QStringLiteral("name"), QStringLiteral("ControlTask")},
            {QStringLiteral("tcb_address"), QStringLiteral("0x20001800")},
            {QStringLiteral("state"), QStringLiteral("RUNNING")},
            {QStringLiteral("priority"), 5},
            {QStringLiteral("stack_size_bytes"), 2048},
            {QStringLiteral("stack_free_min_bytes"), 240},
            {QStringLiteral("stack_used_peak_pct"), 88.3},
        },
        QJsonObject{
            {QStringLiteral("name"), QStringLiteral("TelemetryTask")},
            {QStringLiteral("tcb_address"), QStringLiteral("0x20002200")},
            {QStringLiteral("state"), QStringLiteral("READY")},
            {QStringLiteral("priority"), 3},
            {QStringLiteral("stack_size_bytes"), 2048},
            {QStringLiteral("stack_free_min_bytes"), 560},
            {QStringLiteral("stack_used_peak_pct"), 72.7},
        },
        QJsonObject{
            {QStringLiteral("name"), QStringLiteral("UartDmaTask")},
            {QStringLiteral("tcb_address"), QStringLiteral("0x20002C00")},
            {QStringLiteral("state"), QStringLiteral("BLOCKED")},
            {QStringLiteral("priority"), 2},
            {QStringLiteral("stack_size_bytes"), 1536},
            {QStringLiteral("stack_free_min_bytes"), 940},
            {QStringLiteral("stack_used_peak_pct"), 38.8},
        },
        QJsonObject{
            {QStringLiteral("name"), QStringLiteral("IDLE")},
            {QStringLiteral("tcb_address"), QStringLiteral("0x20003400")},
            {QStringLiteral("state"), QStringLiteral("READY")},
            {QStringLiteral("priority"), 0},
            {QStringLiteral("stack_size_bytes"), 512},
            {QStringLiteral("stack_free_min_bytes"), 416},
            {QStringLiteral("stack_used_peak_pct"), 18.8},
        },
    };
    wb->rtosTasks()->updateTasks(tasksArr, QStringLiteral("ControlTask"));

    QJsonArray hazardsArr{
        QJsonObject{
            {QStringLiteral("severity"), QStringLiteral("critical")},
            {QStringLiteral("code"), QStringLiteral("STACK_WATERMARK_CRITICAL")},
            {QStringLiteral("task_name"), QStringLiteral("ControlTask")},
            {QStringLiteral("message"), QStringLiteral("Stack peak reached 88.3% (only 240 B free); risk of stack overflow during nested FPU ISR.")},
        },
        QJsonObject{
            {QStringLiteral("severity"), QStringLiteral("warning")},
            {QStringLiteral("code"), QStringLiteral("STACK_CAUTION")},
            {QStringLiteral("task_name"), QStringLiteral("TelemetryTask")},
            {QStringLiteral("message"), QStringLiteral("Stack peak reached 72.7% during printf/RTT formatting.")},
        },
    };
    wb->rtosHazards()->updateHazards(hazardsArr);

    // Audit Log
    const double nowSec = static_cast<double>(QDateTime::currentSecsSinceEpoch());
    QJsonArray auditArr{
        QJsonObject{
            {QStringLiteral("seq"), 4},
            {QStringLiteral("timestamp"), nowSec - 12},
            {QStringLiteral("operation"), QStringLiteral("write_memory")},
            {QStringLiteral("target"), QStringLiteral("0x40022040 (FLASH->OPTSR_PRG)")},
            {QStringLiteral("level"), QStringLiteral("hardware_danger")},
            {QStringLiteral("allowed"), false},
            {QStringLiteral("detail"), QStringLiteral("HARD DENY: Option Bytes write blocked by SafetyGuard anti-brick gate")},
        },
        QJsonObject{
            {QStringLiteral("seq"), 3},
            {QStringLiteral("timestamp"), nowSec - 48},
            {QStringLiteral("operation"), QStringLiteral("flash_firmware")},
            {QStringLiteral("target"), QStringLiteral("build/Release/motor_foc.elf")},
            {QStringLiteral("level"), QStringLiteral("hardware_danger")},
            {QStringLiteral("allowed"), true},
            {QStringLiteral("detail"), QStringLiteral("Approved once by human operator; verified 184,320 B")},
        },
        QJsonObject{
            {QStringLiteral("seq"), 2},
            {QStringLiteral("timestamp"), nowSec - 115},
            {QStringLiteral("operation"), QStringLiteral("edit_file")},
            {QStringLiteral("target"), QStringLiteral("Core/Src/usart.c")},
            {QStringLiteral("level"), QStringLiteral("workspace_write")},
            {QStringLiteral("allowed"), true},
            {QStringLiteral("detail"), QStringLiteral("Approved once by human operator")},
        },
        QJsonObject{
            {QStringLiteral("seq"), 1},
            {QStringLiteral("timestamp"), nowSec - 240},
            {QStringLiteral("operation"), QStringLiteral("probe_connect")},
            {QStringLiteral("target"), QStringLiteral("STM32H563VIT6")},
            {QStringLiteral("level"), QStringLiteral("hardware_state")},
            {QStringLiteral("allowed"), true},
            {QStringLiteral("detail"), QStringLiteral("J-Link SWD 4000 kHz")},
        },
    };
    wb->audit()->updateEntries(auditArr);

    // Sessions
    QJsonArray sessionsArr{
        QJsonObject{
            {QStringLiteral("session_id"), QStringLiteral("sess-20261126-foc")},
            {QStringLiteral("message_count"), 6},
            {QStringLiteral("updated_at"), nowSec - 30},
            {QStringLiteral("preview"), QStringLiteral("/crash BusFault during UART3 DMA RX + TIM1 FOC loop")},
            {QStringLiteral("pinned"), true},
            {QStringLiteral("archived"), false},
            {QStringLiteral("tags"), QJsonArray{QStringLiteral("HardFault"), QStringLiteral("DMA")}},
        },
        QJsonObject{
            {QStringLiteral("session_id"), QStringLiteral("sess-20261125-bringup")},
            {QStringLiteral("message_count"), 12},
            {QStringLiteral("updated_at"), nowSec - 7200},
            {QStringLiteral("preview"), QStringLiteral("/bringup Verify STM32H563 HSE 24MHz PLL and SWD probe")},
            {QStringLiteral("pinned"), false},
            {QStringLiteral("archived"), false},
            {QStringLiteral("tags"), QJsonArray{QStringLiteral("Bring-Up")}},
        },
        QJsonObject{
            {QStringLiteral("session_id"), QStringLiteral("sess-20261124-hil")},
            {QStringLiteral("message_count"), 9},
            {QStringLiteral("updated_at"), nowSec - 90000},
            {QStringLiteral("preview"), QStringLiteral("/hil tests/hil_foc_overcurrent.toml regression pass")},
            {QStringLiteral("pinned"), false},
            {QStringLiteral("archived"), true},
            {QStringLiteral("tags"), QJsonArray{QStringLiteral("HIL"), QStringLiteral("Verified")}},
        },
    };
    wb->sessions()->updateSessions(sessionsArr, QStringLiteral("sess-20261126-foc"));

    // Conversation timeline
    wb->conversation()->clear();
    if (state == QStringLiteral("agent-empty") || state == QStringLiteral("ai-unconfigured") || state == QStringLiteral("ai-connect-dialog")) {
        wb->setAgentPhaseDemo(QStringLiteral("idle"));
    } else {
        wb->conversation()->appendUserMessage(
            QStringLiteral("/crash Board resets with HardFault after ~30 s"));
        wb->conversation()->addThinkingEntry(
            QStringLiteral(
                "The target resets consistently after ~30 seconds of closed-loop operation, which points to "
                "either an accumulated buffer/stack overflow or an unguarded DMA transfer once telemetry "
                "traffic ramps up. First, I will run `diagnose_crash` on `build/Release/motor_foc.elf` to "
                "read SCB->CFSR, HFSR, BFAR, MMFAR, and unwind the stacked PC/LR frame on the Cortex-M33 "
                "before inspecting peripheral configuration and board wiring."),
            false,
            4200,
            false);
        wb->conversation()->addToolCall(
            QStringLiteral("tc-1"),
            QStringLiteral("diagnose_crash"),
            QJsonObject{{QStringLiteral("elf_path"), QStringLiteral("build/Release/motor_foc.elf")}});
        wb->conversation()->upsertToolResult(
            QStringLiteral("tc-1"),
            QStringLiteral("diagnose_crash"),
            true,
            false,
            false,
            QJsonObject{
                {QStringLiteral("fault_type"), QStringLiteral("BusFault (PRECISERR, BFARVALID)")},
                {QStringLiteral("cfsr"), QStringLiteral("0x00008200")},
                {QStringLiteral("hfsr"), QStringLiteral("0x40000000")},
                {QStringLiteral("bfar"), QStringLiteral("0x00000000")},
                {QStringLiteral("pc"), QStringLiteral("0x08004A1C")},
                {QStringLiteral("lr"), QStringLiteral("0x080049D5")},
                {QStringLiteral("source_location"), QStringLiteral("Core/Src/usart.c:145")},
                {QStringLiteral("summary"), QStringLiteral("PRECISERR BusFault at Core/Src/usart.c:145 (NULL DMA buffer pointer)")},
            },
            QString());

        if (state == QStringLiteral("agent-streaming")) {
            wb->conversation()->addThinkingEntry(
                QStringLiteral(
                    "CFSR=0x00008200 confirms a precise data bus error with BFAR=0x00000000 at `Core/Src/usart.c:145`. "
                    "Checking `Uart_StartRx()` against the board IOC and USART3/GPDMA1 pin mapping to confirm whether "
                    "the RX ring buffer handle or DMA channel initialization triggers the null dereference..."),
                true,
                0,
                true,
                QDateTime::currentMSecsSinceEpoch() - 2400);
            wb->setAgentPhaseDemo(QStringLiteral("thinking"));
        } else {
            wb->conversation()->addThinkingEntry(
                QStringLiteral(
                    "CFSR=0x00008200 with BFAR=0x00000000 identifies a NULL pointer dereference in `Uart_StartRx()` "
                    "when GPDMA1 Channel 2 wraps the telemetry RX ring buffer. Let me verify the board wiring and "
                    "USART3/GPDMA1 assignments in `motor_foc.ioc` before summarizing the register state and fix."),
                false,
                1800,
                false);
            wb->conversation()->addToolCall(
                QStringLiteral("tc-2"),
                QStringLiteral("inspect_board"),
                QJsonObject{{QStringLiteral("ioc_path"), QStringLiteral("motor_foc.ioc")}, {QStringLiteral("peripheral"), QStringLiteral("USART3")}});
            wb->conversation()->upsertToolResult(
                QStringLiteral("tc-2"),
                QStringLiteral("inspect_board"),
                true,
                false,
                false,
                QJsonObject{
                    {QStringLiteral("peripheral"), QStringLiteral("USART3")},
                    {QStringLiteral("tx_pin"), QStringLiteral("PD8")},
                    {QStringLiteral("rx_pin"), QStringLiteral("PD9")},
                    {QStringLiteral("dma_rx"), QStringLiteral("GPDMA1_Channel2")},
                    {QStringLiteral("summary"), QStringLiteral("USART3 (PD8/PD9 @ 115200 bps) mapped to GPDMA1_Channel2")},
                },
                QString());
            wb->conversation()->finishAssistantMessage(QStringLiteral(
                "### Root Cause: BusFault (`PRECISERR`) in `Uart_StartRx()`\n"
                "After ~30 s of telemetry streaming, `Uart_StartRx()` at `Core/Src/usart.c:145` passes a `NULL` "
                "ring-buffer pointer to `HAL_UART_Receive_DMA(&huart3, buf, len)` when `GPDMA1_Channel2` wraps.\n\n"
                "| Register | Value | Meaning |\n"
                "|---|---|---|\n"
                "| `SCB->CFSR` | `0x00008200` | `PRECISERR` + `BFARVALID` |\n"
                "| `SCB->HFSR` | `0x40000000` | `FORCED` escalation to HardFault |\n"
                "| `SCB->BFAR` | `0x00000000` | Null DMA destination pointer |\n"
                "| `PC / LR` | `0x08004A1C` / `0x080049D5` | `Core/Src/usart.c:145` |\n\n"
                "#### Recommended Fix\n"
                "1. Guard `if (buf == NULL || len == 0U) return HAL_ERROR;` at the entry of `Uart_StartRx()` in `Core/Src/usart.c`.\n"
                "2. Re-arm `HAL_UARTEx_ReceiveToIdle_DMA(&huart3, s_rxRingBuf, RX_BUF_LEN)` atomically inside a critical section so `buf` cannot be cleared mid-wrap.\n"
                "3. Increase `ControlTask` FreeRTOS stack from `2048 B` to `3072 B` (currently at **88.3%** peak watermark)."));
            wb->setAgentPhaseDemo(QStringLiteral("idle"));
        }
    }

    if (state == QStringLiteral("update-available") && updater) {
        updater->setDemoAvailableState();
    }
    if (state == QStringLiteral("crash") && diagnostics) {
        diagnostics->seedDemoCrashReport();
    }

    // Build & Footprint demo state
    QVariantMap lastBuild;
    lastBuild.insert(QStringLiteral("success"), true);
    lastBuild.insert(QStringLiteral("build_system"), QStringLiteral("cmake"));
    lastBuild.insert(QStringLiteral("duration_s"), 2.4);
    lastBuild.insert(QStringLiteral("total_errors"), 0);
    lastBuild.insert(QStringLiteral("total_warnings"), 1);
    lastBuild.insert(QStringLiteral("warnings"), QVariantList{
        QVariantMap{
            {QStringLiteral("file"), QStringLiteral("Core/Src/foc_loop.c")},
            {QStringLiteral("line"), 118},
            {QStringLiteral("column"), 9},
            {QStringLiteral("severity"), QStringLiteral("warning")},
            {QStringLiteral("message"), QStringLiteral("implicit conversion loses floating-point precision: 'double' to 'float'")},
            {QStringLiteral("flag"), QStringLiteral("-Wdouble-promotion")},
        }
    });

    QVariantMap footprint;
    footprint.insert(QStringLiteral("elf_path"), QStringLiteral("/workspace/stm32h563_foc_drive/build/Release/motor_foc.elf"));
    footprint.insert(QStringLiteral("flash_bytes"), 188416);
    footprint.insert(QStringLiteral("ram_bytes"), 73728);
    footprint.insert(QStringLiteral("text_bytes"), 161280);
    footprint.insert(QStringLiteral("rodata_bytes"), 23040);
    footprint.insert(QStringLiteral("data_bytes"), 4096);
    footprint.insert(QStringLiteral("bss_bytes"), 69632);
    footprint.insert(QStringLiteral("stack_headroom_bytes"), 49152);
    footprint.insert(QStringLiteral("map_regions"), QVariantList{
        QVariantMap{
            {QStringLiteral("name"), QStringLiteral("FLASH")},
            {QStringLiteral("origin"), 0x08000000},
            {QStringLiteral("used_bytes"), 188416},
            {QStringLiteral("length"), 2097152},
            {QStringLiteral("percent"), 8.98},
        },
        QVariantMap{
            {QStringLiteral("name"), QStringLiteral("RAM")},
            {QStringLiteral("origin"), 0x20000000},
            {QStringLiteral("used_bytes"), 73728},
            {QStringLiteral("length"), 655360},
            {QStringLiteral("percent"), 11.25},
        }
    });
    footprint.insert(QStringLiteral("top_flash_symbols"), QVariantList{
        QVariantMap{{QStringLiteral("name"), QStringLiteral("FOC_RunCurrentLoop")}, {QStringLiteral("size"), 6420}, {QStringLiteral("address"), QStringLiteral("0x08004120")}, {QStringLiteral("section"), QStringLiteral(".text")}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("HAL_UART_IRQHandler")}, {QStringLiteral("size"), 3840}, {QStringLiteral("address"), QStringLiteral("0x08008800")}, {QStringLiteral("section"), QStringLiteral(".text")}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("vTaskSwitchContext")}, {QStringLiteral("size"), 2912}, {QStringLiteral("address"), QStringLiteral("0x08011200")}, {QStringLiteral("section"), QStringLiteral(".text")}},
    });
    footprint.insert(QStringLiteral("top_ram_symbols"), QVariantList{
        QVariantMap{{QStringLiteral("name"), QStringLiteral("ucHeap")}, {QStringLiteral("size"), 32768}, {QStringLiteral("address"), QStringLiteral("0x20001400")}, {QStringLiteral("section"), QStringLiteral(".bss")}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("s_rxRingBuf")}, {QStringLiteral("size"), 8192}, {QStringLiteral("address"), QStringLiteral("0x20009400")}, {QStringLiteral("section"), QStringLiteral(".bss")}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("g_focCtrl")}, {QStringLiteral("size"), 1536}, {QStringLiteral("address"), QStringLiteral("0x20000400")}, {QStringLiteral("section"), QStringLiteral(".data")}},
    });
    footprint.insert(QStringLiteral("layer_contributions"), QVariantList{
        QVariantMap{{QStringLiteral("layer"), QStringLiteral("App")}, {QStringLiteral("flash_bytes"), 82400}, {QStringLiteral("flash_percent"), 43.7}, {QStringLiteral("ram_bytes"), 18432}, {QStringLiteral("ram_percent"), 25.0}},
        QVariantMap{{QStringLiteral("layer"), QStringLiteral("RTOS")}, {QStringLiteral("flash_bytes"), 44800}, {QStringLiteral("flash_percent"), 23.8}, {QStringLiteral("ram_bytes"), 36864}, {QStringLiteral("ram_percent"), 50.0}},
        QVariantMap{{QStringLiteral("layer"), QStringLiteral("HAL")}, {QStringLiteral("flash_bytes"), 61216}, {QStringLiteral("flash_percent"), 32.5}, {QStringLiteral("ram_bytes"), 18432}, {QStringLiteral("ram_percent"), 25.0}},
    });
    wb->setBuildDemo(
        lastBuild,
        footprint,
        state == QStringLiteral("plugin-build"),
        QStringLiteral("/workspace/stm32h563_foc_drive/build/Release/motor_foc.elf"));

    // Crash & SVD / Peripheral Doctor demo state
    QVariantMap crashReport;
    crashReport.insert(QStringLiteral("fault_detected"), true);
    crashReport.insert(QStringLiteral("summary"), QStringLiteral("[Cortex-M33] HardFault: Precise BusFault at Core/Src/usart.c:145"));
    crashReport.insert(QStringLiteral("active_exception"), QStringLiteral("HardFault"));
    crashReport.insert(QStringLiteral("ipsr"), 3);
    crashReport.insert(QStringLiteral("core"), QVariantMap{
        {QStringLiteral("core_name"), QStringLiteral("Cortex-M33")},
        {QStringLiteral("arch"), QStringLiteral("Armv8-M Mainline")},
    });
    crashReport.insert(QStringLiteral("scb_registers"), QVariantMap{
        {QStringLiteral("CFSR"), QStringLiteral("0x00008200")},
        {QStringLiteral("HFSR"), QStringLiteral("0x40000000")},
        {QStringLiteral("ICSR"), QStringLiteral("0x00000003")},
    });
    crashReport.insert(QStringLiteral("fault_addresses"), QVariantMap{
        {QStringLiteral("BFAR"), QStringLiteral("0x00000000")},
    });
    crashReport.insert(QStringLiteral("active_faults"), QVariantList{
        QVariantMap{
            {QStringLiteral("register"), QStringLiteral("BFSR")},
            {QStringLiteral("name"), QStringLiteral("PRECISERR")},
            {QStringLiteral("bit"), 9},
            {QStringLiteral("title"), QStringLiteral("Precise Data Bus Error")},
            {QStringLiteral("description"), QStringLiteral("DMA/load accessed unmapped address in BFAR (0x00000000).")},
        },
        QVariantMap{
            {QStringLiteral("register"), QStringLiteral("HFSR")},
            {QStringLiteral("name"), QStringLiteral("FORCED")},
            {QStringLiteral("bit"), 30},
            {QStringLiteral("title"), QStringLiteral("Escalated Configurable Fault")},
            {QStringLiteral("description"), QStringLiteral("BusFault escalated to HardFault.")},
        },
    });
    crashReport.insert(QStringLiteral("stacked_frame"), QVariantMap{
        {QStringLiteral("stack_pointer"), QStringLiteral("PSP")},
        {QStringLiteral("sp_address"), QStringLiteral("0x20001EA0")},
        {QStringLiteral("stacked_pc"), QStringLiteral("0x08004A1C")},
        {QStringLiteral("stacked_lr"), QStringLiteral("0x080049D5")},
        {QStringLiteral("stacked_xpsr"), QStringLiteral("0x61000000")},
        {QStringLiteral("r0"), QStringLiteral("0x00000000")},
        {QStringLiteral("r1"), QStringLiteral("0x20009400")},
    });
    crashReport.insert(QStringLiteral("locations"), QVariantMap{
        {QStringLiteral("stacked_pc"), QVariantMap{
            {QStringLiteral("address"), QStringLiteral("0x08004A1C")},
            {QStringLiteral("file"), QStringLiteral("Core/Src/usart.c")},
            {QStringLiteral("line"), 145},
            {QStringLiteral("function"), QStringLiteral("Uart_StartRx")},
        }},
    });
    crashReport.insert(QStringLiteral("recommendations"), QVariantList{
        QStringLiteral("Check NULL ring buffer pointer passed into HAL_UART_Receive_DMA at Core/Src/usart.c:145."),
    });

    QVariantMap svdPeripherals;
    svdPeripherals.insert(QStringLiteral("device"), QStringLiteral("STM32H563"));
    svdPeripherals.insert(QStringLiteral("peripherals"), QVariantList{
        QVariantMap{{QStringLiteral("name"), QStringLiteral("USART3")}, {QStringLiteral("group"), QStringLiteral("USART")}, {QStringLiteral("base_address"), QStringLiteral("0x40004800")}, {QStringLiteral("register_count"), 12}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("TIM1")},   {QStringLiteral("group"), QStringLiteral("TIM")},   {QStringLiteral("base_address"), QStringLiteral("0x40012C00")}, {QStringLiteral("register_count"), 20}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("GPDMA1")}, {QStringLiteral("group"), QStringLiteral("DMA")},   {QStringLiteral("base_address"), QStringLiteral("0x40020000")}, {QStringLiteral("register_count"), 24}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("GPIOA")},  {QStringLiteral("group"), QStringLiteral("GPIO")},  {QStringLiteral("base_address"), QStringLiteral("0x42020000")}, {QStringLiteral("register_count"), 10}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("GPIOD")},  {QStringLiteral("group"), QStringLiteral("GPIO")},  {QStringLiteral("base_address"), QStringLiteral("0x42020C00")}, {QStringLiteral("register_count"), 10}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("RCC")},    {QStringLiteral("group"), QStringLiteral("RCC")},   {QStringLiteral("base_address"), QStringLiteral("0x44020C00")}, {QStringLiteral("register_count"), 48}},
    });

    QVariantMap svdRegisters;
    svdRegisters.insert(QStringLiteral("peripheral"), QStringLiteral("USART3"));
    svdRegisters.insert(QStringLiteral("base_address"), QStringLiteral("0x40004800"));
    svdRegisters.insert(QStringLiteral("registers"), QVariantList{
        QVariantMap{
            {QStringLiteral("register"), QStringLiteral("CR1")},
            {QStringLiteral("address"), QStringLiteral("0x40004800")},
            {QStringLiteral("raw_hex"), QStringLiteral("0x0000002D")},
            {QStringLiteral("reset_value"), QStringLiteral("0x00000000")},
            {QStringLiteral("is_reset_value"), false},
            {QStringLiteral("changed"), false},
            {QStringLiteral("fields"), QVariantList{
                QVariantMap{{QStringLiteral("name"), QStringLiteral("UE")},     {QStringLiteral("bit_range"), QStringLiteral("[0]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("USART enabled")}},
                QVariantMap{{QStringLiteral("name"), QStringLiteral("RE")},     {QStringLiteral("bit_range"), QStringLiteral("[2]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("Receiver enabled")}},
                QVariantMap{{QStringLiteral("name"), QStringLiteral("TE")},     {QStringLiteral("bit_range"), QStringLiteral("[3]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("Transmitter enabled")}},
                QVariantMap{{QStringLiteral("name"), QStringLiteral("RXNEIE")}, {QStringLiteral("bit_range"), QStringLiteral("[5]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("RXNE interrupt enabled")}},
            }},
        },
        QVariantMap{
            {QStringLiteral("register"), QStringLiteral("ISR")},
            {QStringLiteral("address"), QStringLiteral("0x4000481C")},
            {QStringLiteral("raw_hex"), QStringLiteral("0x006000D8")},
            {QStringLiteral("reset_value"), QStringLiteral("0x006000C0")},
            {QStringLiteral("is_reset_value"), false},
            {QStringLiteral("changed"), true},
            {QStringLiteral("prev_hex"), QStringLiteral("0x006000D0")},
            {QStringLiteral("fields"), QVariantList{
                QVariantMap{{QStringLiteral("name"), QStringLiteral("ORE")},  {QStringLiteral("bit_range"), QStringLiteral("[3]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("Overrun error detected")}},
                QVariantMap{{QStringLiteral("name"), QStringLiteral("TXE")},  {QStringLiteral("bit_range"), QStringLiteral("[7]")}, {QStringLiteral("value"), 1}, {QStringLiteral("hex_value"), QStringLiteral("0x1")}, {QStringLiteral("meaning"), QStringLiteral("Transmit data register empty")}},
            }},
        },
        QVariantMap{
            {QStringLiteral("register"), QStringLiteral("BRR")},
            {QStringLiteral("address"), QStringLiteral("0x4000480C")},
            {QStringLiteral("raw_hex"), QStringLiteral("0x0000087A")},
            {QStringLiteral("reset_value"), QStringLiteral("0x00000000")},
            {QStringLiteral("is_reset_value"), false},
            {QStringLiteral("changed"), false},
            {QStringLiteral("fields"), QVariantList{}},
        },
    });

    QVariantMap peripheralDiagnosis;
    peripheralDiagnosis.insert(QStringLiteral("peripheral"), QStringLiteral("USART3"));
    peripheralDiagnosis.insert(QStringLiteral("base_address"), QStringLiteral("0x40004800"));
    peripheralDiagnosis.insert(QStringLiteral("healthy"), false);
    peripheralDiagnosis.insert(QStringLiteral("highest_severity"), QStringLiteral("warning"));
    peripheralDiagnosis.insert(QStringLiteral("summary"), QStringLiteral("USART3 clock enabled; Overrun Error (ORE=1) active in ISR."));
    peripheralDiagnosis.insert(QStringLiteral("clock_gate"), QVariantMap{
        {QStringLiteral("found_in_svd"), true},
        {QStringLiteral("enabled"), true},
        {QStringLiteral("clock_peripheral"), QStringLiteral("RCC")},
        {QStringLiteral("register"), QStringLiteral("APB1LENR")},
        {QStringLiteral("field"), QStringLiteral("USART3EN")},
    });
    peripheralDiagnosis.insert(QStringLiteral("nvic_irqs"), QVariantList{
        QVariantMap{{QStringLiteral("irqn"), 39}, {QStringLiteral("name"), QStringLiteral("USART3")}, {QStringLiteral("enabled"), true}, {QStringLiteral("pending"), false}},
    });
    peripheralDiagnosis.insert(QStringLiteral("configured_gpio_pins"), QVariantList{
        QVariantMap{{QStringLiteral("summary"), QStringLiteral("PD8 (AF7 USART3_TX)")}},
        QVariantMap{{QStringLiteral("summary"), QStringLiteral("PD9 (AF7 USART3_RX)")}},
    });
    peripheralDiagnosis.insert(QStringLiteral("findings"), QVariantList{
        QVariantMap{
            {QStringLiteral("severity"), QStringLiteral("warning")},
            {QStringLiteral("stage"), QStringLiteral("status")},
            {QStringLiteral("code"), QStringLiteral("USART_ORE_SET")},
            {QStringLiteral("title"), QStringLiteral("USART3 Overrun Error Flag (ISR.ORE = 1)")},
            {QStringLiteral("detail"), QStringLiteral("Incoming RX byte arrived before previous RDR read completed.")},
            {QStringLiteral("suggestion"), QStringLiteral("Clear ORE via ICR.ORECF or inspect GPDMA1 Channel 2 RX wrap timing.")},
        },
    });
    wb->setDiagnoseDemo(crashReport, svdPeripherals, svdRegisters, peripheralDiagnosis);

    // Phase 5 AI Workspace File Changes demo
    if (state == QStringLiteral("agent-conversation") || state == QStringLiteral("chat-changes-drawer")) {
        wb->setWorkspaceChangesDemo(QVariantList{
            QVariantMap{
                {QStringLiteral("path"), QStringLiteral("Core/Src/usart.c")},
                {QStringLiteral("status"), QStringLiteral("modified")},
                {QStringLiteral("addedLines"), 4},
                {QStringLiteral("removedLines"), 1},
                {QStringLiteral("editCount"), 1},
                {QStringLiteral("diff"), QStringLiteral("--- a/Core/Src/usart.c\n+++ b/Core/Src/usart.c\n@@ -142,6 +142,9 @@ void Uart_StartRx(uint8_t *buf, uint16_t len)\n {\n-  HAL_UART_Receive_DMA(&huart3, buf, len);\n+  if (buf == NULL || len == 0U) {\n+    return;\n+  }\n+  HAL_UART_Receive_DMA(&huart3, buf, len);\n }")},
            },
            QVariantMap{
                {QStringLiteral("path"), QStringLiteral("Core/Inc/foc_safety.h")},
                {QStringLiteral("status"), QStringLiteral("created")},
                {QStringLiteral("addedLines"), 6},
                {QStringLiteral("removedLines"), 0},
                {QStringLiteral("editCount"), 1},
                {QStringLiteral("diff"), QStringLiteral("--- a/Core/Inc/foc_safety.h\n+++ b/Core/Inc/foc_safety.h\n@@ -0,0 +1,6 @@\n+#pragma once\n+#define FOC_IQ_MAX_MA   3500\n+#define FOC_VBUS_OV_MV 28500\n+#define FOC_WATCHDOG_MS   50")},
            },
        });
    } else {
        wb->setWorkspaceChangesDemo(QVariantList{});
    }

    // Phase 6 Multi-probe USB, DWT Trace, Logic Analyzer & HIL Runner demo state
    const QVariantList demoUsbProbes = {
        QVariantMap{
            {QStringLiteral("backend"), QStringLiteral("jlink")},
            {QStringLiteral("vendor"), QStringLiteral("SEGGER")},
            {QStringLiteral("product"), QStringLiteral("J-Link PLUS")},
            {QStringLiteral("serial_no"), QStringLiteral("601029481")},
            {QStringLiteral("vid_pid"), QStringLiteral("1366:0101")},
        },
        QVariantMap{
            {QStringLiteral("backend"), QStringLiteral("openocd")},
            {QStringLiteral("vendor"), QStringLiteral("STMicroelectronics")},
            {QStringLiteral("product"), QStringLiteral("STLINK-V3")},
            {QStringLiteral("serial_no"), QStringLiteral("0034001A4746")},
            {QStringLiteral("vid_pid"), QStringLiteral("0483:374e")},
        },
    };
    const QVariantMap demoCycles{
        {QStringLiteral("start_cycles"), 1024000},
        {QStringLiteral("end_cycles"), 13524000},
        {QStringLiteral("delta_cycles"), 12500000},
        {QStringLiteral("elapsed_ms"), 50.02},
        {QStringLiteral("estimated_mhz"), 249.90},
        {QStringLiteral("cyccnt_advancing"), true},
        {QStringLiteral("window_precision_note"), QStringLiteral("Estimated 249.90 MHz vs 250 MHz target (-0.04% error).")},
    };
    const QVariantMap demoProfile{
        {QStringLiteral("total_samples"), 100},
        {QStringLiteral("valid_samples"), 92},
        {QStringLiteral("unique_pcs"), 14},
        {QStringLiteral("summary"), QStringLiteral("92/100 active samples · 14 unique PCs · Peak: FOC_ParkClarkeLoop (41.3%)")},
        {QStringLiteral("function_hotspots"), QVariantList{
            QVariantMap{{QStringLiteral("symbol"), QStringLiteral("FOC_ParkClarkeLoop")}, {QStringLiteral("hits"), 38}, {QStringLiteral("active_percent"), 41.3}, {QStringLiteral("file"), QStringLiteral("Core/Src/foc_ctrl.c")}, {QStringLiteral("line"), 118}},
            QVariantMap{{QStringLiteral("symbol"), QStringLiteral("SVPWM_UpdateDuty")},   {QStringLiteral("hits"), 24}, {QStringLiteral("active_percent"), 26.1}, {QStringLiteral("file"), QStringLiteral("Core/Src/svpwm.c")},    {QStringLiteral("line"), 64}},
            QVariantMap{{QStringLiteral("symbol"), QStringLiteral("ADC1_IRQHandler")},    {QStringLiteral("hits"), 19}, {QStringLiteral("active_percent"), 20.7}, {QStringLiteral("file"), QStringLiteral("Core/Src/adc_dma.c")},  {QStringLiteral("line"), 92}},
            QVariantMap{{QStringLiteral("symbol"), QStringLiteral("Uart_PollFrame")},     {QStringLiteral("hits"), 11}, {QStringLiteral("active_percent"), 11.9}, {QStringLiteral("file"), QStringLiteral("Core/Src/usart.c")},    {QStringLiteral("line"), 205}},
        }},
    };
    const QVariantMap demoWatchpoints{
        {QStringLiteral("num_comparators"), 4},
        {QStringLiteral("watchpoints"), QVariantList{
            QVariantMap{{QStringLiteral("slot"), 0}, {QStringLiteral("active"), true},  {QStringLiteral("matched"), true},  {QStringLiteral("address_hex"), QStringLiteral("0x20000410")}, {QStringLiteral("access"), QStringLiteral("write")}, {QStringLiteral("size_bytes"), 4}},
            QVariantMap{{QStringLiteral("slot"), 1}, {QStringLiteral("active"), true},  {QStringLiteral("matched"), false}, {QStringLiteral("address_hex"), QStringLiteral("0x20000420")}, {QStringLiteral("access"), QStringLiteral("rw")},    {QStringLiteral("size_bytes"), 4}},
            QVariantMap{{QStringLiteral("slot"), 2}, {QStringLiteral("active"), false}, {QStringLiteral("matched"), false}},
            QVariantMap{{QStringLiteral("slot"), 3}, {QStringLiteral("active"), false}, {QStringLiteral("matched"), false}},
        }},
    };
    const QVariantMap demoLogic{
        {QStringLiteral("mode"), QStringLiteral("csv")},
        {QStringLiteral("csv_report"), QVariantMap{
            {QStringLiteral("sample_count"), 4000},
            {QStringLiteral("duration_s"), 0.020},
            {QStringLiteral("channels"), QVariantMap{
                {QStringLiteral("TIM1_CH1"), QVariantMap{{QStringLiteral("channel"), QStringLiteral("TIM1_CH1")}, {QStringLiteral("idle_state"), QStringLiteral("TOGGLING")}, {QStringLiteral("frequency_hz"), 20000.0}, {QStringLiteral("duty_cycle_pct"), 42.5}, {QStringLiteral("rising_edges"), 400}, {QStringLiteral("falling_edges"), 400}}},
                {QStringLiteral("USART3_TX"), QVariantMap{{QStringLiteral("channel"), QStringLiteral("USART3_TX")}, {QStringLiteral("idle_state"), QStringLiteral("TOGGLING")}, {QStringLiteral("frequency_hz"), 57600.0}, {QStringLiteral("duty_cycle_pct"), 68.0}, {QStringLiteral("rising_edges"), 112}, {QStringLiteral("falling_edges"), 112}}},
                {QStringLiteral("DRV_EN"),    QVariantMap{{QStringLiteral("channel"), QStringLiteral("DRV_EN")},    {QStringLiteral("idle_state"), QStringLiteral("HIGH")},     {QStringLiteral("frequency_hz"), 0.0},     {QStringLiteral("duty_cycle_pct"), 100.0}, {QStringLiteral("rising_edges"), 0},   {QStringLiteral("falling_edges"), 0}}},
            }},
        }},
    };
    const QVariantList demoHilSuites = {
        QVariantMap{{QStringLiteral("name"), QStringLiteral("foc_smoke")}, {QStringLiteral("path"), QStringLiteral("hil/foc_smoke.hil.toml")}},
        QVariantMap{{QStringLiteral("name"), QStringLiteral("overcurrent_trip")}, {QStringLiteral("path"), QStringLiteral("hil/overcurrent_trip.hil.toml")}},
    };
    const QVariantMap demoHilReport{
        {QStringLiteral("name"), QStringLiteral("FOC Smoke Regression")},
        {QStringLiteral("passed"), true},
        {QStringLiteral("total_tests"), 2},
        {QStringLiteral("passed_tests"), 2},
        {QStringLiteral("failed_tests"), 0},
        {QStringLiteral("duration_ms"), 142.8},
        {QStringLiteral("tests"), QVariantList{
            QVariantMap{
                {QStringLiteral("name"), QStringLiteral("PWM 20kHz & Deadtime Gate")},
                {QStringLiteral("passed"), true},
                {QStringLiteral("duration_ms"), 64.2},
                {QStringLiteral("steps"), QVariantList{
                    QVariantMap{{QStringLiteral("op"), QStringLiteral("assert_register")}, {QStringLiteral("passed"), true}, {QStringLiteral("message"), QStringLiteral("TIM1->CR1.CEN == 1 passed")}},
                    QVariantMap{{QStringLiteral("op"), QStringLiteral("assert_variable")}, {QStringLiteral("passed"), true}, {QStringLiteral("message"), QStringLiteral("g_pwm_duty_pct == 42.5 passed")}},
                }},
                {QStringLiteral("teardown"), QVariantList{
                    QVariantMap{{QStringLiteral("op"), QStringLiteral("halt")}, {QStringLiteral("passed"), true}, {QStringLiteral("message"), QStringLiteral("Safe-Off halted")}},
                }},
            },
            QVariantMap{
                {QStringLiteral("name"), QStringLiteral("Zero-Fault Telemetry Boot")},
                {QStringLiteral("passed"), true},
                {QStringLiteral("duration_ms"), 78.6},
                {QStringLiteral("steps"), QVariantList{
                    QVariantMap{{QStringLiteral("op"), QStringLiteral("assert_no_crash")}, {QStringLiteral("passed"), true}, {QStringLiteral("message"), QStringLiteral("No Cortex-M fault active")}},
                    QVariantMap{{QStringLiteral("op"), QStringLiteral("assert_log")},      {QStringLiteral("passed"), true}, {QStringLiteral("message"), QStringLiteral("RTT contains MOTOR_RUN_CLOSED_LOOP")}},
                }},
                {QStringLiteral("teardown"), QVariantList{}},
            },
        }},
    };
    wb->setPhase6Demo(demoUsbProbes, demoCycles, demoProfile, demoWatchpoints, demoLogic, demoHilSuites, demoHilReport);
}
