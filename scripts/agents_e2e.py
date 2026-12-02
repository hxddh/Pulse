#!/usr/bin/env python3
"""Real agents, end to end: the vendor's own binary in a pseudo-terminal,
Pulse's installed hooks, and the lamp as `pulse-hook --status --json` reads
it. Driven by scripts/agents_e2e.sh, which builds the throwaway home.

Claude Code: a real permission prompt turns the lamp red; Enter (the
prompt's own default, "Yes") answers it and the lamp goes back to running;
the turn's end is "done"; /exit ends the session.
Pi: a real run turns the lamp green and its end is "done"; quitting ends it.

Each step waits for the lamp, not for a sleep. On a failure it prints the
step, the last status and the tail of the agent's screen, and exits 1.

Usage: agents_e2e.py <agent> --bin PATH --launcher PATH --project DIR
                     --model MODEL [--timeout SECONDS]
"""
from __future__ import annotations

import argparse
import json
import os
import pty
import re
import select
import subprocess
import sys
import time

ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|\x1b[()][A-Z0-9]")


class Agent:
    """One agent process on a pty; its screen is drained continuously."""

    def __init__(self, argv: list[str], cwd: str) -> None:
        self.pid, self.fd = pty.fork()
        if self.pid == 0:  # child
            os.chdir(cwd)
            os.execvp(argv[0], argv)
        self.screen = ""

    def pump(self, seconds: float = 0.2) -> None:
        end = time.time() + seconds
        while True:
            left = end - time.time()
            if left <= 0:
                return
            ready, _, _ = select.select([self.fd], [], [], left)
            if not ready:
                return
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                return
            if not chunk:
                return
            self.screen += ANSI.sub("", chunk.decode("utf-8", errors="replace"))
            self.screen = self.screen[-20000:]

    def send(self, text: str) -> None:
        os.write(self.fd, text.encode())

    def alive(self) -> bool:
        pid, _ = os.waitpid(self.pid, os.WNOHANG)
        return pid == 0

    def stop(self) -> None:
        if self.alive():
            try:
                os.kill(self.pid, 15)
            except ProcessLookupError:
                pass


def status(launcher: str) -> dict:
    out = subprocess.run([launcher, "--status", "--json"], capture_output=True, text=True, timeout=20)
    try:
        return json.loads(out.stdout)
    except json.JSONDecodeError:
        return {"error": out.stdout + out.stderr}


def rows(state: dict, agent: str) -> list[dict]:
    return [s for s in state.get("sessions", []) if s.get("agent") == agent]


class Run:
    def __init__(self, agent: Agent, launcher: str, name: str, timeout: float) -> None:
        self.agent, self.launcher, self.name, self.timeout = agent, launcher, name, timeout
        self.last: dict = {}

    def until(self, label: str, test, timeout: float | None = None) -> None:
        end = time.time() + (timeout or self.timeout)
        while time.time() < end:
            self.agent.pump(0.5)
            self.last = status(self.launcher)
            if test(rows(self.last, self.name)):
                print(f"agents-e2e ok   {self.name} {label}: {[r.get('status') for r in rows(self.last, self.name)]}")
                return
        self.fail(label)

    def fail(self, label: str) -> None:
        print(f"agents-e2e FAIL {self.name} {label}")
        print("--- last status")
        print(json.dumps(self.last, indent=2)[:4000])
        print("--- agent screen (tail)")
        print(self.agent.screen[-3000:])
        self.agent.stop()
        sys.exit(1)


def claude(args: argparse.Namespace) -> None:
    target = os.path.join(args.project, "pulse-e2e.txt")
    prompt = "Use the Bash tool to run exactly this command, then stop: touch pulse-e2e.txt"
    agent = Agent([args.bin, "--model", args.model, prompt], args.project)
    run = Run(agent, args.launcher, "claude", args.timeout)
    run.until("blocked on its permission prompt", lambda rs: any(r["status"] == "waiting" for r in rs))
    agent.pump(1.0)
    agent.send("\r")  # the prompt's default choice: Yes
    run.until("answered", lambda rs: rs and not any(r["status"] == "waiting" for r in rs))
    run.until("turn done", lambda rs: any(r["status"] == "done" for r in rs))
    if not os.path.exists(target):
        run.fail("the approved command ran (pulse-e2e.txt)")
    agent.send("/exit\r")
    deadline = time.time() + 30
    while agent.alive() and time.time() < deadline:
        agent.pump(0.5)
    run.until("session ended", lambda rs: not any(r["status"] in ("waiting", "running", "stalled") for r in rs), 30)
    agent.stop()


def pi(args: argparse.Namespace) -> None:
    prompt = "Use the bash tool to run exactly: echo pulse-e2e, then stop."
    agent = Agent([args.bin, "--provider", "anthropic", "--model", args.model, prompt], args.project)
    run = Run(agent, args.launcher, "pi", args.timeout)
    run.until("running", lambda rs: any(r["status"] in ("running", "stalled", "done") for r in rs))
    run.until("turn done", lambda rs: any(r["status"] == "done" for r in rs))
    agent.send("\x03")
    agent.pump(0.5)
    agent.send("\x03")
    deadline = time.time() + 30
    while agent.alive() and time.time() < deadline:
        agent.pump(0.5)
    run.until("session ended", lambda rs: not any(r["status"] in ("waiting", "running", "stalled") for r in rs), 30)
    agent.stop()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("agent", choices=["claude", "pi"])
    parser.add_argument("--bin", required=True)
    parser.add_argument("--launcher", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--timeout", type=float, default=180)
    args = parser.parse_args()
    {"claude": claude, "pi": pi}[args.agent](args)
    return 0


if __name__ == "__main__":
    sys.exit(main())
