#!/usr/bin/env python3
"""Minimal loopback OpenAI-compatible provider for CLI integration tests.

Usage: openai_mock.py PORT_FILE LOG_FILE
Writes the chosen TCP port to PORT_FILE before serving; appends one JSON
object per HTTP request (method, path, headers, body) to LOG_FILE.
Supports GET /v1/models and POST /v1/chat/completions (streaming and not).
"""
import hashlib
import json
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE = sys.argv[1]
LOG_FILE = sys.argv[2]
LOCK = threading.Lock()
EMBED_MODEL = os.environ.get("MOCK_EMBED_MODEL", "mock-embed")
EMBED_DIM = int(os.environ.get("MOCK_EMBED_DIM", "8"))
CHAT_ONLY = os.environ.get("MOCK_CHAT_ONLY", "") in ("1", "true", "yes")
MOCK_TOOL_PATH = os.environ.get("MOCK_TOOL_PATH", "")
MOCK_TOOL_CONTENT = os.environ.get("MOCK_TOOL_CONTENT", "generated-by-mock")


def embed_vector(text, dim):
    """Deterministic concept vectors so semantic recall is testable without an LLM."""
    t = text.lower()
    buckets = [
        ["auth", "login", "authentication", "session", "认证", "登录", "鉴权"],
        ["indent", "format", "spaces", "style", "缩进", "格式", "两空格"],
        ["database", "sqlite", "save", "db", "数据库", "保存"],
        ["test", "dune", "runtest", "测试"],
        ["ui", "tui", "render", "界面"],
        ["error", "fail", "失败", "错误"],
        ["memory", "remember", "记忆"],
        ["project", "rule", "instruction", "项目", "指令"],
    ]
    vec = [0.0] * dim
    for i, keys in enumerate(buckets):
        if i >= dim:
            break
        if any(k in t for k in keys):
            vec[i] = 1.0
    if not any(vec):
        digest = hashlib.sha256(t.encode("utf-8")).digest()
        for j in range(dim):
            vec[j] = (digest[j % len(digest)] % 9) / 10.0
        if not any(vec):
            vec[dim - 1] = 0.1
    return vec


def log_request(method, path, headers, body):
    entry = {
        "method": method,
        "path": path,
        "headers": {k.lower(): v for k, v in headers.items()},
        "body": body,
    }
    with LOCK:
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _json(self, status, obj):
        data = json.dumps(obj).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        log_request("GET", self.path, dict(self.headers), None)
        if self.path.rstrip("/").endswith("/models") and "/v1/" in self.path:
            data = [{"id": "mock-chat", "object": "model"}]
            if not CHAT_ONLY:
                data.append({"id": EMBED_MODEL, "object": "model"})
            self._json(200, {"object": "list", "data": data})
        elif self.path.rstrip("/").endswith("/api/v0/models"):
            data = [{"id": "mock-chat", "type": "llm"}]
            if not CHAT_ONLY:
                data.append({"id": EMBED_MODEL, "type": "embeddings"})
            self._json(200, {"object": "list", "data": data})
        elif self.path.rstrip("/").endswith("/api/tags"):
            models = [{"name": "mock-chat:latest"}]
            if not CHAT_ONLY:
                models.append({"name": EMBED_MODEL + ":latest"})
            self._json(200, {"models": models})
        else:
            self._json(404, {"error": {"message": "not found"}})

    def do_POST(self):
        length = int(self.headers.get("content-length", "0") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            body = json.loads(raw.decode("utf-8"))
        except Exception:
            body = {"_raw": raw.decode("utf-8", "replace")}
        log_request("POST", self.path, dict(self.headers), body)
        if self.path.rstrip("/").endswith("/embeddings"):
            if CHAT_ONLY:
                self._json(404, {"error": {"message": "embeddings unsupported"}})
                return
            model = body.get("model", EMBED_MODEL)
            inp = body.get("input", [])
            texts = [inp] if isinstance(inp, str) else (inp or [])
            data = []
            for i, text in enumerate(texts):
                if not isinstance(text, str):
                    text = json.dumps(text, ensure_ascii=False)
                data.append({
                    "object": "embedding",
                    "index": i,
                    "embedding": embed_vector(text, EMBED_DIM),
                })
            self._json(200, {
                "object": "list",
                "model": model,
                "data": data,
                "usage": {"prompt_tokens": max(1, len(texts)), "total_tokens": max(1, len(texts))},
            })
            return
        if not self.path.rstrip("/").endswith("/chat/completions"):
            self._json(404, {"error": {"message": "not found"}})
            return
        model = body.get("model", "mock-chat")
        text = "MOCK_OK"
        messages = body.get("messages") or []

        def msg_text(m):
            c = m.get("content")
            if isinstance(c, list):
                return "".join(
                    p.get("text", "") for p in c if isinstance(p, dict)
                )
            return c or ""

        system_text = " ".join(
            msg_text(m) for m in messages if m.get("role") == "system"
        ).lower()
        if "session checkpoint agent" in system_text:
            text = json.dumps({
                "task": "COMPACT_TASK_SENTINEL",
                "decisions": ["COMPACT_DECISION_SENTINEL"],
                "files_changed": ["compact_sentinel.txt"],
                "interfaces": ["compact_interface_sentinel"],
                "open_threads": ["compact_thread_sentinel"],
            })
        has_tool_result = any(
            m.get("role") in ("tool", "function") for m in messages
        )
        tool_call = None
        if MOCK_TOOL_PATH and not has_tool_result:
            tool_call = {
                "id": "call_mock_write_1",
                "type": "function",
                "function": {
                    "name": "write",
                    "arguments": json.dumps({
                        "path": MOCK_TOOL_PATH,
                        "content": MOCK_TOOL_CONTENT,
                        "create_dirs": False,
                    }),
                },
            }
        if body.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()
            if tool_call is not None:
                chunk = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion.chunk",
                    "model": model,
                    "choices": [{
                        "index": 0,
                        "delta": {"tool_calls": [{
                            "index": 0,
                            "id": tool_call["id"],
                            "type": "function",
                            "function": tool_call["function"],
                        }]},
                        "finish_reason": None,
                    }],
                }
                self.wfile.write(
                    ("data: " + json.dumps(chunk) + "\n\n").encode("utf-8")
                )
                self.wfile.flush()
            else:
                for piece in [text[:4], text[4:]]:
                    chunk = {
                        "id": "chatcmpl-mock",
                        "object": "chat.completion.chunk",
                        "model": model,
                        "choices": [
                            {"index": 0, "delta": {"content": piece}, "finish_reason": None}
                        ],
                    }
                    self.wfile.write(
                        ("data: " + json.dumps(chunk) + "\n\n").encode("utf-8")
                    )
                    self.wfile.flush()
            done = {
                "id": "chatcmpl-mock",
                "object": "chat.completion.chunk",
                "model": model,
                "choices": [
                    {
                        "index": 0,
                        "delta": {},
                        "finish_reason": "tool_calls" if tool_call else "stop",
                    }
                ],
                "usage": {
                    "prompt_tokens": 3,
                    "completion_tokens": 2,
                    "total_tokens": 5,
                },
            }
            self.wfile.write(
                ("data: " + json.dumps(done) + "\n\n").encode("utf-8")
            )
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
            return
        message = {"role": "assistant", "content": text}
        finish_reason = "stop"
        if tool_call is not None:
            message = {
                "role": "assistant",
                "content": None,
                "tool_calls": [tool_call],
            }
            finish_reason = "tool_calls"
        self._json(200, {
            "id": "chatcmpl-mock",
            "object": "chat.completion",
            "model": model,
            "choices": [
                {
                    "index": 0,
                    "message": message,
                    "finish_reason": finish_reason,
                }
            ],
            "usage": {
                "prompt_tokens": 3,
                "completion_tokens": 2,
                "total_tokens": 5,
            },
        })


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(PORT_FILE, "w", encoding="utf-8") as f:
        f.write(str(server.server_address[1]))
        f.flush()
    server.serve_forever()


if __name__ == "__main__":
    main()
