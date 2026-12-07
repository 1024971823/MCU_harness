"""独立第三方 MCU Agent Harness 的核心 ReAct 运行时、事件流与会话持久化引擎。

职责：
    1. 驱动标准 ReAct 工具调用循环，在每轮开始前刷新零 Token 硬件状态卡片并注入系统提示词。
    2. 强制所有工具调用经由 `HarnessInterlock` 审批互锁门，由宿主设置 `confirmed_by_interlock`，
       大模型无法伪造确认参数。
    3. 维护实时事件订阅流（供 TUI 与 NDJSON RPC 消费），并将对话与事件持久化到
       `<project_dir>/.mcu-harness/sessions/<session_id>.jsonl`。
    4. 提供零 LLM Token 消耗的实时硬件快照 `get_hardware_snapshot()` 与上下文压缩 `compact_history()`。
"""

from __future__ import annotations

import difflib
import inspect
import json
import os
import re
import threading
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Callable

from mcu_harness.agent.context import (
    build_hardware_status_card,
    build_system_prompt,
    expand_slash_command,
    format_slash_help,
)
from mcu_harness.agent.interlock import ApprovalDecision, ApprovalRequest, HarnessInterlock, InterlockOutcome
from mcu_harness.agent.llm import LlmError, LlmProvider
from mcu_harness.agent.registry import ToolContext, ToolRegistry, build_default_registry
from mcu_harness.agent.workspace_tools import (
    _rel_display,
    _resolve_workspace_path,
    tool_read_file,
)
from mcu_harness.config.manifest import ProjectProfile, discover_project
from mcu_harness.crash.cortex_m import SCB_CFSR, SCB_HFSR, SCB_ICSR, decode_exception_name
from mcu_harness.dwarf import load_dwarf_index, read_variable, resolve_watch_target
from mcu_harness.log import RttLogCollector, UartLogCollector, default_rtt_collector, default_uart_collector
from mcu_harness.probe import ProbeManager, default_probe_manager
from mcu_harness.rtos import detect_rtos, inspect_rtos
from mcu_harness.safety import SafetyGuard, default_safety_guard
from mcu_harness.svd import SvdDevice, load_svd

_MAX_TOOL_OUTPUT_CHARS = 16384


class _TurnCancelled(Exception):
    """内部异常：在流式回调中检测到取消标志时立即中断 LLM 请求。"""


@dataclass(frozen=True)
class HarnessEvent:
    """运行时对外广播的实时事件（供 TUI / NDJSON RPC 订阅）。"""

    seq: int
    timestamp: float
    kind: str
    data: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class TurnResult:
    """单轮用户对话（含所有工具调用）执行结果。"""

    text: str
    steps: int = 0
    tool_calls_executed: int = 0
    denied_tools: list[str] = field(default_factory=list)
    aborted: bool = False
    error: str | None = None
    usage: dict[str, int] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


# ---------------------------------------------------------------------------
# 会话持久化辅助函数（JSONL）
# ---------------------------------------------------------------------------


def _sessions_dir(project_dir: str | Path) -> Path:
    root = Path(project_dir).expanduser().resolve()
    harness_dir = root / ".mcu-harness"
    sessions_dir = harness_dir / "sessions"
    sessions_dir.mkdir(parents=True, exist_ok=True)
    gi = harness_dir / ".gitignore"
    if not gi.exists():
        try:
            gi.write_text("*\n", encoding="utf-8")
        except OSError:
            pass
    return sessions_dir


def _clean_session_id(session_id: str) -> str:
    clean_id = Path(str(session_id or "")).name.strip()
    if clean_id.endswith(".jsonl"):
        clean_id = clean_id[:-6]
    if not clean_id or clean_id in (".", ".."):
        raise ValueError("Invalid session_id")
    return clean_id


def _session_meta_path(project_dir: str | os.PathLike) -> Path:
    root = Path(project_dir).expanduser().resolve()
    return root / ".mcu-harness" / "sessions" / "_meta.json"


def _load_session_meta(project_dir: str | os.PathLike) -> dict[str, dict[str, Any]]:
    meta_path = _session_meta_path(project_dir)
    if not meta_path.is_file():
        return {}
    try:
        raw = json.loads(meta_path.read_text(encoding="utf-8"))
    except Exception:
        return {}
    if not isinstance(raw, dict):
        return {}
    out: dict[str, dict[str, Any]] = {}
    for k, v in raw.items():
        if isinstance(k, str) and isinstance(v, dict):
            out[k] = dict(v)
    return out


def _save_session_meta(project_dir: str | os.PathLike, meta: dict[str, dict[str, Any]]) -> None:
    sessions_dir = _sessions_dir(project_dir)
    meta_path = sessions_dir / "_meta.json"
    meta_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _normalize_session_tags(tags: Any) -> list[str]:
    if not isinstance(tags, (list, tuple)):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for t in tags:
        s = str(t or "").strip()
        if s and s not in seen:
            seen.add(s)
            out.append(s[:32])
    return out


def update_session_meta(
    project_dir: str | os.PathLike,
    session_id: str,
    *,
    archived: bool | None = None,
    pinned: bool | None = None,
    title: str | None = None,
    tags: list[str] | None = None,
) -> dict[str, Any]:
    """更新指定会话的归档、置顶标记、自定义标题和标签，持久化到 `_meta.json`。"""
    clean_id = _clean_session_id(session_id)
    meta = _load_session_meta(project_dir)
    entry = dict(meta.get(clean_id, {}))

    if archived is not None:
        entry["archived"] = bool(archived)
    if pinned is not None:
        entry["pinned"] = bool(pinned)
    if title is not None:
        entry["title"] = str(title).strip()[:120]
    if tags is not None:
        entry["tags"] = _normalize_session_tags(tags)

    norm = {
        "archived": bool(entry.get("archived", False)),
        "pinned": bool(entry.get("pinned", False)),
        "title": str(entry.get("title", "") or "").strip(),
        "tags": _normalize_session_tags(entry.get("tags", [])),
    }
    meta[clean_id] = norm
    _save_session_meta(project_dir, meta)
    return norm


def delete_session(project_dir: str | os.PathLike, session_id: str) -> bool:
    """删除会话 `.jsonl` 文件及 `_meta.json` 中的对应元数据。"""
    clean_id = _clean_session_id(session_id)
    root = Path(project_dir).expanduser().resolve()
    fpath = root / ".mcu-harness" / "sessions" / f"{clean_id}.jsonl"
    deleted = False
    if fpath.is_file():
        fpath.unlink()
        deleted = True
    meta = _load_session_meta(project_dir)
    if clean_id in meta:
        del meta[clean_id]
        _save_session_meta(project_dir, meta)
        deleted = True
    return deleted


def list_sessions(project_dir: str | os.PathLike) -> list[dict[str, Any]]:
    """列出 `<project_dir>/.mcu-harness/sessions/` 下已保存的会话，置顶优先、按更新时间倒序。"""
    root = Path(project_dir).expanduser().resolve()
    sessions_dir = root / ".mcu-harness" / "sessions"
    if not sessions_dir.is_dir():
        return []

    meta_map = _load_session_meta(root)
    out: list[dict[str, Any]] = []
    for fpath in sessions_dir.glob("*.jsonl"):
        try:
            st = fpath.stat()
            msg_count = 0
            preview = ""
            for line in fpath.read_text(encoding="utf-8", errors="replace").splitlines():
                if not line.strip():
                    continue
                rec = json.loads(line)
                if rec.get("type") == "message":
                    msg_count += 1
                    payload = rec.get("payload", {})
                    if not preview and payload.get("role") == "user":
                        preview = str(payload.get("content", ""))[:80]
            sid = fpath.stem
            smeta = meta_map.get(sid, {})
            out.append(
                {
                    "session_id": sid,
                    "path": str(fpath),
                    "message_count": msg_count,
                    "updated_at": st.st_mtime,
                    "preview": preview,
                    "title": str(smeta.get("title", "") or "").strip(),
                    "archived": bool(smeta.get("archived", False)),
                    "pinned": bool(smeta.get("pinned", False)),
                    "tags": _normalize_session_tags(smeta.get("tags", [])),
                }
            )
        except Exception:
            continue
    out.sort(key=lambda item: (not item["pinned"], -item["updated_at"]))
    return out


def load_session(project_dir: str | os.PathLike, session_id: str) -> dict[str, Any]:
    """从 JSONL 加载历史会话的消息与事件列表。"""
    root = Path(project_dir).expanduser().resolve()
    clean_id = Path(session_id).name
    if clean_id.endswith(".jsonl"):
        clean_id = clean_id[:-6]
    fpath = root / ".mcu-harness" / "sessions" / f"{clean_id}.jsonl"
    if not fpath.is_file():
        raise FileNotFoundError(f"Session file not found: {fpath}")

    messages: list[dict[str, Any]] = []
    events: list[dict[str, Any]] = []
    for line in fpath.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        rec = json.loads(line)
        rtype = rec.get("type")
        if rtype == "message":
            messages.append(rec.get("payload", {}))
        elif rtype == "event":
            events.append(rec.get("payload", {}))
    return {"session_id": clean_id, "path": str(fpath), "messages": messages, "events": events}


def _truncate_tool_output(raw_json: str, max_chars: int = _MAX_TOOL_OUTPUT_CHARS) -> str:
    if len(raw_json) <= max_chars:
        return raw_json
    head_len = max_chars // 2 - 200
    tail_len = max_chars // 2 - 200
    omitted = len(raw_json) - head_len - tail_len
    return json.dumps(
        {
            "truncated": True,
            "total_chars": len(raw_json),
            "omitted_chars": omitted,
            "head": raw_json[:head_len],
            "tail": raw_json[-tail_len:],
        },
        ensure_ascii=False,
    )


class AgentRuntime:
    """独立第三方 MCU Agent 主循环运行时。"""

    def __init__(
        self,
        *,
        project_dir: str | os.PathLike = ".",
        provider: LlmProvider,
        registry: ToolRegistry | None = None,
        interlock: HarnessInterlock | None = None,
        probe_manager: ProbeManager | None = None,
        rtt_collector: RttLogCollector | None = None,
        uart_collector: UartLogCollector | None = None,
        safety_guard: SafetyGuard | None = None,
        session_id: str | None = None,
        max_steps: int = 20,
        persist_sessions: bool = True,
    ) -> None:
        self.project_dir = str(Path(project_dir).expanduser().resolve())
        self.provider = provider
        self.registry = registry or build_default_registry()
        self.safety_guard = safety_guard or default_safety_guard
        self.interlock = interlock or HarnessInterlock(safety_guard=self.safety_guard)
        self.probe_manager = probe_manager or default_probe_manager
        if rtt_collector is not None:
            self.rtt_collector = rtt_collector
        elif self.probe_manager is default_probe_manager:
            self.rtt_collector = default_rtt_collector
        else:
            self.rtt_collector = RttLogCollector(self.probe_manager)
        self.uart_collector = uart_collector or default_uart_collector
        self.max_steps = max(1, int(max_steps))
        self.persist_sessions = persist_sessions

        self.session_id = session_id or f"sess-{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"
        self.messages: list[dict[str, Any]] = []
        self._events: list[HarnessEvent] = []
        self._next_seq = 1
        self._sub_lock = threading.Lock()
        self._changes_lock = threading.Lock()
        self._subscribers: list[Callable[[HarnessEvent], None]] = []
        self._turn_lock = threading.Lock()
        self._cancel_event = threading.Event()
        self._rtos_detect_cache: tuple[str, int, str | None] | None = None
        self._last_flashed_elf: tuple[str, int] | None = None
        self._svd_cache: tuple[str, int, SvdDevice] | None = None
        self._file_baselines: dict[str, dict[str, Any]] = {}
        self.profile: ProjectProfile | None = self._refresh_profile()

        if session_id:
            try:
                loaded = load_session(self.project_dir, self.session_id)
                self.messages = list(loaded["messages"])
            except FileNotFoundError:
                pass

    def _refresh_profile(self) -> ProjectProfile | None:
        try:
            self.profile = discover_project(self.project_dir)
        except Exception:
            self.profile = None
        return self.profile

    def mark_elf_flashed(self, elf_path: str | Path) -> None:
        """记录最近一次成功烧录的固件路径与修改时间戳，用于判断本地 ELF 是否领先于板载镜像。"""
        try:
            p = Path(elf_path).expanduser().resolve()
            if p.is_file():
                self._last_flashed_elf = (str(p), int(p.stat().st_mtime_ns))
        except Exception:
            pass

    def get_cached_svd(self, svd_path: str | Path) -> SvdDevice:
        """按文件路径与 mtime 缓存加载 CMSIS-SVD 设备模型。"""
        p = Path(svd_path).expanduser().resolve()
        if not p.is_file():
            raise FileNotFoundError(f"SVD file not found: {p}")
        key = str(p)
        mtime_ns = int(p.stat().st_mtime_ns)
        if self._svd_cache is not None and self._svd_cache[0] == key and self._svd_cache[1] == mtime_ns:
            return self._svd_cache[2]
        dev = load_svd(p)
        self._svd_cache = (key, mtime_ns, dev)
        return dev

    def subscribe(self, callback: Callable[[HarnessEvent], None]) -> Callable[[], None]:
        """订阅运行时实时事件，返回取消订阅函数。"""
        with self._sub_lock:
            self._subscribers.append(callback)

        def _unsubscribe() -> None:
            with self._sub_lock:
                if callback in self._subscribers:
                    self._subscribers.remove(callback)

        return _unsubscribe

    def recent_events(self, limit: int = 100) -> list[HarnessEvent]:
        with self._sub_lock:
            return list(self._events[-max(1, limit) :])

    def _append_jsonl(self, record_type: str, payload: dict[str, Any]) -> None:
        if not self.persist_sessions:
            return
        try:
            sdir = _sessions_dir(self.project_dir)
            fpath = sdir / f"{self.session_id}.jsonl"
            line = json.dumps({"type": record_type, "payload": payload}, ensure_ascii=False)
            with fpath.open("a", encoding="utf-8") as fh:
                fh.write(line + "\n")
        except Exception:
            pass

    def _emit(self, kind: str, data: dict[str, Any] | None = None) -> HarnessEvent:
        with self._sub_lock:
            ev = HarnessEvent(
                seq=self._next_seq,
                timestamp=time.time(),
                kind=kind,
                data=dict(data or {}),
            )
            self._next_seq += 1
            self._events.append(ev)
            subs = list(self._subscribers)
        self._append_jsonl("event", ev.to_dict())
        for cb in subs:
            try:
                cb(ev)
            except Exception:
                pass
        return ev

    def _record_message(self, msg: dict[str, Any]) -> None:
        self.messages.append(msg)
        persisted = msg
        raw_atts = msg.get("attachments")
        if isinstance(raw_atts, list) and raw_atts:
            stripped_atts: list[dict[str, Any]] = []
            for att in raw_atts:
                if not isinstance(att, dict):
                    continue
                stripped_atts.append(
                    {
                        "name": str(att.get("name") or "image.png"),
                        "mime_type": str(att.get("mime_type") or "image/png"),
                        "size_bytes": int(att.get("size_bytes") or len(str(att.get("data_base64") or att.get("base64") or ""))),
                    }
                )
            persisted = {**msg, "attachments": stripped_atts}
        self._append_jsonl("message", persisted)

    @staticmethod
    def _normalize_attachments(raw_attachments: Any) -> list[dict[str, Any]]:
        if not isinstance(raw_attachments, list) or not raw_attachments:
            return []
        out: list[dict[str, Any]] = []
        for item in raw_attachments:
            if not isinstance(item, dict):
                continue
            mime = str(item.get("mime_type") or "image/png").strip().lower()
            b64 = str(item.get("data_base64") or item.get("base64") or "").strip()
            if b64.startswith("data:") and ";base64," in b64:
                header, payload = b64.split(";base64,", 1)
                maybe_mime = header[5:].strip().lower()
                if maybe_mime:
                    mime = maybe_mime
                b64 = payload.strip()
            if not mime.startswith("image/") or not b64 or len(b64) > 10 * 1024 * 1024:
                continue
            out.append(
                {
                    "name": str(item.get("name") or f"image_{len(out) + 1}.png")[:120],
                    "mime_type": mime,
                    "data_base64": b64,
                    "size_bytes": int(item.get("size_bytes") or (len(b64) * 3) // 4),
                }
            )
            if len(out) >= 4:
                break
        return out

    def _expand_context_mentions(self, text: str) -> str:
        """解析用户消息中的 `@file:`、`@symbol:`、`@rtos`、`@rtt`、`@uart`、`@fault` 上下文引用。"""
        if "@" not in text:
            return ""
        raw_tokens = re.findall(r"(?<!\S)@(?:rtos|rtt|uart|fault|file:[^\s]+|symbol:[^\s]+)", text)
        if not raw_tokens:
            return ""

        seen: set[str] = set()
        tokens: list[str] = []
        for tok in raw_tokens:
            cleaned = tok.rstrip(",.;:!?)\"'")
            if cleaned and cleaned not in seen:
                seen.add(cleaned)
                tokens.append(cleaned)
        if not tokens:
            return ""

        elf_path = self.profile.paths.elf_path if self.profile else None
        sections: list[str] = []
        for tok in tokens[:8]:
            low = tok.lower()
            if low.startswith("@file:"):
                rel = tok[6:].strip()
                if not rel:
                    continue
                try:
                    res = tool_read_file(self.project_dir, rel, start_line=1, end_line=160)
                    if "error" in res:
                        sections.append(f"### {tok}\nError: {res['error']}")
                    else:
                        trunc_note = " (truncated to first 160 lines)" if res.get("truncated") else ""
                        sections.append(f"### {tok}{trunc_note}\n```\n{res.get('content', '')}\n```")
                except Exception as exc:
                    sections.append(f"### {tok}\nError: {exc}")
            elif low.startswith("@symbol:"):
                expr = tok[8:].strip()
                if not expr:
                    continue
                if not elf_path or not Path(elf_path).is_file():
                    sections.append(f"### {tok}\nELF not available.")
                    continue
                try:
                    with self.probe_manager.session_if_connected() as probe:
                        if probe is not None:
                            val = read_variable(probe, elf_path, expr).to_dict()
                            sections.append(f"### {tok} (live)\n```json\n{json.dumps(val, ensure_ascii=False)}\n```")
                        else:
                            d_idx = load_dwarf_index(elf_path)
                            target = resolve_watch_target(d_idx, expr)
                            info = {
                                "expr": target.expr,
                                "type": target.type_name,
                                "address": target.address_hex,
                                "size": target.read_size,
                            }
                            sections.append(f"### {tok} (static)\n```json\n{json.dumps(info, ensure_ascii=False)}\n```")
                except Exception as exc:
                    sections.append(f"### {tok}\nError: {exc}")
            elif low == "@rtos":
                if not elf_path or not Path(elf_path).is_file():
                    sections.append("### @rtos\nELF not available.")
                    continue
                try:
                    rtos_kind = detect_rtos(elf_path)
                    if rtos_kind is None:
                        sections.append("### @rtos\nNo RTOS symbols detected in ELF.")
                        continue
                    with self.probe_manager.session_if_connected() as probe:
                        if probe is not None:
                            snap = inspect_rtos(probe, elf_path, rtos=rtos_kind).to_dict()
                            sections.append(f"### @rtos\n```json\n{json.dumps(snap, ensure_ascii=False)}\n```")
                        else:
                            sections.append(f"### @rtos\nDetected {rtos_kind}, probe disconnected.")
                except Exception as exc:
                    sections.append(f"### @rtos\nError: {exc}")
            elif low == "@rtt":
                try:
                    res, st = self.rtt_collector.read(tail_lines=40, auto_start=False)
                    lines = [e.text for e in res.entries]
                    body = "\n".join(lines) if lines else f"(no RTT lines; running={st.running})"
                    sections.append(f"### @rtt (last {len(lines)} lines)\n```\n{body}\n```")
                except Exception as exc:
                    sections.append(f"### @rtt\nError: {exc}")
            elif low == "@uart":
                try:
                    res, st = self.uart_collector.read(tail_lines=40, auto_start=False)
                    lines = [e.text for e in res.entries]
                    body = "\n".join(lines) if lines else f"(no UART lines; running={st.running})"
                    sections.append(f"### @uart (last {len(lines)} lines)\n```\n{body}\n```")
                except Exception as exc:
                    sections.append(f"### @uart\nError: {exc}")
            elif low == "@fault":
                try:
                    with self.probe_manager.session_if_connected() as probe:
                        if probe is None:
                            sections.append("### @fault\nProbe disconnected.")
                        else:
                            icsr = int(probe.read_u32(SCB_ICSR, 1)[0])
                            cfsr = int(probe.read_u32(SCB_CFSR, 1)[0])
                            hfsr = int(probe.read_u32(SCB_HFSR, 1)[0])
                            ipsr = icsr & 0x1FF
                            info = {
                                "ipsr": ipsr,
                                "exception": decode_exception_name(ipsr),
                                "icsr": f"0x{icsr:08X}",
                                "cfsr": f"0x{cfsr:08X}",
                                "hfsr": f"0x{hfsr:08X}",
                            }
                            sections.append(f"### @fault\n```json\n{json.dumps(info, ensure_ascii=False)}\n```")
                except Exception as exc:
                    sections.append(f"### @fault\nError: {exc}")

        if not sections:
            return ""
        return "[Attached Context Mentions]\n" + "\n\n".join(sections)

    def clear_workspace_changes(self) -> None:
        """清空当前会话记录的工作区文件修改基线，并通知订阅者。"""
        with self._changes_lock:
            had_items = bool(self._file_baselines)
            self._file_baselines.clear()
        if had_items:
            self._emit("workspace_changes_updated", {"count": 0})

    def _capture_pre_edit_baseline(self, rel_path: str) -> dict[str, Any] | None:
        try:
            root = Path(self.project_dir).expanduser().resolve()
            target = _resolve_workspace_path(root, rel_path)
            rel = _rel_display(target, root)
        except Exception:
            return None
        with self._changes_lock:
            if rel in self._file_baselines:
                return {"rel": rel, "already_tracked": True}
        existed = target.is_file()
        original_content: str | None = None
        if existed:
            try:
                original_content = target.read_text(encoding="utf-8", errors="replace")
            except OSError:
                original_content = ""
        return {
            "rel": rel,
            "already_tracked": False,
            "existed": existed,
            "original_content": original_content,
        }

    def _commit_edit_baseline(self, pending: dict[str, Any] | None, tool_name: str) -> None:
        if not pending:
            return
        rel = pending["rel"]
        now = time.time()
        with self._changes_lock:
            entry = self._file_baselines.get(rel)
            if entry is None:
                self._file_baselines[rel] = {
                    "path": rel,
                    "existed": bool(pending.get("existed", False)),
                    "original_content": pending.get("original_content"),
                    "edit_count": 1,
                    "last_modified_at": now,
                    "tool_name": tool_name,
                }
            else:
                entry["edit_count"] = int(entry.get("edit_count", 0)) + 1
                entry["last_modified_at"] = now
                entry["tool_name"] = tool_name
        self._emit("workspace_changes_updated", {"count": len(self.list_workspace_changes())})

    def list_workspace_changes(self) -> list[dict[str, Any]]:
        """返回本会话 AI 修改过的文件列表及实时 unified diff。"""
        root = Path(self.project_dir).expanduser().resolve()
        with self._changes_lock:
            snapshot = [(k, dict(v)) for k, v in self._file_baselines.items()]

        out: list[dict[str, Any]] = []
        for rel, meta in snapshot:
            target = root / rel
            existed = bool(meta.get("existed", False))
            orig = meta.get("original_content")
            exists_now = target.is_file()
            curr = target.read_text(encoding="utf-8", errors="replace") if exists_now else None

            if not existed and not exists_now:
                continue
            if existed and exists_now and orig == curr:
                continue

            if not existed and exists_now:
                status = "created"
                orig_lines: list[str] = []
                curr_lines = (curr or "").splitlines(keepends=True)
            elif existed and not exists_now:
                status = "deleted"
                orig_lines = (orig or "").splitlines(keepends=True)
                curr_lines = []
            else:
                status = "modified"
                orig_lines = (orig or "").splitlines(keepends=True)
                curr_lines = (curr or "").splitlines(keepends=True)

            diff_lines = list(
                difflib.unified_diff(
                    orig_lines,
                    curr_lines,
                    fromfile=f"a/{rel}",
                    tofile=f"b/{rel}",
                )
            )
            added = sum(1 for ln in diff_lines if ln.startswith("+") and not ln.startswith("+++"))
            removed = sum(1 for ln in diff_lines if ln.startswith("-") and not ln.startswith("---"))
            out.append(
                {
                    "path": rel,
                    "status": status,
                    "added_lines": added,
                    "removed_lines": removed,
                    "edit_count": int(meta.get("edit_count", 1)),
                    "last_modified_at": float(meta.get("last_modified_at", 0.0)),
                    "diff": "".join(diff_lines),
                }
            )
        out.sort(key=lambda item: -item["last_modified_at"])
        return out

    def get_workspace_change_diff(self, rel_path: str) -> dict[str, Any]:
        root = Path(self.project_dir).expanduser().resolve()
        target = _resolve_workspace_path(root, rel_path)
        rel = _rel_display(target, root)
        for item in self.list_workspace_changes():
            if item["path"] == rel:
                return item
        raise FileNotFoundError(f"No tracked AI change for {rel}")

    def revert_workspace_change(self, rel_path: str) -> dict[str, Any]:
        """将单个由 AI 修改或新建的文件回滚到本会话首次改动前的状态。"""
        root = Path(self.project_dir).expanduser().resolve()
        target = _resolve_workspace_path(root, rel_path)
        rel = _rel_display(target, root)
        with self._changes_lock:
            meta = self._file_baselines.pop(rel, None)
        if meta is None:
            raise FileNotFoundError(f"No tracked AI change to revert for {rel}")

        existed = bool(meta.get("existed", False))
        orig = meta.get("original_content")
        if existed:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(str(orig or ""), encoding="utf-8")
            action_taken = "restored"
        else:
            if target.is_file():
                target.unlink()
            action_taken = "deleted"

        remaining = self.list_workspace_changes()
        self._emit("workspace_changes_updated", {"count": len(remaining)})
        return {
            "reverted": True,
            "path": rel,
            "action_taken": action_taken,
            "remaining_count": len(remaining),
        }

    def revert_all_workspace_changes(self) -> dict[str, Any]:
        """回滚本会话内 AI 对工作区的全部文件修改。"""
        with self._changes_lock:
            paths = list(self._file_baselines.keys())
        reverted_paths: list[str] = []
        for rel in paths:
            res = self.revert_workspace_change(rel)
            reverted_paths.append(res["path"])
        return {
            "reverted": True,
            "reverted_paths": reverted_paths,
            "count": len(reverted_paths),
            "remaining_count": 0,
        }

    def compact_history(self) -> dict[str, Any]:
        """压缩历史对话以释放上下文窗口，保留最近 4 条消息。"""
        if len(self.messages) <= 4:
            return {
                "compacted": False,
                "previous_count": len(self.messages),
                "message_count": len(self.messages),
            }

        older = self.messages[:-4]
        recent = self.messages[-4:]
        digest_lines: list[str] = []
        for idx, m in enumerate(older, 1):
            role = m.get("role", "unknown")
            if role == "tool":
                tname = m.get("name", "tool")
                snippet = str(m.get("content", ""))[:120].replace("\n", " ")
                digest_lines.append(f"{idx}. [tool:{tname}] {snippet}")
            elif role == "assistant":
                tcs = [tc.get("name") for tc in m.get("tool_calls", []) if isinstance(tc, dict)]
                txt = str(m.get("content", ""))[:140].replace("\n", " ")
                tc_part = f" calls={tcs}" if tcs else ""
                digest_lines.append(f"{idx}. [assistant]{tc_part} {txt}")
            else:
                txt = str(m.get("content", ""))[:140].replace("\n", " ")
                digest_lines.append(f"{idx}. [{role}] {txt}")

        digest_msg = {
            "role": "user",
            "content": "[Compacted conversation digest]\n" + "\n".join(digest_lines),
        }
        prev_count = len(self.messages)
        self.messages = [digest_msg, *recent]
        self._append_jsonl("message", {"role": "system", "content": f"Compacted {prev_count} -> {len(self.messages)}"})
        return {
            "compacted": True,
            "previous_count": prev_count,
            "message_count": len(self.messages),
        }

    def _handle_meta_command(self, cmd: str, args: str) -> TurnResult:
        if cmd == "status":
            card, _ = build_hardware_status_card(
                self.project_dir,
                probe_manager=self.probe_manager,
                rtt_collector=self.rtt_collector,
                uart_collector=self.uart_collector,
                safety_guard=self.safety_guard,
                profile=self._refresh_profile(),
            )
            return TurnResult(text=card)
        if cmd == "audit":
            entries = self.safety_guard.recent_audit(limit=20)
            if not entries:
                return TurnResult(text="No safety audit entries recorded yet.")
            lines = ["Recent hardware safety audit entries:"]
            for e in entries:
                flag = "ALLOW" if e.allowed else "BLOCK"
                lines.append(f"  #{e.seq} [{flag}/{e.level}] {e.operation}: {e.target} ({e.detail})")
            return TurnResult(text="\n".join(lines))
        if cmd == "compact":
            res = self.compact_history()
            return TurnResult(
                text=f"Compacted history: {res['previous_count']} -> {res['message_count']} messages."
            )
        if cmd == "clear":
            self.messages.clear()
            return TurnResult(text="Conversation history cleared.")
        if cmd == "sessions":
            items = list_sessions(self.project_dir)
            if not items:
                return TurnResult(text="No saved sessions found.")
            lines = [f"Saved sessions in {self.project_dir}:"]
            for item in items[:20]:
                lines.append(
                    f"  - {item['session_id']} ({item['message_count']} msgs) {item['preview']!r}"
                )
            return TurnResult(text="\n".join(lines))
        if cmd == "help":
            return TurnResult(text=format_slash_help())
        if cmd in ("exit", "quit"):
            return TurnResult(text="Bye.", aborted=True)
        return TurnResult(text=f"Unsupported meta command: /{cmd}")

    def _provider_supports_reasoning_delta(self, provider: LlmProvider) -> bool:
        cached = getattr(self, "_cached_reasoning_cap", None)
        if cached is not None and cached[0] is provider:
            return bool(cached[1])
        supports = False
        try:
            sig = inspect.signature(provider.complete)
            for name, param in sig.parameters.items():
                if name == "on_reasoning_delta" or param.kind == inspect.Parameter.VAR_KEYWORD:
                    supports = True
                    break
        except (TypeError, ValueError):
            supports = False
        self._cached_reasoning_cap = (provider, supports)
        return supports

    def request_cancel(self) -> None:
        """请求取消当前正在执行的对话轮次并立即中止进行中的 HTTP 请求。"""
        self._cancel_event.set()
        abort_fn = getattr(self.provider, "abort_active_request", None)
        if callable(abort_fn):
            try:
                abort_fn()
            except Exception:
                pass

    def run_turn(
        self,
        user_input: str,
        *,
        attachments: list[dict[str, Any]] | None = None,
        approver: Callable[[ApprovalRequest], ApprovalDecision] | None = None,
    ) -> TurnResult:
        """执行单轮用户输入（支持斜杠命令、多模态图片附件、`@` 上下文引用、多轮 ReAct 与 HITL 互锁）。"""
        with self._turn_lock:
            self._cancel_event.clear()
            norm_atts = self._normalize_attachments(attachments)
            effective_input = user_input if user_input.strip() else ("Please analyze the attached image(s)." if norm_atts else user_input)
            slash = expand_slash_command(effective_input)
            self._emit(
                "turn_started",
                {"input": effective_input, "kind": slash.kind, "command": slash.command, "attachments_count": len(norm_atts)},
            )

            if slash.kind == "unknown":
                res = TurnResult(text=slash.error or "Unknown command", error=slash.error)
                self._emit("turn_completed", res.to_dict())
                return res

            if slash.is_local_meta and slash.meta_action is not None:
                res = self._handle_meta_command(slash.meta_action, slash.args)
                self._emit("turn_completed", res.to_dict())
                return res

            self._refresh_profile()
            status_card, _ = build_hardware_status_card(
                self.project_dir,
                probe_manager=self.probe_manager,
                rtt_collector=self.rtt_collector,
                uart_collector=self.uart_collector,
                safety_guard=self.safety_guard,
                profile=self.profile,
            )
            playbook_prompt = slash.expanded_prompt if slash.kind == "playbook" else None
            system_prompt = build_system_prompt(status_card, playbook_prompt=playbook_prompt)

            user_content = effective_input.strip() if slash.kind == "playbook" else (slash.expanded_prompt or effective_input)
            mentions_block = self._expand_context_mentions(effective_input)
            if mentions_block:
                user_content = f"{user_content}\n\n{mentions_block}" if user_content else mentions_block
            user_msg: dict[str, Any] = {"role": "user", "content": user_content}
            if norm_atts:
                user_msg["attachments"] = norm_atts
            self._record_message(user_msg)

            llm_tools = self.registry.to_llm_schemas()
            steps = 0
            tool_calls_executed = 0
            denied_tools: list[str] = []
            total_usage: dict[str, int] = {}
            final_text = ""

            cancelled = False
            while steps < self.max_steps:
                if self._cancel_event.is_set():
                    cancelled = True
                    break
                steps += 1
                self._emit("llm_request", {"step": steps, "provider": self.provider.provider_name, "model": self.provider.model})

                partial_deltas: list[str] = []
                partial_reasoning: list[str] = []

                def _on_reasoning_delta(
                    delta: str,
                    _step: int = steps,
                    _buf: list[str] = partial_reasoning,
                ) -> None:
                    if self._cancel_event.is_set():
                        raise _TurnCancelled()
                    _buf.append(delta)
                    self._emit("reasoning_delta", {"step": _step, "delta": delta})

                def _on_text_delta(delta: str, _step: int = steps, _buf: list[str] = partial_deltas) -> None:
                    if self._cancel_event.is_set():
                        raise _TurnCancelled()
                    _buf.append(delta)
                    self._emit("text_delta", {"step": _step, "delta": delta})

                try:
                    complete_kwargs: dict[str, Any] = {
                        "system": system_prompt,
                        "tools": llm_tools,
                        "on_text_delta": _on_text_delta,
                    }
                    if self._provider_supports_reasoning_delta(self.provider):
                        complete_kwargs["on_reasoning_delta"] = _on_reasoning_delta
                    resp = self.provider.complete(
                        self.messages,
                        **complete_kwargs,
                    )
                except _TurnCancelled:
                    if partial_deltas or partial_reasoning:
                        final_text = "".join(partial_deltas)
                        cancel_msg: dict[str, Any] = {"role": "assistant", "content": final_text}
                        if partial_reasoning:
                            cancel_msg["reasoning"] = "".join(partial_reasoning)
                        self._record_message(cancel_msg)
                    cancelled = True
                    break
                except LlmError as exc:
                    if self._cancel_event.is_set():
                        if partial_deltas or partial_reasoning:
                            final_text = "".join(partial_deltas)
                            cancel_msg = {"role": "assistant", "content": final_text}
                            if partial_reasoning:
                                cancel_msg["reasoning"] = "".join(partial_reasoning)
                            self._record_message(cancel_msg)
                        cancelled = True
                        break
                    res = TurnResult(
                        text=final_text,
                        steps=steps,
                        tool_calls_executed=tool_calls_executed,
                        denied_tools=denied_tools,
                        error=str(exc),
                        usage=total_usage,
                    )
                    self._emit("turn_error", {"error": str(exc)})
                    return res

                for k, v in (resp.usage or {}).items():
                    if isinstance(v, int):
                        total_usage[k] = total_usage.get(k, 0) + v

                if self._cancel_event.is_set():
                    reasoning_val = getattr(resp, "reasoning", "") or "".join(partial_reasoning)
                    reasoning_blocks_val = getattr(resp, "reasoning_blocks", None) or []
                    if resp.text or reasoning_val or reasoning_blocks_val:
                        final_text = resp.text or ""
                        cancel_msg = {"role": "assistant", "content": final_text}
                        if reasoning_val:
                            cancel_msg["reasoning"] = reasoning_val
                        if reasoning_blocks_val:
                            cancel_msg["reasoning_blocks"] = [dict(b) for b in reasoning_blocks_val]
                        self._record_message(cancel_msg)
                    cancelled = True
                    break

                assistant_msg: dict[str, Any] = {"role": "assistant", "content": resp.text or ""}
                if resp.tool_calls:
                    assistant_msg["tool_calls"] = [tc.to_dict() for tc in resp.tool_calls]
                reasoning_val = getattr(resp, "reasoning", "") or "".join(partial_reasoning)
                if reasoning_val:
                    assistant_msg["reasoning"] = reasoning_val
                reasoning_blocks_val = getattr(resp, "reasoning_blocks", None) or []
                if reasoning_blocks_val:
                    assistant_msg["reasoning_blocks"] = [dict(b) for b in reasoning_blocks_val]
                self._record_message(assistant_msg)
                final_text = resp.text or ""

                if not resp.tool_calls:
                    res = TurnResult(
                        text=final_text,
                        steps=steps,
                        tool_calls_executed=tool_calls_executed,
                        denied_tools=denied_tools,
                        usage=total_usage,
                    )
                    self._emit("turn_completed", res.to_dict())
                    return res

                for tc in resp.tool_calls:
                    if self._cancel_event.is_set():
                        cancelled = True
                        break
                    self._emit("tool_call", {"step": steps, "id": tc.id, "name": tc.name, "arguments": tc.arguments})
                    spec = self.registry.get(tc.name)
                    if spec is None:
                        err_payload = json.dumps({"error": f"Unknown tool: {tc.name}"}, ensure_ascii=False)
                        self._emit("tool_result", {"id": tc.id, "name": tc.name, "ok": False, "error": f"Unknown tool: {tc.name}"})
                        self._record_message({"role": "tool", "tool_call_id": tc.id, "name": tc.name, "content": err_payload})
                        continue

                    def _wrapped_approver(req: ApprovalRequest) -> ApprovalDecision:
                        self._emit("approval_required", req.to_dict())
                        if approver is None:
                            dec = ApprovalDecision(approved=False, scope="deny", reason="No interactive approver")
                        else:
                            dec = approver(req)
                        self._emit("approval_resolved", {"request_id": req.request_id, **dec.to_dict()})
                        return dec

                    outcome: InterlockOutcome = self.interlock.authorize(
                        spec.name,
                        spec.risk_level,
                        tc.arguments,
                        project_dir=self.project_dir,
                        profile=self.profile,
                        approver=_wrapped_approver if approver is not None else None,
                    )

                    if not outcome.allowed:
                        denied_tools.append(spec.name)
                        if outcome.request is not None and approver is None:
                            self._emit("approval_required", outcome.request.to_dict())
                        deny_payload = json.dumps(
                            {
                                "allowed": False,
                                "hard_denied": outcome.hard_denied,
                                "error": outcome.reason,
                            },
                            ensure_ascii=False,
                        )
                        self._emit(
                            "tool_result",
                            {
                                "id": tc.id,
                                "name": tc.name,
                                "ok": False,
                                "denied": True,
                                "hard_denied": outcome.hard_denied,
                                "error": outcome.reason,
                            },
                        )
                        self._record_message(
                            {"role": "tool", "tool_call_id": tc.id, "name": tc.name, "content": deny_payload}
                        )
                        continue

                    confirmed_flag = bool(
                        outcome.decision is not None and outcome.decision.approved and outcome.decision.scope != "deny"
                    )
                    ctx = ToolContext(
                        project_dir=self.project_dir,
                        probe_manager=self.probe_manager,
                        rtt_collector=self.rtt_collector,
                        uart_collector=self.uart_collector,
                        safety_guard=self.safety_guard,
                        confirmed_by_interlock=confirmed_flag,
                        profile=self._refresh_profile(),
                    )
                    pending_baseline: dict[str, Any] | None = None
                    if spec.name in ("edit_file", "write_file") and "path" in tc.arguments:
                        pending_baseline = self._capture_pre_edit_baseline(str(tc.arguments["path"]))
                    try:
                        raw_result = spec.handler(tc.arguments, ctx)
                        tool_calls_executed += 1
                        serialized = _truncate_tool_output(json.dumps(raw_result, ensure_ascii=False))
                        ok_flag = "error" not in raw_result
                        if pending_baseline is not None and ok_flag and raw_result.get("success", True):
                            self._commit_edit_baseline(pending_baseline, spec.name)
                    except Exception as exc:
                        raw_result = {"error": f"{type(exc).__name__}: {exc}"}
                        serialized = json.dumps(raw_result, ensure_ascii=False)
                        ok_flag = False

                    self._emit(
                        "tool_result",
                        {
                            "id": tc.id,
                            "name": tc.name,
                            "ok": ok_flag,
                            "result": raw_result if len(serialized) <= 4096 else {"summary": "truncated"},
                        },
                    )
                    self._record_message(
                        {"role": "tool", "tool_call_id": tc.id, "name": tc.name, "content": serialized}
                    )

                if cancelled or self._cancel_event.is_set():
                    cancelled = True
                    break

            if cancelled:
                res = TurnResult(
                    text=final_text,
                    steps=steps,
                    tool_calls_executed=tool_calls_executed,
                    denied_tools=denied_tools,
                    aborted=True,
                    error=None,
                    usage=total_usage,
                )
                self._emit("turn_completed", {**res.to_dict(), "cancelled": True})
                return res

            res = TurnResult(
                text=final_text,
                steps=steps,
                tool_calls_executed=tool_calls_executed,
                denied_tools=denied_tools,
                error=f"Reached max_steps limit ({self.max_steps})",
                usage=total_usage,
            )
            self._emit("turn_completed", res.to_dict())
            return res

    def get_hardware_snapshot(self, watch_exprs: list[str] | None = None) -> dict[str, Any]:
        """零 LLM Token 开销获取当前完整硬件实时遥测快照（供 TUI 状态栏与桌面工作台使用）。"""
        prof = self._refresh_profile()
        card_md, telemetry = build_hardware_status_card(
            self.project_dir,
            probe_manager=self.probe_manager,
            rtt_collector=self.rtt_collector,
            uart_collector=self.uart_collector,
            safety_guard=self.safety_guard,
            profile=prof,
        )

        rtt_res, rtt_st = self.rtt_collector.read(tail_lines=30, auto_start=False)
        uart_res, uart_st = self.uart_collector.read(tail_lines=30, auto_start=False)

        watch_values: dict[str, Any] = {}
        rtos_snapshot: dict[str, Any] | None = None
        elf_path = prof.paths.elf_path if prof else None

        rtos_kind: str | None = None
        if elf_path:
            try:
                ep = Path(elf_path)
                if ep.is_file():
                    ep_key = str(ep.resolve())
                    st = ep.stat()
                    mtime_ns = int(st.st_mtime_ns)
                    elf_art = telemetry.setdefault("artifacts", {}).setdefault("elf", {})
                    if isinstance(elf_art, dict):
                        elf_art["mtime_ns"] = mtime_ns
                        elf_art["size_bytes"] = int(st.st_size)
                        elf_art["stale"] = bool(
                            self._last_flashed_elf is not None
                            and self._last_flashed_elf[0] == ep_key
                            and self._last_flashed_elf[1] != mtime_ns
                        )
                    if (
                        self._rtos_detect_cache is not None
                        and self._rtos_detect_cache[0] == ep_key
                        and self._rtos_detect_cache[1] == mtime_ns
                    ):
                        rtos_kind = self._rtos_detect_cache[2]
                    else:
                        rtos_kind = detect_rtos(ep)
                        self._rtos_detect_cache = (ep_key, mtime_ns, rtos_kind)
            except Exception:
                rtos_kind = None

        try:
            with self.probe_manager.session_if_connected() as probe:
                if probe is not None:
                    # 非侵入式 SCB 异常轻量轮询：绝不 halt 运行中的 MCU
                    try:
                        icsr = int(probe.read_u32(SCB_ICSR, 1)[0])
                        cfsr = int(probe.read_u32(SCB_CFSR, 1)[0])
                        hfsr = int(probe.read_u32(SCB_HFSR, 1)[0])
                        ipsr = icsr & 0x1FF
                        fault_active = (ipsr in (3, 4, 5, 6, 7)) or (cfsr != 0) or ((hfsr & 0x40000002) != 0)
                        probe_tel = telemetry.setdefault("probe", {})
                        if isinstance(probe_tel, dict):
                            probe_tel["fault_active"] = bool(fault_active)
                            probe_tel["ipsr"] = ipsr
                            probe_tel["exception_name"] = decode_exception_name(ipsr)
                    except Exception:
                        pass

                if probe is not None and elf_path and Path(elf_path).is_file():
                    if watch_exprs:
                        for expr in watch_exprs:
                            try:
                                val = read_variable(probe, elf_path, expr)
                                watch_values[expr] = val.to_dict()
                            except Exception as exc:
                                watch_values[expr] = {"error": str(exc)}
                    if rtos_kind is not None:
                        try:
                            rtos_snapshot = inspect_rtos(probe, elf_path, rtos=rtos_kind).to_dict()
                            rtos_snapshot["probe_connected"] = True
                        except Exception as exc:
                            rtos_snapshot = {
                                "rtos": rtos_kind,
                                "elf_path": str(elf_path),
                                "probe_connected": True,
                                "error": str(exc),
                            }
                else:
                    if watch_exprs:
                        for expr in watch_exprs:
                            watch_values[expr] = {"error": "Probe disconnected or ELF unavailable"}
                    if rtos_kind is not None and elf_path:
                        rtos_snapshot = {
                            "rtos": rtos_kind,
                            "elf_path": str(elf_path),
                            "probe_connected": False,
                            "elf_mismatch": False,
                            "tasks": [],
                            "hazards": [],
                        }
        except Exception as exc:
            telemetry["probe_snapshot_error"] = str(exc)

        return {
            "session_id": self.session_id,
            "provider": self.provider.provider_name,
            "model": self.provider.model,
            "interlock_mode": self.interlock.mode,
            "status_card": card_md,
            "telemetry": telemetry,
            "logs": {
                "rtt": {"status": rtt_st.to_dict(), **rtt_res.to_dict()},
                "uart": {"status": uart_st.to_dict(), **uart_res.to_dict()},
            },
            "watch": watch_values,
            "rtos": rtos_snapshot,
            "audit": [e.to_dict() for e in self.safety_guard.recent_audit(limit=15)],
        }
