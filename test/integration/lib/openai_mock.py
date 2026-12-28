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
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE = sys.argv[1]
LOG_FILE = sys.argv[2]
LOCK = threading.Lock()
EMBED_MODEL = os.environ.get("MOCK_EMBED_MODEL", "mock-embed")
EMBED_DIM = int(os.environ.get("MOCK_EMBED_DIM", "8"))
CHAT_ONLY = os.environ.get("MOCK_CHAT_ONLY", "") in ("1", "true", "yes")
MOCK_BIND = os.environ.get("MOCK_BIND", "127.0.0.1")
MOCK_DISTILL = os.environ.get("MOCK_DISTILL", "") in ("1", "true", "yes")
MOCK_REPLY_TEXT = os.environ.get("MOCK_REPLY_TEXT", "MOCK_OK")
MOCK_FINISH_REASON = os.environ.get("MOCK_FINISH_REASON", "")
MOCK_CHECKPOINT_DELAY = float(os.environ.get("MOCK_CHECKPOINT_DELAY", "0") or "0")
MOCK_CHAT_DELAY = float(os.environ.get("MOCK_CHAT_DELAY", "0") or "0")
MOCK_REQUIRE_AUTH = os.environ.get("MOCK_REQUIRE_AUTH", "")
MOCK_REQUIRE_HEADER = os.environ.get("MOCK_REQUIRE_HEADER", "")
MOCK_TOOL_PATH = os.environ.get("MOCK_TOOL_PATH", "")
MOCK_TOOL_CONTENT = os.environ.get("MOCK_TOOL_CONTENT", "generated-by-mock")
MOCK_MEMORY_TOOL = os.environ.get("MOCK_MEMORY_TOOL", "") in ("1", "true", "yes")
MOCK_ORDER_SEQUENCE = os.environ.get("MOCK_ORDER_SEQUENCE", "") in ("1", "true", "yes")
MOCK_REPEAT_SEQUENCE = os.environ.get("MOCK_REPEAT_SEQUENCE", "") in ("1", "true", "yes")
MOCK_USAGE_TOTAL = max(2, int(os.environ.get("MOCK_USAGE_TOTAL", "5")))
MOCK_USAGE_PROMPT = min(3, MOCK_USAGE_TOTAL - 1)
MOCK_USAGE_COMPLETION = MOCK_USAGE_TOTAL - MOCK_USAGE_PROMPT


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

    def _embeddings_authorized(self):
        if MOCK_REQUIRE_AUTH and (self.headers.get("Authorization") or "") != MOCK_REQUIRE_AUTH:
            return False
        if MOCK_REQUIRE_HEADER:
            name, sep, value = MOCK_REQUIRE_HEADER.partition(":")
            if not sep or (self.headers.get(name.strip()) or "") != value.strip():
                return False
        return True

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
            if not self._embeddings_authorized():
                self._json(401, {"error": {"message": "unauthorized"}})
                return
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
        text = MOCK_REPLY_TEXT
        messages = body.get("messages") or []

        def msg_text(m):
            c = m.get("content")
            if isinstance(c, list):
                return "".join(
                    p.get("text", "") for p in c if isinstance(p, dict)
                )
            return c or ""

        last_user = max(
            (i for i, m in enumerate(messages) if m.get("role") == "user"),
            default=-1,
        )
        turn_messages = messages[last_user + 1:] if last_user >= 0 else messages
        turn_tool_results = [
            m for m in turn_messages if m.get("role") in ("tool", "function")
        ]
        system_text = " ".join(
            msg_text(m) for m in messages if m.get("role") == "system"
        ).lower()
        reasoning = None
        is_checkpoint = "session checkpoint agent" in system_text
        if is_checkpoint and MOCK_CHECKPOINT_DELAY > 0:
            time.sleep(MOCK_CHECKPOINT_DELAY)
        if (not is_checkpoint) and MOCK_CHAT_DELAY > 0:
            time.sleep(MOCK_CHAT_DELAY)
        if is_checkpoint:
            text = json.dumps({
                "task": "COMPACT_TASK_SENTINEL",
                "decisions": ["COMPACT_DECISION_SENTINEL"],
                "files_changed": ["compact_sentinel.txt"],
                "interfaces": ["compact_interface_sentinel"],
                "open_threads": ["compact_thread_sentinel"],
            })
        elif MOCK_DISTILL and "skill distiller" in system_text:
            text = json.dumps({
                "id": "mock-distilled-skill",
                "name": "Mock distilled skill",
                "description": "Mock proposal for consent tests",
                "body": "1. Inspect the project.\n2. Run the checks.",
            })
        has_tool_result = any(
            m.get("role") in ("tool", "function") for m in messages
        )
        tool_call = None
        def read_call(call_id, path):
            return {
                "id": call_id,
                "type": "function",
                "function": {
                    "name": "read",
                    "arguments": json.dumps({
                        "path": path,
                        "offset": 0,
                        "limit": 10,
                    }),
                },
            }
        if os.environ.get("MOCK_M1") and "team role:" in system_text:
            task = msg_text(messages[last_user])
            if ("team transient" in task and "Task review1" in task and
                    body.get("model") == "review-model"):
                self._json(503, {"error": {"message": "temporary outage"}})
                return
            if "Task plan" in task and "team retry" in task and not os.path.exists(LOG_FILE + ".go"):
                self._json(400, {"error": {"message": "forced model error"}})
                return
            if (("team hold" in task and "Task explore1" in task) or
                    ("team stale" in task and "Task review1" in task)):
                for _ in range(240):
                    if os.path.exists(LOG_FILE + ".go"):
                        break
                    time.sleep(0.1)
            if "Task plan" in task:
                text = json.dumps({"investigations": ["inspect", "inspect"],
                                   "changes": ["first", "second"]})
            elif "Task dev" in task and not turn_tool_results:
                name = "two.txt" if "Task dev2" in task else "one.txt"
                if "team conflict" in task:
                    name = "one.txt"
                if "team metadata" in task:
                    name = ".par/team-note"
                content = "done" if "team exact" in task else "done\n"
                if "team mixed" in task:
                    content = "done\n" if name == "one.txt" else "done"
                text = None
                tool_call = {"id": "call_team", "type": "function", "function": {
                    "name": "write", "arguments": json.dumps({
                        "path": name, "content": content, "create_dirs": False})}}
            elif "Task verify" in task and not turn_tool_results:
                text = None
                tool_call = {"id": "call_verify", "type": "function", "function": {
                    "name": "bash", "arguments": json.dumps({"argv": ["make", "test"]})}}
            elif "Task review1" in task and "team rework" in task:
                text = "Changes requested\nRepeat verification"
            elif "team role: reviewer" in system_text:
                text = "Passed\nInspected"
            elif "Task deliver" in task:
                text = "TEAM_DELIVERED"
            else:
                text = "Team response"
        elif os.environ.get("MOCK_M1") and last_user >= 0:
            task = msg_text(messages[last_user])
            if (task.startswith("M1_hold") or task == "M4_wait" or
                    (task == "M1_edit" and turn_tool_results)):
                for _ in range(300):
                    if os.path.exists(LOG_FILE + ".go"):
                        break
                    time.sleep(0.1)
            if task == "M1_propose":
                text = "/team"
            elif task == "M1_goal" and not turn_tool_results:
                tool_call = {
                    "id": "call_goal", "type": "function",
                    "function": {"name": "goal_done", "arguments": json.dumps({
                        "summary": "Complete, ready for verification"})}}
                text = None
            elif task in ("M3_check", "M3_read") and not turn_tool_results:
                argv = ["make", "test"] if task == "M3_check" else ["ls"]
                tool_call = {
                    "id": "call_" + str(last_user), "type": "function",
                    "function": {"name": "bash", "arguments": json.dumps({"argv": argv})}}
                text = None
            elif task.startswith("M4_") and not turn_tool_results:
                name = "bash"
                args = {"argv": ["make", "test"]}
                if task.startswith("M4_write"):
                    name = "write"
                    args = {"path": task.split(" ", 1)[1], "content": "edited", "create_dirs": False}
                elif task.startswith("M4_touch"):
                    args = {"argv": ["touch", task.split(" ", 1)[1]]}
                tool_call = {
                    "id": "call_" + str(last_user), "type": "function",
                    "function": {"name": name, "arguments": json.dumps(args)}}
                text = None
            elif task == "M1_shell" and not turn_tool_results:
                tool_call = {
                    "id": "call_shell", "type": "function",
                    "function": {"name": "bash", "arguments": json.dumps({
                        "argv": ["touch", "should-not-exist"]})}}
                text = None
            elif task == "M10_patch" and not turn_tool_results:
                patch = ("--- a/skip.txt\n+++ b/skip.txt\n@@ -1 +1 @@\n-old\n+wrong\n"
                         "--- a/add.txt\n+++ b/add.txt\n@@ -1 +1 @@\n-old\n"
                         "\\ No newline at end of file\n+new\n"
                         "--- a/drop.txt\n+++ b/drop.txt\n@@ -1 +1 @@\n-old\n+new\n"
                         "\\ No newline at end of file\n")
                tool_call = {
                    "id": "call_patch", "type": "function",
                    "function": {"name": "apply_patch", "arguments": json.dumps({
                        "patch": patch, "dry_run": False})}}
                text = None
            elif task.startswith("M1_edit") and not turn_tool_results:
                edits = [{"old": f"before-{i}", "new": f"after-{i}"}
                         for i in range(1, 10)]
                if "again" in task:
                    edits = [edits[3]]
                if "long" in task:
                    edits[8]["new"] = "多行修改" * 500
                tool_call = {
                    "id": "call_" + task, "type": "function",
                    "function": {"name": "edit", "arguments": json.dumps({
                        "path": "./work.txt", "edits": edits})}}
                text = None
            else:
                text = "DONE_" + task
        elif MOCK_ORDER_SEQUENCE:
            step = len(turn_tool_results)
            if step == 0:
                text = "ORDER_START"
                tool_call = read_call("call_order_1", "a.txt")
            elif step == 1:
                text = None
                reasoning = "ORDER_THINK_1"
                tool_call = read_call("call_order_2", "b.txt")
            elif step == 2:
                text = None
                reasoning = "ORDER_THINK_2"
                tool_call = read_call("call_order_3", "c.txt")
            else:
                text = "ORDER_DONE"
        elif MOCK_REPEAT_SEQUENCE:
            step = len(turn_tool_results)
            if step < 4:
                text = None
                tool_call = read_call(
                    "call_repeat_%d" % (step + 1), "a.txt"
                )
            else:
                text = "REPEAT_DONE"
        elif MOCK_MEMORY_TOOL:
            if not turn_tool_results:
                text = "Trying project memory."
                user_count = sum(
                    1 for m in messages if m.get("role") == "user"
                )
                tool_call = {
                    "id": "call_memory_%d" % user_count,
                    "type": "function",
                    "function": {
                        "name": "remember_memory",
                        "arguments": json.dumps({
                            "kind": "convention",
                            "content": "mock project convention",
                            "summary": "mock memory",
                        }),
                    },
                }
            else:
                result_text = msg_text(turn_tool_results[-1])
                if "/memory consent on" in result_text:
                    text = result_text
                else:
                    text = "MEMORY_SAVED"
        elif MOCK_TOOL_PATH and not has_tool_result:
            text = None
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

            def stream_chunk(delta, finish=None, usage=None):
                chunk = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion.chunk",
                    "model": model,
                    "choices": [{
                        "index": 0,
                        "delta": delta,
                        "finish_reason": finish,
                    }],
                }
                if usage is not None:
                    chunk["usage"] = usage
                self.wfile.write(
                    ("data: " + json.dumps(chunk) + "\n\n").encode("utf-8")
                )
                self.wfile.flush()

            if reasoning:
                stream_chunk({"reasoning_content": reasoning})
            if text:
                for piece in [text[:4], text[4:]]:
                    stream_chunk({"content": piece})
            if tool_call is not None:
                stream_chunk({"tool_calls": [{
                    "index": 0,
                    "id": tool_call["id"],
                    "type": "function",
                    "function": tool_call["function"],
                }]})
            stream_chunk(
                {},
                finish=("tool_calls" if tool_call else (MOCK_FINISH_REASON or "stop")),
                usage={
                    "prompt_tokens": MOCK_USAGE_PROMPT,
                    "completion_tokens": MOCK_USAGE_COMPLETION,
                    "total_tokens": MOCK_USAGE_TOTAL,
                },
            )
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
            return
        message = {"role": "assistant", "content": text}
        finish_reason = MOCK_FINISH_REASON or "stop"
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
                "prompt_tokens": MOCK_USAGE_PROMPT,
                "completion_tokens": MOCK_USAGE_COMPLETION,
                "total_tokens": MOCK_USAGE_TOTAL,
            },
        })


def main():
    server = ThreadingHTTPServer((MOCK_BIND, 0), Handler)
    with open(PORT_FILE, "w", encoding="utf-8") as f:
        f.write(str(server.server_address[1]))
        f.flush()
    server.serve_forever()


if __name__ == "__main__":
    main()
