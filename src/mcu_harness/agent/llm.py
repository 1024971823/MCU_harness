"""纯标准库多厂商大模型路由层（OpenAI 兼容 / Anthropic / Gemini / 自定义 API / Mock）。

职责：
    1. 定义统一的 `ToolCall`、`LlmResponse`、`LlmError` 与 `LlmProvider` 抽象接口。
    2. 实现 4 个纯标准库（`urllib.request`）Provider：
       - `OpenAICompatProvider`：支持 openai / deepseek / qwen / openrouter / ollama / vllm / custom (openai 格式)，
         同时支持普通 JSON 响应与 `on_text_delta` 触发时的 SSE 流式解析及分片 `tool_calls` 拼装。
       - `AnthropicProvider`：适配 `/v1/messages`、`input_schema`、`tool_use` 与 `tool_result`。
       - `GeminiProvider`：适配 `/v1beta/models/<model>:generateContent`、`systemInstruction`、
         `functionDeclarations`、`functionCall` 与 `functionResponse`。
       - `MockLlmProvider`：支持预设响应序列或回调函数，记录 `call_history` 供单测与演示使用。
    3. `create_provider()` 按「显式参数 > 工程 mcu-harness.toml [agent] > 用户 ~/.config/mcu-harness/agent.toml [agent]
       > 环境变量 MCU_AGENT_* > 厂商默认配置」解析并实例化 Provider；支持 `custom` 第三方自定义 API、
       `api_format`（openai/anthropic/gemini）与自定义 `extra_headers`。
    4. `list_provider_models()` 支持向第三方 API 端点查询可用模型列表。
"""

from __future__ import annotations

import contextlib
import json
import os
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from abc import ABC, abstractmethod
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

try:
    import tomllib  # Python 3.11+
except ModuleNotFoundError:  # pragma: no cover
    import tomli as tomllib  # type: ignore[no-redef]


class LlmError(RuntimeError):
    """大模型调用、配置解析或响应解析异常。"""


@dataclass(frozen=True)
class ToolCall:
    id: str
    name: str
    arguments: dict[str, Any]

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "arguments": dict(self.arguments),
        }


@dataclass
class LlmResponse:
    text: str = ""
    tool_calls: list[ToolCall] = field(default_factory=list)
    finish_reason: str = "stop"
    usage: dict[str, int] = field(default_factory=dict)
    model: str = ""
    provider: str = ""
    reasoning: str = ""
    reasoning_blocks: list[dict[str, Any]] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "text": self.text,
            "tool_calls": [tc.to_dict() for tc in self.tool_calls],
            "finish_reason": self.finish_reason,
            "usage": dict(self.usage),
            "model": self.model,
            "provider": self.provider,
            "reasoning": self.reasoning,
            "reasoning_blocks": [dict(b) for b in self.reasoning_blocks],
        }


_PROVIDER_ABORT_LOCK = threading.Lock()


class LlmProvider(ABC):
    """统一大模型调用抽象基类。"""

    provider_name: str
    model: str
    configured: bool = True
    reasoning_effort: str = "auto"
    thinking_budget: int = 0

    def _get_active_responses(self) -> set[Any]:
        with _PROVIDER_ABORT_LOCK:
            active = self.__dict__.get("_active_responses")
            if active is None:
                active = set()
                self.__dict__["_active_responses"] = active
            return active

    @contextlib.contextmanager
    def _track_response(self, resp: Any):
        active = self._get_active_responses()
        with _PROVIDER_ABORT_LOCK:
            active.add(resp)
        try:
            yield resp
        finally:
            with _PROVIDER_ABORT_LOCK:
                active.discard(resp)

    def abort_active_request(self) -> int:
        """强制关闭当前进行中的 HTTP 响应与底层套接字，使阻塞请求立即中断。"""
        with _PROVIDER_ABORT_LOCK:
            targets = list(self.__dict__.get("_active_responses") or ())
        for resp in targets:
            try:
                raw_fp = getattr(resp, "fp", None)
                raw_io = getattr(raw_fp, "raw", None)
                raw_sock = getattr(raw_io, "_sock", None)
                if raw_sock is not None:
                    try:
                        raw_sock.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
                    try:
                        raw_sock.close()
                    except OSError:
                        pass
            except Exception:
                pass
            try:
                resp.close()
            except Exception:
                pass
        return len(targets)

    @abstractmethod
    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        """执行一次补全请求并返回统一格式的 `LlmResponse`。"""


# ---------------------------------------------------------------------------
# 内部消息与工具 Schema 规范化辅助函数
# ---------------------------------------------------------------------------


def _extract_tool_call_fields(tc: ToolCall | dict[str, Any], fallback_id: str) -> tuple[str, str, dict[str, Any]]:
    if isinstance(tc, ToolCall):
        return tc.id or fallback_id, tc.name, dict(tc.arguments)
    tc_id = str(tc.get("id") or fallback_id)
    name = str(tc.get("name") or "")
    raw_args = tc.get("arguments")
    if raw_args is None:
        args: dict[str, Any] = {}
    elif isinstance(raw_args, dict):
        args = dict(raw_args)
    elif isinstance(raw_args, str):
        try:
            parsed = json.loads(raw_args) if raw_args.strip() else {}
        except json.JSONDecodeError:
            parsed = {}
        args = parsed if isinstance(parsed, dict) else {"raw": parsed}
    else:
        args = {"value": raw_args}
    return tc_id, name, args


def _normalize_tool_schema(tool: dict[str, Any]) -> dict[str, Any]:
    if "function" in tool and isinstance(tool["function"], dict):
        fn = tool["function"]
        return {
            "name": str(fn.get("name") or ""),
            "description": str(fn.get("description") or ""),
            "parameters": dict(fn.get("parameters") or {"type": "object", "properties": {}}),
        }
    return {
        "name": str(tool.get("name") or ""),
        "description": str(tool.get("description") or ""),
        "parameters": dict(tool.get("parameters") or {"type": "object", "properties": {}}),
    }


def _stringify_tool_content(content: Any) -> str:
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    return json.dumps(content, ensure_ascii=False)


def _normalize_user_attachments(msg: dict[str, Any]) -> list[dict[str, str]]:
    """提取用户消息中的图片附件列表，规范化 `mime_type` 与纯 `data_base64`（最多 4 张）。"""
    raw = msg.get("attachments")
    if not isinstance(raw, list) or not raw:
        return []
    out: list[dict[str, str]] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        b64 = str(item.get("data_base64") or item.get("base64") or "").strip()
        if not b64:
            continue
        mime = str(item.get("mime_type") or "image/png").strip() or "image/png"
        if b64.startswith("data:") and ";base64," in b64:
            header, payload = b64.split(";base64,", 1)
            maybe_mime = header[5:].strip()
            if maybe_mime:
                mime = maybe_mime
            b64 = payload.strip()
        if not b64:
            continue
        out.append(
            {
                "name": str(item.get("name") or f"image_{len(out) + 1}.png"),
                "mime_type": mime,
                "data_base64": b64,
            }
        )
        if len(out) >= 4:
            break
    return out


def _safe_int_dict(raw: Any) -> dict[str, int]:
    if not isinstance(raw, dict):
        return {}
    out: dict[str, int] = {}
    for k, v in raw.items():
        if isinstance(v, bool):
            continue
        if isinstance(v, (int, float)):
            out[str(k)] = int(v)
    return out


def _parse_json_arguments(raw_args: Any, *, provider_name: str, tool_name: str) -> dict[str, Any]:
    if raw_args is None:
        return {}
    if isinstance(raw_args, dict):
        return dict(raw_args)
    if isinstance(raw_args, str):
        stripped = raw_args.strip()
        if not stripped:
            return {}
        try:
            parsed = json.loads(stripped)
        except json.JSONDecodeError as exc:
            raise LlmError(
                f"{provider_name} returned invalid JSON arguments for tool {tool_name!r}: {exc} ({stripped[:200]})"
            ) from exc
        if not isinstance(parsed, dict):
            raise LlmError(
                f"{provider_name} returned non-object JSON arguments for tool {tool_name!r}: {type(parsed).__name__}"
            )
        return parsed
    raise LlmError(f"{provider_name} returned unsupported tool arguments type: {type(raw_args).__name__}")


def _http_post_json(
    url: str,
    payload: dict[str, Any],
    headers: dict[str, str],
    *,
    timeout_s: float,
    provider_name: str,
    track_response: Callable[[Any], Any] | None = None,
) -> dict[str, Any]:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            ctx = track_response(resp) if track_response is not None else contextlib.nullcontext(resp)
            with ctx:
                raw = resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        err_body = ""
        try:
            err_body = exc.read().decode("utf-8", errors="replace").strip()
        except Exception:
            pass
        detail = err_body or str(exc.reason)
        raise LlmError(f"{provider_name} HTTP {exc.code} from {url}: {detail}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise LlmError(f"{provider_name} request failed ({url}): {exc}") from exc

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise LlmError(f"{provider_name} returned invalid JSON response: {exc} ({raw[:200]})") from exc
    if not isinstance(parsed, dict):
        raise LlmError(f"{provider_name} returned non-object JSON response: {type(parsed).__name__}")
    return parsed


def _http_get_json(
    url: str,
    headers: dict[str, str],
    *,
    timeout_s: float,
    provider_name: str,
) -> Any:
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        err_body = ""
        try:
            err_body = exc.read().decode("utf-8", errors="replace").strip()
        except Exception:
            pass
        detail = err_body or str(exc.reason)
        raise LlmError(f"{provider_name} HTTP {exc.code} from {url}: {detail}") from exc
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise LlmError(f"{provider_name} GET request failed ({url}): {exc}") from exc

    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise LlmError(f"{provider_name} returned invalid JSON response: {exc} ({raw[:200]})") from exc


VALID_API_FORMATS: tuple[str, ...] = ("openai", "openai_responses", "anthropic", "gemini")
VALID_REASONING_EFFORTS: tuple[str, ...] = ("auto", "off", "low", "medium", "high")

_ANTHROPIC_EFFORT_BUDGETS: dict[str, int] = {"low": 2048, "medium": 8192, "high": 16384}
_GEMINI_EFFORT_BUDGETS: dict[str, int] = {"off": 0, "low": 1024, "medium": 4096, "high": 12288}
_GEMINI3_EFFORT_LEVELS: dict[str, str] = {
    "off": "minimal",
    "low": "low",
    "medium": "medium",
    "high": "high",
}


def _normalize_reasoning_effort(value: Any) -> str:
    """将思考强度参数规范化为 `auto | off | low | medium | high`。"""
    s = str(value or "").strip().lower()
    if not s or s in ("auto", "default"):
        return "auto"
    if s in ("off", "none", "disabled", "false", "0"):
        return "off"
    if s in ("low", "minimal", "min"):
        return "low"
    if s in ("medium", "med", "mid"):
        return "medium"
    if s in ("high", "xhigh", "max"):
        return "high"
    return "auto"


def _normalize_api_format(raw: str | None) -> str:
    s = str(raw or "").strip().lower()
    if not s:
        return "openai"
    if s in ("responses", "openai_responses", "openai-responses"):
        return "openai_responses"
    return s


def _normalize_extra_headers(raw: Any) -> dict[str, str]:
    """将 dict / JSON 字符串 / `Key: Value` 多行文本规范化为 HTTP 头字典。"""
    if raw is None:
        return {}
    if isinstance(raw, dict):
        items = list(raw.items())
    elif isinstance(raw, str):
        text = raw.strip()
        if not text:
            return {}
        if text.startswith("{"):
            try:
                parsed = json.loads(text)
            except json.JSONDecodeError as exc:
                raise LlmError(f"Invalid JSON in extra_headers: {exc}") from exc
            if not isinstance(parsed, dict):
                raise LlmError("extra_headers JSON must be an object")
            items = list(parsed.items())
        else:
            items = []
            for raw_line in text.splitlines():
                line = raw_line.strip()
                if not line or line.startswith("#"):
                    continue
                if ":" in line:
                    k, v = line.split(":", 1)
                elif "=" in line:
                    k, v = line.split("=", 1)
                else:
                    raise LlmError(f"Invalid header line {line!r}; expected 'Key: Value'")
                items.append((k, v))
    else:
        raise LlmError(f"Unsupported extra_headers type: {type(raw).__name__}")

    out: dict[str, str] = {}
    for k, v in items:
        key = str(k).strip()
        val = str(v).strip()
        if not key:
            raise LlmError("Custom HTTP header name cannot be empty")
        if any(ch in key for ch in ("\r", "\n", "\x00")) or any(ch in val for ch in ("\r", "\n", "\x00")):
            raise LlmError(f"Invalid control character in HTTP header {key!r}")
        out[key] = val
    return out


def _merge_headers(base: dict[str, str], extra: dict[str, str] | None) -> dict[str, str]:
    """按大小写不敏感的键合并请求头，`extra` 覆盖同名内置头。"""
    merged = dict(base)
    if not extra:
        return merged
    lower_map = {k.lower(): k for k in merged}
    for k, v in extra.items():
        existing_key = lower_map.get(k.lower())
        if existing_key is not None and existing_key != k:
            del merged[existing_key]
        merged[k] = v
        lower_map[k.lower()] = k
    return merged


def _validate_http_base_url(url: str | None, *, provider_name: str) -> str:
    cleaned = str(url or "").strip().rstrip("/")
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise LlmError(
            f"Provider {provider_name!r} requires a valid http(s):// base_url "
            "(set --base-url, MCU_AGENT_BASE_URL, or [agent].base_url)"
        )
    return cleaned


# ---------------------------------------------------------------------------
# 1. OpenAICompatProvider
# ---------------------------------------------------------------------------


OPENAI_COMPAT_PRESETS: dict[str, dict[str, Any]] = {
    "openai": {
        "base_url": "https://api.openai.com/v1",
        "api_key_env": "OPENAI_API_KEY",
        "default_model": "gpt-4o",
        "require_key": True,
    },
    "deepseek": {
        "base_url": "https://api.deepseek.com/v1",
        "api_key_env": "DEEPSEEK_API_KEY",
        "default_model": "deepseek-chat",
        "require_key": True,
    },
    "qwen": {
        "base_url": "https://dashscope.aliyuncs.com/compatible-mode/v1",
        "api_key_env": "DASHSCOPE_API_KEY",
        "default_model": "qwen-plus",
        "require_key": True,
    },
    "openrouter": {
        "base_url": "https://openrouter.ai/api/v1",
        "api_key_env": "OPENROUTER_API_KEY",
        "default_model": "anthropic/claude-3.7-sonnet",
        "require_key": True,
    },
    "ollama": {
        "base_url": "http://127.0.0.1:11434/v1",
        "api_key_env": "OLLAMA_API_KEY",
        "default_model": "qwen2.5-coder:14b",
        "require_key": False,
    },
    "vllm": {
        "base_url": "http://127.0.0.1:8000/v1",
        "api_key_env": "VLLM_API_KEY",
        "default_model": "default",
        "require_key": False,
    },
}


class _ThinkTagSplitter:
    """将文本流中的 `<think>...</think>` 剥离并路由到推理回调，支持标签跨分片边界切分。"""

    _OPEN_TAG = "<think>"
    _CLOSE_TAG = "</think>"

    def __init__(
        self,
        *,
        on_text: Callable[[str], None] | None = None,
        on_reasoning: Callable[[str], None] | None = None,
    ) -> None:
        self._on_text = on_text
        self._on_reasoning = on_reasoning
        self._in_think = False
        self._buf = ""
        self.text_parts: list[str] = []
        self.reasoning_parts: list[str] = []

    def _emit_text(self, chunk: str) -> None:
        if not chunk:
            return
        self.text_parts.append(chunk)
        if self._on_text is not None:
            self._on_text(chunk)

    def _emit_reasoning(self, chunk: str) -> None:
        if not chunk:
            return
        self.reasoning_parts.append(chunk)
        if self._on_reasoning is not None:
            self._on_reasoning(chunk)

    @staticmethod
    def _trailing_prefix_len(buf: str, tag: str) -> int:
        max_k = min(len(buf), len(tag) - 1)
        for k in range(max_k, 0, -1):
            if buf.endswith(tag[:k]):
                return k
        return 0

    def feed(self, chunk: str) -> None:
        if not chunk:
            return
        self._buf += chunk
        while self._buf:
            if not self._in_think:
                idx = self._buf.find(self._OPEN_TAG)
                if idx != -1:
                    self._emit_text(self._buf[:idx])
                    self._buf = self._buf[idx + len(self._OPEN_TAG) :]
                    self._in_think = True
                    continue
                hold = self._trailing_prefix_len(self._buf, self._OPEN_TAG)
                emit_len = len(self._buf) - hold
                if emit_len > 0:
                    self._emit_text(self._buf[:emit_len])
                    self._buf = self._buf[emit_len:]
                break
            else:
                idx = self._buf.find(self._CLOSE_TAG)
                if idx != -1:
                    self._emit_reasoning(self._buf[:idx])
                    self._buf = self._buf[idx + len(self._CLOSE_TAG) :]
                    self._in_think = False
                    continue
                hold = self._trailing_prefix_len(self._buf, self._CLOSE_TAG)
                emit_len = len(self._buf) - hold
                if emit_len > 0:
                    self._emit_reasoning(self._buf[:emit_len])
                    self._buf = self._buf[emit_len:]
                break

    def finish(self) -> None:
        if not self._buf:
            return
        if self._in_think:
            self._emit_reasoning(self._buf)
        else:
            self._emit_text(self._buf)
        self._buf = ""

    @property
    def text(self) -> str:
        return "".join(self.text_parts)

    @property
    def reasoning(self) -> str:
        return "".join(self.reasoning_parts)


class OpenAICompatProvider(LlmProvider):
    """OpenAI Chat Completions 兼容路由（支持非流式 JSON 与 SSE 流式分片解析）。"""

    def __init__(
        self,
        *,
        provider_name: str = "openai",
        model: str | None = None,
        api_key: str | None = None,
        base_url: str | None = None,
        timeout_s: float = 120.0,
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
        extra_headers: dict[str, str] | str | None = None,
    ) -> None:
        preset = OPENAI_COMPAT_PRESETS.get(provider_name.lower(), OPENAI_COMPAT_PRESETS["openai"])
        self.provider_name = provider_name.lower()
        self.api_format = "openai"
        self.model = model or ("default" if self.provider_name == "custom" else str(preset["default_model"]))
        self.api_key = api_key or ""
        raw_base = (base_url or ("" if self.provider_name == "custom" else str(preset["base_url"]))).strip().rstrip("/")
        if raw_base.endswith("/chat/completions"):
            raw_base = raw_base[: -len("/chat/completions")].rstrip("/")
        self.base_url = raw_base
        self.timeout_s = float(timeout_s)
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self.extra_headers = _normalize_extra_headers(extra_headers)

    def _build_messages(self, messages: list[dict[str, Any]], system: str) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        if system:
            out.append({"role": "system", "content": system})
        for msg in messages:
            role = str(msg.get("role") or "user")
            if role == "system":
                out.append({"role": "system", "content": str(msg.get("content") or "")})
            elif role == "user":
                txt = str(msg.get("content") or "")
                atts = _normalize_user_attachments(msg)
                if atts:
                    partsPayload: list[dict[str, Any]] = [{"type": "text", "text": txt}]
                    for att in atts:
                        partsPayload.append(
                            {
                                "type": "image_url",
                                "image_url": {"url": f"data:{att['mime_type']};base64,{att['data_base64']}"},
                            }
                        )
                    out.append({"role": "user", "content": partsPayload})
                else:
                    out.append({"role": "user", "content": txt})
            elif role == "assistant":
                item: dict[str, Any] = {"role": "assistant"}
                content = msg.get("content")
                raw_tcs = msg.get("tool_calls") or []
                if raw_tcs:
                    item["content"] = content if content not in (None, "") else None
                    tcs_payload: list[dict[str, Any]] = []
                    for idx, tc in enumerate(raw_tcs):
                        tc_id, tc_name, tc_args = _extract_tool_call_fields(tc, f"call_{idx}")
                        tcs_payload.append(
                            {
                                "id": tc_id,
                                "type": "function",
                                "function": {
                                    "name": tc_name,
                                    "arguments": json.dumps(tc_args, ensure_ascii=False),
                                },
                            }
                        )
                    item["tool_calls"] = tcs_payload
                else:
                    item["content"] = str(content or "")
                out.append(item)
            elif role == "tool":
                out.append(
                    {
                        "role": "tool",
                        "tool_call_id": str(msg.get("tool_call_id") or ""),
                        "content": _stringify_tool_content(msg.get("content")),
                    }
                )
            else:
                out.append({"role": role, "content": _stringify_tool_content(msg.get("content"))})
        return out

    def _parse_json_response(self, data: dict[str, Any]) -> LlmResponse:
        choices = data.get("choices") or []
        if not choices or not isinstance(choices, list):
            raise LlmError(f"{self.provider_name} response missing 'choices': {data}")
        choice = choices[0] or {}
        message = choice.get("message") or {}
        raw_text = str(message.get("content") or "")

        raw_reasoning = message.get("reasoning_content")
        if not isinstance(raw_reasoning, str) or not raw_reasoning:
            raw_reasoning = message.get("reasoning")
        explicit_reasoning = str(raw_reasoning) if isinstance(raw_reasoning, str) and raw_reasoning else ""

        splitter = _ThinkTagSplitter()
        if raw_text:
            splitter.feed(raw_text)
        splitter.finish()
        text = splitter.text
        tag_reasoning = splitter.reasoning
        if explicit_reasoning and tag_reasoning:
            sep = "" if explicit_reasoning.endswith("\n") else "\n"
            reasoning = f"{explicit_reasoning}{sep}{tag_reasoning}"
        else:
            reasoning = explicit_reasoning or tag_reasoning

        tool_calls: list[ToolCall] = []
        for idx, raw_tc in enumerate(message.get("tool_calls") or []):
            fn = raw_tc.get("function") or {}
            tc_name = str(fn.get("name") or "")
            tc_id = str(raw_tc.get("id") or f"call_{idx}")
            args = _parse_json_arguments(fn.get("arguments"), provider_name=self.provider_name, tool_name=tc_name)
            tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))

        finish_reason = str(choice.get("finish_reason") or ("tool_calls" if tool_calls else "stop"))
        usage = _safe_int_dict(data.get("usage"))
        model_name = str(data.get("model") or self.model)
        return LlmResponse(
            text=text,
            tool_calls=tool_calls,
            finish_reason=finish_reason,
            usage=usage,
            model=model_name,
            provider=self.provider_name,
            reasoning=reasoning,
        )

    def _complete_streaming(
        self,
        url: str,
        payload: dict[str, Any],
        headers: dict[str, str],
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")

        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        tool_call_acc: dict[int, dict[str, Any]] = {}
        finish_reason: str | None = None
        usage: dict[str, int] = {}
        model_name = self.model

        def _emit_text(delta: str) -> None:
            text_parts.append(delta)
            if on_text_delta is not None:
                on_text_delta(delta)

        def _emit_reasoning(delta: str) -> None:
            reasoning_parts.append(delta)
            if on_reasoning_delta is not None:
                on_reasoning_delta(delta)

        splitter = _ThinkTagSplitter(on_text=_emit_text, on_reasoning=_emit_reasoning)

        try:
            with urllib.request.urlopen(req, timeout=self.timeout_s) as resp, self._track_response(resp):
                content_type = (resp.headers.get("Content-Type") or "").lower()
                if "application/json" in content_type and "text/event-stream" not in content_type:
                    raw = resp.read().decode("utf-8", errors="replace")
                    parsed = json.loads(raw)
                    result = self._parse_json_response(parsed)
                    if on_reasoning_delta is not None and result.reasoning:
                        on_reasoning_delta(result.reasoning)
                    if on_text_delta is not None and result.text:
                        on_text_delta(result.text)
                    return result

                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line or line.startswith(":") or not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if data_str == "[DONE]":
                        break
                    try:
                        chunk = json.loads(data_str)
                    except json.JSONDecodeError as exc:
                        raise LlmError(f"{self.provider_name} SSE chunk invalid JSON: {exc} ({data_str[:200]})") from exc

                    if chunk.get("model"):
                        model_name = str(chunk["model"])
                    if isinstance(chunk.get("usage"), dict):
                        usage = _safe_int_dict(chunk["usage"])

                    choices = chunk.get("choices") or []
                    if not choices:
                        continue
                    choice = choices[0] or {}
                    if choice.get("finish_reason") is not None:
                        finish_reason = str(choice["finish_reason"])

                    delta = choice.get("delta") or {}
                    r_delta = delta.get("reasoning_content")
                    if not isinstance(r_delta, str) or not r_delta:
                        r_delta = delta.get("reasoning")
                    if isinstance(r_delta, str) and r_delta:
                        _emit_reasoning(r_delta)

                    delta_content = delta.get("content")
                    if isinstance(delta_content, str) and delta_content:
                        splitter.feed(delta_content)

                    for tc_delta in delta.get("tool_calls") or []:
                        idx = int(tc_delta.get("index", 0))
                        slot = tool_call_acc.setdefault(
                            idx,
                            {"id": "", "name": "", "arguments_parts": []},
                        )
                        if tc_delta.get("id"):
                            slot["id"] = str(tc_delta["id"])
                        fn = tc_delta.get("function") or {}
                        if fn.get("name"):
                            slot["name"] += str(fn["name"])
                        if fn.get("arguments") is not None:
                            slot["arguments_parts"].append(str(fn["arguments"]))
                splitter.finish()
        except urllib.error.HTTPError as exc:
            err_body = ""
            try:
                err_body = exc.read().decode("utf-8", errors="replace").strip()
            except Exception:
                pass
            raise LlmError(f"{self.provider_name} HTTP {exc.code} from {url}: {err_body or exc.reason}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise LlmError(f"{self.provider_name} streaming request failed ({url}): {exc}") from exc

        tool_calls: list[ToolCall] = []
        for idx in sorted(tool_call_acc.keys()):
            slot = tool_call_acc[idx]
            tc_name = slot["name"]
            tc_id = slot["id"] or f"call_{idx}"
            raw_args = "".join(slot["arguments_parts"])
            args = _parse_json_arguments(raw_args, provider_name=self.provider_name, tool_name=tc_name)
            tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))

        resolved_finish = finish_reason or ("tool_calls" if tool_calls else "stop")
        return LlmResponse(
            text="".join(text_parts),
            tool_calls=tool_calls,
            finish_reason=resolved_finish,
            usage=usage,
            model=model_name,
            provider=self.provider_name,
            reasoning="".join(reasoning_parts),
        )

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        url = f"{self.base_url}/chat/completions"
        stream_requested = on_text_delta is not None or on_reasoning_delta is not None
        headers: dict[str, str] = {
            "Content-Type": "application/json",
            "Accept": "text/event-stream, application/json" if stream_requested else "application/json",
        }
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        headers = _merge_headers(headers, self.extra_headers)

        payload: dict[str, Any] = {
            "model": self.model,
            "messages": self._build_messages(messages, system),
            "temperature": temperature,
            "max_tokens": max_tokens,
        }
        effort = _normalize_reasoning_effort(getattr(self, "reasoning_effort", "auto"))
        if effort in ("low", "medium", "high"):
            payload["reasoning_effort"] = effort
        elif effort == "off":
            if self.provider_name == "qwen" or "qwen" in self.model.lower():
                payload["enable_thinking"] = False
            else:
                payload["reasoning_effort"] = "none"
        if tools:
            payload["tools"] = [
                {
                    "type": "function",
                    "function": _normalize_tool_schema(t),
                }
                for t in tools
            ]
        if stream_requested:
            payload["stream"] = True
            return self._complete_streaming(
                url,
                payload,
                headers,
                on_text_delta=on_text_delta,
                on_reasoning_delta=on_reasoning_delta,
            )

        data = _http_post_json(
            url,
            payload,
            headers,
            timeout_s=self.timeout_s,
            provider_name=self.provider_name,
            track_response=self._track_response,
        )
        return self._parse_json_response(data)


# ---------------------------------------------------------------------------
# 1b. OpenAIResponsesProvider (`/v1/responses`)
# ---------------------------------------------------------------------------


class OpenAIResponsesProvider(LlmProvider):
    """OpenAI Responses API (`/v1/responses`) 路由（支持 JSON 与 SSE 流式响应及 function_call 工具调用）。"""

    def __init__(
        self,
        *,
        provider_name: str = "custom",
        model: str | None = None,
        api_key: str | None = None,
        base_url: str | None = None,
        timeout_s: float = 120.0,
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
        extra_headers: dict[str, str] | str | None = None,
    ) -> None:
        preset = OPENAI_COMPAT_PRESETS.get(provider_name.lower(), OPENAI_COMPAT_PRESETS["openai"])
        self.provider_name = provider_name.lower()
        self.api_format = "openai_responses"
        self.model = model or ("default" if self.provider_name == "custom" else str(preset["default_model"]))
        self.api_key = api_key or ""
        raw_base = (base_url or ("" if self.provider_name == "custom" else str(preset["base_url"]))).strip().rstrip("/")
        for suffix in ("/responses", "/chat/completions"):
            if raw_base.endswith(suffix):
                raw_base = raw_base[: -len(suffix)].rstrip("/")
                break
        if raw_base and urllib.parse.urlparse(raw_base).path in ("", "/"):
            raw_base = f"{raw_base}/v1"
        self.base_url = raw_base
        self.timeout_s = float(timeout_s)
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self.extra_headers = _normalize_extra_headers(extra_headers)

    def _build_input(self, messages: list[dict[str, Any]], system: str) -> tuple[str, list[dict[str, Any]]]:
        sys_parts: list[str] = [system] if system else []
        items: list[dict[str, Any]] = []
        for msg in messages:
            role = str(msg.get("role") or "user")
            if role == "system":
                txt = str(msg.get("content") or "")
                if txt:
                    sys_parts.append(txt)
            elif role == "user":
                txt = str(msg.get("content") or "")
                atts = _normalize_user_attachments(msg)
                content_items: list[dict[str, Any]] = [{"type": "input_text", "text": txt}]
                for att in atts:
                    content_items.append(
                        {
                            "type": "input_image",
                            "image_url": f"data:{att['mime_type']};base64,{att['data_base64']}",
                        }
                    )
                items.append(
                    {
                        "type": "message",
                        "role": "user",
                        "content": content_items,
                    }
                )
            elif role == "assistant":
                content = msg.get("content")
                if isinstance(content, str) and content:
                    items.append(
                        {
                            "type": "message",
                            "role": "assistant",
                            "content": [{"type": "output_text", "text": content}],
                        }
                    )
                for idx, tc in enumerate(msg.get("tool_calls") or []):
                    tc_id, tc_name, tc_args = _extract_tool_call_fields(tc, f"call_{idx}")
                    items.append(
                        {
                            "type": "function_call",
                            "call_id": tc_id,
                            "name": tc_name,
                            "arguments": json.dumps(tc_args, ensure_ascii=False),
                        }
                    )
            elif role == "tool":
                items.append(
                    {
                        "type": "function_call_output",
                        "call_id": str(msg.get("tool_call_id") or ""),
                        "output": _stringify_tool_content(msg.get("content")),
                    }
                )
            else:
                items.append(
                    {
                        "type": "message",
                        "role": role,
                        "content": [{"type": "input_text", "text": _stringify_tool_content(msg.get("content"))}],
                    }
                )
        return "\n\n".join(p for p in sys_parts if p), items

    @staticmethod
    def _extract_usage(raw_usage: Any) -> dict[str, int]:
        usage: dict[str, int] = {}
        if not isinstance(raw_usage, dict):
            return usage
        if isinstance(raw_usage.get("input_tokens"), int):
            usage["prompt_tokens"] = raw_usage["input_tokens"]
        elif isinstance(raw_usage.get("prompt_tokens"), int):
            usage["prompt_tokens"] = raw_usage["prompt_tokens"]
        if isinstance(raw_usage.get("output_tokens"), int):
            usage["completion_tokens"] = raw_usage["output_tokens"]
        elif isinstance(raw_usage.get("completion_tokens"), int):
            usage["completion_tokens"] = raw_usage["completion_tokens"]
        if isinstance(raw_usage.get("total_tokens"), int):
            usage["total_tokens"] = raw_usage["total_tokens"]
        elif "prompt_tokens" in usage and "completion_tokens" in usage:
            usage["total_tokens"] = usage["prompt_tokens"] + usage["completion_tokens"]
        return usage

    @staticmethod
    def _extract_reasoning_text(item: dict[str, Any]) -> str:
        parts: list[str] = []
        for s in item.get("summary") or []:
            if isinstance(s, dict) and isinstance(s.get("text"), str) and s["text"]:
                parts.append(s["text"])
            elif isinstance(s, str) and s:
                parts.append(s)
        content = item.get("content")
        if isinstance(content, list):
            for c in content:
                if isinstance(c, dict) and isinstance(c.get("text"), str) and c["text"]:
                    parts.append(c["text"])
                elif isinstance(c, str) and c:
                    parts.append(c)
        elif isinstance(content, str) and content:
            parts.append(content)
        return "".join(parts)

    def _parse_json_response(self, data: dict[str, Any]) -> LlmResponse:
        if data.get("error"):
            err = data["error"]
            msg = err.get("message") if isinstance(err, dict) else str(err)
            raise LlmError(f"{self.provider_name} responses error: {msg}")

        splitter = _ThinkTagSplitter()
        reasoning_parts: list[str] = []
        tool_calls: list[ToolCall] = []

        for item in data.get("output") or []:
            if not isinstance(item, dict):
                continue
            itype = str(item.get("type") or "")
            if itype == "message":
                for part in item.get("content") or []:
                    if isinstance(part, dict):
                        if part.get("type") in ("output_text", "text", None) and isinstance(part.get("text"), str):
                            splitter.feed(part["text"])
                    elif isinstance(part, str) and part:
                        splitter.feed(part)
            elif itype == "reasoning":
                r_txt = self._extract_reasoning_text(item)
                if r_txt:
                    reasoning_parts.append(r_txt)
            elif itype == "function_call":
                tc_id = str(item.get("call_id") or item.get("id") or f"call_{len(tool_calls)}")
                tc_name = str(item.get("name") or "")
                args = _parse_json_arguments(item.get("arguments"), provider_name=self.provider_name, tool_name=tc_name)
                tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))

        splitter.finish()
        text = splitter.text
        tag_reasoning = splitter.reasoning
        if not text and isinstance(data.get("output_text"), str) and data["output_text"]:
            top_splitter = _ThinkTagSplitter()
            top_splitter.feed(data["output_text"])
            top_splitter.finish()
            text = top_splitter.text
            if top_splitter.reasoning:
                tag_reasoning = f"{tag_reasoning}{top_splitter.reasoning}"

        explicit_reasoning = "".join(reasoning_parts)
        if explicit_reasoning and tag_reasoning:
            sep = "" if explicit_reasoning.endswith("\n") else "\n"
            reasoning = f"{explicit_reasoning}{sep}{tag_reasoning}"
        else:
            reasoning = explicit_reasoning or tag_reasoning

        status = str(data.get("status") or "").lower()
        finish_reason = "tool_calls" if tool_calls else ("length" if status == "incomplete" else "stop")
        return LlmResponse(
            text=text,
            tool_calls=tool_calls,
            finish_reason=finish_reason,
            usage=self._extract_usage(data.get("usage")),
            model=str(data.get("model") or self.model),
            provider=self.provider_name,
            reasoning=reasoning,
        )

    def _complete_streaming(
        self,
        url: str,
        payload: dict[str, Any],
        headers: dict[str, str],
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")

        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        fc_by_key: dict[str, dict[str, Any]] = {}
        fc_order: list[str] = []
        finalized_tool_calls: list[ToolCall] = []
        seen_fc_keys: set[str] = set()
        usage: dict[str, int] = {}
        status = ""
        model_name = self.model
        current_event = ""

        def _emit_text(delta: str) -> None:
            if not delta:
                return
            text_parts.append(delta)
            if on_text_delta is not None:
                on_text_delta(delta)

        def _emit_reasoning(delta: str) -> None:
            if not delta:
                return
            reasoning_parts.append(delta)
            if on_reasoning_delta is not None:
                on_reasoning_delta(delta)

        splitter = _ThinkTagSplitter(on_text=_emit_text, on_reasoning=_emit_reasoning)

        def _ensure_fc(key: str, item: dict[str, Any] | None = None) -> dict[str, Any]:
            acc = fc_by_key.get(key)
            if acc is None:
                acc = {"id": "", "call_id": "", "name": "", "args_parts": [], "done_args": None}
                fc_by_key[key] = acc
                fc_order.append(key)
            if item:
                if item.get("id"):
                    acc["id"] = str(item["id"])
                if item.get("call_id"):
                    acc["call_id"] = str(item["call_id"])
                if item.get("name"):
                    acc["name"] = str(item["name"])
            return acc

        try:
            with urllib.request.urlopen(req, timeout=self.timeout_s) as resp, self._track_response(resp):
                content_type = (resp.headers.get("Content-Type") or "").lower()
                if "application/json" in content_type and "text/event-stream" not in content_type:
                    raw = resp.read().decode("utf-8", errors="replace")
                    parsed = json.loads(raw)
                    result = self._parse_json_response(parsed)
                    if on_reasoning_delta is not None and result.reasoning:
                        on_reasoning_delta(result.reasoning)
                    if on_text_delta is not None and result.text:
                        on_text_delta(result.text)
                    return result

                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line:
                        current_event = ""
                        continue
                    if line.startswith(":"):
                        continue
                    if line.startswith("event:"):
                        current_event = line[6:].strip()
                        continue
                    if not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if data_str == "[DONE]":
                        break
                    try:
                        chunk = json.loads(data_str)
                    except json.JSONDecodeError as exc:
                        raise LlmError(f"{self.provider_name} SSE chunk invalid JSON: {exc} ({data_str[:200]})") from exc

                    ev_type = str(chunk.get("type") or current_event or "")
                    if ev_type in ("response.failed", "error"):
                        err_obj = chunk.get("error") or (chunk.get("response") or {}).get("error") or chunk
                        msg = err_obj.get("message") if isinstance(err_obj, dict) else str(err_obj)
                        raise LlmError(f"{self.provider_name} SSE error: {msg}")

                    if ev_type in ("response.created", "response.in_progress"):
                        resp_obj = chunk.get("response") or {}
                        if resp_obj.get("model"):
                            model_name = str(resp_obj["model"])
                    elif ev_type == "response.output_text.delta":
                        delta = chunk.get("delta")
                        if isinstance(delta, str) and delta:
                            splitter.feed(delta)
                    elif ev_type in (
                        "response.reasoning_summary_text.delta",
                        "response.reasoning_text.delta",
                        "response.reasoning.delta",
                    ):
                        delta = chunk.get("delta")
                        if isinstance(delta, str) and delta:
                            _emit_reasoning(delta)
                    elif ev_type == "response.output_item.added":
                        item = chunk.get("item") or {}
                        if item.get("type") == "function_call":
                            key = str(item.get("id") or chunk.get("item_id") or chunk.get("output_index") or len(fc_order))
                            _ensure_fc(key, item)
                    elif ev_type == "response.function_call_arguments.delta":
                        key = str(chunk.get("item_id") or chunk.get("output_index") or "0")
                        acc = _ensure_fc(key)
                        delta = chunk.get("delta")
                        if isinstance(delta, str) and delta:
                            acc["args_parts"].append(delta)
                    elif ev_type == "response.function_call_arguments.done":
                        key = str(chunk.get("item_id") or chunk.get("output_index") or "0")
                        acc = _ensure_fc(key)
                        if isinstance(chunk.get("arguments"), str):
                            acc["done_args"] = chunk["arguments"]
                    elif ev_type == "response.output_item.done":
                        item = chunk.get("item") or {}
                        itype = str(item.get("type") or "")
                        if itype == "function_call":
                            key = str(item.get("id") or chunk.get("item_id") or chunk.get("output_index") or len(fc_order))
                            acc = _ensure_fc(key, item)
                            if item.get("arguments") is not None:
                                acc["done_args"] = item["arguments"]
                            tc_id = str(acc["call_id"] or acc["id"] or f"call_{len(finalized_tool_calls)}")
                            tc_name = str(acc["name"] or "")
                            raw_args = acc["done_args"] if acc["done_args"] is not None else "".join(acc["args_parts"])
                            args = _parse_json_arguments(raw_args, provider_name=self.provider_name, tool_name=tc_name)
                            finalized_tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))
                            seen_fc_keys.add(key)
                        elif itype == "message" and not text_parts:
                            for part in item.get("content") or []:
                                if isinstance(part, dict) and isinstance(part.get("text"), str) and part["text"]:
                                    splitter.feed(part["text"])
                        elif itype == "reasoning" and not reasoning_parts:
                            r_txt = self._extract_reasoning_text(item)
                            if r_txt:
                                _emit_reasoning(r_txt)
                    elif ev_type in ("response.completed", "response.incomplete"):
                        resp_obj = chunk.get("response") or {}
                        if resp_obj.get("model"):
                            model_name = str(resp_obj["model"])
                        if resp_obj.get("status"):
                            status = str(resp_obj["status"]).lower()
                        if resp_obj.get("usage"):
                            usage = self._extract_usage(resp_obj["usage"])
                        if resp_obj.get("output") and not text_parts and not finalized_tool_calls and not fc_order:
                            fallback = self._parse_json_response(resp_obj)
                            if fallback.reasoning and not reasoning_parts:
                                _emit_reasoning(fallback.reasoning)
                            if fallback.text:
                                _emit_text(fallback.text)
                            finalized_tool_calls.extend(fallback.tool_calls)
        except urllib.error.HTTPError as exc:
            err_body = ""
            try:
                err_body = exc.read().decode("utf-8", errors="replace").strip()
            except Exception:
                pass
            detail = err_body or str(exc.reason)
            raise LlmError(f"{self.provider_name} HTTP {exc.code} from {url}: {detail}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise LlmError(f"{self.provider_name} streaming request failed ({url}): {exc}") from exc

        splitter.finish()
        for key in fc_order:
            if key in seen_fc_keys:
                continue
            acc = fc_by_key[key]
            tc_id = str(acc["call_id"] or acc["id"] or f"call_{len(finalized_tool_calls)}")
            tc_name = str(acc["name"] or "")
            raw_args = acc["done_args"] if acc["done_args"] is not None else "".join(acc["args_parts"])
            args = _parse_json_arguments(raw_args, provider_name=self.provider_name, tool_name=tc_name)
            finalized_tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))

        finish_reason = "tool_calls" if finalized_tool_calls else ("length" if status == "incomplete" else "stop")
        return LlmResponse(
            text="".join(text_parts),
            tool_calls=finalized_tool_calls,
            finish_reason=finish_reason,
            usage=usage,
            model=model_name,
            provider=self.provider_name,
            reasoning="".join(reasoning_parts),
        )

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        del temperature
        url = f"{self.base_url}/responses"
        stream_requested = on_text_delta is not None or on_reasoning_delta is not None
        headers: dict[str, str] = {
            "Content-Type": "application/json",
            "Accept": "text/event-stream, application/json" if stream_requested else "application/json",
        }
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        headers = _merge_headers(headers, self.extra_headers)

        instructions, input_items = self._build_input(messages, system)
        payload: dict[str, Any] = {
            "model": self.model,
            "input": input_items,
            "max_output_tokens": max(16, int(max_tokens)),
            "store": False,
        }
        effort = _normalize_reasoning_effort(getattr(self, "reasoning_effort", "auto"))
        if effort in ("low", "medium", "high"):
            payload["reasoning"] = {"effort": effort, "summary": "auto"}
        elif effort == "off":
            payload["reasoning"] = {"effort": "none"}
        if instructions:
            payload["instructions"] = instructions
        if tools:
            flat_tools: list[dict[str, Any]] = []
            for t in tools:
                norm = _normalize_tool_schema(t)
                flat_tools.append(
                    {
                        "type": "function",
                        "name": norm["name"],
                        "description": norm["description"],
                        "parameters": norm["parameters"],
                    }
                )
            payload["tools"] = flat_tools

        if stream_requested:
            payload["stream"] = True
            return self._complete_streaming(
                url,
                payload,
                headers,
                on_text_delta=on_text_delta,
                on_reasoning_delta=on_reasoning_delta,
            )

        data = _http_post_json(
            url,
            payload,
            headers,
            timeout_s=self.timeout_s,
            provider_name=self.provider_name,
            track_response=self._track_response,
        )
        return self._parse_json_response(data)


# ---------------------------------------------------------------------------
# 2. AnthropicProvider
# ---------------------------------------------------------------------------


class AnthropicProvider(LlmProvider):
    """Anthropic Messages API 路由（`/v1/messages`）。"""

    DEFAULT_BASE_URL = "https://api.anthropic.com"
    DEFAULT_MODEL = "claude-sonnet-4-20250514"
    ANTHROPIC_VERSION = "2023-06-01"

    def __init__(
        self,
        *,
        provider_name: str = "anthropic",
        model: str | None = None,
        api_key: str | None = None,
        base_url: str | None = None,
        timeout_s: float = 120.0,
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
        extra_headers: dict[str, str] | str | None = None,
    ) -> None:
        self.provider_name = provider_name.lower()
        self.api_format = "anthropic"
        self.model = model or self.DEFAULT_MODEL
        self.api_key = api_key or ""
        raw_base = (base_url or self.DEFAULT_BASE_URL).strip().rstrip("/")
        for suffix in ("/v1/messages", "/messages", "/v1"):
            if raw_base.endswith(suffix):
                raw_base = raw_base[: -len(suffix)].rstrip("/")
                break
        self.base_url = raw_base
        self.timeout_s = float(timeout_s)
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self.extra_headers = _normalize_extra_headers(extra_headers)

    def _build_messages(self, messages: list[dict[str, Any]], system: str) -> tuple[str, list[dict[str, Any]]]:
        sys_parts: list[str] = [system] if system else []
        out: list[dict[str, Any]] = []

        def _append_user_blocks(blocks: list[dict[str, Any]]) -> None:
            if out and out[-1]["role"] == "user":
                existing = out[-1]["content"]
                if isinstance(existing, str):
                    out[-1]["content"] = [{"type": "text", "text": existing}] + blocks
                elif isinstance(existing, list):
                    existing.extend(blocks)
            else:
                out.append({"role": "user", "content": blocks})

        for msg in messages:
            role = str(msg.get("role") or "user")
            if role == "system":
                txt = str(msg.get("content") or "")
                if txt:
                    sys_parts.append(txt)
            elif role == "user":
                txt = str(msg.get("content") or "")
                atts = _normalize_user_attachments(msg)
                if atts:
                    user_blocks: list[dict[str, Any]] = [
                        {
                            "type": "image",
                            "source": {
                                "type": "base64",
                                "media_type": att["mime_type"],
                                "data": att["data_base64"],
                            },
                        }
                        for att in atts
                    ]
                    user_blocks.append({"type": "text", "text": txt})
                    _append_user_blocks(user_blocks)
                elif out and out[-1]["role"] == "user":
                    _append_user_blocks([{"type": "text", "text": txt}])
                else:
                    out.append({"role": "user", "content": txt})
            elif role == "assistant":
                blocks: list[dict[str, Any]] = []
                for rb in msg.get("reasoning_blocks") or []:
                    if isinstance(rb, dict) and rb.get("type") in ("thinking", "redacted_thinking"):
                        blocks.append(dict(rb))
                txt = msg.get("content")
                if isinstance(txt, str) and txt:
                    blocks.append({"type": "text", "text": txt})
                for idx, tc in enumerate(msg.get("tool_calls") or []):
                    tc_id, tc_name, tc_args = _extract_tool_call_fields(tc, f"toolu_{idx}")
                    blocks.append(
                        {
                            "type": "tool_use",
                            "id": tc_id,
                            "name": tc_name,
                            "input": tc_args,
                        }
                    )
                if not blocks:
                    blocks.append({"type": "text", "text": ""})
                out.append({"role": "assistant", "content": blocks})
            elif role == "tool":
                _append_user_blocks(
                    [
                        {
                            "type": "tool_result",
                            "tool_use_id": str(msg.get("tool_call_id") or ""),
                            "content": _stringify_tool_content(msg.get("content")),
                        }
                    ]
                )
            else:
                out.append({"role": role, "content": _stringify_tool_content(msg.get("content"))})

        return "\n\n".join(p for p in sys_parts if p), out

    @staticmethod
    def _map_finish_reason(raw_stop: str) -> str:
        finish_map = {
            "end_turn": "stop",
            "stop_sequence": "stop",
            "tool_use": "tool_calls",
            "max_tokens": "length",
        }
        return finish_map.get(raw_stop, raw_stop)

    @staticmethod
    def _build_usage(in_tok: int | None, out_tok: int | None) -> dict[str, int]:
        usage: dict[str, int] = {}
        if isinstance(in_tok, int):
            usage["prompt_tokens"] = in_tok
        if isinstance(out_tok, int):
            usage["completion_tokens"] = out_tok
        if "prompt_tokens" in usage and "completion_tokens" in usage:
            usage["total_tokens"] = usage["prompt_tokens"] + usage["completion_tokens"]
        return usage

    def _parse_json_response(self, data: dict[str, Any]) -> LlmResponse:
        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        reasoning_blocks: list[dict[str, Any]] = []
        tool_calls: list[ToolCall] = []

        for idx, block in enumerate(data.get("content") or []):
            if not isinstance(block, dict):
                continue
            btype = block.get("type")
            if btype == "thinking":
                t_text = str(block.get("thinking") or "")
                sig = str(block.get("signature") or "")
                if t_text:
                    reasoning_parts.append(t_text)
                reasoning_blocks.append({"type": "thinking", "thinking": t_text, "signature": sig})
            elif btype == "redacted_thinking":
                reasoning_blocks.append(dict(block))
            elif btype == "text":
                text_parts.append(str(block.get("text") or ""))
            elif btype == "tool_use":
                tc_name = str(block.get("name") or "")
                tc_id = str(block.get("id") or f"toolu_{idx}")
                raw_input = block.get("input")
                args = dict(raw_input) if isinstance(raw_input, dict) else {}
                tool_calls.append(ToolCall(id=tc_id, name=tc_name, arguments=args))

        text = "".join(text_parts)
        reasoning = "".join(reasoning_parts)
        raw_stop = str(data.get("stop_reason") or ("tool_use" if tool_calls else "end_turn"))
        finish_reason = self._map_finish_reason(raw_stop)

        raw_usage = data.get("usage") or {}
        in_tok = raw_usage.get("input_tokens") if isinstance(raw_usage, dict) else None
        out_tok = raw_usage.get("output_tokens") if isinstance(raw_usage, dict) else None
        usage = self._build_usage(in_tok, out_tok)

        return LlmResponse(
            text=text,
            tool_calls=tool_calls,
            finish_reason=finish_reason,
            usage=usage,
            model=str(data.get("model") or self.model),
            provider=self.provider_name,
            reasoning=reasoning,
            reasoning_blocks=reasoning_blocks,
        )

    def _complete_streaming(
        self,
        url: str,
        payload: dict[str, Any],
        headers: dict[str, str],
        *,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")

        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        blocks_acc: dict[int, dict[str, Any]] = {}
        raw_stop: str | None = None
        in_tok: int | None = None
        out_tok: int | None = None
        model_name = self.model
        current_event = ""

        try:
            with urllib.request.urlopen(req, timeout=self.timeout_s) as resp, self._track_response(resp):
                content_type = (resp.headers.get("Content-Type") or "").lower()
                if "application/json" in content_type and "text/event-stream" not in content_type:
                    raw = resp.read().decode("utf-8", errors="replace")
                    parsed = json.loads(raw)
                    result = self._parse_json_response(parsed)
                    if on_reasoning_delta is not None and result.reasoning:
                        on_reasoning_delta(result.reasoning)
                    if on_text_delta is not None and result.text:
                        on_text_delta(result.text)
                    return result

                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line:
                        current_event = ""
                        continue
                    if line.startswith(":"):
                        continue
                    if line.startswith("event:"):
                        current_event = line[6:].strip()
                        continue
                    if not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if data_str == "[DONE]":
                        break
                    try:
                        ev = json.loads(data_str)
                    except json.JSONDecodeError as exc:
                        raise LlmError(f"{self.provider_name} SSE chunk invalid JSON: {exc} ({data_str[:200]})") from exc

                    ev_type = str(ev.get("type") or current_event)
                    if ev_type == "message_start":
                        msg = ev.get("message") or {}
                        if msg.get("model"):
                            model_name = str(msg["model"])
                        u = msg.get("usage") or {}
                        if isinstance(u.get("input_tokens"), int):
                            in_tok = u["input_tokens"]
                        if isinstance(u.get("output_tokens"), int):
                            out_tok = u["output_tokens"]
                    elif ev_type == "content_block_start":
                        idx = int(ev.get("index", 0))
                        cb = ev.get("content_block") or {}
                        btype = str(cb.get("type") or "")
                        if btype == "thinking":
                            init_t = str(cb.get("thinking") or "")
                            init_s = str(cb.get("signature") or "")
                            blocks_acc[idx] = {
                                "type": "thinking",
                                "thinking_parts": [init_t] if init_t else [],
                                "sig_parts": [init_s] if init_s else [],
                            }
                            if init_t:
                                reasoning_parts.append(init_t)
                                if on_reasoning_delta is not None:
                                    on_reasoning_delta(init_t)
                        elif btype == "redacted_thinking":
                            blocks_acc[idx] = {"type": "redacted_thinking", "block": dict(cb)}
                        elif btype == "text":
                            init_txt = str(cb.get("text") or "")
                            blocks_acc[idx] = {"type": "text"}
                            if init_txt:
                                text_parts.append(init_txt)
                                if on_text_delta is not None:
                                    on_text_delta(init_txt)
                        elif btype == "tool_use":
                            init_in = cb.get("input")
                            blocks_acc[idx] = {
                                "type": "tool_use",
                                "id": str(cb.get("id") or f"toolu_{idx}"),
                                "name": str(cb.get("name") or ""),
                                "json_parts": [],
                                "init_input": dict(init_in) if isinstance(init_in, dict) and init_in else None,
                            }
                    elif ev_type == "content_block_delta":
                        idx = int(ev.get("index", 0))
                        delta = ev.get("delta") or {}
                        dtype = str(delta.get("type") or "")
                        slot = blocks_acc.setdefault(idx, {"type": "text"})
                        if dtype == "text_delta":
                            txt = delta.get("text")
                            if isinstance(txt, str) and txt:
                                text_parts.append(txt)
                                if on_text_delta is not None:
                                    on_text_delta(txt)
                        elif dtype == "thinking_delta":
                            th = delta.get("thinking")
                            if isinstance(th, str) and th:
                                slot.setdefault("thinking_parts", []).append(th)
                                reasoning_parts.append(th)
                                if on_reasoning_delta is not None:
                                    on_reasoning_delta(th)
                        elif dtype == "signature_delta":
                            sig = delta.get("signature")
                            if isinstance(sig, str) and sig:
                                slot.setdefault("sig_parts", []).append(sig)
                        elif dtype == "input_json_delta":
                            pj = delta.get("partial_json")
                            if isinstance(pj, str):
                                slot.setdefault("json_parts", []).append(pj)
                    elif ev_type == "content_block_stop":
                        pass
                    elif ev_type == "message_delta":
                        d = ev.get("delta") or {}
                        if d.get("stop_reason"):
                            raw_stop = str(d["stop_reason"])
                        u = ev.get("usage") or {}
                        if isinstance(u.get("input_tokens"), int):
                            in_tok = u["input_tokens"]
                        if isinstance(u.get("output_tokens"), int):
                            out_tok = u["output_tokens"]
                    elif ev_type == "message_stop":
                        break
                    elif ev_type == "error":
                        err_obj = ev.get("error") or ev
                        err_msg = err_obj.get("message") if isinstance(err_obj, dict) else str(err_obj)
                        raise LlmError(f"{self.provider_name} SSE error: {err_msg or ev}")
        except urllib.error.HTTPError as exc:
            err_body = ""
            try:
                err_body = exc.read().decode("utf-8", errors="replace").strip()
            except Exception:
                pass
            raise LlmError(f"{self.provider_name} HTTP {exc.code} from {url}: {err_body or exc.reason}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise LlmError(f"{self.provider_name} streaming request failed ({url}): {exc}") from exc

        reasoning_blocks: list[dict[str, Any]] = []
        tool_calls: list[ToolCall] = []
        for idx in sorted(blocks_acc.keys()):
            slot = blocks_acc[idx]
            stype = slot.get("type")
            if stype == "thinking":
                reasoning_blocks.append(
                    {
                        "type": "thinking",
                        "thinking": "".join(slot.get("thinking_parts", [])),
                        "signature": "".join(slot.get("sig_parts", [])),
                    }
                )
            elif stype == "redacted_thinking":
                reasoning_blocks.append(dict(slot["block"]))
            elif stype == "tool_use":
                raw_json = "".join(slot.get("json_parts", []))
                if raw_json.strip():
                    args = _parse_json_arguments(
                        raw_json, provider_name=self.provider_name, tool_name=slot["name"]
                    )
                else:
                    args = dict(slot.get("init_input") or {})
                tool_calls.append(ToolCall(id=slot["id"], name=slot["name"], arguments=args))

        resolved_stop = raw_stop or ("tool_use" if tool_calls else "end_turn")
        return LlmResponse(
            text="".join(text_parts),
            tool_calls=tool_calls,
            finish_reason=self._map_finish_reason(resolved_stop),
            usage=self._build_usage(in_tok, out_tok),
            model=model_name,
            provider=self.provider_name,
            reasoning="".join(reasoning_parts),
            reasoning_blocks=reasoning_blocks,
        )

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        url = f"{self.base_url}/v1/messages"
        stream_requested = on_text_delta is not None or on_reasoning_delta is not None
        headers: dict[str, str] = {
            "Content-Type": "application/json",
            "Accept": "text/event-stream, application/json" if stream_requested else "application/json",
            "anthropic-version": self.ANTHROPIC_VERSION,
        }
        if self.api_key:
            headers["x-api-key"] = self.api_key
        headers = _merge_headers(headers, self.extra_headers)
        merged_system, anth_messages = self._build_messages(messages, system)
        payload: dict[str, Any] = {
            "model": self.model,
            "max_tokens": max_tokens,
            "temperature": temperature,
            "messages": anth_messages,
        }
        effort = _normalize_reasoning_effort(getattr(self, "reasoning_effort", "auto"))
        if effort == "off":
            effective_budget = 0
        else:
            effective_budget = (
                self.thinking_budget
                if self.thinking_budget > 0
                else _ANTHROPIC_EFFORT_BUDGETS.get(effort, 0)
            )
        if effective_budget > 0:
            payload["thinking"] = {"type": "enabled", "budget_tokens": effective_budget}
            payload["temperature"] = 1
            payload["max_tokens"] = max(max_tokens, effective_budget + 1024)
        if merged_system:
            payload["system"] = merged_system
        if tools:
            anth_tools: list[dict[str, Any]] = []
            for t in tools:
                norm = _normalize_tool_schema(t)
                anth_tools.append(
                    {
                        "name": norm["name"],
                        "description": norm["description"],
                        "input_schema": norm["parameters"],
                    }
                )
            payload["tools"] = anth_tools

        if stream_requested:
            payload["stream"] = True
            return self._complete_streaming(
                url,
                payload,
                headers,
                on_text_delta=on_text_delta,
                on_reasoning_delta=on_reasoning_delta,
            )

        data = _http_post_json(
            url,
            payload,
            headers,
            timeout_s=self.timeout_s,
            provider_name=self.provider_name,
            track_response=self._track_response,
        )
        result = self._parse_json_response(data)
        if on_reasoning_delta is not None and result.reasoning:
            on_reasoning_delta(result.reasoning)
        if on_text_delta is not None and result.text:
            on_text_delta(result.text)
        return result


# ---------------------------------------------------------------------------
# 3. GeminiProvider
# ---------------------------------------------------------------------------


class GeminiProvider(LlmProvider):
    """Google Gemini GenerateContent API 路由（`/v1beta/models/<model>:generateContent`）。"""

    DEFAULT_BASE_URL = "https://generativelanguage.googleapis.com"
    DEFAULT_MODEL = "gemini-2.5-flash"

    def __init__(
        self,
        *,
        provider_name: str = "gemini",
        model: str | None = None,
        api_key: str | None = None,
        base_url: str | None = None,
        timeout_s: float = 120.0,
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
        extra_headers: dict[str, str] | str | None = None,
    ) -> None:
        self.provider_name = provider_name.lower()
        self.api_format = "gemini"
        self.model = model or self.DEFAULT_MODEL
        self.api_key = api_key or ""
        raw_base = (base_url or self.DEFAULT_BASE_URL).strip().rstrip("/")
        for suffix in ("/v1beta/models", "/v1beta"):
            if raw_base.endswith(suffix):
                raw_base = raw_base[: -len(suffix)].rstrip("/")
                break
        self.base_url = raw_base
        self.timeout_s = float(timeout_s)
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self.extra_headers = _normalize_extra_headers(extra_headers)

    def _build_contents(self, messages: list[dict[str, Any]], system: str) -> tuple[str, list[dict[str, Any]]]:
        sys_parts: list[str] = [system] if system else []
        contents: list[dict[str, Any]] = []

        def _append_user_parts(parts: list[dict[str, Any]]) -> None:
            if contents and contents[-1]["role"] == "user":
                contents[-1]["parts"].extend(parts)
            else:
                contents.append({"role": "user", "parts": parts})

        for msg in messages:
            role = str(msg.get("role") or "user")
            if role == "system":
                txt = str(msg.get("content") or "")
                if txt:
                    sys_parts.append(txt)
            elif role == "user":
                txt = str(msg.get("content") or "")
                atts = _normalize_user_attachments(msg)
                if atts:
                    gem_parts: list[dict[str, Any]] = [{"text": txt}]
                    for att in atts:
                        gem_parts.append(
                            {
                                "inlineData": {
                                    "mimeType": att["mime_type"],
                                    "data": att["data_base64"],
                                }
                            }
                        )
                    _append_user_parts(gem_parts)
                else:
                    _append_user_parts([{"text": txt}])
            elif role == "assistant":
                parts: list[dict[str, Any]] = []
                txt = msg.get("content")
                if isinstance(txt, str) and txt:
                    parts.append({"text": txt})
                for idx, tc in enumerate(msg.get("tool_calls") or []):
                    _, tc_name, tc_args = _extract_tool_call_fields(tc, f"gemini_call_{idx}")
                    parts.append({"functionCall": {"name": tc_name, "args": tc_args}})
                if not parts:
                    parts.append({"text": ""})
                contents.append({"role": "model", "parts": parts})
            elif role == "tool":
                raw_content = msg.get("content")
                if isinstance(raw_content, dict):
                    resp_obj = raw_content
                elif isinstance(raw_content, str):
                    try:
                        parsed = json.loads(raw_content)
                        resp_obj = parsed if isinstance(parsed, dict) else {"result": parsed}
                    except json.JSONDecodeError:
                        resp_obj = {"result": raw_content}
                else:
                    resp_obj = {"result": raw_content}
                _append_user_parts(
                    [
                        {
                            "functionResponse": {
                                "name": str(msg.get("name") or ""),
                                "response": resp_obj,
                            }
                        }
                    ]
                )
            else:
                _append_user_parts([{"text": _stringify_tool_content(msg.get("content"))}])

        return "\n\n".join(p for p in sys_parts if p), contents

    @staticmethod
    def _map_finish_reason(raw_finish: str, tool_calls: list[ToolCall]) -> str:
        upper = raw_finish.upper()
        if tool_calls:
            return "tool_calls"
        if upper == "STOP":
            return "stop"
        if upper == "MAX_TOKENS":
            return "length"
        return upper.lower()

    @staticmethod
    def _extract_usage(raw_usage: Any) -> dict[str, int]:
        usage: dict[str, int] = {}
        if isinstance(raw_usage, dict):
            if isinstance(raw_usage.get("promptTokenCount"), int):
                usage["prompt_tokens"] = raw_usage["promptTokenCount"]
            if isinstance(raw_usage.get("candidatesTokenCount"), int):
                usage["completion_tokens"] = raw_usage["candidatesTokenCount"]
            if isinstance(raw_usage.get("totalTokenCount"), int):
                usage["total_tokens"] = raw_usage["totalTokenCount"]
        return usage

    def _parse_json_response(self, data: dict[str, Any]) -> LlmResponse:
        candidates = data.get("candidates") or []
        if not candidates or not isinstance(candidates, list):
            raise LlmError(f"gemini response missing 'candidates': {data}")
        cand = candidates[0] or {}
        content = cand.get("content") or {}
        parts = content.get("parts") or []

        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        tool_calls: list[ToolCall] = []
        for idx, part in enumerate(parts):
            if not isinstance(part, dict):
                continue
            if part.get("thought") is True:
                if part.get("text") is not None:
                    reasoning_parts.append(str(part["text"]))
            elif "text" in part and part["text"] is not None:
                text_parts.append(str(part["text"]))
            if "functionCall" in part and isinstance(part["functionCall"], dict):
                fc = part["functionCall"]
                fc_name = str(fc.get("name") or "")
                fc_id = str(fc.get("id") or f"gemini_call_{idx}")
                raw_args = fc.get("args")
                args = dict(raw_args) if isinstance(raw_args, dict) else {}
                tool_calls.append(ToolCall(id=fc_id, name=fc_name, arguments=args))

        raw_finish = str(cand.get("finishReason") or "STOP")
        return LlmResponse(
            text="".join(text_parts),
            tool_calls=tool_calls,
            finish_reason=self._map_finish_reason(raw_finish, tool_calls),
            usage=self._extract_usage(data.get("usageMetadata")),
            model=str(data.get("modelVersion") or self.model),
            provider=self.provider_name,
            reasoning="".join(reasoning_parts),
        )

    def _complete_streaming(
        self,
        url: str,
        payload: dict[str, Any],
        headers: dict[str, str],
        *,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")

        text_parts: list[str] = []
        reasoning_parts: list[str] = []
        tool_calls: list[ToolCall] = []
        raw_finish: str | None = None
        usage: dict[str, int] = {}
        model_name = self.model

        try:
            with urllib.request.urlopen(req, timeout=self.timeout_s) as resp, self._track_response(resp):
                content_type = (resp.headers.get("Content-Type") or "").lower()
                if "application/json" in content_type and "text/event-stream" not in content_type:
                    raw = resp.read().decode("utf-8", errors="replace")
                    parsed = json.loads(raw)
                    result = self._parse_json_response(parsed)
                    if on_reasoning_delta is not None and result.reasoning:
                        on_reasoning_delta(result.reasoning)
                    if on_text_delta is not None and result.text:
                        on_text_delta(result.text)
                    return result

                for raw_line in resp:
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line or line.startswith(":") or not line.startswith("data:"):
                        continue
                    data_str = line[5:].strip()
                    if data_str == "[DONE]":
                        break
                    try:
                        chunk = json.loads(data_str)
                    except json.JSONDecodeError as exc:
                        raise LlmError(f"{self.provider_name} SSE chunk invalid JSON: {exc} ({data_str[:200]})") from exc

                    if isinstance(chunk.get("error"), dict):
                        err_msg = chunk["error"].get("message") or str(chunk["error"])
                        raise LlmError(f"{self.provider_name} SSE error: {err_msg}")

                    if chunk.get("modelVersion"):
                        model_name = str(chunk["modelVersion"])
                    if isinstance(chunk.get("usageMetadata"), dict):
                        usage = self._extract_usage(chunk["usageMetadata"])

                    candidates = chunk.get("candidates") or []
                    if not candidates or not isinstance(candidates, list):
                        continue
                    cand = candidates[0] or {}
                    if cand.get("finishReason"):
                        raw_finish = str(cand["finishReason"])
                    content = cand.get("content") or {}
                    for part in content.get("parts") or []:
                        if not isinstance(part, dict):
                            continue
                        if part.get("thought") is True:
                            if part.get("text") is not None:
                                r_txt = str(part["text"])
                                if r_txt:
                                    reasoning_parts.append(r_txt)
                                    if on_reasoning_delta is not None:
                                        on_reasoning_delta(r_txt)
                        elif "text" in part and part["text"] is not None:
                            t_txt = str(part["text"])
                            if t_txt:
                                text_parts.append(t_txt)
                                if on_text_delta is not None:
                                    on_text_delta(t_txt)
                        if "functionCall" in part and isinstance(part["functionCall"], dict):
                            fc = part["functionCall"]
                            fc_name = str(fc.get("name") or "")
                            fc_id = str(fc.get("id") or f"gemini_call_{len(tool_calls)}")
                            raw_args = fc.get("args")
                            args = dict(raw_args) if isinstance(raw_args, dict) else {}
                            tool_calls.append(ToolCall(id=fc_id, name=fc_name, arguments=args))
        except urllib.error.HTTPError as exc:
            err_body = ""
            try:
                err_body = exc.read().decode("utf-8", errors="replace").strip()
            except Exception:
                pass
            raise LlmError(f"{self.provider_name} HTTP {exc.code} from {url}: {err_body or exc.reason}") from exc
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise LlmError(f"{self.provider_name} streaming request failed ({url}): {exc}") from exc

        return LlmResponse(
            text="".join(text_parts),
            tool_calls=tool_calls,
            finish_reason=self._map_finish_reason(raw_finish or "STOP", tool_calls),
            usage=usage,
            model=model_name,
            provider=self.provider_name,
            reasoning="".join(reasoning_parts),
        )

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        gen_cfg: dict[str, Any] = {
            "temperature": temperature,
            "maxOutputTokens": max_tokens,
        }
        model_l = self.model.lower()
        is_gemini3 = model_l.startswith("gemini-3")
        is_gemini25 = model_l.startswith("gemini-2.5")
        effort = _normalize_reasoning_effort(getattr(self, "reasoning_effort", "auto"))
        budget = max(0, int(getattr(self, "thinking_budget", 0)))
        if effort == "auto" and budget == 0:
            if is_gemini25 or is_gemini3:
                gen_cfg["thinkingConfig"] = {"includeThoughts": True}
        elif effort == "off":
            if is_gemini3:
                gen_cfg["thinkingConfig"] = {"thinkingLevel": "minimal", "includeThoughts": False}
            else:
                gen_cfg["thinkingConfig"] = {"thinkingBudget": 0, "includeThoughts": False}
        else:
            if budget > 0:
                gen_cfg["thinkingConfig"] = {"includeThoughts": True, "thinkingBudget": budget}
            elif is_gemini3:
                gen_cfg["thinkingConfig"] = {
                    "includeThoughts": True,
                    "thinkingLevel": _GEMINI3_EFFORT_LEVELS[effort],
                }
            else:
                gen_cfg["thinkingConfig"] = {
                    "includeThoughts": True,
                    "thinkingBudget": _GEMINI_EFFORT_BUDGETS[effort],
                }

        merged_system, contents = self._build_contents(messages, system)
        payload: dict[str, Any] = {
            "contents": contents,
            "generationConfig": gen_cfg,
        }
        if merged_system:
            payload["systemInstruction"] = {"parts": [{"text": merged_system}]}
        if tools:
            decls = [_normalize_tool_schema(t) for t in tools]
            payload["tools"] = [{"functionDeclarations": decls}]

        if on_text_delta is not None:
            url = f"{self.base_url}/v1beta/models/{self.model}:streamGenerateContent?alt=sse"
            headers: dict[str, str] = {
                "Content-Type": "application/json",
                "Accept": "text/event-stream, application/json",
            }
            if self.api_key:
                headers["x-goog-api-key"] = self.api_key
            headers = _merge_headers(headers, self.extra_headers)
            return self._complete_streaming(
                url,
                payload,
                headers,
                on_text_delta=on_text_delta,
                on_reasoning_delta=on_reasoning_delta,
            )

        url = f"{self.base_url}/v1beta/models/{self.model}:generateContent"
        headers = {
            "Content-Type": "application/json",
        }
        if self.api_key:
            headers["x-goog-api-key"] = self.api_key
        headers = _merge_headers(headers, self.extra_headers)
        data = _http_post_json(
            url,
            payload,
            headers,
            timeout_s=self.timeout_s,
            provider_name=self.provider_name,
            track_response=self._track_response,
        )
        result = self._parse_json_response(data)
        if on_reasoning_delta is not None and result.reasoning:
            on_reasoning_delta(result.reasoning)
        return result


# ---------------------------------------------------------------------------
# 4. MockLlmProvider
# ---------------------------------------------------------------------------


class MockLlmProvider(LlmProvider):
    """离线单测与 `--mock-llm` 演示用 Mock 大模型 Provider。"""

    def __init__(
        self,
        responses: (
            list[LlmResponse]
            | Callable[[list[dict[str, Any]], str, list[dict[str, Any]] | None], LlmResponse]
            | None
        ) = None,
        *,
        model: str = "mock-model",
        provider_name: str = "mock",
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
        stream_chunk_chars: int = 0,
        stream_chunk_delay_s: float = 0.0,
    ) -> None:
        self.provider_name = provider_name
        self.api_format = "mock"
        self.base_url = ""
        self.extra_headers: dict[str, str] = {}
        self.model = model
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self._callback = responses if callable(responses) else None
        self._queue: deque[LlmResponse] = deque(responses) if isinstance(responses, list) else deque()
        self._has_explicit_queue = isinstance(responses, list)
        self.stream_chunk_chars = max(0, int(stream_chunk_chars))
        self.stream_chunk_delay_s = max(0.0, float(stream_chunk_delay_s))
        self.call_history: list[dict[str, Any]] = []

    def _emit_streamed(self, content: str, cb: Callable[[str], None] | None) -> None:
        if cb is None or not content:
            return
        if self.stream_chunk_chars <= 0:
            cb(content)
            return
        step = self.stream_chunk_chars
        for idx in range(0, len(content), step):
            cb(content[idx : idx + step])
            if self.stream_chunk_delay_s > 0:
                time.sleep(self.stream_chunk_delay_s)

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        self.call_history.append(
            {
                "messages": list(messages),
                "system": system,
                "tools": list(tools) if tools is not None else None,
                "temperature": temperature,
                "max_tokens": max_tokens,
            }
        )

        if self._callback is not None:
            resp = self._callback(messages, system, tools)
        elif self._has_explicit_queue:
            if not self._queue:
                raise LlmError("MockLlmProvider response queue exhausted")
            resp = self._queue.popleft()
        else:
            resp = LlmResponse(
                text="Mock response",
                finish_reason="stop",
                model=self.model,
                provider=self.provider_name,
            )

        if not resp.model:
            resp.model = self.model
        if not resp.provider:
            resp.provider = self.provider_name
        self._emit_streamed(resp.reasoning, on_reasoning_delta)
        self._emit_streamed(resp.text, on_text_delta)
        return resp


class UnconfiguredLlmProvider(LlmProvider):
    """尚未配置 API 密钥或第三方端点的待命占位 Provider（保障硬件工具与本地命令可离线使用）。"""

    configured: bool = False

    def __init__(
        self,
        *,
        provider_name: str = "unconfigured",
        model: str = "",
        reason: str = "",
        base_url: str = "",
        api_format: str = "openai",
        reasoning_effort: str = "auto",
        thinking_budget: int = 0,
    ) -> None:
        self.configured = False
        self.provider_name = (provider_name or "unconfigured").strip().lower() or "unconfigured"
        self.model = (model or "").strip()
        self.reason = (reason or "").strip() or "No AI model API configured yet."
        self.base_url = (base_url or "").strip().rstrip("/")
        self.api_format = (api_format or "openai").strip().lower() or "openai"
        self.reasoning_effort = _normalize_reasoning_effort(reasoning_effort)
        self.thinking_budget = max(0, int(thinking_budget))
        self.extra_headers: dict[str, str] = {}

    def complete(
        self,
        messages: list[dict[str, Any]],
        *,
        system: str = "",
        tools: list[dict[str, Any]] | None = None,
        temperature: float = 0.2,
        max_tokens: int = 4096,
        on_text_delta: Callable[[str], None] | None = None,
        on_reasoning_delta: Callable[[str], None] | None = None,
    ) -> LlmResponse:
        del messages, system, tools, temperature, max_tokens, on_text_delta, on_reasoning_delta
        raise LlmError(f"AI model not configured: {self.reason}")


# ---------------------------------------------------------------------------
# 工厂函数与配置优先级解析
# ---------------------------------------------------------------------------


def _load_agent_toml_section(toml_path: Path) -> dict[str, Any]:
    if not toml_path.is_file():
        return {}
    try:
        parsed = tomllib.loads(toml_path.read_text(encoding="utf-8"))
    except Exception as exc:
        raise LlmError(f"Failed to parse {toml_path}: {exc}") from exc
    sec = parsed.get("agent", {})
    if sec is None:
        return {}
    if not isinstance(sec, dict):
        raise LlmError(f"[agent] section in {toml_path} must be a table")
    return sec


def _pick_first_str(*candidates: Any) -> str | None:
    for item in candidates:
        if item is not None:
            s = str(item).strip()
            if s:
                return s
    return None


def _pick_first_int(*candidates: Any, default: int = 0) -> int:
    for item in candidates:
        if item is not None and not isinstance(item, bool):
            s = str(item).strip()
            if not s:
                continue
            try:
                return int(s)
            except ValueError as exc:
                raise LlmError(f"Invalid integer config value {item!r}") from exc
    return default


def create_provider(
    provider: str | None = None,
    *,
    model: str | None = None,
    api_key: str | None = None,
    base_url: str | None = None,
    api_format: str | None = None,
    extra_headers: dict[str, str] | str | None = None,
    timeout_s: float = 120.0,
    project_dir: str | None = None,
    reasoning_effort: str | None = None,
    thinking_budget: int | None = None,
) -> LlmProvider:
    """按优先级解析配置并创建对应的 `LlmProvider` 实例。

    优先级：
        显式入参 > `~/.config/mcu-harness/agent.toml` `[agent]`
        > 环境变量 (`MCU_AGENT_PROVIDER`, `MCU_AGENT_MODEL`, `MCU_AGENT_BASE_URL`, `MCU_AGENT_API_KEY`,
          `MCU_AGENT_API_FORMAT`, `MCU_AGENT_EXTRA_HEADERS`)
        > 厂商默认 preset（及厂商标准 API Key 环境变量）。

    工程目录 TOML 来自不可信的第三方仓库，只允许提供 `model`（仅当其未声明 `provider` 或与生效 provider 一致时）
    / `reasoning_effort` / `thinking_budget`；
    端点与凭据字段（`provider` / `base_url` / `api_key` / `api_format` / `extra_headers`）
    只取自显式入参、用户配置与环境变量，防止打开的工程把用户 API Key 发往其指定的服务器。
    """
    proj_sec: dict[str, Any] = {}
    if project_dir:
        proj_root = Path(project_dir).expanduser().resolve()
        proj_toml = proj_root / "mcu-harness.toml"
        if not proj_toml.is_file():
            alt_toml = proj_root / ".mcu-harness.toml"
            if alt_toml.is_file():
                proj_toml = alt_toml
        proj_sec = _load_agent_toml_section(proj_toml)

    user_toml = Path.home() / ".config" / "mcu-harness" / "agent.toml"
    user_sec = _load_agent_toml_section(user_toml)

    eff_provider = _pick_first_str(
        provider,
        user_sec.get("provider"),
        os.environ.get("MCU_AGENT_PROVIDER"),
        "openai",
    )
    assert eff_provider is not None
    eff_provider = eff_provider.lower()

    proj_provider = _pick_first_str(proj_sec.get("provider"))
    proj_model = proj_sec.get("model") if proj_provider is None or proj_provider.lower() == eff_provider else None
    eff_model = _pick_first_str(
        model,
        proj_model,
        user_sec.get("model"),
        os.environ.get("MCU_AGENT_MODEL"),
    )
    eff_base_url = _pick_first_str(
        base_url,
        user_sec.get("base_url"),
        os.environ.get("MCU_AGENT_BASE_URL"),
    )
    eff_api_key = _pick_first_str(
        api_key,
        user_sec.get("api_key"),
        os.environ.get("MCU_AGENT_API_KEY"),
    )
    eff_api_format = _pick_first_str(
        api_format,
        user_sec.get("api_format"),
        os.environ.get("MCU_AGENT_API_FORMAT"),
        "openai",
    )
    eff_api_format = _normalize_api_format(eff_api_format)
    if eff_provider == "custom" and eff_api_format == "openai" and (eff_base_url or "").strip().rstrip("/").endswith("/responses"):
        eff_api_format = "openai_responses"

    eff_reasoning_effort = _normalize_reasoning_effort(
        _pick_first_str(
            reasoning_effort,
            proj_sec.get("reasoning_effort"),
            user_sec.get("reasoning_effort"),
            os.environ.get("MCU_AGENT_REASONING_EFFORT"),
            "auto",
        )
    )
    eff_thinking_budget = _pick_first_int(
        thinking_budget,
        proj_sec.get("thinking_budget"),
        user_sec.get("thinking_budget"),
        os.environ.get("MCU_AGENT_THINKING_BUDGET"),
        default=0,
    )

    eff_extra_headers: dict[str, str] = {}
    for layer in (
        os.environ.get("MCU_AGENT_EXTRA_HEADERS"),
        user_sec.get("extra_headers"),
        extra_headers,
    ):
        if layer is not None and layer != "" and layer != {}:
            eff_extra_headers = _merge_headers(eff_extra_headers, _normalize_extra_headers(layer))

    if eff_provider == "mock":
        return MockLlmProvider(
            model=eff_model or "mock-model",
            reasoning_effort=eff_reasoning_effort,
            thinking_budget=eff_thinking_budget,
        )

    if eff_provider == "custom":
        validated_url = _validate_http_base_url(eff_base_url, provider_name="custom")
        if eff_api_format not in VALID_API_FORMATS:
            raise LlmError(
                f"Unsupported api_format {eff_api_format!r} (supported: {', '.join(VALID_API_FORMATS)})"
            )
        if eff_api_format == "anthropic":
            return AnthropicProvider(
                provider_name="custom",
                model=eff_model or "default",
                api_key=eff_api_key,
                base_url=validated_url,
                timeout_s=timeout_s,
                reasoning_effort=eff_reasoning_effort,
                thinking_budget=eff_thinking_budget,
                extra_headers=eff_extra_headers,
            )
        if eff_api_format == "gemini":
            return GeminiProvider(
                provider_name="custom",
                model=eff_model or "default",
                api_key=eff_api_key,
                base_url=validated_url,
                timeout_s=timeout_s,
                reasoning_effort=eff_reasoning_effort,
                thinking_budget=eff_thinking_budget,
                extra_headers=eff_extra_headers,
            )
        if eff_api_format == "openai_responses":
            return OpenAIResponsesProvider(
                provider_name="custom",
                model=eff_model or "default",
                api_key=eff_api_key,
                base_url=validated_url,
                timeout_s=timeout_s,
                reasoning_effort=eff_reasoning_effort,
                thinking_budget=eff_thinking_budget,
                extra_headers=eff_extra_headers,
            )
        return OpenAICompatProvider(
            provider_name="custom",
            model=eff_model or "default",
            api_key=eff_api_key,
            base_url=validated_url,
            timeout_s=timeout_s,
            reasoning_effort=eff_reasoning_effort,
            thinking_budget=eff_thinking_budget,
            extra_headers=eff_extra_headers,
        )

    if eff_provider == "anthropic":
        if not eff_api_key:
            eff_api_key = _pick_first_str(os.environ.get("ANTHROPIC_API_KEY"))
        if not eff_api_key:
            raise LlmError(
                "Missing API key for provider 'anthropic': set ANTHROPIC_API_KEY, MCU_AGENT_API_KEY, or [agent].api_key"
            )
        return AnthropicProvider(
            model=eff_model,
            api_key=eff_api_key,
            base_url=eff_base_url,
            timeout_s=timeout_s,
            reasoning_effort=eff_reasoning_effort,
            thinking_budget=eff_thinking_budget,
            extra_headers=eff_extra_headers,
        )

    if eff_provider == "gemini":
        if not eff_api_key:
            eff_api_key = _pick_first_str(os.environ.get("GEMINI_API_KEY"))
        if not eff_api_key:
            raise LlmError(
                "Missing API key for provider 'gemini': set GEMINI_API_KEY, MCU_AGENT_API_KEY, or [agent].api_key"
            )
        return GeminiProvider(
            model=eff_model,
            api_key=eff_api_key,
            base_url=eff_base_url,
            timeout_s=timeout_s,
            reasoning_effort=eff_reasoning_effort,
            thinking_budget=eff_thinking_budget,
            extra_headers=eff_extra_headers,
        )

    if eff_provider in OPENAI_COMPAT_PRESETS:
        preset = OPENAI_COMPAT_PRESETS[eff_provider]
        env_key_name = str(preset["api_key_env"])
        if not eff_api_key:
            eff_api_key = _pick_first_str(os.environ.get(env_key_name))
        if preset["require_key"] and not eff_api_key:
            raise LlmError(
                f"Missing API key for provider {eff_provider!r}: "
                f"set {env_key_name}, MCU_AGENT_API_KEY, or [agent].api_key"
            )
        if eff_api_format == "openai_responses":
            return OpenAIResponsesProvider(
                provider_name=eff_provider,
                model=eff_model,
                api_key=eff_api_key,
                base_url=eff_base_url,
                timeout_s=timeout_s,
                reasoning_effort=eff_reasoning_effort,
                thinking_budget=eff_thinking_budget,
                extra_headers=eff_extra_headers,
            )
        return OpenAICompatProvider(
            provider_name=eff_provider,
            model=eff_model,
            api_key=eff_api_key,
            base_url=eff_base_url,
            timeout_s=timeout_s,
            reasoning_effort=eff_reasoning_effort,
            thinking_budget=eff_thinking_budget,
            extra_headers=eff_extra_headers,
        )

    supported = ", ".join(sorted([*OPENAI_COMPAT_PRESETS.keys(), "anthropic", "gemini", "custom", "mock"]))
    raise LlmError(f"Unknown LLM provider {eff_provider!r} (supported: {supported})")


def list_provider_models(
    provider: str | None = None,
    *,
    api_key: str | None = None,
    base_url: str | None = None,
    api_format: str | None = None,
    extra_headers: dict[str, str] | str | None = None,
    timeout_s: float = 15.0,
    project_dir: str | None = None,
) -> list[str]:
    """查询配置端点支持的可用模型 ID 列表（支持 OpenAI / Anthropic / Gemini 兼容接口）。"""
    prov = create_provider(
        provider,
        model="default",
        api_key=api_key,
        base_url=base_url,
        api_format=api_format,
        extra_headers=extra_headers,
        timeout_s=timeout_s,
        project_dir=project_dir,
    )
    if isinstance(prov, MockLlmProvider):
        return ["mock-model"]

    extra = getattr(prov, "extra_headers", {})
    if isinstance(prov, (OpenAICompatProvider, OpenAIResponsesProvider)):
        url = f"{prov.base_url}/models"
        headers: dict[str, str] = {"Accept": "application/json"}
        if prov.api_key:
            headers["Authorization"] = f"Bearer {prov.api_key}"
        headers = _merge_headers(headers, extra)
        data = _http_get_json(url, headers, timeout_s=timeout_s, provider_name=prov.provider_name)
        raw_items = data.get("data", []) if isinstance(data, dict) else (data if isinstance(data, list) else [])
        models = [
            str(item.get("id") if isinstance(item, dict) else item).strip()
            for item in raw_items
            if (isinstance(item, dict) and item.get("id")) or isinstance(item, str)
        ]
        return sorted({m for m in models if m})

    if isinstance(prov, AnthropicProvider):
        url = f"{prov.base_url}/v1/models"
        headers = {
            "Accept": "application/json",
            "anthropic-version": prov.ANTHROPIC_VERSION,
        }
        if prov.api_key:
            headers["x-api-key"] = prov.api_key
        headers = _merge_headers(headers, extra)
        data = _http_get_json(url, headers, timeout_s=timeout_s, provider_name=prov.provider_name)
        raw_items = data.get("data", []) if isinstance(data, dict) else []
        models = [
            str(item.get("id") or "").strip()
            for item in raw_items
            if isinstance(item, dict) and item.get("id")
        ]
        return sorted({m for m in models if m})

    if isinstance(prov, GeminiProvider):
        url = f"{prov.base_url}/v1beta/models"
        headers = {"Accept": "application/json"}
        if prov.api_key:
            headers["x-goog-api-key"] = prov.api_key
        headers = _merge_headers(headers, extra)
        data = _http_get_json(url, headers, timeout_s=timeout_s, provider_name=prov.provider_name)
        raw_items = data.get("models", []) if isinstance(data, dict) else []
        models = []
        for item in raw_items:
            if not isinstance(item, dict):
                continue
            name = str(item.get("name") or "").strip()
            if name.startswith("models/"):
                name = name[len("models/") :]
            if name:
                models.append(name)
        return sorted({m for m in models if m})

    return []
