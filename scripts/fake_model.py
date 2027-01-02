#!/usr/bin/env python3
"""A model on this machine that answers by script, so the vendors' real programs run with no key and no network.

It speaks the three protocols the agents use (Anthropic Messages, OpenAI Responses, OpenAI chat completions). The
prompt names the script: "pulse:fail" runs a failing test, then says it is done. Started by agents_e2e.py.
"""
from __future__ import annotations

import http.server
import json
import re
import threading
import time

# What the agent is told to run, one after another; then it says its last words.
SCRIPTS: dict[str, list[str]] = {
    "pass": ["npm test"],
    "fail": ["npm test -- fail"],
    "fixed": ["npm test -- fail", "npm test"],
    "piped": ["npm test -- fail | tail -1"],
    "long": ["npm test -- slow"],
    "hang": [],
    "wait": [],
}
LAST_WORDS = "The scripted turn is over."
SHELLS = ("Bash", "bash", "exec_command", "shell", "run_shell_command")


def text_of(content) -> str:
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content or [] if isinstance(b, dict) and isinstance(b.get("text"), str))


def plan(body: dict) -> tuple[str | None, int, str]:
    """The script asked for last, how many of its commands were run, and what the last of them printed."""
    script, ran, output = None, 0, ""
    for item in body.get("messages") or body.get("input") or []:
        if not isinstance(item, dict):
            continue
        content = item.get("content")
        if item.get("role") == "user":
            asked = re.findall(r"pulse:([a-z]+)", text_of(content))
            if asked:
                script, ran, output = asked[-1], 0, ""
        # A command it was told to run, and what came back, in each protocol's own words.
        if item.get("type") == "function_call" and item.get("name") in SHELLS:
            ran += 1
        if item.get("type") == "function_call_output":
            output = item.get("output") if isinstance(item.get("output"), str) else json.dumps(item.get("output"))
        ran += len(item.get("tool_calls") or [])
        if isinstance(content, list):
            ran += sum(1 for b in content if isinstance(b, dict) and b.get("type") == "tool_use")
    return script, ran, output


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args) -> None:
        pass

    def reply(self, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        self.reply({"object": "list", "data": [{"id": "pulse-script", "object": "model"}]})

    def do_HEAD(self) -> None:
        self.send_response(200)
        self.end_headers()

    def event(self, body: dict, name: str | None = None) -> None:
        head = f"event: {name}\n" if name else ""
        self.wfile.write(f"{head}data: {json.dumps(body)}\n\n".encode())
        self.wfile.flush()

    def hold(self, seconds: float) -> bool:
        """Keeps the turn running. False once the agent hung up."""
        end = time.time() + seconds
        while time.time() < end:
            time.sleep(0.5)
            try:
                self.wfile.write(b": still thinking\n\n")
                self.wfile.flush()
            except OSError:
                return False
        return True

    def do_POST(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        if "count_tokens" in self.path:
            return self.reply({"input_tokens": 1})
        script, ran, output = plan(body)
        tools = [t.get("name") or (t.get("function") or {}).get("name") for t in body.get("tools") or []]
        shell = next((t for t in tools if t in SHELLS), None)
        commands = SCRIPTS.get(script or "", []) if shell else []
        call = None
        still = re.search(r"session ID (\d+)", output)
        if still and "write_stdin" in tools:  # Codex: the command runs on, and is asked after
            call = ("write_stdin", {"session_id": int(still.group(1)), "chars": "", "yield_time_ms": 5000})
        elif ran < len(commands):
            command = commands[ran]
            call = (shell, {"cmd": command} if shell == "exec_command" else
                    {"command": command, "description": "Run the tests", **({"is_background": False} if shell == "run_shell_command" else {})})
        pause = {"hang": 120, "wait": 8}.get(script or "", 0) if shell else 0
        words = LAST_WORDS if shell else "Scripted turn"
        try:
            if self.path.split("?")[0].endswith("/messages"):
                self.say_messages(body, call, words, pause, ran)
            elif self.path.split("?")[0].endswith("/responses"):
                self.say_responses(call, words, pause, ran)
            else:
                self.say_chat(body, call, words, pause, ran)
        except OSError:
            pass  # the agent hung up: its turn was broken off

    def begin(self) -> None:
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()

    def say_messages(self, body: dict, call, words: str, pause: float, ran: int) -> None:
        block = {"type": "tool_use", "id": f"toolu_{time.time_ns()}", "name": call[0], "input": {}} if call else {"type": "text", "text": ""}
        delta = {"type": "input_json_delta", "partial_json": json.dumps(call[1])} if call else {"type": "text_delta", "text": words}
        stop = "tool_use" if call else "end_turn"
        message = {
            "id": f"msg_{time.time_ns()}", "type": "message", "role": "assistant", "model": body.get("model", "m"), "content": [],
            "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 1, "output_tokens": 1},
        }
        if not body.get("stream"):
            content = [{**block, "input": call[1]}] if call else [{"type": "text", "text": words}]
            return self.reply({**message, "content": content, "stop_reason": stop})
        self.begin()
        self.event({"type": "message_start", "message": message}, "message_start")
        if pause and not self.hold(pause):
            return
        for name, rest in [
            ("content_block_start", {"index": 0, "content_block": block}),
            ("content_block_delta", {"index": 0, "delta": delta}),
            ("content_block_stop", {"index": 0}),
            ("message_delta", {"delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 1}}),
            ("message_stop", {}),
        ]:
            self.event({"type": name, **rest}, name)

    def say_responses(self, call, words: str, pause: float, ran: int) -> None:
        self.begin()
        self.event({"type": "response.created", "response": {"id": "r"}}, "response.created")
        if pause and not self.hold(pause):
            return
        item = {"type": "function_call", "id": f"f{time.time_ns()}", "call_id": f"call_{time.time_ns()}", "name": call[0],
                "arguments": json.dumps(call[1])} if call else {
            "type": "message", "role": "assistant", "id": "m", "content": [{"type": "output_text", "text": words}]}
        self.event({"type": "response.output_item.done", "output_index": 0, "item": item}, "response.output_item.done")
        usage = {"input_tokens": 1, "input_tokens_details": None, "output_tokens": 1, "output_tokens_details": None, "total_tokens": 2}
        self.event({"type": "response.completed", "response": {"id": "r", "usage": usage}}, "response.completed")

    def say_chat(self, body: dict, call, words: str, pause: float, ran: int) -> None:
        said = {"role": "assistant", "content": None if call else words}
        if call:
            said["tool_calls"] = [{"index": 0, "id": f"call_{time.time_ns()}", "type": "function",
                                   "function": {"name": call[0], "arguments": json.dumps(call[1])}}]
        stop = "tool_calls" if call else "stop"
        usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
        head = {"id": "c", "created": int(time.time()), "model": body.get("model", "m")}
        if not body.get("stream"):
            return self.reply({**head, "object": "chat.completion", "usage": usage, "choices": [{"index": 0, "message": said, "finish_reason": stop}]})
        self.begin()
        if pause and not self.hold(pause):
            return
        chunk = {**head, "object": "chat.completion.chunk"}
        self.event({**chunk, "choices": [{"index": 0, "delta": said, "finish_reason": None}]})
        self.event({**chunk, "choices": [{"index": 0, "delta": {}, "finish_reason": stop}], "usage": usage})
        self.wfile.write(b"data: [DONE]\n\n")


def start() -> str:
    """Listens on this machine alone; its address."""
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{server.server_address[1]}"
