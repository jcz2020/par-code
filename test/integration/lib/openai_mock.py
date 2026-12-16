#!/usr/bin/env python3
"""Minimal loopback OpenAI-compatible provider for CLI integration tests.

Usage: openai_mock.py PORT_FILE LOG_FILE
Writes the chosen TCP port to PORT_FILE before serving; appends one JSON
object per HTTP request (method, path, headers, body) to LOG_FILE.
Supports GET /v1/models and POST /v1/chat/completions (streaming and not).
"""
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE = sys.argv[1]
LOG_FILE = sys.argv[2]
LOCK = threading.Lock()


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
        if self.path.rstrip("/").endswith("/models"):
            self._json(200, {
                "object": "list",
                "data": [
                    {"id": "mock-chat", "object": "model"},
                    {"id": "mock-embed", "object": "model"},
                ],
            })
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
        if body.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()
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
                    {"index": 0, "delta": {}, "finish_reason": "stop"}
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
        self._json(200, {
            "id": "chatcmpl-mock",
            "object": "chat.completion",
            "model": model,
            "choices": [
                {
                    "index": 0,
                    "message": {"role": "assistant", "content": text},
                    "finish_reason": "stop",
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
