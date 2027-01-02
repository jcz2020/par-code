"""Loopback-only SSE fault injection. Record counts and request equality, never prompts."""
import json
import sys
from collections import Counter
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

port_file, log = map(Path, sys.argv[1:])
previous = {}
counts = Counter()


def event(delta, finish=None):
    choice = {"index": 0, "delta": delta, "finish_reason": finish}
    return b"data: " + json.dumps({"choices": [choice]}).encode() + b"\n\n"


def chunk(data):
    return b"%x\r\n" % len(data) + data + b"\r\n"


class Provider(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        self.close_connection = True
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        messages = body["messages"]
        case = next(m["content"] for m in reversed(messages) if m["role"] == "user")
        if isinstance(case, list):
            case = case[0]["text"]
        if "FINAL INSTRUCTION" in case:
            case = "synthesize"
        tools = [m for m in messages if m["role"] == "tool"]
        repeat = previous.get(case) == body
        previous[case] = body
        counts[case] += 1
        with log.open("a") as f:
            print(case, len(tools), "PROBE_VALUE" in str(tools), repeat, file=f)

        failures = {"unauthorized": 401, "limited": 429, "unavailable": 503}
        if case in failures:
            self.send_error(failures[case])
            return
        if (case in ("always", "cancel", "synthesize")
                or (case == "plan-once" and not repeat)
                or (case == "recover" and counts[case] <= 2)):
            return  # EOF before the HTTP status line

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        if case == "once" and not repeat:
            self.wfile.write(b"0\r\n\r\n")  # clean HTTP end, missing SSE terminator
            return
        call = {"index": 0, "id": "call_probe", "type": "function",
                "function": {"name": "read", "arguments": '{"path":"file.txt","offset":0,"limit":10}'}}
        if case in ("partial", "reasoning", "incomplete-tool"):
            call["function"]["arguments"] = "{"
            delta = {"partial": {"content": "PARTIAL_TEXT"},
                     "reasoning": {"reasoning_content": "PARTIAL_THOUGHT"},
                     "incomplete-tool": {"tool_calls": [call]}}[case]
            self.wfile.write(chunk(event(delta)) + b"20\r\nabc")
            return
        if case == "tool-once" and not tools:
            data = event({"tool_calls": [call]}) + event({}, "tool_calls")
        elif case == "tool-once" and not repeat:
            self.wfile.write(b"80\r\nabc")  # truncated first chunk after the read
            return
        else:
            data = event({"content": "OK_" + case}) + event({}, "stop")
        self.wfile.write(chunk(data + b"data: [DONE]\n\n") + b"0\r\n\r\n")


server = HTTPServer(("127.0.0.1", 0), Provider)
port_file.write_text(str(server.server_port))
server.serve_forever()
