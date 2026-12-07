"""NDJSON stdio RPC 桥接（`mcu-rpc`）与原生桌面启动器（`mcu-desktop`）单元测试与 E2E 测试。

覆盖：
1. 内存流 NDJSON RPC：`ready` 帧、stdout 隔离、`ping`、`get_state`、`telemetry`、`watch`、
   `probe`（info/connect/disconnect/halt/resume/reset/rtt_start/rtt_write/uart_start/uart_write + 审计）、
   `sessions`（list/new/load）、`configure`（热更新 + TOML 转义保存 + `0o600` 权限）、无效 JSON 容错与 `shutdown`。
2. 异步 `chat` + `approval_required` + `resolve_approval`（`once` 批准写入、`approved=False` 强制 `scope="deny"`）
   + STM32H5 Option Bytes (`0x08FFF000`) `hard_denied` 防砖拦截 + 并发对话拒绝。
3. 真实子进程管道端到端：`python3 -m mcu_harness.agent.rpc --mock-llm` 全流程 NDJSON 校验。
4. `desktop_launcher` 二进制探测优先级、未构建提示退出码 1 与 `--install-desktop` 逻辑。

同时兼容 `pytest` 与 `PYTHONPATH=src python3 tests/test_agent_rpc.py -v`。
"""

from __future__ import annotations

import io
import json
import os
import pty
import queue
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path
from typing import Any
from unittest import mock

from mcu_harness import __version__
from mcu_harness.agent import RpcBridge
from mcu_harness.agent.desktop_launcher import (
    build_parser as build_desktop_parser,
    find_desktop_binary,
    install_desktop_entry,
    main as desktop_main,
)
from mcu_harness.agent.interlock import HarnessInterlock
from mcu_harness.agent.llm import LlmResponse, MockLlmProvider, ToolCall
from mcu_harness.agent.rpc import serve_stdio
from mcu_harness.agent.runtime import AgentRuntime
from mcu_harness.log import RttLogCollector, UartLogCollector
from mcu_harness.probe import MockProbe, ProbeManager
from mcu_harness.safety import SafetyGuard

try:
    import tomllib  # Python 3.11+
except ModuleNotFoundError:  # pragma: no cover
    import tomli as tomllib  # type: ignore[no-redef]

_FIXTURE_SVD = Path(__file__).resolve().parent / "fixtures" / "stm32h563_mini.svd"
_REPO_ROOT = Path(__file__).resolve().parents[1]


def _create_temp_mcu_project(root: Path, *, name: str = "STM32H563ZI") -> Path:
    root.mkdir(parents=True, exist_ok=True)
    svd_dest = root / "stm32h563_mini.svd"
    shutil.copyfile(_FIXTURE_SVD, svd_dest)
    (root / "src").mkdir(parents=True, exist_ok=True)
    (root / "src" / "main.c").write_text("int g_counter = 0;\n", encoding="utf-8")
    (root / "mcu-harness.toml").write_text(
        f'[target]\ndevice = "{name}"\ncore = "Cortex-M33"\nprobe_backend = "mock"\n\n'
        f'[paths]\nsvd_path = "{svd_dest.name}"\n',
        encoding="utf-8",
    )
    return root


class _QueueTextIn:
    """线程安全的阻塞式行输入流，供内存级 `serve_stdio` 双向交互测试使用。"""

    def __init__(self) -> None:
        self._q: queue.Queue[str] = queue.Queue()

    def push_line(self, obj: dict[str, Any] | str) -> None:
        if isinstance(obj, str):
            line = obj if obj.endswith("\n") else obj + "\n"
        else:
            line = json.dumps(obj, ensure_ascii=False) + "\n"
        self._q.put(line)

    def close(self) -> None:
        self._q.put("")

    def readline(self) -> str:
        return self._q.get()


class _QueueTextOut:
    """线程安全的行输出捕获器，每写入一行 NDJSON 立即入队供测试断言。"""

    def __init__(self) -> None:
        self._q: queue.Queue[dict[str, Any]] = queue.Queue()
        self.raw_lines: list[str] = []
        self._buf = ""
        self._lock = threading.Lock()

    def write(self, data: str) -> int:
        with self._lock:
            self._buf += data
            while "\n" in self._buf:
                line, self._buf = self._buf.split("\n", 1)
                if line.strip():
                    self.raw_lines.append(line)
                    self._q.put(json.loads(line))
        return len(data)

    def flush(self) -> None:
        pass

    def next_frame(self, *, timeout: float = 5.0) -> dict[str, Any]:
        return self._q.get(timeout=timeout)

    def wait_for(
        self,
        predicate: Any,
        *,
        timeout: float = 5.0,
        collected: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(f"Timed out waiting for matching NDJSON frame; collected={collected}")
            frame = self._q.get(timeout=remaining)
            if collected is not None:
                collected.append(frame)
            if predicate(frame):
                return frame


class TestAgentRpcInMemory(unittest.TestCase):
    def _create_env(
        self,
        tmp_dir: str,
        responses: list[LlmResponse] | None = None,
        *,
        approval_timeout_s: float = 30.0,
    ) -> tuple[MockProbe, ProbeManager, MockLlmProvider, SafetyGuard, AgentRuntime, RpcBridge]:
        proj = _create_temp_mcu_project(Path(tmp_dir))
        probe = MockProbe(device="STM32H563ZI")
        probe.connect()
        probe.set_word(0x42020014, 0x00000000)
        probe.set_word(0x08FFF000, 0xCAFEBABE)

        pm = ProbeManager()
        pm.set_probe(probe)
        rtt = RttLogCollector(pm)
        uart = UartLogCollector()
        guard = SafetyGuard()
        provider = MockLlmProvider(responses=responses)
        interlock = HarnessInterlock(mode="interactive", safety_guard=guard)
        runtime = AgentRuntime(
            project_dir=str(proj),
            provider=provider,
            interlock=interlock,
            probe_manager=pm,
            rtt_collector=rtt,
            uart_collector=uart,
            safety_guard=guard,
            persist_sessions=True,
        )
        bridge = RpcBridge(runtime, approval_timeout_s=approval_timeout_s)
        return probe, pm, provider, guard, runtime, bridge

    def test_01_ndjson_basic_methods_watch_probe_sessions_configure_and_stdout_isolation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            probe, pm, provider, guard, runtime, bridge = self._create_env(tmp)
            proj2 = _create_temp_mcu_project(Path(tmp) / "proj2", name="STM32H573II")

            in_stream = _QueueTextIn()
            out_stream = _QueueTextOut()
            err_capture = io.StringIO()
            orig_stdout = sys.stdout
            orig_stderr = sys.stderr

            rc_holder: list[int] = []

            def _runner() -> None:
                # redirect_stdout=True 时，sys.stdout 会被重定向至 sys.stderr
                rc_holder.append(
                    serve_stdio(bridge, in_stream=in_stream, out_stream=out_stream, redirect_stdout=True)
                )

            sys.stderr = err_capture
            t = threading.Thread(target=_runner, name="test-rpc-stdio", daemon=True)
            t.start()
            master_fd: int | None = None
            slave_fd: int | None = None
            try:
                # 1. 启动即发送 ready 异步事件
                ready = out_stream.next_frame()
                self.assertEqual(ready["event"], "ready")
                self.assertEqual(ready["seq"], 0)
                self.assertEqual(ready["data"]["session_id"], runtime.session_id)
                self.assertEqual(ready["data"]["interlock_mode"], "interactive")

                # 2. 验证 stdout 隔离：此时向 sys.stdout 打印必须落入 stderr 而非 proto out_stream
                time.sleep(0.05)
                print("stray diagnostic print must not break NDJSON")

                # 3. ping
                in_stream.push_line({"id": 1, "method": "ping"})
                resp = out_stream.next_frame()
                self.assertEqual(resp, {"id": 1, "ok": True, "result": {"pong": True, "version": __version__}})

                # 4. 无效 JSON 与未知方法容错
                in_stream.push_line("{not-valid-json")
                bad_json = out_stream.next_frame()
                self.assertFalse(bad_json["ok"])
                self.assertIn("Invalid JSON", bad_json["error"])

                in_stream.push_line({"id": "u1", "method": "nonexistent_method"})
                unk = out_stream.next_frame()
                self.assertEqual(unk["id"], "u1")
                self.assertFalse(unk["ok"])
                self.assertIn("Unknown RPC method", unk["error"])

                # 5. get_state & telemetry（零 LLM 调用）
                in_stream.push_line({"id": 2, "method": "get_state"})
                st_resp = out_stream.next_frame()
                self.assertTrue(st_resp["ok"])
                st = st_resp["result"]
                self.assertEqual(st["session_id"], runtime.session_id)
                self.assertGreaterEqual(len(st["playbooks"]), 5)
                self.assertIn("telemetry", st)
                self.assertEqual(len(provider.call_history), 0)

                # 6. watch CRUD
                in_stream.push_line({"id": 3, "method": "watch", "params": {"action": "add", "expression": "g_counter"}})
                w_add = out_stream.next_frame()
                self.assertEqual(w_add["result"]["watch_exprs"], ["g_counter"])

                in_stream.push_line({"id": 4, "method": "telemetry"})
                tel = out_stream.next_frame()["result"]
                self.assertEqual(tel["watch_exprs"], ["g_counter"])
                self.assertIn("g_counter", tel["watch"])
                self.assertFalse(tel["turn_running"])
                self.assertEqual(tel["pending_approvals_count"], 0)

                in_stream.push_line({"id": "alias-pb", "method": "playbooks", "params": {}})
                pb_res = out_stream.next_frame()
                self.assertTrue(pb_res["ok"], msg=pb_res)
                self.assertGreaterEqual(len(pb_res["result"]["playbooks"]), 5)

                in_stream.push_line({"id": "alias-mode", "method": "set_mode", "params": {"mode": "auto_safe"}})
                mode_res = out_stream.next_frame()
                self.assertTrue(mode_res["ok"], msg=mode_res)
                self.assertEqual(mode_res["result"]["mode"], "auto_safe")

                in_stream.push_line({"id": "alias-snap", "method": "snapshot", "params": {"watch_exprs": ["g_counter"]}})
                snap_res = out_stream.next_frame()
                self.assertTrue(snap_res["ok"], msg=snap_res)
                self.assertEqual(snap_res["result"]["interlock_mode"], "auto_safe")
                self.assertEqual(snap_res["result"]["watch_exprs"], ["g_counter"])

                in_stream.push_line({"id": "alias-mode-restore", "method": "set_mode", "params": {"mode": "interactive"}})
                self.assertTrue(out_stream.next_frame()["ok"])

                in_stream.push_line({"id": 5, "method": "watch", "params": {"action": "remove", "expression": "g_counter"}})
                self.assertEqual(out_stream.next_frame()["result"]["watch_exprs"], [])

                in_stream.push_line({"id": 6, "method": "watch", "params": {"action": "add", "expression": "g_x"}})
                out_stream.next_frame()
                in_stream.push_line({"id": 7, "method": "watch", "params": {"action": "clear"}})
                w_clr = out_stream.next_frame()["result"]
                self.assertEqual(w_clr["cleared"], 1)
                self.assertEqual(w_clr["watch_exprs"], [])

                # 7. probe 控制：info / halt / resume / reset / rtt_start / rtt_write / uart_start / uart_write / disconnect / connect
                for rid, act, extra in (
                    ("p1", "info", {}),
                    ("p2", "halt", {}),
                    ("p3", "resume", {}),
                    ("p4", "reset", {"halt_on_reset": True}),
                    ("p5", "rtt_start", {"channel": 0}),
                    ("p6", "rtt_write", {"channel": 0, "command": "hello\n"}),
                ):
                    in_stream.push_line({"id": rid, "method": "probe", "params": {"action": act, **extra}})
                    pr = out_stream.next_frame()
                    self.assertTrue(pr["ok"], msg=f"probe {act} failed: {pr}")
                    self.assertEqual(pr["result"]["action"], act)

                self.assertEqual(probe.pop_rtt_down(), b"hello\n")

                # 使用真实 POSIX PTY 测试 uart_start / uart_write
                master_fd, slave_fd = pty.openpty()
                slave_path = os.ttyname(slave_fd)
                in_stream.push_line({"id": "p7", "method": "probe", "params": {"action": "uart_start", "port": slave_path, "baudrate": 115200}})
                u_st = out_stream.next_frame()
                self.assertTrue(u_st["ok"], msg=u_st)
                self.assertTrue(u_st["result"]["running"])

                in_stream.push_line({"id": "p8", "method": "probe", "params": {"action": "uart_write", "command": "ping\n"}})
                u_wr = out_stream.next_frame()
                self.assertTrue(u_wr["ok"], msg=u_wr)
                self.assertEqual(u_wr["result"]["written_bytes"], 5)
                self.assertEqual(os.read(master_fd, 64), b"ping\n")

                runtime.uart_collector.stop()

                in_stream.push_line({"id": "p9", "method": "probe", "params": {"action": "disconnect"}})
                self.assertFalse(out_stream.next_frame()["result"]["connected"])
                in_stream.push_line({"id": "p10", "method": "probe", "params": {"action": "connect", "backend": "mock", "device": "STM32H563ZI"}})
                c_res = out_stream.next_frame()
                self.assertTrue(c_res["ok"], msg=c_res)
                self.assertTrue(c_res["result"]["connected"])

                audits = guard.recent_audit(limit=20)
                audit_ops = {a.operation for a in audits}
                self.assertTrue({"probe_info", "halt", "resume", "reset", "rtt_start", "rtt_write", "uart_start", "uart_write", "probe_disconnect", "probe_connect"}.issubset(audit_ops))

                # 8. sessions: new -> list -> load
                first_sid = runtime.session_id
                runtime._record_message({"role": "user", "content": "saved msg 1"})
                in_stream.push_line({"id": "s1", "method": "sessions", "params": {"action": "new"}})
                s_new = out_stream.next_frame()["result"]
                self.assertNotEqual(s_new["session_id"], first_sid)
                self.assertEqual(runtime.messages, [])

                in_stream.push_line({"id": "s2", "method": "sessions", "params": {"action": "list"}})
                s_list = out_stream.next_frame()["result"]
                self.assertTrue(any(item["session_id"] == first_sid for item in s_list["sessions"]))

                in_stream.push_line({"id": "s3", "method": "sessions", "params": {"action": "load", "session_id": first_sid}})
                s_load = out_stream.next_frame()["result"]
                self.assertEqual(s_load["session_id"], first_sid)
                self.assertEqual(s_load["message_count"], 1)

                # 9. configure 热更新 + TOML 转义保存 + 0o600 权限
                cfg_path = Path(tmp) / "user_agent.toml"
                special_key = 'sk-test-"quote"\\slash\nnext'
                in_stream.push_line(
                    {
                        "id": "cfg1",
                        "method": "configure",
                        "params": {
                            "project_dir": str(proj2),
                            "provider": "deepseek",
                            "model": "deepseek-chat",
                            "api_key": special_key,
                            "interlock_mode": "auto_safe",
                            "save_user_config": True,
                            "config_path": str(cfg_path),
                        },
                    }
                )
                cfg_resp = out_stream.next_frame()
                self.assertTrue(cfg_resp["ok"], msg=cfg_resp)
                self.assertEqual(cfg_resp["result"]["interlock_mode"], "auto_safe")
                self.assertEqual(cfg_resp["result"]["provider"], "deepseek")
                self.assertEqual(runtime.interlock.mode, "auto_safe")
                self.assertTrue(cfg_path.is_file())
                mode_bits = stat.S_IMODE(cfg_path.stat().st_mode)
                self.assertEqual(mode_bits, 0o600)
                parsed_toml = tomllib.loads(cfg_path.read_text(encoding="utf-8"))
                self.assertEqual(parsed_toml["agent"]["provider"], "deepseek")
                self.assertEqual(parsed_toml["agent"]["api_key"], special_key)

                # 10. shutdown
                in_stream.push_line({"id": 99, "method": "shutdown"})
                sd = out_stream.next_frame()
                self.assertEqual(sd, {"id": 99, "ok": True, "result": {"shutdown": True}})
                t.join(timeout=3.0)
                self.assertEqual(rc_holder, [0])
                self.assertIn("stray diagnostic print must not break NDJSON", err_capture.getvalue())
            finally:
                in_stream.close()
                t.join(timeout=2.0)
                sys.stdout = orig_stdout
                sys.stderr = orig_stderr
                for fd in (master_fd, slave_fd):
                    if fd is not None:
                        try:
                            os.close(fd)
                        except OSError:
                            pass
                runtime.uart_collector.stop()
                pm.disconnect()

    def test_02_async_hitl_approval_once_deny_and_option_bytes_hard_deny(self) -> None:
        responses = [
            # Turn 1: write_memory GPIOA->ODR 0x20 (approve once)
            LlmResponse(
                text="Setting GPIOA->ODR bit 5.",
                tool_calls=[
                    ToolCall(
                        id="tc_approve",
                        name="write_memory",
                        arguments={
                            "address": "0x42020014",
                            "values": [0x20],
                            "width": 32,
                            "peripheral_hint": "GPIOA",
                        },
                    )
                ],
                finish_reason="tool_calls",
            ),
            LlmResponse(text="Set to 0x20.", finish_reason="stop"),
            # Turn 2: write_memory GPIOA->ODR 0x40 (deny even if scope="once" sent)
            LlmResponse(
                text="Trying 0x40.",
                tool_calls=[
                    ToolCall(
                        id="tc_deny",
                        name="write_memory",
                        arguments={"address": "0x42020014", "values": [0x40], "width": 32},
                    )
                ],
                finish_reason="tool_calls",
            ),
            LlmResponse(text="Denied by operator.", finish_reason="stop"),
            # Turn 3: Option Bytes 0x08FFF000 -> hard_denied
            LlmResponse(
                text="Trying Option Bytes.",
                tool_calls=[
                    ToolCall(
                        id="tc_ob",
                        name="write_memory",
                        arguments={"address": "0x08FFF000", "values": [0xAA], "width": 32},
                    )
                ],
                finish_reason="tool_calls",
            ),
            LlmResponse(text="Hard denied.", finish_reason="stop"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            probe, pm, _provider, _guard, _runtime, bridge = self._create_env(tmp, responses=responses)
            in_stream = _QueueTextIn()
            out_stream = _QueueTextOut()
            t = threading.Thread(
                target=lambda: serve_stdio(bridge, in_stream=in_stream, out_stream=out_stream, redirect_stdout=False),
                name="test-rpc-hitl",
                daemon=True,
            )
            t.start()
            try:
                ready = out_stream.next_frame()
                self.assertEqual(ready["event"], "ready")

                # --- Turn 1: approve once ---
                in_stream.push_line({"id": 1, "method": "chat", "params": {"message": "Set PA5 high"}})
                chat1 = out_stream.wait_for(lambda f: f.get("id") == 1)
                self.assertTrue(chat1["ok"])
                self.assertTrue(chat1["result"]["accepted"])

                ap_ev = out_stream.wait_for(lambda f: f.get("event") == "approval_required")
                req_id = ap_ev["data"]["request_id"]
                self.assertEqual(ap_ev["data"]["tool_name"], "write_memory")
                self.assertIn("GPIOA->ODR", ap_ev["data"]["svd_preview"])

                # 挂起审批期间并发 chat 与 configure 应被拒绝
                in_stream.push_line({"id": 10, "method": "chat", "params": {"message": "concurrent"}})
                c_rej = out_stream.wait_for(lambda f: f.get("id") == 10)
                self.assertFalse(c_rej["ok"])

                in_stream.push_line({"id": 11, "method": "configure", "params": {"interlock_mode": "auto_safe"}})
                cfg_rej = out_stream.wait_for(lambda f: f.get("id") == 11)
                self.assertFalse(cfg_rej["ok"])

                # list_approvals 应看到挂起项
                in_stream.push_line({"id": 12, "method": "list_approvals"})
                la = out_stream.wait_for(lambda f: f.get("id") == 12)
                self.assertEqual(la["result"]["count"], 1)

                # resolve_approval (approved=True, scope="once")
                in_stream.push_line(
                    {
                        "id": 2,
                        "method": "resolve_approval",
                        "params": {"request_id": req_id, "approved": True, "scope": "once", "reason": "ok"},
                    }
                )
                r_ap = out_stream.wait_for(lambda f: f.get("id") == 2)
                self.assertTrue(r_ap["ok"])

                done1 = out_stream.wait_for(lambda f: f.get("event") == "turn_completed")
                self.assertEqual(done1["data"]["tool_calls_executed"], 1)
                self.assertEqual(probe.read_u32(0x42020014, 1), [0x00000020])

                # --- Turn 2: deny (approved=False, 传入 scope="once" 也必须强制变为 "deny") ---
                in_stream.push_line({"id": 3, "method": "chat", "params": {"message": "Set PA6 high"}})
                out_stream.wait_for(lambda f: f.get("id") == 3)
                ap_ev2 = out_stream.wait_for(lambda f: f.get("event") == "approval_required")
                req_id2 = ap_ev2["data"]["request_id"]

                in_stream.push_line(
                    {
                        "id": 4,
                        "method": "resolve_approval",
                        "params": {"request_id": req_id2, "approved": False, "scope": "once", "reason": "no"},
                    }
                )
                r_deny = out_stream.wait_for(lambda f: f.get("id") == 4)
                self.assertTrue(r_deny["ok"])
                self.assertEqual(r_deny["result"]["decision"]["scope"], "deny")

                done2 = out_stream.wait_for(lambda f: f.get("event") == "turn_completed")
                self.assertIn("write_memory", done2["data"]["denied_tools"])
                self.assertEqual(probe.read_u32(0x42020014, 1), [0x00000020])

                # --- Turn 3: Option Bytes hard_denied ---
                in_stream.push_line({"id": 5, "method": "chat", "params": {"message": "Write Option Bytes"}})
                out_stream.wait_for(lambda f: f.get("id") == 5)
                frames3: list[dict[str, Any]] = []
                done3 = out_stream.wait_for(lambda f: f.get("event") == "turn_completed", collected=frames3)
                self.assertIn("write_memory", done3["data"]["denied_tools"])
                tr3 = next(f for f in frames3 if f.get("event") == "tool_result")
                self.assertTrue(tr3["data"]["hard_denied"])
                self.assertFalse(any(f.get("event") == "approval_required" for f in frames3))
                self.assertEqual(probe.read_u32(0x08FFF000, 1), [0xCAFEBABE])

                in_stream.push_line({"id": 99, "method": "shutdown"})
                out_stream.wait_for(lambda f: f.get("id") == 99)
                t.join(timeout=3.0)
            finally:
                in_stream.close()
                t.join(timeout=2.0)
                pm.disconnect()

    def test_03_new_rpc_methods_cancel_logs_since_serial_stop_test_llm_and_diagnostics(self) -> None:
        responses = [
            LlmResponse(
                text="Writing PA5",
                tool_calls=[
                    ToolCall(
                        id="tc_cancel_1",
                        name="write_memory",
                        arguments={"address": "0x42020014", "values": [0x80], "width": 32},
                    )
                ],
                finish_reason="tool_calls",
            ),
            LlmResponse(text="Should not execute step 2", finish_reason="stop"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            probe, pm, _provider, guard, runtime, bridge = self._create_env(tmp, responses=responses)
            in_stream = _QueueTextIn()
            out_stream = _QueueTextOut()
            t = threading.Thread(
                target=lambda: serve_stdio(bridge, in_stream=in_stream, out_stream=out_stream, redirect_stdout=False),
                name="test-rpc-phase1",
                daemon=True,
            )
            t.start()
            master_fd: int | None = None
            slave_fd: int | None = None
            try:
                ready = out_stream.next_frame()
                self.assertEqual(ready["event"], "ready")

                # 1. cancel when idle
                in_stream.push_line({"id": "c0", "method": "cancel"})
                c0 = out_stream.wait_for(lambda f: f.get("id") == "c0")
                self.assertTrue(c0["ok"])
                self.assertFalse(c0["result"]["cancelled"])

                # 2. cancel while waiting on approval
                in_stream.push_line({"id": "c1", "method": "chat", "params": {"message": "Write PA5"}})
                self.assertTrue(out_stream.wait_for(lambda f: f.get("id") == "c1")["ok"])
                out_stream.wait_for(lambda f: f.get("event") == "approval_required")

                in_stream.push_line({"id": "c2", "method": "cancel"})
                c2 = out_stream.wait_for(lambda f: f.get("id") == "c2")
                self.assertTrue(c2["ok"])
                self.assertTrue(c2["result"]["cancelled"])

                done = out_stream.wait_for(lambda f: f.get("event") == "turn_completed")
                self.assertTrue(done["data"]["aborted"])
                self.assertTrue(done["data"]["cancelled"])
                self.assertIsNone(done["data"]["error"])
                self.assertEqual(probe.read_u32(0x42020014, 1), [0x00000000])

                # 3. logs_since (RTT + UART) and rtt_stop / uart_stop
                runtime.rtt_collector.buffer.feed_bytes(b"rtt line 1\nrtt line 2\nrtt line 3\n")
                in_stream.push_line({"id": "l1", "method": "logs_since", "params": {"source": "rtt", "after_seq": 0, "limit": 99999}})
                l1 = out_stream.wait_for(lambda f: f.get("id") == "l1")
                self.assertTrue(l1["ok"], msg=l1)
                self.assertEqual(l1["result"]["source"], "rtt")
                self.assertEqual(len(l1["result"]["entries"]), 3)
                self.assertEqual(l1["result"]["last_seq"], 3)
                self.assertEqual(l1["result"]["dropped"], 0)

                in_stream.push_line({"id": "l2", "method": "logs_since", "params": {"source": "rtt", "after_seq": 2, "limit": 0}})
                l2 = out_stream.wait_for(lambda f: f.get("id") == "l2")
                self.assertTrue(l2["ok"], msg=l2)
                self.assertEqual([e["seq"] for e in l2["result"]["entries"]], [3])

                runtime.uart_collector.buffer.feed_text("uart line 1\nuart line 2\n")
                in_stream.push_line({"id": "l3", "method": "logs_since", "params": {"source": "uart", "after_seq": 1}})
                l3 = out_stream.wait_for(lambda f: f.get("id") == "l3")
                self.assertTrue(l3["ok"], msg=l3)
                self.assertEqual([e["text"] for e in l3["result"]["entries"]], ["uart line 2"])

                in_stream.push_line({"id": "rs1", "method": "probe", "params": {"action": "rtt_start", "channel": 0}})
                self.assertTrue(out_stream.wait_for(lambda f: f.get("id") == "rs1")["ok"])
                in_stream.push_line({"id": "rs2", "method": "probe", "params": {"action": "rtt_stop"}})
                rs2 = out_stream.wait_for(lambda f: f.get("id") == "rs2")
                self.assertTrue(rs2["ok"], msg=rs2)
                self.assertEqual(rs2["result"]["action"], "rtt_stop")
                self.assertFalse(rs2["result"]["running"])

                master_fd, slave_fd = pty.openpty()
                slave_path = os.ttyname(slave_fd)
                in_stream.push_line({"id": "us1", "method": "probe", "params": {"action": "uart_start", "port": slave_path, "baudrate": 115200}})
                self.assertTrue(out_stream.wait_for(lambda f: f.get("id") == "us1")["ok"])
                in_stream.push_line({"id": "us2", "method": "probe", "params": {"action": "uart_stop"}})
                us2 = out_stream.wait_for(lambda f: f.get("id") == "us2")
                self.assertTrue(us2["ok"], msg=us2)
                self.assertEqual(us2["result"]["action"], "uart_stop")
                self.assertFalse(us2["result"]["running"])

                audit_ops = {a.operation for a in guard.recent_audit(limit=20)}
                self.assertTrue({"rtt_stop", "uart_stop"}.issubset(audit_ops))

                # 4. list_serial_ports
                with mock.patch("mcu_harness.agent.rpc.list_serial_ports", return_value=[]) as lsp_mock:
                    in_stream.push_line({"id": "sp1", "method": "list_serial_ports"})
                    sp1 = out_stream.wait_for(lambda f: f.get("id") == "sp1")
                self.assertTrue(sp1["ok"])
                self.assertEqual(sp1["result"], {"ports": []})
                self.assertEqual(lsp_mock.call_count, 1)

                # 5. test_llm (mock_llm=True and error path without mutating runtime.provider)
                orig_provider = runtime.provider
                in_stream.push_line({"id": "tl1", "method": "test_llm", "params": {"mock_llm": True, "model": "probe-check"}})
                tl1 = out_stream.wait_for(lambda f: f.get("id") == "tl1")
                self.assertTrue(tl1["ok"])
                self.assertTrue(tl1["result"]["ok"])
                self.assertEqual(tl1["result"]["provider"], "mock")
                self.assertEqual(tl1["result"]["model"], "probe-check")
                self.assertIs(runtime.provider, orig_provider)

                in_stream.push_line({"id": "tl2", "method": "test_llm", "params": {"provider": "unknown_provider_xyz"}})
                tl2 = out_stream.wait_for(lambda f: f.get("id") == "tl2")
                self.assertTrue(tl2["ok"])
                self.assertFalse(tl2["result"]["ok"])
                self.assertIn("Unknown LLM provider", tl2["result"]["error"])

                # 6. export_diagnostics + redaction + >20MB skipping
                log_file = Path(tmp) / "secrets.log"
                log_file.write_text(
                    "openai=sk-1234567890abcdef\n"
                    "google=AIzaSyDummyKey1234567890abcd\n"
                    'api_key = "my_toml_secret"\n'
                    "x-api-key: custom_gw_secret_888\n"
                    "Authorization: Bearer super_secret_token_999\n",
                    encoding="utf-8",
                )
                huge_file = Path(tmp) / "huge_dump.bin"
                with huge_file.open("wb") as fh:
                    fh.seek(21 * 1024 * 1024)
                    fh.write(b"\x00")

                zip_path = Path(tmp) / "diag.zip"
                in_stream.push_line(
                    {
                        "id": "ed1",
                        "method": "export_diagnostics",
                        "params": {
                            "target_path": str(zip_path),
                            "files": [str(log_file), str(huge_file), str(Path(tmp) / "missing.txt")],
                            "app_info": {
                                "studio_version": "1.0.0",
                                "api_key": "should_be_redacted",
                                "token": "sk-appinfo1234567890",
                            },
                        },
                    }
                )
                ed1 = out_stream.wait_for(lambda f: f.get("id") == "ed1")
                self.assertTrue(ed1["ok"], msg=ed1)
                self.assertTrue(zip_path.is_file())
                self.assertGreater(ed1["result"]["size_bytes"], 0)
                self.assertIn("attachments/secrets.log", ed1["result"]["files_included"])
                self.assertNotIn("attachments/huge_dump.bin", ed1["result"]["files_included"])

                with zipfile.ZipFile(zip_path, "r") as zf:
                    names = set(zf.namelist())
                    self.assertTrue({"app_info.json", "engine_info.json", "audit.json", "attachments/secrets.log"}.issubset(names))
                    eng = json.loads(zf.read("engine_info.json").decode("utf-8"))
                    self.assertNotIn("api_key", eng)
                    self.assertEqual(eng["version"], __version__)
                    self.assertEqual(eng["profile"]["device"], "STM32H563ZI")
                    app_txt = zf.read("app_info.json").decode("utf-8")
                    sec_txt = zf.read("attachments/secrets.log").decode("utf-8")
                    for secret in (
                        "sk-1234567890abcdef",
                        "AIzaSyDummyKey1234567890abcd",
                        "my_toml_secret",
                        "custom_gw_secret_888",
                        "super_secret_token_999",
                        "should_be_redacted",
                        "sk-appinfo1234567890",
                    ):
                        self.assertNotIn(secret, app_txt)
                        self.assertNotIn(secret, sec_txt)
                    self.assertIn("***REDACTED***", sec_txt)

                # 7. custom third-party API configure + [agent.extra_headers] TOML save + test_connection + list_models
                custom_cfg_path = Path(tmp) / "custom_agent.toml"
                in_stream.push_line(
                    {
                        "id": "cfg_custom",
                        "method": "configure",
                        "params": {
                            "provider": "custom",
                            "api_format": "anthropic",
                            "base_url": "https://relay.example.com/v1/messages",
                            "model": "claude-custom-4",
                            "api_key": "relay-secret-1",
                            "extra_headers": "X-Tenant: team-b\nX-Custom-Token: tok-9",
                            "save_user_config": True,
                            "config_path": str(custom_cfg_path),
                        },
                    }
                )
                cfg_c = out_stream.wait_for(lambda f: f.get("id") == "cfg_custom")
                self.assertTrue(cfg_c["ok"], msg=cfg_c)
                self.assertEqual(cfg_c["result"]["provider"], "custom")
                self.assertEqual(cfg_c["result"]["api_format"], "anthropic")
                self.assertEqual(cfg_c["result"]["base_url"], "https://relay.example.com")
                self.assertEqual(stat.S_IMODE(custom_cfg_path.stat().st_mode), 0o600)
                parsed_custom = tomllib.loads(custom_cfg_path.read_text(encoding="utf-8"))
                self.assertEqual(parsed_custom["agent"]["provider"], "custom")
                self.assertEqual(parsed_custom["agent"]["api_format"], "anthropic")
                self.assertEqual(
                    parsed_custom["agent"]["extra_headers"],
                    {"X-Tenant": "team-b", "X-Custom-Token": "tok-9"},
                )

                in_stream.push_line(
                    {
                        "id": "tc_alias",
                        "method": "test_connection",
                        "params": {"provider": "mock", "model": "mock-alias"},
                    }
                )
                tc_res = out_stream.wait_for(lambda f: f.get("id") == "tc_alias")
                self.assertTrue(tc_res["ok"])
                self.assertTrue(tc_res["result"]["ok"])
                self.assertEqual(tc_res["result"]["provider"], "mock")

                with mock.patch("mcu_harness.agent.rpc.list_provider_models", return_value=["m-a", "m-b"]) as lm_mock:
                    in_stream.push_line(
                        {
                            "id": "lm1",
                            "method": "list_models",
                            "params": {
                                "provider": "custom",
                                "base_url": "https://relay.example.com/v1",
                                "api_format": "openai",
                            },
                        }
                    )
                    lm1 = out_stream.wait_for(lambda f: f.get("id") == "lm1")
                self.assertTrue(lm1["ok"], msg=lm1)
                self.assertTrue(lm1["result"]["ok"])
                self.assertEqual(lm1["result"]["models"], ["m-a", "m-b"])
                self.assertEqual(lm1["result"]["count"], 2)
                self.assertEqual(lm_mock.call_count, 1)

                in_stream.push_line({"id": 99, "method": "shutdown"})
                out_stream.wait_for(lambda f: f.get("id") == 99)
                t.join(timeout=3.0)
            finally:
                in_stream.close()
                t.join(timeout=2.0)
                for fd in (master_fd, slave_fd):
                    if fd is not None:
                        try:
                            os.close(fd)
                        except OSError:
                            pass
                runtime.uart_collector.stop()
                pm.disconnect()

    def test_04_abort_alias_cancel_active_session_switch_and_configure_format_key_preservation(self) -> None:
        from mcu_harness.agent.llm import AnthropicProvider, GeminiProvider, OpenAICompatProvider, OpenAIResponsesProvider

        with tempfile.TemporaryDirectory() as tmp:
            _, pm, _, _, runtime, bridge = self._create_env(
                tmp,
                responses=[
                    LlmResponse(
                        text="",
                        tool_calls=[ToolCall(id="tc_s1", name="write_memory", arguments={"address": "0x20000000", "values": [1]})],
                    ),
                    LlmResponse(
                        text="",
                        tool_calls=[ToolCall(id="tc_s2", name="write_memory", arguments={"address": "0x20000000", "values": [2]})],
                    ),
                    LlmResponse(
                        text="",
                        tool_calls=[ToolCall(id="tc_s3", name="write_memory", arguments={"address": "0x20000000", "values": [3]})],
                    ),
                ],
            )
            saved_id = "sess-saved-target"
            prev_id = runtime.session_id
            runtime.session_id = saved_id
            runtime._record_message({"role": "user", "content": "saved prompt"})
            runtime._record_message({"role": "assistant", "content": "saved reply"})
            runtime.session_id = prev_id
            runtime.messages = []

            in_stream = _QueueTextIn()
            out_stream = _QueueTextOut()
            collected: list[dict[str, Any]] = []
            t = threading.Thread(
                target=serve_stdio,
                kwargs={
                    "bridge": bridge,
                    "in_stream": in_stream,
                    "out_stream": out_stream,
                    "redirect_stdout": False,
                },
                daemon=True,
            )
            t.start()
            try:
                out_stream.wait_for(lambda f: f.get("event") == "ready", collected=collected)

                # 1. 不传 cancel_active 时 load 仍拒接；abort 别名可正常中断
                in_stream.push_line({"id": "c1", "method": "chat", "params": {"message": "turn 1"}})
                out_stream.wait_for(lambda f: f.get("event") == "approval_required", collected=collected)

                in_stream.push_line({"id": "s_fail", "method": "sessions", "params": {"action": "load", "session_id": saved_id}})
                s_fail = out_stream.wait_for(lambda f: f.get("id") == "s_fail", collected=collected)
                self.assertFalse(s_fail["ok"])
                self.assertIn("Cannot switch session while a chat turn is running", s_fail["error"])

                in_stream.push_line({"id": "ab1", "method": "abort"})
                ab1 = out_stream.wait_for(lambda f: f.get("id") == "ab1", collected=collected)
                self.assertTrue(ab1["ok"])
                self.assertTrue(ab1["result"]["cancelled"])
                done1 = out_stream.wait_for(lambda f: f.get("event") == "turn_completed", collected=collected)
                self.assertTrue(done1["data"]["aborted"])

                # 2. cancel_active=True 自动中断当前轮次并完成 new / load 会话切换
                in_stream.push_line({"id": "c2", "method": "chat", "params": {"message": "turn 2"}})
                out_stream.wait_for(lambda f: f.get("event") == "approval_required", collected=collected)
                in_stream.push_line({"id": "s_new", "method": "sessions", "params": {"action": "new", "cancel_active": True}})
                s_new = out_stream.wait_for(lambda f: f.get("id") == "s_new", collected=collected)
                self.assertTrue(s_new["ok"], msg=s_new)
                self.assertNotEqual(s_new["result"]["session_id"], prev_id)

                in_stream.push_line({"id": "c3", "method": "chat", "params": {"message": "turn 3"}})
                out_stream.wait_for(lambda f: f.get("event") == "approval_required", collected=collected)
                in_stream.push_line(
                    {"id": "s_load", "method": "sessions", "params": {"action": "load", "session_id": saved_id, "cancel_active": True}}
                )
                s_load = out_stream.wait_for(lambda f: f.get("id") == "s_load", collected=collected)
                self.assertTrue(s_load["ok"], msg=s_load)
                self.assertEqual(s_load["result"]["session_id"], saved_id)
                self.assertEqual(s_load["result"]["message_count"], 2)

                # 3. 第三方 custom API 切换协议格式（openai -> anthropic -> gemini）并保留内存 api_key
                in_stream.push_line(
                    {
                        "id": "cfg1",
                        "method": "configure",
                        "params": {
                            "provider": "custom",
                            "base_url": "https://relay.example.com/v1",
                            "api_key": "sk-custom-preserve",
                            "api_format": "openai",
                            "model": "gpt-custom",
                        },
                    }
                )
                cfg1 = out_stream.wait_for(lambda f: f.get("id") == "cfg1", collected=collected)
                self.assertTrue(cfg1["ok"], msg=cfg1)
                self.assertEqual(cfg1["result"]["api_format"], "openai")
                self.assertIsInstance(runtime.provider, OpenAICompatProvider)

                in_stream.push_line(
                    {
                        "id": "cfg_resp",
                        "method": "configure",
                        "params": {
                            "provider": "custom",
                            "base_url": "https://relay.example.com/v1/responses",
                            "api_format": "openai_responses",
                            "model": "gpt-5-codex",
                        },
                    }
                )
                cfg_resp = out_stream.wait_for(lambda f: f.get("id") == "cfg_resp", collected=collected)
                self.assertTrue(cfg_resp["ok"], msg=cfg_resp)
                self.assertEqual(cfg_resp["result"]["api_format"], "openai_responses")
                self.assertIsInstance(runtime.provider, OpenAIResponsesProvider)
                self.assertEqual(getattr(runtime.provider, "api_key", None), "sk-custom-preserve")

                in_stream.push_line(
                    {
                        "id": "cfg2",
                        "method": "configure",
                        "params": {
                            "provider": "custom",
                            "base_url": "https://relay.example.com",
                            "api_format": "anthropic",
                            "model": "claude-custom",
                        },
                    }
                )
                cfg2 = out_stream.wait_for(lambda f: f.get("id") == "cfg2", collected=collected)
                self.assertTrue(cfg2["ok"], msg=cfg2)
                self.assertEqual(cfg2["result"]["api_format"], "anthropic")
                self.assertIsInstance(runtime.provider, AnthropicProvider)
                self.assertEqual(getattr(runtime.provider, "api_key", None), "sk-custom-preserve")

                in_stream.push_line(
                    {
                        "id": "cfg3",
                        "method": "configure",
                        "params": {
                            "provider": "custom",
                            "base_url": "https://relay.example.com",
                            "api_format": "gemini",
                            "model": "gemini-custom",
                        },
                    }
                )
                cfg3 = out_stream.wait_for(lambda f: f.get("id") == "cfg3", collected=collected)
                self.assertTrue(cfg3["ok"], msg=cfg3)
                self.assertEqual(cfg3["result"]["api_format"], "gemini")
                self.assertIsInstance(runtime.provider, GeminiProvider)
                self.assertEqual(getattr(runtime.provider, "api_key", None), "sk-custom-preserve")
            finally:
                bridge.shutdown()
                in_stream.close()
                t.join(timeout=3.0)
                pm.disconnect()


class TestAgentRpcSubprocessE2E(unittest.TestCase):
    def test_subprocess_pipe_mock_llm_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp))
            env = dict(os.environ)
            src_dir = str(_REPO_ROOT / "src")
            env["PYTHONPATH"] = f"{src_dir}:{env['PYTHONPATH']}" if env.get("PYTHONPATH") else src_dir

            proc = subprocess.Popen(
                [sys.executable, "-m", "mcu_harness.agent.rpc", "--mock-llm", str(proj)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                env=env,
                bufsize=1,
            )
            assert proc.stdin is not None
            assert proc.stdout is not None
            try:
                ready_line = proc.stdout.readline()
                self.assertTrue(ready_line, "Expected ready NDJSON line on stdout")
                ready = json.loads(ready_line)
                self.assertEqual(ready["event"], "ready")
                self.assertEqual(ready["data"]["provider"], "mock")

                def _send(obj: dict[str, Any]) -> None:
                    proc.stdin.write(json.dumps(obj) + "\n")
                    proc.stdin.flush()

                def _read_until(pred: Any) -> dict[str, Any]:
                    while True:
                        line = proc.stdout.readline()
                        self.assertTrue(line, "Unexpected EOF from mcu-rpc stdout")
                        frame = json.loads(line)
                        if pred(frame):
                            return frame

                _send({"id": 1, "method": "ping"})
                pong = _read_until(lambda f: f.get("id") == 1)
                self.assertTrue(pong["ok"])
                self.assertTrue(pong["result"]["pong"])

                _send({"id": 2, "method": "get_state"})
                state = _read_until(lambda f: f.get("id") == 2)
                self.assertTrue(state["ok"])
                self.assertEqual(state["result"]["telemetry"]["telemetry"]["device"], "STM32H563ZI")

                _send({"id": 3, "method": "chat", "params": {"message": "Summarize this project"}})
                c_ack = _read_until(lambda f: f.get("id") == 3)
                self.assertTrue(c_ack["result"]["accepted"])

                done = _read_until(lambda f: f.get("event") == "turn_completed")
                self.assertIsNone(done["data"]["error"])
                self.assertIn("STM32H563ZI", done["data"]["text"])

                _send({"id": 4, "method": "shutdown"})
                sd = _read_until(lambda f: f.get("id") == 4)
                self.assertEqual(sd["result"], {"shutdown": True})

                rc = proc.wait(timeout=5.0)
                self.assertEqual(rc, 0, msg=proc.stderr.read() if proc.stderr else "")
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=2.0)
                for pipe in (proc.stdin, proc.stdout, proc.stderr):
                    if pipe is not None:
                        try:
                            pipe.close()
                        except Exception:
                            pass

    def test_subprocess_standby_when_unconfigured_stays_alive_and_configures_live(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp) / "proj")
            fake_home = Path(tmp) / "home"
            fake_home.mkdir()

            clean_env = {
                k: v
                for k, v in os.environ.items()
                if "API_KEY" not in k and not k.startswith("MCU_AGENT_")
            }
            clean_env["HOME"] = str(fake_home)
            src_dir = str(_REPO_ROOT / "src")
            clean_env["PYTHONPATH"] = f"{src_dir}:{clean_env['PYTHONPATH']}" if clean_env.get("PYTHONPATH") else src_dir

            proc = subprocess.Popen(
                [sys.executable, "-m", "mcu_harness.agent.rpc", "--provider", "openai", str(proj)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                env=clean_env,
                bufsize=1,
            )
            assert proc.stdin is not None
            assert proc.stdout is not None
            try:
                ready_line = proc.stdout.readline()
                self.assertTrue(ready_line, "Expected ready NDJSON line in standby mode without API key")
                ready = json.loads(ready_line)
                self.assertEqual(ready["event"], "ready")
                self.assertFalse(ready["data"]["llm_configured"])
                self.assertIn("Missing API key", ready["data"]["llm_error"])

                def _send(obj: dict[str, Any]) -> None:
                    proc.stdin.write(json.dumps(obj) + "\n")
                    proc.stdin.flush()

                def _recv_id(rid: Any) -> dict[str, Any]:
                    deadline = time.monotonic() + 5.0
                    while time.monotonic() < deadline:
                        line = proc.stdout.readline()
                        self.assertTrue(line)
                        frame = json.loads(line)
                        if frame.get("id") == rid:
                            return frame
                    self.fail(f"Timed out waiting for response id={rid!r}")

                # ping & telemetry work normally in standby mode
                _send({"id": 1, "method": "ping"})
                r_ping = _recv_id(1)
                self.assertTrue(r_ping["ok"])

                _send({"id": 2, "method": "telemetry"})
                r_tel = _recv_id(2)
                self.assertTrue(r_tel["ok"])
                self.assertFalse(r_tel["result"]["llm_configured"])

                # Local /status command still works offline
                _send({"id": 3, "method": "chat", "params": {"message": "/status"}})
                r_chat = _recv_id(3)
                self.assertTrue(r_chat["ok"])
                deadline = time.monotonic() + 5.0
                done_ev = None
                while time.monotonic() < deadline:
                    line = proc.stdout.readline()
                    self.assertTrue(line)
                    frame = json.loads(line)
                    if frame.get("event") == "turn_completed":
                        done_ev = frame
                        break
                self.assertIsNotNone(done_ev)
                assert done_ev is not None
                self.assertIsNone(done_ev["data"]["error"])

                # Hot-configure activates AI without engine restart
                _send({"id": 4, "method": "configure", "params": {"mock_llm": True}})
                r_cfg = _recv_id(4)
                self.assertTrue(r_cfg["ok"])
                self.assertTrue(r_cfg["result"]["llm_configured"])
                self.assertEqual(r_cfg["result"]["provider"], "mock")

                # clear_llm returns cleanly to standby
                _send({"id": 5, "method": "configure", "params": {"clear_llm": True}})
                r_clr = _recv_id(5)
                self.assertTrue(r_clr["ok"])
                self.assertFalse(r_clr["result"]["llm_configured"])

                _send({"id": 99, "method": "shutdown"})
                _recv_id(99)
                rc = proc.wait(timeout=5.0)
                self.assertEqual(rc, 0)
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=2.0)
                for pipe in (proc.stdin, proc.stdout, proc.stderr):
                    if pipe is not None:
                        try:
                            pipe.close()
                        except Exception:
                            pass


class TestSessionArchiveAndMark(unittest.TestCase):
    def test_session_meta_update_pin_archive_tags_and_delete(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp))
            guard = SafetyGuard()
            pm = ProbeManager()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=True,
            )
            bridge = RpcBridge(runtime)

            # 创建并写入两个会话
            r1 = bridge.dispatch("sessions", {"action": "new", "session_id": "sess-alpha"})
            self.assertEqual(r1["session_id"], "sess-alpha")
            runtime.run_turn("hello alpha")

            r2 = bridge.dispatch("sessions", {"action": "new", "session_id": "sess-beta"})
            self.assertEqual(r2["session_id"], "sess-beta")
            runtime.run_turn("hello beta")

            # 标记置顶、归档、标题、标签并持久化到 _meta.json
            upd1 = bridge.dispatch(
                "sessions",
                {
                    "action": "update_meta",
                    "session_id": "sess-alpha",
                    "pinned": True,
                    "archived": False,
                    "title": "TIM1 Motor Bringup",
                    "tags": ["Bring-Up", "DMA", "Bring-Up"],
                },
            )
            self.assertTrue(upd1["meta"]["pinned"])
            self.assertEqual(upd1["meta"]["title"], "TIM1 Motor Bringup")
            self.assertEqual(upd1["meta"]["tags"], ["Bring-Up", "DMA"])

            upd2 = bridge.dispatch(
                "sessions",
                {
                    "action": "archive",
                    "session_id": "sess-beta",
                    "archived": True,
                    "tags": ["ArchivedTag"],
                },
            )
            self.assertTrue(upd2["meta"]["archived"])

            # list 返回置顶优先且携带元数据
            listed = bridge.dispatch("sessions", {"action": "list"})["sessions"]
            self.assertEqual(len(listed), 2)
            self.assertEqual(listed[0]["session_id"], "sess-alpha")
            self.assertTrue(listed[0]["pinned"])
            self.assertFalse(listed[0]["archived"])
            self.assertEqual(listed[0]["title"], "TIM1 Motor Bringup")
            self.assertEqual(listed[0]["tags"], ["Bring-Up", "DMA"])
            self.assertEqual(listed[1]["session_id"], "sess-beta")
            self.assertTrue(listed[1]["archived"])

            # 删除当前活跃会话 sess-beta：清理文件与元数据并切换新 session_id
            del_res = bridge.dispatch("sessions", {"action": "delete", "session_id": "sess-beta"})
            self.assertTrue(del_res["deleted"])
            self.assertNotEqual(del_res["current_session_id"], "sess-beta")
            remaining_ids = [s["session_id"] for s in del_res["sessions"]]
            self.assertEqual(remaining_ids, ["sess-alpha"])


class TestDesktopLauncher(unittest.TestCase):
    def test_binary_discovery_missing_binary_and_install_desktop(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_repo = Path(tmp) / "repo"
            (fake_repo / "studio" / "resources" / "app").mkdir(parents=True, exist_ok=True)
            (fake_repo / "studio" / "resources" / "app" / "mcu-harness-studio.svg").write_text("<svg/>", encoding="utf-8")

            # 1. 未构建时返回 None（环境变量覆盖为空）
            prev_env = os.environ.get("MCU_HARNESS_STUDIO_BIN")
            os.environ.pop("MCU_HARNESS_STUDIO_BIN", None)
            try:
                with mock.patch("mcu_harness.agent.desktop_launcher.shutil.which", return_value=None):
                    self.assertIsNone(find_desktop_binary(repo_root=fake_repo))

                # debug < release < env var 优先级
                dbg = fake_repo / "studio" / "build" / "debug" / "mcu-harness-studio"
                rel = fake_repo / "studio" / "build" / "release" / "mcu-harness-studio"
                env_bin = Path(tmp) / "custom-bin"
                dbg.parent.mkdir(parents=True, exist_ok=True)
                rel.parent.mkdir(parents=True, exist_ok=True)
                dbg.write_text("#!/bin/sh\n", encoding="utf-8")
                self.assertEqual(find_desktop_binary(repo_root=fake_repo), dbg)

                rel.write_text("#!/bin/sh\n", encoding="utf-8")
                self.assertEqual(find_desktop_binary(repo_root=fake_repo), rel)

                env_bin.write_text("#!/bin/sh\n", encoding="utf-8")
                os.environ["MCU_HARNESS_STUDIO_BIN"] = str(env_bin)
                self.assertEqual(find_desktop_binary(repo_root=fake_repo), env_bin)
                os.environ.pop("MCU_HARNESS_STUDIO_BIN", None)

                # install_desktop_entry 写入图标与 .desktop
                data_home = Path(tmp) / "xdg_data"
                icon_dest, desktop_dest = install_desktop_entry(repo_root=fake_repo, data_home=data_home)
                self.assertTrue(icon_dest.is_file())
                self.assertEqual(icon_dest.name, "mcu-harness-studio.svg")
                self.assertTrue(desktop_dest.is_file())
                self.assertEqual(desktop_dest.name, "mcu-harness-studio.desktop")
                desktop_txt = desktop_dest.read_text(encoding="utf-8")
                self.assertIn(f"Exec={rel}", desktop_txt)
                self.assertIn("Name=MCU Harness Studio", desktop_txt)
                self.assertIn("Name[zh_CN]=MCU Harness Studio", desktop_txt)
                self.assertIn("Icon=mcu-harness-studio", desktop_txt)
                self.assertIn("Categories=Development;Electronics;IDE;", desktop_txt)
                self.assertIn("StartupWMClass=mcu-harness-studio", desktop_txt)
            finally:
                if prev_env is not None:
                    os.environ["MCU_HARNESS_STUDIO_BIN"] = prev_env
                else:
                    os.environ.pop("MCU_HARNESS_STUDIO_BIN", None)

        # 未找到二进制时 default main 返回 1 并提示 --build
        parser = build_desktop_parser()
        parsed = parser.parse_args(["--mock-llm", "--mode", "auto_safe"])
        self.assertTrue(parsed.mock_llm)
        self.assertEqual(parsed.mode, "auto_safe")

        stderr_buf = io.StringIO()
        prev_stderr = sys.stderr
        sys.stderr = stderr_buf
        try:
            with mock.patch("mcu_harness.agent.desktop_launcher.find_desktop_binary", return_value=None):
                rc = desktop_main(["--mock-llm"])
        finally:
            sys.stderr = prev_stderr
        self.assertEqual(rc, 1)
        self.assertIn("mcu-desktop --build", stderr_buf.getvalue())

        # --build 调用 cmake --preset release 与 cmake --build --preset release
        with (
            mock.patch("mcu_harness.agent.desktop_launcher.shutil.which", return_value="/usr/bin/cmake"),
            mock.patch("mcu_harness.agent.desktop_launcher.subprocess.run", return_value=mock.Mock(returncode=0)) as build_mock,
        ):
            rc_build = desktop_main(["--build"])
        self.assertEqual(rc_build, 0)
        self.assertEqual(build_mock.call_count, 2)
        self.assertEqual(build_mock.call_args_list[0][0][0], ["cmake", "--preset", "release"])
        self.assertEqual(build_mock.call_args_list[1][0][0], ["cmake", "--build", "--preset", "release"])
        self.assertEqual(build_mock.call_args_list[0][1]["cwd"], str(_REPO_ROOT / "studio"))

        # 二进制存在时将标准参数转发给原生进程
        fake_bin = Path("/tmp/fake-mcu-harness-studio")
        with (
            mock.patch("mcu_harness.agent.desktop_launcher.find_desktop_binary", return_value=fake_bin),
            mock.patch("mcu_harness.agent.desktop_launcher.subprocess.run", return_value=mock.Mock(returncode=0)) as run_mock,
        ):
            rc2 = desktop_main(
                [
                    "--provider",
                    "custom",
                    "--api-format",
                    "anthropic",
                    "--base-url",
                    "https://relay.example.com",
                    "--model",
                    "claude-custom-4",
                    "--mode",
                    "auto_safe",
                    "--mock-llm",
                ]
            )
        self.assertEqual(rc2, 0)
        called_cmd = run_mock.call_args[0][0]
        self.assertEqual(called_cmd[0], str(fake_bin))
        self.assertIn("--provider", called_cmd)
        self.assertIn("custom", called_cmd)
        self.assertIn("--api-format", called_cmd)
        self.assertIn("anthropic", called_cmd)
        self.assertIn("--mock-llm", called_cmd)


class TestProbeFlashRpc(unittest.TestCase):
    def test_probe_flash_rpc_elf_and_bin_fallback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            fw_elf = proj / "build" / "test_fw.elf"
            fw_elf.parent.mkdir(parents=True, exist_ok=True)
            fw_elf.write_bytes(b"\x7fELF\x01\x01\x01" + b"\x00" * 64)
            fw_bin = proj / "build" / "test_fw.bin"
            fw_bin.write_bytes(b"\x00\x00\x0a\x20\x45\x24\x01\x08" + b"\xff" * 24)

            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            resp1 = bridge.handle_request(
                {"id": 101, "method": "probe", "params": {"action": "flash", "firmware_path": str(fw_elf)}}
            )
            self.assertTrue(resp1["ok"], msg=resp1)
            self.assertEqual(resp1["result"]["action"], "flash")
            self.assertTrue(resp1["result"]["success"])
            self.assertEqual(len(probe.flashed_images), 1)

            # .bin 未传 address 时自动使用目标芯片 flash_base (0x08000000)
            resp2 = bridge.handle_request(
                {"id": 102, "method": "probe", "params": {"action": "flash", "firmware_path": "build/test_fw.bin"}}
            )
            self.assertTrue(resp2["ok"], msg=resp2)
            self.assertEqual(resp2["result"]["address"], "0x08000000")
            self.assertEqual(len(probe.flashed_images), 2)
            self.assertGreaterEqual(len(guard.recent_audit(limit=10)), 2)


class TestBuildAndFootprintRpc(unittest.TestCase):
    def test_nested_makefile_build_and_flash_and_staleness(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            dev_dir = proj / "device"
            (dev_dir / "build").mkdir(parents=True, exist_ok=True)
            (dev_dir / "src").mkdir(parents=True, exist_ok=True)
            c_file = dev_dir / "src" / "main.c"
            c_file.write_text("int g_counter = 42;\nint main(void) { return g_counter; }\n", encoding="utf-8")

            # Use gcc if available to emit a real ELF for footprint tests, otherwise write a minimal ELF stub.
            has_gcc = shutil.which("gcc") is not None
            elf_target = dev_dir / "build" / "app.elf"
            if has_gcc:
                build_cmd = f"\tgcc -g -O0 -Wl,-Map=build/app.map src/main.c -o build/app.elf"
            else:
                build_cmd = (
                    "\tpython3 -c \"from pathlib import Path; "
                    "Path('build/app.elf').write_bytes(b'\\x7fELF\\x01\\x01\\x01' + b'\\x00'*64)\""
                )
            (dev_dir / "Makefile").write_text(
                f"all:\n{build_cmd}\n\nclean:\n\trm -f build/app.elf build/app.map\n",
                encoding="utf-8",
            )

            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            resp = bridge.handle_request(
                {"id": 201, "method": "build", "params": {"action": "build_and_flash"}}
            )
            self.assertTrue(resp["ok"], msg=resp)
            res = resp["result"]
            self.assertEqual(res["action"], "build_and_flash")
            self.assertTrue(res["success"])
            self.assertEqual(Path(res["project_dir"]).resolve(), dev_dir.resolve())
            self.assertTrue(res["flash"]["success"])
            self.assertTrue(elf_target.is_file())
            self.assertEqual(len(probe.flashed_images), 1)

            # Snapshot right after flash -> elf_art.stale is False
            snap1 = bridge.handle_request({"id": 202, "method": "telemetry", "params": {}})
            self.assertTrue(snap1["ok"], msg=snap1)
            elf_meta1 = snap1["result"]["telemetry"]["artifacts"]["elf"]
            self.assertFalse(elf_meta1["stale"])
            self.assertGreater(elf_meta1["size_bytes"], 0)

            # Modify ELF mtime -> stale becomes True
            old_stat = elf_target.stat()
            os.utime(elf_target, ns=(old_stat.st_atime_ns, old_stat.st_mtime_ns + 5_000_000_000))
            snap2 = bridge.handle_request({"id": 203, "method": "telemetry", "params": {}})
            self.assertTrue(snap2["ok"], msg=snap2)
            self.assertTrue(snap2["result"]["telemetry"]["artifacts"]["elf"]["stale"])

            if has_gcc:
                fp_resp = bridge.handle_request(
                    {"id": 204, "method": "build", "params": {"action": "footprint", "top_n": 10}}
                )
                self.assertTrue(fp_resp["ok"], msg=fp_resp)
                fp = fp_resp["result"]
                self.assertEqual(fp["action"], "footprint")
                self.assertGreater(fp["flash_bytes"], 0)
                self.assertTrue(any(s["name"] == "main" for s in fp["top_flash_symbols"]))

    def test_build_failure_reports_diagnostics(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            (proj / "src").mkdir(parents=True, exist_ok=True)
            (proj / "src" / "bad.c").write_text("int broken(void) { return missing_var; }\n", encoding="utf-8")
            compiler = "gcc" if shutil.which("gcc") else "sh"
            cmd = "gcc -c src/bad.c -o bad.o" if compiler == "gcc" else "echo 'src/bad.c:1:27: error: missing_var undeclared' >&2; exit 2"
            (proj / "Makefile").write_text(f"all:\n\t{cmd}\n", encoding="utf-8")

            pm = ProbeManager()
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)
            resp = bridge.handle_request({"id": 205, "method": "build", "params": {"action": "run"}})
            self.assertTrue(resp["ok"], msg=resp)
            self.assertFalse(resp["result"]["success"])
            self.assertGreaterEqual(resp["result"]["total_errors"], 1)


class TestDiagnoseRpc(unittest.TestCase):
    def _write_test_svd(self, svd_path: Path) -> None:
        svd_path.write_text(
            """<?xml version="1.0" encoding="utf-8"?>
<device schemaVersion="1.1">
  <name>STM32H563</name>
  <cpu><name>CM33</name><revision>r0p4</revision><endian>little</endian><nvicPrioBits>4</nvicPrioBits></cpu>
  <peripherals>
    <peripheral>
      <name>RCC</name>
      <groupName>RCC</groupName>
      <baseAddress>0x44020C00</baseAddress>
      <registers>
        <register>
          <name>APB2ENR</name>
          <addressOffset>0xA4</addressOffset>
          <size>32</size>
          <resetValue>0x00000000</resetValue>
          <fields>
            <field>
              <name>USART1EN</name>
              <bitOffset>14</bitOffset>
              <bitWidth>1</bitWidth>
              <enumeratedValues>
                <enumeratedValue><name>Disabled</name><value>0</value></enumeratedValue>
                <enumeratedValue><name>Enabled</name><value>1</value></enumeratedValue>
              </enumeratedValues>
            </field>
          </fields>
        </register>
      </registers>
    </peripheral>
    <peripheral>
      <name>USART1</name>
      <groupName>USART</groupName>
      <baseAddress>0x40013800</baseAddress>
      <interrupt><name>USART1</name><value>37</value></interrupt>
      <registers>
        <register>
          <name>CR1</name>
          <addressOffset>0x00</addressOffset>
          <size>32</size>
          <resetValue>0x00000000</resetValue>
          <fields>
            <field><name>UE</name><bitOffset>0</bitOffset><bitWidth>1</bitWidth></field>
          </fields>
        </register>
        <register>
          <name>ISR</name>
          <addressOffset>0x1C</addressOffset>
          <size>32</size>
          <resetValue>0x006000D0</resetValue>
          <fields>
            <field><name>ORE</name><bitOffset>3</bitOffset><bitWidth>1</bitWidth></field>
          </fields>
        </register>
      </registers>
    </peripheral>
  </peripherals>
</device>
""",
            encoding="utf-8",
        )

    def test_crash_and_svd_and_doctor_rpc(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            svd_file = proj / "STM32H563.svd"
            self._write_test_svd(svd_file)

            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            probe.halt()
            # Setup HardFault + PRECISERR + BFARVALID in MockProbe memory & regs
            probe.write_memory(0xE000ED00, (0x410FD210).to_bytes(4, "little"))  # CPUID Cortex-M33
            probe.write_memory(0xE000ED04, (0x00000003).to_bytes(4, "little"))  # ICSR HardFault (IPSR=3)
            probe.write_memory(0xE000ED28, (0x00008200).to_bytes(4, "little"))  # CFSR PRECISERR|BFARVALID
            probe.write_memory(0xE000ED2C, (0x40000000).to_bytes(4, "little"))  # HFSR FORCED
            probe.write_memory(0xE000ED38, (0x2000FF00).to_bytes(4, "little"))  # BFAR
            # Build exception stack frame at MSP = 0x20001000
            probe.write_memory(
                0x20001000,
                b"".join(
                    v.to_bytes(4, "little")
                    for v in (1, 2, 3, 4, 5, 0x08001235, 0x08001240, 0x21000000)
                ),
            )
            for rname, rval in (("msp", 0x20001000), ("lr", 0xFFFFFFF9), ("xpsr", 0x01000003), ("pc", 0x08000200)):
                probe.set_core_reg(rname, rval)

            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            # 1. Passive telemetry surfaces fault_active=True
            snap = bridge.handle_request({"id": 301, "method": "telemetry", "params": {}})
            self.assertTrue(snap["ok"], msg=snap)
            probe_tel = snap["result"]["telemetry"]["probe"]
            self.assertTrue(probe_tel["fault_active"])
            self.assertEqual(probe_tel["ipsr"], 3)
            self.assertEqual(probe_tel["exception_name"], "HardFault")

            # 2. Crash diagnosis
            crash_res = bridge.handle_request({"id": 302, "method": "diagnose", "params": {"action": "crash"}})
            self.assertTrue(crash_res["ok"], msg=crash_res)
            cr = crash_res["result"]
            self.assertTrue(cr["fault_detected"])
            self.assertEqual(cr["active_exception"], "HardFault")
            fault_names = {f["name"] for f in cr["active_faults"]}
            self.assertIn("PRECISERR", fault_names)
            self.assertIn("FORCED", fault_names)

            # 3. SVD peripheral list
            list_res = bridge.handle_request(
                {"id": 303, "method": "diagnose", "params": {"action": "svd_peripherals", "svd_path": str(svd_file)}}
            )
            self.assertTrue(list_res["ok"], msg=list_res)
            names = [p["name"] for p in list_res["result"]["peripherals"]]
            self.assertEqual(names, ["RCC", "USART1"])

            # 4. SVD read + change tracking
            probe.write_memory(0x40013800, (0x00000001).to_bytes(4, "little"))
            probe.write_memory(0x4001381C, (0x006000D0).to_bytes(4, "little"))
            r1 = bridge.handle_request(
                {"id": 304, "method": "diagnose", "params": {"action": "svd_read", "peripheral": "USART1", "svd_path": str(svd_file)}}
            )
            self.assertTrue(r1["ok"], msg=r1)
            self.assertFalse(r1["result"]["registers"][0]["changed"])

            probe.write_memory(0x4001381C, (0x006000D8).to_bytes(4, "little"))  # Set ORE bit 3
            r2 = bridge.handle_request(
                {"id": 305, "method": "diagnose", "params": {"action": "svd_read", "peripheral": "USART1", "svd_path": str(svd_file)}}
            )
            self.assertTrue(r2["ok"], msg=r2)
            isr_reg = next(x for x in r2["result"]["registers"] if x["register"] == "ISR")
            self.assertTrue(isr_reg["changed"])
            self.assertEqual(isr_reg["prev_hex"], "0x006000D0")

            # 5. Peripheral Doctor detects CLOCK_DISABLED when RCC->APB2ENR.USART1EN == 0
            probe.write_memory(0x44020CA4, (0x00000000).to_bytes(4, "little"))
            doc_res = bridge.handle_request(
                {"id": 306, "method": "diagnose", "params": {"action": "peripheral_doctor", "peripheral": "USART1", "svd_path": str(svd_file)}}
            )
            self.assertTrue(doc_res["ok"], msg=doc_res)
            dr = doc_res["result"]
            self.assertFalse(dr["healthy"])
            self.assertEqual(dr["highest_severity"], "critical")
            self.assertTrue(any(f["code"] == "CLOCK_DISABLED" for f in dr["findings"]))


@unittest.skipUnless(shutil.which("gcc"), "Requires host gcc")
class TestWatchProRpc(unittest.TestCase):
    def test_search_write_sample_and_read_only_block(self) -> None:
        from mcu_harness.dwarf import extract_elf_initialized_memory

        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            c_file = proj / "src" / "motor.c"
            c_file.parent.mkdir(parents=True, exist_ok=True)
            c_file.write_text(
                "struct Motor { int iq; float duty; };\n"
                "struct Motor g_motor = {1200, 42.5f};\n"
                "int g_count = 7;\n"
                "int main(void) { return g_count + g_motor.iq; }\n",
                encoding="utf-8",
            )
            elf_path = proj / "build" / "test_watch.elf"
            elf_path.parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(
                ["gcc", "-g", "-gdwarf-4", "-O0", str(c_file), "-o", str(elf_path)],
                check=True,
            )

            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            for addr, raw in extract_elf_initialized_memory(elf_path).items():
                probe.write_memory(addr, raw)

            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            # 1. Search global symbols
            s1 = bridge.handle_request(
                {"id": 401, "method": "watch", "params": {"action": "search", "expression": "", "query": "g_", "elf_path": str(elf_path)}}
            )
            self.assertTrue(s1["ok"], msg=s1)
            exprs1 = [item["expr"] for item in s1["result"]["symbols"]]
            self.assertIn("g_motor", exprs1)
            self.assertIn("g_count", exprs1)

            # 2. Struct member completion
            s2 = bridge.handle_request(
                {"id": 402, "method": "watch", "params": {"action": "search", "query": "g_motor.", "elf_path": str(elf_path)}}
            )
            self.assertTrue(s2["ok"], msg=s2)
            exprs2 = [item["expr"] for item in s2["result"]["symbols"]]
            self.assertEqual(exprs2, ["g_motor.iq", "g_motor.duty"])

            # 3. Typed write (int & float) + verified readback
            w1 = bridge.handle_request(
                {"id": 403, "method": "watch", "params": {"action": "write", "expression": "g_count", "value": "99", "elf_path": str(elf_path)}}
            )
            self.assertTrue(w1["ok"], msg=w1)
            self.assertEqual(w1["result"]["readback"]["value"], 99)

            w2 = bridge.handle_request(
                {"id": 404, "method": "watch", "params": {"action": "write", "expression": "g_motor.duty", "value": "55.25", "elf_path": str(elf_path)}}
            )
            self.assertTrue(w2["ok"], msg=w2)
            self.assertAlmostEqual(float(w2["result"]["readback"]["value"]), 55.25, places=3)

            # 4. Sample bursts
            smp = bridge.handle_request(
                {"id": 405, "method": "watch", "params": {"action": "sample", "expression": "g_count", "samples": 5, "interval_ms": 0, "elf_path": str(elf_path)}}
            )
            self.assertTrue(smp["ok"], msg=smp)
            self.assertEqual(smp["result"]["sample_count"], 5)
            self.assertEqual(smp["result"]["last"], 99)

            # 5. Interlock read_only blocks watch write
            runtime.interlock.mode = "read_only"
            w_denied = bridge.handle_request(
                {"id": 406, "method": "watch", "params": {"action": "write", "expression": "g_count", "value": "1", "elf_path": str(elf_path)}}
            )
            self.assertFalse(w_denied["ok"])
            self.assertIn("read_only", w_denied["error"])


class TestConsoleProRpc(unittest.TestCase):
    def test_ring_buffer_raw_hex_and_hex_tx_payload(self) -> None:
        from mcu_harness.log.ring_buffer import RingLogBuffer

        rb = RingLogBuffer()
        added = rb.feed_bytes(b"\x01\x03\x00\x00\x00\x02\xC4\x0B\r\nOK\n")
        self.assertEqual(added, 2)
        res = rb.read(tail_lines=10)
        self.assertEqual(res.entries[0].raw_hex, "01 03 00 00 00 02 C4 0B")
        self.assertEqual(res.entries[1].raw_hex, "4F 4B")
        self.assertEqual(res.entries[1].text, "OK")

        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            r_hex = bridge.handle_request(
                {
                    "id": 501,
                    "method": "probe",
                    "params": {"action": "rtt_write", "command": "01 03 00 00 00 02 C4 0B", "hex_mode": True},
                }
            )
            self.assertTrue(r_hex["ok"], msg=r_hex)
            self.assertEqual(r_hex["result"]["written_bytes"], 8)
            self.assertTrue(r_hex["result"]["hex_mode"])

            r_bad = bridge.handle_request(
                {"id": 502, "method": "probe", "params": {"action": "rtt_write", "command": "01 GG", "hex_mode": True}}
            )
            self.assertFalse(r_bad["ok"])

            r_crlf = bridge.handle_request(
                {
                    "id": 503,
                    "method": "probe",
                    "params": {"action": "rtt_write", "command": "status", "append_crlf": True},
                }
            )
            self.assertTrue(r_crlf["ok"], msg=r_crlf)
            self.assertEqual(r_crlf["result"]["written_bytes"], 8)  # "status\r\n"


class TestChatProRpc(unittest.TestCase):
    def test_multimodal_provider_formatting(self) -> None:
        from mcu_harness.agent.llm import (
            AnthropicProvider,
            GeminiProvider,
            OpenAICompatProvider,
            OpenAIResponsesProvider,
        )

        msgs = [
            {
                "role": "user",
                "content": "Check schematic",
                "attachments": [
                    {
                        "name": "sch.png",
                        "mime_type": "image/png",
                        "data_base64": "AAAA",
                    }
                ],
            }
        ]
        oai_msgs = OpenAICompatProvider(api_key="k")._build_messages(msgs, "")
        self.assertIsInstance(oai_msgs[0]["content"], list)
        self.assertEqual(oai_msgs[0]["content"][1]["type"], "image_url")
        self.assertEqual(oai_msgs[0]["content"][1]["image_url"]["url"], "data:image/png;base64,AAAA")

        resp_sys, resp_items = OpenAIResponsesProvider(api_key="k")._build_input(msgs, "")
        self.assertEqual(resp_sys, "")
        self.assertEqual(resp_items[0]["content"][1]["type"], "input_image")
        self.assertEqual(resp_items[0]["content"][1]["image_url"], "data:image/png;base64,AAAA")

        anth_sys, anth_msgs = AnthropicProvider(api_key="k")._build_messages(msgs, "")
        self.assertEqual(anth_sys, "")
        self.assertEqual(anth_msgs[0]["content"][0]["type"], "image")
        self.assertEqual(anth_msgs[0]["content"][0]["source"]["data"], "AAAA")

        gem_sys, gem_contents = GeminiProvider(api_key="k")._build_contents(msgs, "")
        self.assertEqual(gem_sys, "")
        self.assertEqual(gem_contents[0]["parts"][1]["inlineData"]["mimeType"], "image/png")
        self.assertEqual(gem_contents[0]["parts"][1]["inlineData"]["data"], "AAAA")

        # Without attachments, OpenAICompat keeps string content
        plain = OpenAICompatProvider(api_key="k")._build_messages([{"role": "user", "content": "hi"}], "")
        self.assertEqual(plain[0]["content"], "hi")

    def test_mentions_diff_revert_compact_and_image_turn(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            proj = _create_temp_mcu_project(Path(tmp), name="STM32H563ZI")
            src_file = proj / "src" / "main.c"
            src_file.parent.mkdir(parents=True, exist_ok=True)
            src_file.write_text("int speed = 100;\n", encoding="utf-8")

            captured_calls: list[list[dict[str, Any]]] = []

            def _mock_script(messages: list[dict[str, Any]], _sys: str, _tools: Any) -> LlmResponse:
                captured_calls.append([dict(m) for m in messages])
                if len(captured_calls) == 1:
                    return LlmResponse(
                        text="",
                        tool_calls=[
                            ToolCall(
                                id="tc_edit",
                                name="edit_file",
                                arguments={"path": "src/main.c", "old_text": "int speed = 100;", "new_text": "int speed = 250;"},
                            ),
                            ToolCall(
                                id="tc_write",
                                name="write_file",
                                arguments={"path": "src/new_cfg.h", "content": "#define PWM_HZ 20000\n", "overwrite": True},
                            ),
                        ],
                    )
                return LlmResponse(text="Updated speed and header.")

            pm = ProbeManager()
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(responses=_mock_script),
                interlock=HarnessInterlock(mode="auto_safe", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=True,
            )
            bridge = RpcBridge(runtime)

            # 1. Context suggest lists builtins + project files
            sug = bridge.handle_request({"id": 601, "method": "context_suggest", "params": {"query": "main", "kind": "all"}})
            self.assertTrue(sug["ok"], msg=sug)
            tokens = [item["token"] for item in sug["result"]["items"]]
            self.assertIn("@file:src/main.c", tokens)

            sug_builtin = bridge.handle_request({"id": 602, "method": "context_suggest", "params": {"query": "rt", "kind": "builtin"}})
            self.assertTrue(sug_builtin["ok"], msg=sug_builtin)
            builtin_toks = [x["token"] for x in sug_builtin["result"]["items"]]
            self.assertIn("@rtos", builtin_toks)
            self.assertIn("@rtt", builtin_toks)

            # 2. Run turn with image attachment and @file mention (synchronous via run_turn for deterministic check)
            res = runtime.run_turn(
                "Please update @file:src/main.c and create new_cfg.h",
                attachments=[{"name": "board.png", "mime_type": "image/png", "data_base64": "AQID"}],
            )
            self.assertEqual(res.text, "Updated speed and header.")
            self.assertIn("int speed = 100;", captured_calls[0][0]["content"])
            self.assertEqual(captured_calls[0][0]["attachments"][0]["data_base64"], "AQID")

            # Verify JSONL session file redacted base64
            sess_file = proj / ".mcu-harness" / "sessions" / f"{runtime.session_id}.jsonl"
            self.assertTrue(sess_file.is_file())
            self.assertNotIn("AQID", sess_file.read_text(encoding="utf-8"))

            # 3. Changes RPC lists both files with unified diffs
            ch_list = bridge.handle_request({"id": 603, "method": "changes", "params": {"action": "list"}})
            self.assertTrue(ch_list["ok"], msg=ch_list)
            self.assertEqual(ch_list["result"]["count"], 2)
            by_path = {c["path"]: c for c in ch_list["result"]["changes"]}
            self.assertEqual(by_path["src/main.c"]["status"], "modified")
            self.assertIn("+int speed = 250;", by_path["src/main.c"]["diff"])
            self.assertEqual(by_path["src/new_cfg.h"]["status"], "created")

            # 4. Revert created file unlinks it; revert modified file restores original text
            rev1 = bridge.handle_request({"id": 604, "method": "changes", "params": {"action": "revert", "path": "src/new_cfg.h"}})
            self.assertTrue(rev1["ok"], msg=rev1)
            self.assertFalse((proj / "src" / "new_cfg.h").exists())
            self.assertEqual(rev1["result"]["remaining_count"], 1)

            rev2 = bridge.handle_request({"id": 605, "method": "changes", "params": {"action": "revert", "path": "src/main.c"}})
            self.assertTrue(rev2["ok"], msg=rev2)
            self.assertEqual(src_file.read_text(encoding="utf-8"), "int speed = 100;\n")
            self.assertEqual(rev2["result"]["remaining_count"], 0)

            # 5. Compact RPC reduces >4 messages to <=5
            runtime.messages.extend(
                [
                    {"role": "user", "content": "msg 1"},
                    {"role": "assistant", "content": "ans 1"},
                    {"role": "user", "content": "msg 2"},
                    {"role": "assistant", "content": "ans 2"},
                ]
            )
            cmp_res = bridge.handle_request({"id": 606, "method": "compact", "params": {}})
            self.assertTrue(cmp_res["ok"], msg=cmp_res)
            self.assertTrue(cmp_res["result"]["compacted"])
            self.assertEqual(cmp_res["result"]["message_count"], 5)


class TestPhase6PluginsAndDiscoveryRpc(unittest.TestCase):
    def test_usb_probe_discovery_trace_logic_and_hil_rpcs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            # 1. Mock sysfs USB tree with J-Link, ST-LINK V3, and CMSIS-DAP
            sysfs = tmp_path / "usb_devices"
            for dname, vid, pid, prod, serial in (
                ("1-1", "1366", "0101", "J-Link PLUS", "601029481"),
                ("1-2", "0483", "374e", "STLINK-V3", "0034001A4746"),
                ("1-3", "0d28", "0204", "DAPLink CMSIS-DAP", "DAP123456"),
                ("1-4", "1d6b", "0002", "xHCI Root Hub", "0000:00:14.0"),
            ):
                d = sysfs / dname
                d.mkdir(parents=True, exist_ok=True)
                (d / "idVendor").write_text(vid + "\n", encoding="utf-8")
                (d / "idProduct").write_text(pid + "\n", encoding="utf-8")
                (d / "product").write_text(prod + "\n", encoding="utf-8")
                (d / "serial").write_text(serial + "\n", encoding="utf-8")

            proj = _create_temp_mcu_project(tmp_path / "proj", name="STM32H563ZI")
            hil_dir = proj / "hil"
            hil_dir.mkdir(parents=True, exist_ok=True)
            suite_file = hil_dir / "smoke.hil.toml"
            suite_file.write_text(
                'name = "Smoke HIL"\n'
                '[[tests]]\n'
                'name = "Read SRAM flag"\n'
                'steps = [\n'
                '  { op = "assert_memory", address = "0x20000100", eq = "0x12345678", mask = "0xFFFFFFFF" },\n'
                ']\n'
                'teardown = [\n'
                '  { op = "halt" },\n'
                ']\n',
                encoding="utf-8",
            )

            probe = MockProbe(device="STM32H563ZI")
            probe.connect()
            # Setup Cortex-M33 CPUID, DWT NUMCOMP=4, incrementing CYCCNT, and SRAM memory
            probe.write_memory(0xE000ED00, (0x410FD210).to_bytes(4, "little"))
            probe.write_memory(0xE0001000, ((4 << 28) | 1).to_bytes(4, "little"))
            probe.write_memory(0xE0001004, (1000).to_bytes(4, "little"))
            probe.write_memory(0xE000101C, (0x08001200).to_bytes(4, "little"))
            probe.write_memory(0x20000100, (0x12345678).to_bytes(4, "little"))

            pm = ProbeManager()
            pm.set_probe(probe)
            guard = SafetyGuard()
            runtime = AgentRuntime(
                project_dir=str(proj),
                provider=MockLlmProvider(),
                interlock=HarnessInterlock(mode="interactive", safety_guard=guard),
                probe_manager=pm,
                rtt_collector=RttLogCollector(pm),
                uart_collector=UartLogCollector(),
                safety_guard=guard,
                persist_sessions=False,
            )
            bridge = RpcBridge(runtime)

            # A. Probe USB discover
            disc = bridge.handle_request({"id": 701, "method": "probe", "params": {"action": "discover", "sysfs_root": str(sysfs)}})
            self.assertTrue(disc["ok"], msg=disc)
            serials = {p["serial_no"]: p for p in disc["result"]["probes"]}
            self.assertIn("601029481", serials)
            self.assertIn("0034001A4746", serials)
            self.assertIn("DAP123456", serials)
            self.assertEqual(serials["601029481"]["backend"], "jlink")
            self.assertEqual(serials["0034001A4746"]["openocd_interface"], "interface/stlink.cfg")

            # B. DWT Trace RPCs
            cyc = bridge.handle_request({"id": 702, "method": "trace", "params": {"action": "measure_cycles", "duration_ms": 5}})
            self.assertTrue(cyc["ok"], msg=cyc)
            self.assertIn("estimated_mhz", cyc["result"])

            prof_pc = bridge.handle_request({"id": 703, "method": "trace", "params": {"action": "profile_pc", "samples": 4, "interval_ms": 0}})
            self.assertTrue(prof_pc["ok"], msg=prof_pc)
            self.assertEqual(prof_pc["result"]["total_samples"], 4)

            wp_set = bridge.handle_request(
                {"id": 704, "method": "trace", "params": {"action": "set_watchpoint", "target": "0x20000100", "access": "write", "size_bytes": 4}}
            )
            self.assertTrue(wp_set["ok"], msg=wp_set)
            self.assertTrue(wp_set["result"]["active"])

            wp_list = bridge.handle_request({"id": 705, "method": "trace", "params": {"action": "list_watchpoints"}})
            self.assertTrue(wp_list["ok"], msg=wp_list)
            self.assertEqual(wp_list["result"]["active_count"], 1)

            wp_clr = bridge.handle_request({"id": 706, "method": "trace", "params": {"action": "clear_watchpoints"}})
            self.assertTrue(wp_clr["ok"], msg=wp_clr)

            # C. Logic Analyzer CSV RPC
            csv_txt = "time,CH0,CH1\n0,0,1\n1,1,1\n2,0,1\n3,1,1\n4,0,1\n"
            log_res = bridge.handle_request(
                {"id": 707, "method": "logic", "params": {"action": "analyze_csv", "csv_text": csv_txt, "time_unit_s": 0.001}}
            )
            self.assertTrue(log_res["ok"], msg=log_res)
            chans = log_res["result"]["csv_report"]["channels"]
            self.assertEqual(chans["CH0"]["idle_state"], "TOGGLING")
            self.assertEqual(chans["CH1"]["idle_state"], "HIGH")
            self.assertGreater(chans["CH0"]["rising_edges"], 0)

            # D. HIL Suites List & Run RPC
            suites = bridge.handle_request({"id": 708, "method": "hil", "params": {"action": "list_suites"}})
            self.assertTrue(suites["ok"], msg=suites)
            self.assertEqual(suites["result"]["suites"][0]["path"], "hil/smoke.hil.toml")

            hil_run = bridge.handle_request({"id": 709, "method": "hil", "params": {"action": "run", "spec_path": "hil/smoke.hil.toml", "confirmed": False}})
            self.assertTrue(hil_run["ok"], msg=hil_run)
            self.assertTrue(hil_run["result"]["passed"])
            self.assertEqual(hil_run["result"]["passed_tests"], 1)

            # E. read_only interlock blocks hardware trace write & confirmed HIL
            runtime.interlock.mode = "read_only"
            wp_blk = bridge.handle_request({"id": 710, "method": "trace", "params": {"action": "set_watchpoint", "target": "0x20000100"}})
            self.assertFalse(wp_blk["ok"])
            hil_blk = bridge.handle_request({"id": 711, "method": "hil", "params": {"action": "run", "spec_path": "hil/smoke.hil.toml", "confirmed": True}})
            self.assertFalse(hil_blk["ok"])


class TestReasoningEffortRpc(unittest.TestCase):
    def test_configure_live_reasoning_effort_and_toml_persistence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg_path = root / "agent.toml"
            prov = MockLlmProvider([LlmResponse(text="ok")], model="mock-v1")
            runtime = AgentRuntime(
                project_dir=str(root),
                provider=prov,
                interlock=HarnessInterlock(mode="interactive"),
            )
            bridge = RpcBridge(runtime)

            st0 = bridge.handle_request({"id": 801, "method": "get_state"})
            self.assertTrue(st0["ok"])
            self.assertEqual(st0["result"]["reasoning_effort"], "auto")
            self.assertEqual(st0["result"]["thinking_budget"], 0)

            # Live update without recreating provider
            cfg1 = bridge.handle_request(
                {
                    "id": 802,
                    "method": "configure",
                    "params": {
                        "reasoning_effort": "high",
                        "thinking_budget": 6144,
                        "save_user_config": True,
                        "config_path": str(cfg_path),
                    },
                }
            )
            self.assertTrue(cfg1["ok"], msg=cfg1)
            self.assertIs(runtime.provider, prov)
            self.assertEqual(cfg1["result"]["reasoning_effort"], "high")
            self.assertEqual(cfg1["result"]["thinking_budget"], 6144)
            toml_text = cfg_path.read_text(encoding="utf-8")
            self.assertIn('reasoning_effort = "high"', toml_text)
            self.assertIn("thinking_budget = 6144", toml_text)

            # Invalid budget rejected cleanly
            bad_cfg = bridge.handle_request(
                {"id": 803, "method": "configure", "params": {"thinking_budget": "not_an_int"}}
            )
            self.assertFalse(bad_cfg["ok"])

            # Reset back to auto persists auto cleanly
            cfg2 = bridge.handle_request(
                {
                    "id": 804,
                    "method": "configure",
                    "params": {
                        "reasoning_effort": "auto",
                        "thinking_budget": 0,
                        "save_user_config": True,
                        "config_path": str(cfg_path),
                    },
                }
            )
            self.assertTrue(cfg2["ok"], msg=cfg2)
            self.assertEqual(cfg2["result"]["reasoning_effort"], "auto")
            self.assertEqual(cfg2["result"]["thinking_budget"], 0)
            self.assertIn('reasoning_effort = "auto"', cfg_path.read_text(encoding="utf-8"))
            self.assertNotIn("thinking_budget", cfg_path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
