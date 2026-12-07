"""独立第三方 MCU Agent Harness NDJSON stdio RPC 桥接器（`mcu-rpc`，纯 Python 标准库）。

职责：
    1. 为 MCU Harness Studio 原生 Qt 6 桌面前端及其他本地客户端提供按行分隔的 NDJSON 双向通信协议。
    2. 在 `serve_stdio()` 启动时执行 stdout 隔离：保存真实协议通道 `proto_out`，将 `sys.stdout`
       重定向至 `sys.stderr`，确保任何意外 `print()` 不会污染 NDJSON 帧流；`finally` 恢复。
    3. 订阅 `AgentRuntime` 实时事件流并异步推送事件帧；支持后台线程执行 ReAct 对话与
       可挂起/唤醒的 HITL 安全审批弹窗（`_PendingApproval`），以及零 Token 硬件控制与配置热更新。
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import sys
import threading
import time
import uuid
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Sequence, TextIO

from mcu_harness import __version__
from mcu_harness.agent.context import PLAYBOOKS
from mcu_harness.agent.interlock import (
    VALID_APPROVAL_SCOPES,
    VALID_INTERLOCK_MODES,
    ApprovalDecision,
    ApprovalRequest,
    HarnessInterlock,
)
from mcu_harness.agent.llm import (
    VALID_API_FORMATS,
    VALID_REASONING_EFFORTS,
    LlmError,
    LlmProvider,
    UnconfiguredLlmProvider,
    _normalize_extra_headers,
    _normalize_reasoning_effort,
    create_provider,
    list_provider_models,
)
from mcu_harness.agent.runtime import (
    AgentRuntime,
    HarnessEvent,
    delete_session,
    list_sessions,
    load_session,
    update_session_meta,
)
from mcu_harness.agent.tui import _build_demo_mock_provider
from mcu_harness.agent.workspace_tools import _SKIP_DIRS
from mcu_harness.build.footprint import FootprintError, analyze_footprint
from mcu_harness.build.runner import build_firmware
from mcu_harness.crash.cortex_m import diagnose_crash
from mcu_harness.diagnose.peripheral_doctor import diagnose_peripheral
from mcu_harness.dwarf import (
    load_dwarf_index,
    resolve_watch_target,
    sample_variable,
    search_watch_symbols,
    write_variable,
)
from mcu_harness.log.uart_collector import list_serial_ports
from mcu_harness.hil import decode_with_sigrok, run_hil_suite
from mcu_harness.probe import discover_probes
from mcu_harness.probe.peripheral import inspect_peripheral_registers
from mcu_harness.trace import (
    clear_watchpoints,
    list_watchpoints,
    measure_cycles,
    profile_pc_hotspots,
    set_watchpoint,
)

_MAX_DIAGNOSTIC_ATTACHMENT_BYTES = 20 * 1024 * 1024

_RE_REDACT_PATTERNS: tuple[tuple[re.Pattern[str], str], ...] = (
    (re.compile(r"sk-[A-Za-z0-9_\-]{12,}"), "***REDACTED***"),
    (re.compile(r"AIza[0-9A-Za-z_\-]{20,}"), "***REDACTED***"),
    (re.compile(r'(?i)("?(?:api_key|x-api-key|x-goog-api-key|x-auth-token|api-key)"?\s*[=:]\s*)(["\']?)([^"\'\n,}]+)'), r"\1\2***REDACTED***"),
    (re.compile(r'(?i)(Authorization"?\s*:\s*"?Bearer\s+)[^\s"]+'), r"\1***REDACTED***"),
)


def _redact_secrets(text: str) -> str:
    """对诊断导出的文本与 JSON 中的常见 API Key / Bearer Token 进行脱敏替换。"""
    out = text
    for pattern, repl in _RE_REDACT_PATTERNS:
        out = pattern.sub(repl, out)
    return out


@dataclass
class _PendingApproval:
    request: ApprovalRequest
    event: threading.Event = field(default_factory=threading.Event)
    decision: ApprovalDecision | None = None
    created_at: float = field(default_factory=time.time)


class RpcError(RuntimeError):
    """RPC 请求参数、状态或执行错误。"""


def _toml_escape(value: str) -> str:
    """将字符串安全转义为 TOML 基本字符串内容（不含外层双引号）。"""
    out: list[str] = []
    for ch in value:
        code = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\b":
            out.append("\\b")
        elif ch == "\t":
            out.append("\\t")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\f":
            out.append("\\f")
        elif ch == "\r":
            out.append("\\r")
        elif code < 0x20 or code == 0x7F:
            out.append(f"\\u{code:04X}")
        else:
            out.append(ch)
    return "".join(out)


def _write_user_agent_config(
    target_path: Path,
    *,
    provider: str | None = None,
    model: str | None = None,
    base_url: str | None = None,
    api_key: str | None = None,
    api_format: str | None = None,
    reasoning_effort: str | None = None,
    thinking_budget: int | None = None,
    extra_headers: dict[str, str] | None = None,
) -> Path:
    """将 `[agent]` 配置写入 TOML 文件并强制设置 `0o600` 权限。"""
    resolved = target_path.expanduser().resolve()
    resolved.parent.mkdir(parents=True, exist_ok=True)

    lines = ["[agent]"]
    for key, val in (
        ("provider", provider),
        ("model", model),
        ("base_url", base_url),
        ("api_key", api_key),
        ("api_format", api_format),
    ):
        if val is not None:
            sval = str(val).strip()
            if sval:
                lines.append(f'{key} = "{_toml_escape(sval)}"')

    if reasoning_effort is not None:
        norm_effort = _normalize_reasoning_effort(reasoning_effort)
        lines.append(f'reasoning_effort = "{_toml_escape(norm_effort)}"')

    if thinking_budget is not None and int(thinking_budget) > 0:
        lines.append(f"thinking_budget = {int(thinking_budget)}")

    clean_headers = _normalize_extra_headers(extra_headers) if extra_headers else {}
    if clean_headers:
        lines.append("")
        lines.append("[agent.extra_headers]")
        for hk, hv in clean_headers.items():
            lines.append(f'"{_toml_escape(hk)}" = "{_toml_escape(hv)}"')

    content = "\n".join(lines) + "\n"
    fd = os.open(str(resolved), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(content)
    finally:
        try:
            os.chmod(resolved, 0o600)
        except OSError:
            pass
    return resolved


class RpcBridge:
    """将 `AgentRuntime` 封装为线程安全的 NDJSON RPC 控制器。"""

    def __init__(
        self,
        runtime: AgentRuntime,
        *,
        approval_timeout_s: float = 300.0,
    ) -> None:
        self.runtime = runtime
        self.approval_timeout_s = float(approval_timeout_s)

        self._state_lock = threading.Lock()
        self._watch_exprs: list[str] = []
        self._svd_prev_values: dict[str, dict[str, int]] = {}
        self._pending_approvals: dict[str, _PendingApproval] = {}

        self._turn_running = False
        self._turn_thread: threading.Thread | None = None
        self._stop_event = threading.Event()
        self._shutdown_requested = False

        self._event_sink: Callable[[dict[str, Any]], None] | None = None
        self._unsubscribe_runtime: Callable[[], None] | None = None

    @property
    def shutdown_requested(self) -> bool:
        return self._shutdown_requested or self._stop_event.is_set()

    def attach_event_sink(self, sink: Callable[[dict[str, Any]], None]) -> None:
        """绑定异步事件发送回调并订阅 `AgentRuntime` 事件流。"""
        with self._state_lock:
            self._event_sink = sink
            if self._unsubscribe_runtime is None:
                self._unsubscribe_runtime = self.runtime.subscribe(self._on_runtime_event)

    def detach_event_sink(self) -> None:
        """取消订阅 `AgentRuntime` 事件流并清除事件发送回调。"""
        with self._state_lock:
            unsub = self._unsubscribe_runtime
            self._unsubscribe_runtime = None
            self._event_sink = None
        if unsub is not None:
            try:
                unsub()
            except Exception:
                pass

    def _on_runtime_event(self, ev: HarnessEvent) -> None:
        with self._state_lock:
            sink = self._event_sink
        if sink is not None:
            sink(
                {
                    "event": ev.kind,
                    "seq": ev.seq,
                    "timestamp": ev.timestamp,
                    "data": ev.data,
                }
            )

    def _build_telemetry(self, watch_exprs_override: Any = None) -> dict[str, Any]:
        with self._state_lock:
            if isinstance(watch_exprs_override, list):
                cleaned = [str(x).strip() for x in watch_exprs_override if str(x).strip()]
                self._watch_exprs = cleaned
            watch_exprs = list(self._watch_exprs)
            turn_running = self._turn_running
            pending_count = sum(1 for pa in self._pending_approvals.values() if pa.decision is None)

        snap = self.runtime.get_hardware_snapshot(watch_exprs=watch_exprs)
        snap["watch_exprs"] = watch_exprs
        snap["turn_running"] = turn_running
        snap["pending_approvals_count"] = pending_count
        snap["llm_configured"] = bool(getattr(self.runtime.provider, "configured", True))
        snap["llm_error"] = str(getattr(self.runtime.provider, "reason", ""))
        return snap

    def _list_pending_approvals(self) -> list[dict[str, Any]]:
        with self._state_lock:
            return [
                {
                    **pa.request.to_dict(),
                    "created_at": pa.created_at,
                }
                for pa in self._pending_approvals.values()
                if pa.decision is None
            ]

    # ------------------------------------------------------------------
    # RPC 请求分发
    # ------------------------------------------------------------------

    def dispatch(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        """执行单个 RPC 方法并返回结果字典；参数或状态错误时抛出 `RpcError` / `ValueError`。"""
        clean_params = dict(params) if params is not None else {}
        handlers: dict[str, Callable[[dict[str, Any]], dict[str, Any]]] = {
            "ping": self._rpc_ping,
            "get_state": self._rpc_get_state,
            "telemetry": self._rpc_telemetry,
            "snapshot": self._rpc_telemetry,
            "get_snapshot": self._rpc_telemetry,
            "playbooks": self._rpc_playbooks,
            "set_mode": self._rpc_set_mode,
            "chat": self._rpc_chat,
            "context_suggest": self._rpc_context_suggest,
            "changes": self._rpc_changes,
            "compact": self._rpc_compact,
            "cancel": self._rpc_cancel,
            "abort": self._rpc_cancel,
            "logs_since": self._rpc_logs_since,
            "list_serial_ports": self._rpc_list_serial_ports,
            "resolve_approval": self._rpc_resolve_approval,
            "approve": self._rpc_resolve_approval,
            "list_approvals": self._rpc_list_approvals,
            "watch": self._rpc_watch,
            "probe": self._rpc_probe,
            "build": self._rpc_build,
            "diagnose": self._rpc_diagnose,
            "trace": self._rpc_trace,
            "logic": self._rpc_logic,
            "hil": self._rpc_hil,
            "configure": self._rpc_configure,
            "test_llm": self._rpc_test_llm,
            "test_connection": self._rpc_test_llm,
            "list_models": self._rpc_list_models,
            "export_diagnostics": self._rpc_export_diagnostics,
            "sessions": self._rpc_sessions,
            "shutdown": self._rpc_shutdown,
        }
        handler = handlers.get(method)
        if handler is None:
            raise RpcError(f"Unknown RPC method: {method!r}")
        return handler(clean_params)

    def handle_request(self, raw_req: Any) -> dict[str, Any]:
        """校验并执行已解析的 JSON 请求对象，返回标准响应字典。"""
        if not isinstance(raw_req, dict):
            return {"id": None, "ok": False, "error": "RPC request must be a JSON object"}

        req_id = raw_req.get("id")
        method = raw_req.get("method")
        if not isinstance(method, str) or not method.strip():
            return {"id": req_id, "ok": False, "error": "Missing or invalid 'method'"}

        params = raw_req.get("params")
        if params is None:
            params = {}
        elif not isinstance(params, dict):
            return {"id": req_id, "ok": False, "error": "'params' must be a JSON object"}

        try:
            result = self.dispatch(method.strip(), params)
        except Exception as exc:
            return {"id": req_id, "ok": False, "error": str(exc)}
        return {"id": req_id, "ok": True, "result": result}

    def _rpc_ping(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        return {"pong": True, "version": __version__}

    def _rpc_get_state(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        with self._state_lock:
            watch_exprs = list(self._watch_exprs)
            turn_running = self._turn_running
        return {
            "project_dir": self.runtime.project_dir,
            "session_id": self.runtime.session_id,
            "provider": self.runtime.provider.provider_name,
            "model": self.runtime.provider.model,
            "api_format": getattr(self.runtime.provider, "api_format", "openai"),
            "base_url": getattr(self.runtime.provider, "base_url", ""),
            "reasoning_effort": _normalize_reasoning_effort(
                getattr(self.runtime.provider, "reasoning_effort", "auto")
            ),
            "thinking_budget": max(0, int(getattr(self.runtime.provider, "thinking_budget", 0) or 0)),
            "llm_configured": bool(getattr(self.runtime.provider, "configured", True)),
            "llm_error": str(getattr(self.runtime.provider, "reason", "")),
            "interlock_mode": self.runtime.interlock.mode,
            "playbooks": [spec.to_dict() for spec in PLAYBOOKS.values()],
            "watch_exprs": watch_exprs,
            "turn_running": turn_running,
            "pending_approvals": self._list_pending_approvals(),
            "messages": list(self.runtime.messages),
            "workspace_changes": self.runtime.list_workspace_changes(),
            "sessions": list_sessions(self.runtime.project_dir),
            "telemetry": self._build_telemetry(),
        }

    def _rpc_telemetry(self, params: dict[str, Any]) -> dict[str, Any]:
        return self._build_telemetry(watch_exprs_override=params.get("watch_exprs"))

    def _rpc_playbooks(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        return {"playbooks": [spec.to_dict() for spec in PLAYBOOKS.values()]}

    def _rpc_set_mode(self, params: dict[str, Any]) -> dict[str, Any]:
        raw_mode = params.get("mode") if params.get("mode") is not None else params.get("interlock_mode")
        if raw_mode is None or not str(raw_mode).strip():
            raise RpcError("Missing 'mode'")
        norm_mode = str(raw_mode).strip().lower()
        if norm_mode not in VALID_INTERLOCK_MODES:
            raise RpcError(
                f"Unsupported interlock mode {raw_mode!r}; expected one of {VALID_INTERLOCK_MODES}"
            )
        self.runtime.interlock.mode = norm_mode
        return {"ok": True, "mode": norm_mode, "interlock_mode": norm_mode}

    def _rpc_chat(self, params: dict[str, Any]) -> dict[str, Any]:
        message = str(params.get("message") or "").strip()
        raw_atts = params.get("attachments")
        attachments = list(raw_atts) if isinstance(raw_atts, list) else []
        if not message and not attachments:
            raise RpcError("Missing or empty 'message'")

        with self._state_lock:
            if self._stop_event.is_set():
                raise RpcError("RPC bridge is shutting down")
            if self._turn_running:
                raise RpcError("A chat turn is already running")
            self._turn_running = True
            t = threading.Thread(
                target=self._run_chat_turn,
                args=(message, attachments),
                name="mcu-rpc-turn",
                daemon=True,
            )
            self._turn_thread = t
            t.start()

        return {
            "accepted": True,
            "session_id": self.runtime.session_id,
            "message": message,
            "attachments_count": len(attachments),
        }

    def _run_chat_turn(self, message: str, attachments: list[dict[str, Any]] | None = None) -> None:
        def rpc_approver(req: ApprovalRequest) -> ApprovalDecision:
            if self._stop_event.is_set():
                return ApprovalDecision(approved=False, scope="deny", reason="RPC bridge stopped")
            pending = _PendingApproval(request=req)
            with self._state_lock:
                self._pending_approvals[req.request_id] = pending
            signaled = pending.event.wait(timeout=self.approval_timeout_s)
            with self._state_lock:
                self._pending_approvals.pop(req.request_id, None)
                dec = pending.decision
            if not signaled or dec is None:
                return ApprovalDecision(
                    approved=False,
                    scope="deny",
                    reason="HITL approval timed out in RPC bridge",
                )
            return dec

        try:
            self.runtime.run_turn(message, attachments=attachments, approver=rpc_approver)
        except Exception as exc:
            self.runtime._emit("turn_error", {"error": f"{type(exc).__name__}: {exc}"})
        finally:
            with self._state_lock:
                self._turn_running = False
                if self._turn_thread is threading.current_thread():
                    self._turn_thread = None

    def _rpc_context_suggest(self, params: dict[str, Any]) -> dict[str, Any]:
        raw_q = str(params.get("query") or "").strip()
        q = raw_q.lstrip("@")
        q_low = q.lower()
        kind = str(params.get("kind") or "all").strip().lower()
        limit = max(1, min(50, int(params.get("limit") or 14)))

        items: list[dict[str, Any]] = []
        builtins = [
            ("@rtos", "builtin", "RTOS Tasks & Stacks", "Live RTOS scheduler, task states & stack watermarks"),
            ("@rtt", "builtin", "RTT Recent Logs", "Attach latest 40 RTT lines"),
            ("@uart", "builtin", "UART Recent Logs", "Attach latest 40 UART lines"),
            ("@fault", "builtin", "SCB Fault Registers", "Attach live Cortex-M ICSR/CFSR/HFSR registers"),
        ]
        if kind in ("all", "", "builtin"):
            for tok, kname, label, detail in builtins:
                if not q_low or tok.lstrip("@").startswith(q_low) or q_low in label.lower():
                    items.append({"token": tok, "kind": kname, "label": label, "detail": detail})

        if kind in ("all", "", "file") and not q_low.startswith("symbol:"):
            file_q = q_low[5:] if q_low.startswith("file:") else q_low
            root = Path(self.runtime.project_dir).expanduser().resolve()
            skip_dirs = set(_SKIP_DIRS) | {".mcu-harness"}
            skip_exts = {".o", ".d", ".a", ".elf", ".bin", ".hex", ".png", ".jpg", ".jpeg", ".pyc", ".qm", ".svg"}
            file_hits: list[dict[str, Any]] = []
            max_files = 10
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = sorted(d for d in dirnames if d not in skip_dirs and not d.startswith("cmake-build"))
                cur = Path(dirpath)
                for fname in sorted(filenames):
                    fpath = cur / fname
                    if fpath.suffix.lower() in skip_exts:
                        continue
                    try:
                        rel = fpath.relative_to(root).as_posix()
                    except ValueError:
                        continue
                    if file_q and file_q not in rel.lower():
                        continue
                    file_hits.append(
                        {
                            "token": f"@file:{rel}",
                            "kind": "file",
                            "label": fname,
                            "detail": rel,
                        }
                    )
                    if len(file_hits) >= max_files:
                        break
                if len(file_hits) >= max_files:
                    break
            items.extend(file_hits)

        if kind in ("all", "", "symbol") and not q_low.startswith("file:"):
            sym_q = q[7:] if q_low.startswith("symbol:") else q
            if kind == "symbol" or q_low.startswith("symbol:") or len(sym_q) >= 2:
                prof = self.runtime.profile or self.runtime._refresh_profile()
                elf_path = prof.paths.elf_path if prof else None
                if elf_path and Path(elf_path).is_file():
                    try:
                        syms = search_watch_symbols(elf_path, query=sym_q, limit=min(limit, 8))
                        for sym in syms:
                            expr = str(sym.get("expr") or sym.get("name") or "")
                            if not expr:
                                continue
                            tname = str(sym.get("type_name") or "")
                            addr = str(sym.get("address_hex") or "")
                            items.append(
                                {
                                    "token": f"@symbol:{expr}",
                                    "kind": "symbol",
                                    "label": expr,
                                    "detail": f"{tname} @ {addr}".strip(),
                                }
                            )
                    except Exception:
                        pass

        return {"query": raw_q, "items": items[:limit]}

    def _rpc_changes(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "list").strip().lower()
        if action == "list":
            changes = self.runtime.list_workspace_changes()
            return {"action": "list", "count": len(changes), "changes": changes}
        if action == "diff":
            rel_path = str(params.get("path") or "").strip()
            if not rel_path:
                raise RpcError("Missing 'path' for changes diff")
            try:
                item = self.runtime.get_workspace_change_diff(rel_path)
            except FileNotFoundError as exc:
                raise RpcError(str(exc)) from exc
            return {"action": "diff", **item}
        if action == "revert":
            rel_path = str(params.get("path") or "").strip()
            if not rel_path:
                raise RpcError("Missing 'path' for changes revert")
            try:
                res = self.runtime.revert_workspace_change(rel_path)
            except FileNotFoundError as exc:
                raise RpcError(str(exc)) from exc
            return {"action": "revert", **res}
        if action == "revert_all":
            res = self.runtime.revert_all_workspace_changes()
            return {"action": "revert_all", **res}
        raise RpcError(f"Unknown changes action {action!r} (expected list/diff/revert/revert_all)")

    def _rpc_compact(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        res = self.runtime.compact_history()
        return {**res, "messages": list(self.runtime.messages)}

    def _self_heal_turn_state_locked(self) -> None:
        if self._turn_running and (self._turn_thread is None or not self._turn_thread.is_alive()):
            self._turn_running = False
            self._turn_thread = None

    def _cancel_and_wait_turn(self, timeout_s: float = 2.0) -> bool:
        with self._state_lock:
            self._self_heal_turn_state_locked()
            if not self._turn_running:
                return True
            turn_thread = self._turn_thread

        self._rpc_cancel({})
        cur = threading.current_thread()
        if turn_thread is not None and turn_thread is not cur and turn_thread.is_alive():
            turn_thread.join(timeout=timeout_s)

        with self._state_lock:
            self._self_heal_turn_state_locked()
            return not self._turn_running

    def _rpc_cancel(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        self.runtime.request_cancel()
        with self._state_lock:
            self._self_heal_turn_state_locked()
            turn_running = self._turn_running
            pending_items = list(self._pending_approvals.values())
            self._pending_approvals.clear()
            for pa in pending_items:
                if pa.decision is None:
                    pa.decision = ApprovalDecision(
                        approved=False,
                        scope="deny",
                        reason="Cancelled by user",
                    )
                pa.event.set()
        return {"cancelled": bool(turn_running)}

    def _rpc_logs_since(self, params: dict[str, Any]) -> dict[str, Any]:
        source = str(params.get("source") or "rtt").strip().lower()
        if source not in ("rtt", "uart"):
            raise RpcError(f"Unknown log source {source!r} (expected 'rtt' or 'uart')")
        raw_after = params.get("after_seq")
        after_seq = int(raw_after) if raw_after is not None else 0
        raw_limit = params.get("limit")
        limit = int(raw_limit) if raw_limit is not None else 2000
        limit = max(1, min(5000, limit))

        collector = self.runtime.rtt_collector if source == "rtt" else self.runtime.uart_collector
        res, st = collector.read(tail_lines=limit, since_seq=after_seq, auto_start=False)
        return {
            "source": source,
            "entries": [e.to_dict() for e in res.entries],
            "last_seq": res.newest_seq if res.newest_seq is not None else after_seq,
            "dropped": res.dropped_since_requested,
            "status": st.to_dict(),
        }

    def _rpc_list_serial_ports(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        return {"ports": [p.to_dict() for p in list_serial_ports()]}

    def _rpc_resolve_approval(self, params: dict[str, Any]) -> dict[str, Any]:
        req_id = str(params.get("request_id") or "").strip()
        if not req_id:
            raise RpcError("Missing 'request_id'")
        if "approved" not in params:
            raise RpcError("Missing required field 'approved'")

        approved = bool(params.get("approved"))
        default_scope = "once" if approved else "deny"
        scope = str(params.get("scope") or default_scope).strip()
        if scope not in VALID_APPROVAL_SCOPES:
            raise RpcError(f"Invalid scope {scope!r}; expected one of {VALID_APPROVAL_SCOPES}")
        if not approved:
            scope = "deny"
        reason = str(params.get("reason") or "")

        decision = ApprovalDecision(approved=approved, scope=scope, reason=reason)
        with self._state_lock:
            pending = self._pending_approvals.pop(req_id, None)
            if pending is None:
                raise RpcError(f"Approval request not found or already resolved: {req_id}")
            pending.decision = decision
            pending.event.set()

        return {
            "ok": True,
            "request_id": req_id,
            "decision": decision.to_dict(),
        }

    def _rpc_list_approvals(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        items = self._list_pending_approvals()
        return {"count": len(items), "approvals": items}

    def _rpc_watch(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "list").strip().lower()
        expr = str(params.get("expression") or "").strip()

        with self._state_lock:
            if action == "list":
                return {"action": "list", "watch_exprs": list(self._watch_exprs)}
            if action == "add":
                if not expr:
                    raise RpcError("Missing 'expression' for watch add")
                if expr not in self._watch_exprs:
                    self._watch_exprs.append(expr)
                return {
                    "ok": True,
                    "action": "add",
                    "expression": expr,
                    "watch_exprs": list(self._watch_exprs),
                }
            if action == "remove":
                if not expr:
                    raise RpcError("Missing 'expression' for watch remove")
                removed = expr in self._watch_exprs
                if removed:
                    self._watch_exprs.remove(expr)
                return {
                    "ok": True,
                    "action": "remove",
                    "expression": expr,
                    "removed": removed,
                    "watch_exprs": list(self._watch_exprs),
                }
            if action == "clear":
                count = len(self._watch_exprs)
                self._watch_exprs.clear()
                return {
                    "ok": True,
                    "action": "clear",
                    "cleared": count,
                    "watch_exprs": [],
                }

        if action == "search":
            prof = self.runtime._refresh_profile()
            eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)
            if not eff_elf or not Path(str(eff_elf)).is_file():
                return {"action": "search", "symbols": []}
            query = str(params.get("query") or "")
            limit = int(params.get("limit") or 20)
            syms = search_watch_symbols(str(eff_elf), query=query, limit=limit)
            return {"action": "search", "symbols": syms}

        if action == "write":
            if not expr:
                raise RpcError("Missing 'expression' for watch write")
            if "value" not in params:
                raise RpcError("Missing 'value' for watch write")
            if self.runtime.interlock.mode == "read_only":
                raise RpcError("Memory write is blocked in read_only interlock mode")

            prof = self.runtime._refresh_profile()
            t_cfg = prof.target if prof else None
            eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)
            if not eff_elf or not Path(str(eff_elf)).is_file():
                raise RpcError("No .elf firmware symbols found for typed variable write")
            eff_dev = str(params.get("device")).strip() if params.get("device") else (t_cfg.device if t_cfg else None)
            eff_backend = str(params.get("backend")).strip() if params.get("backend") else (t_cfg.probe_backend if t_cfg else None)

            with self.runtime.probe_manager.session(
                device=eff_dev,
                backend=eff_backend,
                openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                openocd_target=t_cfg.openocd_target if t_cfg else None,
            ) as probe:
                d_idx = load_dwarf_index(str(eff_elf))
                target = resolve_watch_target(d_idx, expr, probe=probe)
                dec = self.runtime.safety_guard.check_memory_write(
                    target.address,
                    max(1, target.read_size),
                    device=eff_dev,
                    config=prof.safety if prof else None,
                    confirmed=True,
                    peripheral_hint=expr,
                )
                if not dec.allowed:
                    raise RpcError(dec.reason)
                wres = write_variable(probe, str(eff_elf), expr, params["value"])
            return {"action": "write", "ok": True, **wres}

        if action == "sample":
            if not expr:
                raise RpcError("Missing 'expression' for watch sample")
            prof = self.runtime._refresh_profile()
            t_cfg = prof.target if prof else None
            eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)
            if not eff_elf or not Path(str(eff_elf)).is_file():
                raise RpcError("No .elf firmware symbols found for variable sampling")
            eff_dev = str(params.get("device")).strip() if params.get("device") else (t_cfg.device if t_cfg else None)
            eff_backend = str(params.get("backend")).strip() if params.get("backend") else (t_cfg.probe_backend if t_cfg else None)
            samples = int(params.get("samples") or 20)
            interval_ms = float(params.get("interval_ms") if params.get("interval_ms") is not None else 5.0)
            with self.runtime.probe_manager.session(
                device=eff_dev,
                backend=eff_backend,
                openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                openocd_target=t_cfg.openocd_target if t_cfg else None,
            ) as probe:
                rep = sample_variable(probe, str(eff_elf), expr, samples=samples, interval_ms=interval_ms)
            return {"action": "sample", **rep.to_dict()}

        raise RpcError(f"Unknown watch action {action!r} (expected list/add/remove/clear/search/write/sample)")

    def _rpc_probe(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "info").strip().lower()
        prof = self.runtime.profile
        t_cfg = prof.target if prof else None
        eff_dev = params.get("device") or (t_cfg.device if t_cfg else None)
        eff_backend = params.get("backend") or (
            t_cfg.probe_backend if prof and prof.manifest_path else None
        )
        eff_elf = prof.paths.elf_path if prof else None

        if action == "discover":
            sysfs_root = params.get("sysfs_root") or "/sys/bus/usb/devices"
            items = discover_probes(sysfs_root=str(sysfs_root))
            return {
                "action": "discover",
                "count": len(items),
                "probes": [p.to_dict() for p in items],
            }

        if action == "info":
            with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend) as probe:
                info = probe.info().to_dict()
            self.runtime.safety_guard.record_audit(
                "probe_info",
                str(info.get("device") or eff_dev or "target"),
                level="read_only",
                allowed=True,
                detail="rpc probe info",
            )
            return {"action": "info", **info}

        if action == "connect":
            info = self.runtime.probe_manager.connect(
                backend=eff_backend,
                device=eff_dev,
                interface=params.get("interface") or (t_cfg.interface if t_cfg else None),
                speed=params.get("speed") if params.get("speed") is not None else (t_cfg.speed if t_cfg else None),
                serial_no=params.get("serial_no") or (t_cfg.serial_no if t_cfg else None),
                reconnect=bool(params.get("reconnect", False)),
            ).to_dict()
            self.runtime.safety_guard.record_audit(
                "probe_connect",
                str(info.get("device") or eff_dev or "target"),
                level="hardware_state",
                allowed=True,
                detail=f"rpc probe connect backend={info.get('backend')}",
            )
            return {"action": "connect", **info}

        if action == "disconnect":
            self.runtime.probe_manager.disconnect()
            self.runtime.safety_guard.record_audit(
                "probe_disconnect",
                str(eff_dev or "target"),
                level="hardware_state",
                allowed=True,
                detail="rpc probe disconnect",
            )
            return {"action": "disconnect", "connected": False}

        if action == "halt":
            with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend) as probe:
                changed = probe.halt()
                halted = probe.is_halted()
                dev_name = probe.info().device
            self.runtime.safety_guard.record_audit(
                "halt",
                dev_name,
                level="hardware_state",
                allowed=True,
                detail=f"rpc probe halt changed={changed}",
            )
            return {"action": "halt", "halted": halted, "changed": changed}

        if action == "resume":
            with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend) as probe:
                changed = probe.resume()
                halted = probe.is_halted()
                dev_name = probe.info().device
            self.runtime.safety_guard.record_audit(
                "resume",
                dev_name,
                level="hardware_state",
                allowed=True,
                detail=f"rpc probe resume changed={changed}",
            )
            return {"action": "resume", "halted": halted, "changed": changed}

        if action == "reset":
            halt_on_reset = bool(params.get("halt_on_reset", False))
            with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend) as probe:
                res = probe.reset(halt=halt_on_reset)
                dev_name = probe.info().device
            self.runtime.safety_guard.record_audit(
                "reset",
                dev_name,
                level="hardware_state",
                allowed=True,
                detail=f"rpc probe reset halt={halt_on_reset}",
            )
            return {"action": "reset", **res.to_dict()}

        if action == "rtt_start":
            channel = int(params.get("channel", 0))
            if eff_backend is not None:
                with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend):
                    pass
            st = self.runtime.rtt_collector.start(
                channel=channel,
                elf_path=eff_elf,
                device=eff_dev,
            )
            self.runtime.safety_guard.record_audit(
                "rtt_start",
                f"ch{channel}",
                level="hardware_state",
                allowed=True,
                detail=f"device={eff_dev or ''}",
            )
            return {"action": "rtt_start", **st.to_dict()}

        if action == "rtt_stop":
            st = self.runtime.rtt_collector.stop()
            self.runtime.safety_guard.record_audit(
                "rtt_stop",
                f"ch{st.channel}",
                level="hardware_state",
                allowed=True,
                detail="rpc probe rtt_stop",
            )
            return {"action": "rtt_stop", **st.to_dict()}

        if action == "rtt_write":
            command = str(params.get("command") or "")
            if not command:
                raise RpcError("Missing 'command' for rtt_write")
            hex_mode = bool(params.get("hex_mode", False))
            append_crlf = bool(params.get("append_crlf", False))
            payload = self._parse_tx_payload(command, hex_mode=hex_mode, append_crlf=append_crlf)
            channel = int(params.get("channel", 0))
            if eff_backend is not None:
                with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend):
                    pass
            self.runtime.rtt_collector.start(channel=channel, elf_path=eff_elf, device=eff_dev)
            with self.runtime.probe_manager.session(device=eff_dev, backend=eff_backend) as probe:
                written = probe.rtt_write(payload, channel=channel)
            self.runtime.safety_guard.record_audit(
                "rtt_write",
                f"ch{channel}",
                level="hardware_state",
                allowed=True,
                detail=("[HEX] " if hex_mode else "") + command[:80],
            )
            return {
                "action": "rtt_write",
                "written_bytes": written,
                "channel": channel,
                "hex_mode": hex_mode,
            }

        if action == "uart_start":
            port = params.get("port")
            baudrate = int(params.get("baudrate", 115200))
            st = self.runtime.uart_collector.start(
                port=str(port) if port else None,
                baudrate=baudrate,
            )
            target_port = str(port or (st.port or "uart"))
            self.runtime.safety_guard.record_audit(
                "uart_start",
                target_port,
                level="hardware_state",
                allowed=True,
                detail=f"baudrate={baudrate}",
            )
            return {"action": "uart_start", **st.to_dict()}

        if action == "uart_stop":
            st = self.runtime.uart_collector.stop()
            self.runtime.safety_guard.record_audit(
                "uart_stop",
                str(st.port or "uart"),
                level="hardware_state",
                allowed=True,
                detail="rpc probe uart_stop",
            )
            return {"action": "uart_stop", **st.to_dict()}

        if action == "uart_write":
            command = str(params.get("command") or "")
            if not command:
                raise RpcError("Missing 'command' for uart_write")
            hex_mode = bool(params.get("hex_mode", False))
            append_crlf = bool(params.get("append_crlf", False))
            payload = self._parse_tx_payload(command, hex_mode=hex_mode, append_crlf=append_crlf)
            port = params.get("port")
            baudrate = int(params.get("baudrate", 115200))
            if port:
                self.runtime.uart_collector.start(port=str(port), baudrate=baudrate)
            written = self.runtime.uart_collector.write(payload)
            target_port = str(port or (self.runtime.uart_collector.status().port or "uart"))
            self.runtime.safety_guard.record_audit(
                "uart_write",
                target_port,
                level="hardware_state",
                allowed=True,
                detail=("[HEX] " if hex_mode else "") + command[:80],
            )
            return {
                "action": "uart_write",
                "written_bytes": written,
                "source": "uart",
                "hex_mode": hex_mode,
            }

        if action == "flash":
            return self._execute_flash(params, prof, eff_elf, eff_dev, eff_backend, t_cfg)

        raise RpcError(
            f"Unknown probe action {action!r} "
            "(expected info/connect/disconnect/halt/resume/reset/flash/"
            "rtt_start/rtt_stop/rtt_write/uart_start/uart_stop/uart_write)"
        )

    @staticmethod
    def _parse_tx_payload(command: str, *, hex_mode: bool = False, append_crlf: bool = False) -> bytes:
        if not hex_mode:
            text = command
            if append_crlf and not text.endswith(("\r", "\n")):
                text += "\r\n"
            return text.encode("utf-8")
        tokens = re.sub(r"0[xX]", " ", command)
        cleaned = re.sub(r"[\s,;:\-]+", "", tokens)
        if not cleaned or len(cleaned) % 2 != 0:
            raise RpcError("HEX payload must contain an even number of hex nibbles (e.g. '01 03 00 02')")
        try:
            return bytes.fromhex(cleaned)
        except ValueError as exc:
            raise RpcError(f"Invalid HEX byte sequence: {exc}") from exc

    def _execute_flash(
        self,
        params: dict[str, Any],
        prof: Any,
        eff_elf: str | None,
        eff_dev: str | None,
        eff_backend: str | None,
        t_cfg: Any,
    ) -> dict[str, Any]:
        raw_fw = params.get("firmware_path") or eff_elf
        if not raw_fw or not str(raw_fw).strip():
            raise RpcError("No firmware file specified and no .elf discovered in project")
        fw_cand = Path(str(raw_fw).strip()).expanduser()
        if not fw_cand.is_absolute():
            fw_cand = Path(self.runtime.project_dir) / fw_cand
        resolved_fw = fw_cand.resolve()
        if not resolved_fw.is_file():
            raise RpcError(f"Firmware file not found: {resolved_fw}")

        raw_addr = params.get("address")
        load_addr: int | None = None
        if raw_addr is not None and str(raw_addr).strip():
            if isinstance(raw_addr, bool):
                raise RpcError("Invalid 'address' for flash")
            if isinstance(raw_addr, int):
                load_addr = raw_addr
            else:
                try:
                    load_addr = int(str(raw_addr).strip().replace("_", ""), 0)
                except ValueError as exc:
                    raise RpcError(f"Invalid flash address {raw_addr!r}") from exc
        if load_addr is None and resolved_fw.suffix.lower() == ".bin" and t_cfg and t_cfg.flash_base is not None:
            load_addr = t_cfg.flash_base

        verify = bool(params.get("verify", True))
        reset_after = bool(params.get("reset_after", True))
        run_after = bool(params.get("run_after", True))

        dec = self.runtime.safety_guard.check_flash(
            str(resolved_fw),
            device=eff_dev,
            config=prof.safety if prof else None,
            confirmed=True,
        )
        if not dec.allowed:
            raise RpcError(dec.reason)

        rtt_st = self.runtime.rtt_collector.status()
        rtt_was_running = bool(rtt_st.running)
        rtt_channel = int(rtt_st.channel)
        if rtt_was_running:
            try:
                self.runtime.rtt_collector.stop()
            except Exception:
                pass

        with self.runtime.probe_manager.session(
            device=eff_dev,
            backend=eff_backend,
            openocd_interface=t_cfg.openocd_interface if t_cfg else None,
            openocd_target=t_cfg.openocd_target if t_cfg else None,
        ) as probe:
            res = probe.flash(
                resolved_fw,
                address=load_addr,
                verify=verify,
                reset_after=reset_after,
                run_after=run_after,
            )

        if res.success:
            self.runtime.mark_elf_flashed(resolved_fw)

        if rtt_was_running and run_after:
            try:
                self.runtime.rtt_collector.start(
                    channel=rtt_channel,
                    elf_path=eff_elf or str(resolved_fw),
                    device=eff_dev,
                )
            except Exception:
                pass

        return {"action": "flash", **res.to_dict()}

    @staticmethod
    def _has_build_file(directory: Path) -> bool:
        if not directory.is_dir():
            return False
        for name in ("CMakeLists.txt", "Makefile", "makefile", "GNUmakefile"):
            if (directory / name).is_file():
                return True
        return False

    @classmethod
    def _resolve_build_project_dir(cls, base_dir: Path, eff_elf: str | None) -> Path:
        base = base_dir.expanduser().resolve()
        if cls._has_build_file(base):
            return base
        for sub in ("device", "firmware", "fw", "mcu", "embedded"):
            cand = base / sub
            if cls._has_build_file(cand):
                return cand.resolve()
        if eff_elf:
            ep = Path(eff_elf).expanduser().resolve()
            try:
                ep.relative_to(base)
                cur = ep.parent
                while cur != base.parent:
                    if cls._has_build_file(cur):
                        return cur
                    if cur == base:
                        break
                    cur = cur.parent
            except ValueError:
                pass
        return base

    def _rpc_build(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "run").strip().lower()
        prof = self.runtime._refresh_profile()
        t_cfg = prof.target if prof else None
        b_cfg = prof.build if prof and prof.manifest_path else None
        eff_elf = prof.paths.elf_path if prof else None
        eff_map = prof.paths.map_path if prof else None
        eff_dev = str(params.get("device")).strip() if params.get("device") else (t_cfg.device if t_cfg else None)
        eff_backend = str(params.get("backend")).strip() if params.get("backend") else (t_cfg.probe_backend if t_cfg else None)

        raw_proj = params.get("project_dir")
        if raw_proj and str(raw_proj).strip():
            build_proj_dir = Path(str(raw_proj).strip()).expanduser().resolve()
        else:
            build_proj_dir = self._resolve_build_project_dir(Path(self.runtime.project_dir), eff_elf)

        if action == "footprint":
            req_elf = params.get("elf_path") or eff_elf
            req_map = params.get("map_path") or eff_map
            try:
                top_n = max(1, min(100, int(params.get("top_n") or 12)))
                rep = analyze_footprint(
                    elf_path=req_elf,
                    map_path=req_map,
                    project_dir=build_proj_dir,
                    top_n=top_n,
                )
            except (FootprintError, FileNotFoundError, ValueError) as exc:
                raise RpcError(str(exc)) from exc
            return {"action": "footprint", **rep.to_dict()}

        if action in ("run", "build_and_flash"):
            extra_args = params.get("extra_args")
            if extra_args is None and b_cfg:
                extra_args = list(b_cfg.extra_args)
            req_bs = str(params.get("build_system") or (b_cfg.system if b_cfg else "auto"))
            res = build_firmware(
                project_dir=build_proj_dir,
                build_dir=params.get("build_dir") or (b_cfg.build_dir if b_cfg else None),
                target=params.get("target") or (b_cfg.target if b_cfg else None),
                build_type=str(params.get("build_type") or (b_cfg.build_type if b_cfg else "Debug")),
                toolchain_file=params.get("toolchain_file") or (b_cfg.toolchain_file if b_cfg else None),
                generator=str(params.get("generator") or (b_cfg.generator if b_cfg else "Ninja")),
                clean=bool(params.get("clean", False)),
                reconfigure=bool(params.get("reconfigure", False)),
                jobs=params.get("jobs"),
                max_errors=int(params.get("max_errors", 20)),
                max_warnings=int(params.get("max_warnings", 20)),
                build_system=req_bs,
                makefile=params.get("makefile") or (b_cfg.makefile if b_cfg else None),
                extra_args=extra_args,
            )
            prof = self.runtime._refresh_profile()
            out: dict[str, Any] = {
                "action": action,
                "project_dir": str(build_proj_dir),
                **res.to_dict(),
            }
            if res.success and action == "build_and_flash":
                flash_fw: str | None = None
                elf_arts = [a for a in res.artifacts if str(a.path).lower().endswith(".elf")]
                if elf_arts:
                    elf_arts.sort(key=lambda a: a.modified, reverse=True)
                    cand_fw = Path(elf_arts[0].path)
                    if not cand_fw.is_absolute():
                        cand_fw = (build_proj_dir / cand_fw).resolve()
                    flash_fw = str(cand_fw)
                if not flash_fw:
                    flash_fw = (prof.paths.elf_path if prof else None) or eff_elf
                if not flash_fw:
                    raise RpcError("Build succeeded, but no .elf firmware artifact was found to flash")
                flash_res = self._execute_flash(
                    {**params, "firmware_path": flash_fw},
                    prof,
                    flash_fw,
                    eff_dev,
                    eff_backend,
                    t_cfg,
                )
                out["flash"] = flash_res
            return out

        raise RpcError(f"Unknown build action {action!r} (expected run/build_and_flash/footprint)")

    def _rpc_diagnose(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "crash").strip().lower()
        prof = self.runtime._refresh_profile()
        t_cfg = prof.target if prof else None
        eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)
        eff_svd = params.get("svd_path") or (prof.paths.svd_path if prof else None)
        eff_dev = str(params.get("device")).strip() if params.get("device") else (t_cfg.device if t_cfg else None)
        eff_backend = str(params.get("backend")).strip() if params.get("backend") else (t_cfg.probe_backend if t_cfg else None)

        if action == "crash":
            with self.runtime.probe_manager.session(
                device=eff_dev,
                backend=eff_backend,
                openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                openocd_target=t_cfg.openocd_target if t_cfg else None,
            ) as probe:
                rep = diagnose_crash(
                    probe,
                    elf_path=eff_elf,
                    project_dir=self.runtime.project_dir,
                    keep_halted=bool(params.get("keep_halted", False)),
                )
            return {"action": "crash", **rep.to_dict()}

        if action == "svd_peripherals":
            if not eff_svd:
                raise RpcError("No CMSIS-SVD file discovered in project")
            try:
                dev = self.runtime.get_cached_svd(eff_svd)
            except Exception as exc:
                raise RpcError(f"Failed to load SVD: {exc}") from exc
            items = [
                {
                    "name": p.name,
                    "group": p.group_name,
                    "base_address": f"0x{p.base_address:08X}",
                    "register_count": len(p.registers),
                    "description": p.description,
                }
                for p in sorted(dev.peripherals, key=lambda x: x.name)
            ]
            return {
                "action": "svd_peripherals",
                "device": dev.name,
                "svd_path": str(eff_svd),
                "peripherals": items,
            }

        if action == "svd_read":
            if not eff_svd:
                raise RpcError("No CMSIS-SVD file discovered in project")
            peripheral = str(params.get("peripheral") or "").strip()
            if not peripheral:
                raise RpcError("Missing 'peripheral' for svd_read")
            try:
                dev = self.runtime.get_cached_svd(eff_svd)
            except Exception as exc:
                raise RpcError(f"Failed to load SVD: {exc}") from exc

            try:
                with self.runtime.probe_manager.session(
                    device=eff_dev,
                    backend=eff_backend,
                    openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                    openocd_target=t_cfg.openocd_target if t_cfg else None,
                ) as probe:
                    snap = inspect_peripheral_registers(probe, dev, peripheral, read_all=True)
            except KeyError as exc:
                raise RpcError(str(exc)) from exc

            snap_dict = snap.to_dict()
            pkey = snap.peripheral.upper()
            with self._state_lock:
                prev_map = dict(self._svd_prev_values.get(pkey, {}))
                new_map: dict[str, int] = {}
                for reg in snap_dict.get("registers", []):
                    rname = str(reg.get("register") or "")
                    rval = int(reg.get("raw_value", 0))
                    new_map[rname] = rval
                    changed = rname in prev_map and prev_map[rname] != rval
                    reg["changed"] = changed
                    reg["prev_hex"] = f"0x{prev_map[rname]:08X}" if changed else None
                self._svd_prev_values[pkey] = new_map
            return {"action": "svd_read", **snap_dict}

        if action == "peripheral_doctor":
            if not eff_svd:
                raise RpcError("No CMSIS-SVD file discovered in project")
            peripheral = str(params.get("peripheral") or "").strip()
            if not peripheral:
                raise RpcError("Missing 'peripheral' for peripheral_doctor")
            try:
                dev = self.runtime.get_cached_svd(eff_svd)
            except Exception as exc:
                raise RpcError(f"Failed to load SVD: {exc}") from exc
            try:
                with self.runtime.probe_manager.session(
                    device=eff_dev,
                    backend=eff_backend,
                    openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                    openocd_target=t_cfg.openocd_target if t_cfg else None,
                ) as probe:
                    rep = diagnose_peripheral(
                        probe,
                        dev,
                        peripheral,
                        include_gpio_mux=bool(params.get("include_gpio_mux", True)),
                    )
            except KeyError as exc:
                raise RpcError(str(exc)) from exc
            return {"action": "peripheral_doctor", **rep.to_dict()}

        raise RpcError(
            f"Unknown diagnose action {action!r} "
            "(expected crash/svd_peripherals/svd_read/peripheral_doctor)"
        )

    def _rpc_trace(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "list_watchpoints").strip().lower()
        prof = self.runtime._refresh_profile()
        t_cfg = prof.target if prof else None
        eff_dev = params.get("device") or (t_cfg.device if t_cfg else None)
        eff_backend = params.get("backend") or (t_cfg.probe_backend if prof and prof.manifest_path else None)
        eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)

        if action in ("set_watchpoint", "clear_watchpoints") and self.runtime.interlock.mode == "read_only":
            raise RpcError("Hardware watchpoint write is blocked in read_only interlock mode")

        with self.runtime.probe_manager.session(
            device=eff_dev,
            backend=eff_backend,
            openocd_interface=t_cfg.openocd_interface if t_cfg else None,
            openocd_target=t_cfg.openocd_target if t_cfg else None,
        ) as probe:
            if action == "measure_cycles":
                duration_ms = float(params.get("duration_ms") or 50.0)
                raw_hz = params.get("core_hz")
                core_hz = int(raw_hz) if raw_hz not in (None, "", 0) else None
                rep = measure_cycles(probe, duration_ms=duration_ms, core_hz=core_hz)
                return {"action": "measure_cycles", **rep.to_dict()}

            if action == "profile_pc":
                samples = int(params.get("samples") or 100)
                interval_ms = float(params.get("interval_ms") if params.get("interval_ms") is not None else 1.0)
                rep = profile_pc_hotspots(
                    probe,
                    elf_path=eff_elf if eff_elf and Path(str(eff_elf)).is_file() else None,
                    project_dir=self.runtime.project_dir,
                    samples=samples,
                    interval_ms=interval_ms,
                )
                return {"action": "profile_pc", **rep.to_dict()}

            if action == "list_watchpoints":
                rep = list_watchpoints(probe)
                return {"action": "list_watchpoints", **rep.to_dict()}

            if action == "set_watchpoint":
                target = params.get("target")
                if target is None or str(target).strip() == "":
                    raise RpcError("Missing 'target' for trace set_watchpoint")
                access = str(params.get("access") or "write").strip().lower()
                raw_size = params.get("size_bytes")
                size_bytes = int(raw_size) if raw_size not in (None, "", 0) else None
                raw_slot = params.get("slot")
                slot = int(raw_slot) if raw_slot not in (None, "", -1) else None
                wp = set_watchpoint(
                    probe,
                    target,
                    access=access,
                    size_bytes=size_bytes,
                    slot=slot,
                    elf_path=eff_elf if eff_elf and Path(str(eff_elf)).is_file() else None,
                )
                return {"action": "set_watchpoint", **wp.to_dict()}

            if action == "clear_watchpoints":
                raw_slot = params.get("slot")
                slot = int(raw_slot) if raw_slot not in (None, "", -1) else None
                res = clear_watchpoints(probe, slot=slot)
                return {"action": "clear_watchpoints", **res}

        raise RpcError(
            f"Unknown trace action {action!r} "
            "(expected measure_cycles/profile_pc/list_watchpoints/set_watchpoint/clear_watchpoints)"
        )

    def _rpc_logic(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "analyze_csv").strip().lower()
        root = Path(self.runtime.project_dir).expanduser().resolve()

        def _resolve_input(raw: Any) -> str | None:
            s = str(raw or "").strip()
            if not s:
                return None
            p = Path(s).expanduser()
            if not p.is_absolute():
                p = (root / p).resolve()
            return str(p)

        if action == "analyze_csv":
            csv_text = params.get("csv_text")
            csv_path = _resolve_input(params.get("csv_path"))
            source_arg = str(csv_text) if csv_text else csv_path
            if not source_arg:
                raise RpcError("Missing 'csv_path' or 'csv_text' for logic analyze_csv")
            time_unit_s = float(params.get("time_unit_s") or 1.0)
            protocol = str(params.get("protocol")).strip() if params.get("protocol") else None
            rep = decode_with_sigrok(
                csv_path=source_arg,
                time_unit_s=time_unit_s,
                protocol=protocol,
            )
            return {"action": "analyze_csv", **rep.to_dict()}

        if action == "decode_sigrok":
            input_file = _resolve_input(params.get("input_file"))
            driver = str(params.get("driver") or "").strip() or None
            if not input_file and not driver:
                raise RpcError("Specify 'input_file' or 'driver' for logic decode_sigrok")
            channels = params.get("channels")
            samplerate = params.get("samplerate") or "4m"
            samples = int(params["samples"]) if params.get("samples") not in (None, "", 0) else None
            duration_ms = float(params["duration_ms"]) if params.get("duration_ms") not in (None, "", 0) else None
            protocol = str(params.get("protocol") or "").strip() or None
            protocol_options = params.get("protocol_options")
            timeout_s = float(params.get("timeout_s") or 15.0)
            rep = decode_with_sigrok(
                input_file=input_file,
                driver=driver,
                channels=channels,
                samplerate=samplerate,
                samples=samples,
                duration_ms=duration_ms,
                protocol=protocol,
                protocol_options=protocol_options,
                timeout_s=timeout_s,
            )
            return {"action": "decode_sigrok", **rep.to_dict()}

        raise RpcError(f"Unknown logic action {action!r} (expected analyze_csv/decode_sigrok)")

    def _rpc_hil(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "list_suites").strip().lower()
        root = Path(self.runtime.project_dir).expanduser().resolve()

        if action == "list_suites":
            skip_dirs = set(_SKIP_DIRS) | {".mcu-harness"}
            suites: list[dict[str, str]] = []
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = sorted(d for d in dirnames if d not in skip_dirs and not d.startswith("cmake-build"))
                cur = Path(dirpath)
                in_hil_dir = cur.name.lower() in ("hil", "tests", "suites") or "hil" in cur.relative_to(root).parts
                for fname in sorted(filenames):
                    low = fname.lower()
                    is_suite = low.endswith((".hil.toml", ".hil.json")) or (in_hil_dir and low.endswith((".toml", ".json")))
                    if not is_suite:
                        continue
                    fpath = cur / fname
                    rel = fpath.relative_to(root).as_posix()
                    suites.append({"name": fpath.stem, "path": rel, "full_path": str(fpath)})
            return {"action": "list_suites", "count": len(suites), "suites": suites[:40]}

        if action == "run":
            confirmed = bool(params.get("confirmed", False))
            if confirmed and self.runtime.interlock.mode == "read_only":
                raise RpcError("Confirmed hardware-write HIL suite is blocked in read_only interlock mode")

            spec_obj = params.get("spec")
            spec_path = str(params.get("spec_path") or "").strip()
            if isinstance(spec_obj, dict):
                spec_arg: Any = spec_obj
            elif spec_path:
                p = Path(spec_path).expanduser()
                if not p.is_absolute():
                    p = (root / p).resolve()
                spec_arg = str(p)
            else:
                raise RpcError("Missing 'spec_path' or 'spec' for hil run")

            prof = self.runtime._refresh_profile()
            t_cfg = prof.target if prof else None
            eff_dev = params.get("device") or (t_cfg.device if t_cfg else None)
            eff_backend = params.get("backend") or (t_cfg.probe_backend if prof and prof.manifest_path else None)
            eff_elf = params.get("elf_path") or (prof.paths.elf_path if prof else None)
            eff_svd = params.get("svd_path") or (prof.paths.svd_path if prof else None)

            with self.runtime.probe_manager.session(
                device=eff_dev,
                backend=eff_backend,
                openocd_interface=t_cfg.openocd_interface if t_cfg else None,
                openocd_target=t_cfg.openocd_target if t_cfg else None,
            ) as probe:
                rep = run_hil_suite(
                    spec_arg,
                    probe=probe,
                    project_dir=self.runtime.project_dir,
                    elf_path=eff_elf if eff_elf and Path(str(eff_elf)).is_file() else None,
                    svd_path=eff_svd if eff_svd and Path(str(eff_svd)).is_file() else None,
                    rtt_collector=self.runtime.rtt_collector,
                    uart_collector=self.runtime.uart_collector,
                    confirmed=confirmed,
                )
            return {"action": "run", **rep.to_dict()}

        raise RpcError(f"Unknown hil action {action!r} (expected list_suites/run)")

    def _rpc_configure(self, params: dict[str, Any]) -> dict[str, Any]:
        with self._state_lock:
            self._self_heal_turn_state_locked()
            busy = self._turn_running
        if busy and bool(params.get("cancel_active", False)):
            self._cancel_and_wait_turn(timeout_s=2.0)
        with self._state_lock:
            self._self_heal_turn_state_locked()
            if self._turn_running:
                raise RpcError("Cannot configure while a chat turn is running")

        raw_project_dir = params.get("project_dir")
        target_project_dir = self.runtime.project_dir
        if raw_project_dir is not None and str(raw_project_dir).strip():
            resolved = Path(str(raw_project_dir)).expanduser().resolve()
            if not resolved.is_dir():
                raise RpcError(f"Project directory does not exist: {resolved}")
            target_project_dir = str(resolved)

        raw_mode = params.get("interlock_mode")
        new_mode: str | None = None
        if raw_mode is not None:
            norm_mode = str(raw_mode).strip().lower()
            if norm_mode not in VALID_INTERLOCK_MODES:
                raise RpcError(
                    f"Unsupported interlock mode {raw_mode!r}; expected one of {VALID_INTERLOCK_MODES}"
                )
            new_mode = norm_mode

        mock_llm = params.get("mock_llm")
        clear_llm = bool(params.get("clear_llm", False))
        provider_arg = params.get("provider")
        model_arg = params.get("model")
        base_url_arg = params.get("base_url")
        api_key_arg = params.get("api_key")
        api_format_arg = params.get("api_format")
        has_extra_headers_param = "extra_headers" in params and params.get("extra_headers") is not None
        extra_headers_arg = params.get("extra_headers")
        reasoning_effort_arg = params.get("reasoning_effort")
        has_effort_param = reasoning_effort_arg is not None
        eff_req_effort = (
            _normalize_reasoning_effort(reasoning_effort_arg)
            if has_effort_param
            else _normalize_reasoning_effort(getattr(self.runtime.provider, "reasoning_effort", "auto"))
        )
        thinking_budget_arg = params.get("thinking_budget")
        has_budget_param = thinking_budget_arg is not None
        if has_budget_param:
            try:
                eff_req_budget = max(0, int(thinking_budget_arg))
            except (TypeError, ValueError) as exc:
                raise RpcError(f"Invalid thinking_budget: {thinking_budget_arg!r}") from exc
        else:
            eff_req_budget = max(0, int(getattr(self.runtime.provider, "thinking_budget", 0) or 0))

        if has_extra_headers_param and extra_headers_arg in ("", {}):
            os.environ.pop("MCU_AGENT_EXTRA_HEADERS", None)

        use_mock = (mock_llm is True) or (
            provider_arg is not None and str(provider_arg).strip().lower() == "mock"
        )
        new_provider: LlmProvider | None = None
        if clear_llm:
            new_provider = UnconfiguredLlmProvider(
                provider_name="unconfigured",
                reason="Signed out; connect an API key or sign in to continue.",
                reasoning_effort=eff_req_effort,
                thinking_budget=eff_req_budget,
            )
        elif use_mock:
            new_provider = _build_demo_mock_provider(
                model=str(model_arg).strip() if model_arg else None,
                reasoning_effort=eff_req_effort,
                thinking_budget=eff_req_budget,
            )
        elif (
            mock_llm is False
            or any(
                val is not None
                for val in (provider_arg, model_arg, base_url_arg, api_key_arg, api_format_arg)
            )
            or has_extra_headers_param
        ):
            eff_key = str(api_key_arg).strip() if api_key_arg else None
            cur_prov_name = str(getattr(self.runtime.provider, "provider_name", "") or "").lower()
            req_prov_name = str(provider_arg).strip().lower() if provider_arg else cur_prov_name
            if not eff_key and req_prov_name == cur_prov_name:
                prev_key = getattr(self.runtime.provider, "api_key", None)
                if isinstance(prev_key, str) and prev_key.strip():
                    eff_key = prev_key.strip()
            new_provider = create_provider(
                str(provider_arg).strip() if provider_arg else None,
                model=str(model_arg).strip() if model_arg else None,
                api_key=eff_key,
                base_url=str(base_url_arg).strip() if base_url_arg else None,
                api_format=str(api_format_arg).strip() if api_format_arg else None,
                reasoning_effort=eff_req_effort,
                thinking_budget=eff_req_budget,
                extra_headers=extra_headers_arg if has_extra_headers_param else None,
                project_dir=target_project_dir,
            )
        elif has_effort_param or has_budget_param:
            if has_effort_param:
                setattr(self.runtime.provider, "reasoning_effort", eff_req_effort)
            if has_budget_param:
                setattr(self.runtime.provider, "thinking_budget", eff_req_budget)

        save_cfg = bool(params.get("save_user_config", False))
        saved_path: Path | None = None
        if save_cfg and not clear_llm:
            raw_cfg_path = params.get("config_path")
            cfg_target = (
                Path(str(raw_cfg_path))
                if raw_cfg_path is not None and str(raw_cfg_path).strip()
                else Path.home() / ".config" / "mcu-harness" / "agent.toml"
            )
            eff_provider_obj = new_provider or self.runtime.provider
            if getattr(eff_provider_obj, "configured", True):
                eff_provider_name = (
                    str(provider_arg).strip()
                    if provider_arg
                    else eff_provider_obj.provider_name
                )
                eff_model_name = (
                    str(model_arg).strip()
                    if model_arg
                    else eff_provider_obj.model
                )
                eff_base_url = (
                    str(base_url_arg).strip()
                    if base_url_arg
                    else getattr(eff_provider_obj, "base_url", None)
                )
                eff_api_key = (
                    str(api_key_arg).strip()
                    if api_key_arg
                    else getattr(eff_provider_obj, "api_key", None)
                )
                eff_api_format = (
                    str(api_format_arg).strip()
                    if api_format_arg
                    else getattr(eff_provider_obj, "api_format", None)
                )
                eff_extra_headers = (
                    _normalize_extra_headers(extra_headers_arg)
                    if has_extra_headers_param
                    else getattr(eff_provider_obj, "extra_headers", None)
                )
                eff_cfg_effort = _normalize_reasoning_effort(
                    getattr(eff_provider_obj, "reasoning_effort", eff_req_effort)
                )
                eff_cfg_budget = max(
                    0, int(getattr(eff_provider_obj, "thinking_budget", eff_req_budget) or 0)
                )
                saved_path = _write_user_agent_config(
                    cfg_target,
                    provider=eff_provider_name,
                    model=eff_model_name,
                    base_url=eff_base_url,
                    api_key=eff_api_key,
                    api_format=eff_api_format,
                    reasoning_effort=eff_cfg_effort,
                    thinking_budget=eff_cfg_budget,
                    extra_headers=eff_extra_headers,
                )

        if target_project_dir != self.runtime.project_dir:
            self.runtime.project_dir = target_project_dir
            self.runtime._refresh_profile()
        if new_mode is not None:
            self.runtime.interlock.mode = new_mode
        if new_provider is not None:
            self.runtime.provider = new_provider

        res: dict[str, Any] = {
            "ok": True,
            "project_dir": self.runtime.project_dir,
            "provider": self.runtime.provider.provider_name,
            "model": self.runtime.provider.model,
            "api_format": getattr(self.runtime.provider, "api_format", "openai"),
            "base_url": getattr(self.runtime.provider, "base_url", ""),
            "reasoning_effort": _normalize_reasoning_effort(
                getattr(self.runtime.provider, "reasoning_effort", "auto")
            ),
            "thinking_budget": max(0, int(getattr(self.runtime.provider, "thinking_budget", 0) or 0)),
            "llm_configured": bool(getattr(self.runtime.provider, "configured", True)),
            "llm_error": str(getattr(self.runtime.provider, "reason", "")),
            "interlock_mode": self.runtime.interlock.mode,
        }
        if saved_path is not None:
            res["saved_config_path"] = str(saved_path)
        return res

    def _rpc_test_llm(self, params: dict[str, Any]) -> dict[str, Any]:
        t0 = time.monotonic()
        try:
            mock_llm = bool(params.get("mock_llm", False))
            provider_arg = params.get("provider")
            model_arg = params.get("model")
            base_url_arg = params.get("base_url")
            api_key_arg = params.get("api_key")
            api_format_arg = params.get("api_format")
            extra_headers_arg = params.get("extra_headers")

            use_mock = mock_llm or (
                provider_arg is not None and str(provider_arg).strip().lower() == "mock"
            )
            if use_mock:
                tmp_provider: LlmProvider = _build_demo_mock_provider(
                    model=str(model_arg).strip() if model_arg else None
                )
            else:
                tmp_provider = create_provider(
                    str(provider_arg).strip() if provider_arg else None,
                    model=str(model_arg).strip() if model_arg else None,
                    api_key=str(api_key_arg).strip() if api_key_arg else None,
                    base_url=str(base_url_arg).strip() if base_url_arg else None,
                    api_format=str(api_format_arg).strip() if api_format_arg else None,
                    extra_headers=extra_headers_arg,
                    project_dir=self.runtime.project_dir,
                )

            resp = tmp_provider.complete(
                [{"role": "user", "content": "Reply with OK."}],
                system="",
                tools=None,
                max_tokens=8,
            )
            latency_ms = int((time.monotonic() - t0) * 1000)
            return {
                "ok": True,
                "latency_ms": latency_ms,
                "provider": tmp_provider.provider_name,
                "api_format": getattr(tmp_provider, "api_format", "openai"),
                "model": tmp_provider.model,
                "reply": (resp.text or "")[:80],
            }
        except Exception as exc:
            latency_ms = int((time.monotonic() - t0) * 1000)
            return {
                "ok": False,
                "error": str(exc),
                "latency_ms": latency_ms,
            }

    def _rpc_list_models(self, params: dict[str, Any]) -> dict[str, Any]:
        try:
            provider_arg = params.get("provider")
            base_url_arg = params.get("base_url")
            api_key_arg = params.get("api_key")
            api_format_arg = params.get("api_format")
            extra_headers_arg = params.get("extra_headers")
            models = list_provider_models(
                str(provider_arg).strip() if provider_arg else None,
                api_key=str(api_key_arg).strip() if api_key_arg else None,
                base_url=str(base_url_arg).strip() if base_url_arg else None,
                api_format=str(api_format_arg).strip() if api_format_arg else None,
                extra_headers=extra_headers_arg,
                project_dir=self.runtime.project_dir,
            )
            return {
                "ok": True,
                "models": models,
                "count": len(models),
            }
        except Exception as exc:
            return {
                "ok": False,
                "models": [],
                "error": str(exc),
            }

    def _rpc_export_diagnostics(self, params: dict[str, Any]) -> dict[str, Any]:
        raw_target = str(params.get("target_path") or "").strip()
        if not raw_target:
            raise RpcError("Missing 'target_path'")
        target = Path(raw_target).expanduser().resolve()
        target.parent.mkdir(parents=True, exist_ok=True)

        raw_app_info = params.get("app_info")
        app_info = dict(raw_app_info) if isinstance(raw_app_info, dict) else {}

        raw_files = params.get("files")
        file_paths = [str(f) for f in raw_files] if isinstance(raw_files, list) else []

        prof = self.runtime.profile
        profile_summary = {
            "device": prof.target.device if prof else None,
            "core": prof.target.core if prof else None,
            "build_system": prof.build.system if prof else None,
            "elf_path": prof.paths.elf_path if prof else None,
            "svd_path": prof.paths.svd_path if prof else None,
        }
        engine_info = {
            "version": __version__,
            "python_version": sys.version,
            "platform": platform.platform(),
            "project_dir": self.runtime.project_dir,
            "profile": profile_summary,
            "interlock_mode": self.runtime.interlock.mode,
            "provider": self.runtime.provider.provider_name,
            "model": self.runtime.provider.model,
            "session_count": len(list_sessions(self.runtime.project_dir)),
        }
        audit_entries = [e.to_dict() for e in self.runtime.safety_guard.recent_audit(limit=200)]

        files_included: list[str] = []
        used_arcnames: set[str] = set()
        with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for member_name, obj in (
                ("app_info.json", app_info),
                ("engine_info.json", engine_info),
                ("audit.json", audit_entries),
            ):
                payload_text = _redact_secrets(json.dumps(obj, indent=2, ensure_ascii=False))
                zf.writestr(member_name, payload_text.encode("utf-8"))
                files_included.append(member_name)

            for idx, raw_file in enumerate(file_paths):
                fpath = Path(raw_file).expanduser()
                if not fpath.is_file():
                    continue
                try:
                    fsize = fpath.stat().st_size
                except OSError:
                    continue
                if fsize > _MAX_DIAGNOSTIC_ATTACHMENT_BYTES:
                    continue

                base_name = fpath.name
                arcname = f"attachments/{base_name}"
                if arcname in used_arcnames:
                    arcname = f"attachments/{idx}_{base_name}"
                used_arcnames.add(arcname)

                raw_bytes = fpath.read_bytes()
                if b"\x00" not in raw_bytes:
                    try:
                        decoded = raw_bytes.decode("utf-8")
                        zf.writestr(arcname, _redact_secrets(decoded).encode("utf-8"))
                        files_included.append(arcname)
                        continue
                    except UnicodeDecodeError:
                        pass
                zf.writestr(arcname, raw_bytes)
                files_included.append(arcname)

        return {
            "path": str(target),
            "size_bytes": target.stat().st_size,
            "files_included": files_included,
        }

    def _rpc_sessions(self, params: dict[str, Any]) -> dict[str, Any]:
        action = str(params.get("action") or "list").strip().lower()
        if action == "list":
            return {
                "action": "list",
                "current_session_id": self.runtime.session_id,
                "sessions": list_sessions(self.runtime.project_dir),
            }

        if action == "load":
            with self._state_lock:
                self._self_heal_turn_state_locked()
                busy = self._turn_running
            if busy and bool(params.get("cancel_active", False)):
                self._cancel_and_wait_turn(timeout_s=2.0)
            with self._state_lock:
                self._self_heal_turn_state_locked()
                if self._turn_running:
                    raise RpcError("Cannot switch session while a chat turn is running")
            session_id = str(params.get("session_id") or "").strip()
            if not session_id:
                raise RpcError("Missing 'session_id' for sessions load")
            loaded = load_session(self.runtime.project_dir, session_id)
            self.runtime.session_id = loaded["session_id"]
            self.runtime.messages = list(loaded["messages"])
            return {
                "action": "load",
                "session_id": self.runtime.session_id,
                "message_count": len(self.runtime.messages),
                "messages": list(self.runtime.messages),
                "events": list(loaded["events"]),
            }

        if action == "new":
            with self._state_lock:
                self._self_heal_turn_state_locked()
                busy = self._turn_running
            if busy and bool(params.get("cancel_active", False)):
                self._cancel_and_wait_turn(timeout_s=2.0)
            with self._state_lock:
                self._self_heal_turn_state_locked()
                if self._turn_running:
                    raise RpcError("Cannot create new session while a chat turn is running")
            custom_id = str(params.get("session_id") or "").strip()
            new_id = custom_id or f"sess-{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"
            self.runtime.session_id = new_id
            self.runtime.messages = []
            self.runtime.clear_workspace_changes()
            return {
                "action": "new",
                "session_id": self.runtime.session_id,
                "message_count": 0,
            }

        if action in ("update_meta", "mark", "archive"):
            session_id = str(params.get("session_id") or "").strip()
            if not session_id:
                raise RpcError(f"Missing 'session_id' for sessions {action}")
            updated = update_session_meta(
                self.runtime.project_dir,
                session_id,
                archived=bool(params["archived"]) if "archived" in params and params["archived"] is not None else None,
                pinned=bool(params["pinned"]) if "pinned" in params and params["pinned"] is not None else None,
                title=str(params["title"]) if "title" in params and params["title"] is not None else None,
                tags=list(params["tags"]) if "tags" in params and isinstance(params["tags"], list) else None,
            )
            return {
                "action": action,
                "session_id": session_id,
                "meta": updated,
                "current_session_id": self.runtime.session_id,
                "sessions": list_sessions(self.runtime.project_dir),
            }

        if action == "delete":
            session_id = str(params.get("session_id") or "").strip()
            if not session_id:
                raise RpcError("Missing 'session_id' for sessions delete")
            if session_id == self.runtime.session_id:
                with self._state_lock:
                    self._self_heal_turn_state_locked()
                    busy = self._turn_running
                if busy and bool(params.get("cancel_active", False)):
                    self._cancel_and_wait_turn(timeout_s=2.0)
                with self._state_lock:
                    self._self_heal_turn_state_locked()
                    if self._turn_running:
                        raise RpcError("Cannot delete active session while a chat turn is running")
                self.runtime.session_id = f"sess-{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"
                self.runtime.messages = []
            deleted = delete_session(self.runtime.project_dir, session_id)
            return {
                "action": "delete",
                "session_id": session_id,
                "deleted": deleted,
                "current_session_id": self.runtime.session_id,
                "sessions": list_sessions(self.runtime.project_dir),
            }

        raise RpcError(f"Unknown sessions action {action!r} (expected list/load/new/update_meta/mark/archive/delete)")

    def _rpc_shutdown(self, params: dict[str, Any]) -> dict[str, Any]:
        del params
        self.shutdown()
        return {"shutdown": True}

    def shutdown(self) -> None:
        """优雅关闭 RPC 桥接：拒绝并唤醒所有挂起审批、取消订阅并回收活跃对话线程。"""
        self._shutdown_requested = True
        self._stop_event.set()

        with self._state_lock:
            pending_items = list(self._pending_approvals.values())
            self._pending_approvals.clear()
            for pa in pending_items:
                if pa.decision is None:
                    pa.decision = ApprovalDecision(
                        approved=False,
                        scope="deny",
                        reason="RPC bridge shutting down",
                    )
                pa.event.set()

            unsub = self._unsubscribe_runtime
            self._unsubscribe_runtime = None
            self._event_sink = None
            turn_thread = self._turn_thread

        if unsub is not None:
            try:
                unsub()
            except Exception:
                pass

        cur = threading.current_thread()
        if turn_thread is not None and turn_thread is not cur and turn_thread.is_alive():
            turn_thread.join(timeout=3.0)

        with self._state_lock:
            self._turn_running = False
            if self._turn_thread is None or not self._turn_thread.is_alive():
                self._turn_thread = None


# ---------------------------------------------------------------------------
# Stdio NDJSON 主循环与 CLI 入口
# ---------------------------------------------------------------------------


def serve_stdio(
    bridge: RpcBridge,
    *,
    in_stream: TextIO | None = None,
    out_stream: TextIO | None = None,
    redirect_stdout: bool = True,
) -> int:
    """运行 NDJSON stdio 事件/请求循环，支持严格的 stdout 隔离。"""
    prev_stdout = sys.stdout
    proto_out = out_stream if out_stream is not None else prev_stdout
    proto_in = in_stream if in_stream is not None else sys.stdin

    if redirect_stdout:
        sys.stdout = sys.stderr

    write_lock = threading.Lock()

    def _emit_line(obj: dict[str, Any]) -> None:
        line = json.dumps(obj, ensure_ascii=False) + "\n"
        with write_lock:
            proto_out.write(line)
            proto_out.flush()

    bridge.attach_event_sink(_emit_line)
    try:
        _emit_line(
            {
                "event": "ready",
                "seq": 0,
                "timestamp": time.time(),
                "data": {
                    "session_id": bridge.runtime.session_id,
                    "project_dir": bridge.runtime.project_dir,
                    "provider": bridge.runtime.provider.provider_name,
                    "model": bridge.runtime.provider.model,
                    "api_format": getattr(bridge.runtime.provider, "api_format", "openai"),
                    "base_url": getattr(bridge.runtime.provider, "base_url", ""),
                    "reasoning_effort": _normalize_reasoning_effort(
                        getattr(bridge.runtime.provider, "reasoning_effort", "auto")
                    ),
                    "thinking_budget": max(
                        0, int(getattr(bridge.runtime.provider, "thinking_budget", 0) or 0)
                    ),
                    "llm_configured": bool(getattr(bridge.runtime.provider, "configured", True)),
                    "llm_error": str(getattr(bridge.runtime.provider, "reason", "")),
                    "interlock_mode": bridge.runtime.interlock.mode,
                },
            }
        )

        while not bridge.shutdown_requested:
            raw_line = proto_in.readline()
            if raw_line == "":
                break
            stripped = raw_line.strip()
            if not stripped:
                continue

            try:
                parsed = json.loads(stripped)
            except json.JSONDecodeError as exc:
                _emit_line({"id": None, "ok": False, "error": f"Invalid JSON: {exc}"})
                continue

            resp = bridge.handle_request(parsed)
            _emit_line(resp)
    finally:
        bridge.shutdown()
        if redirect_stdout:
            sys.stdout = prev_stdout

    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="mcu-rpc",
        description="MCU Harness NDJSON stdio RPC 桥接后端（供原生桌面端与本地脚本调用）",
    )
    parser.add_argument(
        "project_dir",
        nargs="?",
        default=".",
        help="目标嵌入式工程根目录（默认当前目录）",
    )
    parser.add_argument(
        "--provider",
        default=None,
        help="LLM Provider (openai/deepseek/qwen/openrouter/ollama/vllm/anthropic/gemini/custom/mock)",
    )
    parser.add_argument("--model", default=None, help="指定模型名称")
    parser.add_argument("--base-url", default=None, help="自定义 API Base URL")
    parser.add_argument("--api-key", default=None, help="自定义 API Key（无鉴权本地端点可留空）")
    parser.add_argument(
        "--api-format",
        choices=list(VALID_API_FORMATS),
        default=None,
        help="custom Provider 兼容协议格式（openai/openai_responses/anthropic/gemini）",
    )
    parser.add_argument(
        "--reasoning-effort",
        choices=list(VALID_REASONING_EFFORTS),
        default=None,
        help="思考强度（auto/off/low/medium/high）",
    )
    parser.add_argument(
        "--thinking-budget",
        type=int,
        default=None,
        help="Anthropic/Gemini 显式思考 token 预算（>0 时覆盖预设）",
    )
    parser.add_argument(
        "--header",
        action="append",
        default=None,
        help="自定义 HTTP 请求头 KEY:VALUE（可重复指定）",
    )
    parser.add_argument(
        "--mode",
        choices=list(VALID_INTERLOCK_MODES),
        default="interactive",
        help="硬件安全互锁模式（默认 interactive）",
    )
    parser.add_argument("--session", default=None, help="恢复指定 ID 的历史会话")
    parser.add_argument("--mock-llm", action="store_true", help="离线演示模式：使用内置智能 MockLlmProvider")
    parser.add_argument("--max-steps", type=int, default=20, help="单轮 ReAct 最大步数（默认 20）")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    """`mcu-rpc` 命令行入口。"""
    parser = build_parser()
    args = parser.parse_args(list(argv) if argv is not None else None)
    project_dir = str(Path(args.project_dir).expanduser().resolve())

    if args.mock_llm:
        provider: LlmProvider = _build_demo_mock_provider(
            model=args.model,
            reasoning_effort=args.reasoning_effort or "auto",
            thinking_budget=args.thinking_budget if args.thinking_budget is not None else 0,
        )
    else:
        try:
            cli_headers = _normalize_extra_headers("\n".join(args.header)) if args.header else None
            provider = create_provider(
                args.provider,
                model=args.model,
                api_key=args.api_key,
                base_url=args.base_url,
                api_format=args.api_format,
                reasoning_effort=args.reasoning_effort,
                thinking_budget=args.thinking_budget,
                extra_headers=cli_headers,
                project_dir=project_dir,
            )
        except LlmError as exc:
            sys.stderr.write(f"[rpc] Standby mode (AI model not configured yet): {exc}\n")
            sys.stderr.flush()
            provider = UnconfiguredLlmProvider(
                provider_name=args.provider or "unconfigured",
                model=args.model or "",
                reason=str(exc),
                base_url=args.base_url or "",
                api_format=args.api_format or "openai",
                reasoning_effort=args.reasoning_effort or "auto",
                thinking_budget=args.thinking_budget if args.thinking_budget is not None else 0,
            )

    interlock = HarnessInterlock(mode=args.mode)
    runtime = AgentRuntime(
        project_dir=project_dir,
        provider=provider,
        interlock=interlock,
        session_id=args.session,
        max_steps=args.max_steps,
    )
    bridge = RpcBridge(runtime)
    return serve_stdio(bridge)


if __name__ == "__main__":
    raise SystemExit(main())
