#!/usr/bin/env python3
"""The vendors' real programs, in a terminal of their own, with Pulse's hooks installed and a scripted model
(fake_model.py) in place of a paid one. Each run is checked by what `pulse-hook --status --json` says.

Run by agents_e2e.sh, which makes the throwaway home. Prints one line a check; exits 1 when one failed.

Usage: agents_e2e.py --bin DIR --launcher PATH --home DIR --work DIR [--agents a,b] [--only run,run]
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import sqlite3
import struct
import subprocess
import sys
import termios
import time

import fake_model

ANSI = re.compile(r"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][A-Z0-9]|\x1b[=>78]")
ENTER, ESC, TAB = "\r", "\x1b", "\t"


class Terminal:
    """One agent in a terminal; what it draws is read all the time."""

    def __init__(self, argv: list[str], cwd: str, env: dict[str, str]) -> None:
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 140, 0, 0))
            os.chdir(cwd)
            os.execvpe(argv[0], argv, env)
        self.screen = ""
        self.gone = False

    def pump(self, seconds: float) -> None:
        end = time.time() + seconds
        while (left := end - time.time()) > 0:
            if self.gone:
                time.sleep(left)
                return
            if not select.select([self.fd], [], [], left)[0]:
                return  # quiet all along
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                self.gone = True
                continue
            # What a terminal answers when asked where the cursor is, and what it is.
            if b"\x1b[6n" in chunk:
                self.send("\x1b[1;1R")
            if b"\x1b[c" in chunk:
                self.send("\x1b[?62;c")
            self.screen = (self.screen + ANSI.sub("", chunk.decode("utf-8", "replace")))[-20000:]

    def send(self, text: str) -> None:
        try:
            os.write(self.fd, text.encode())
        except OSError:
            self.gone = True

    def stop(self) -> None:
        for sign in (signal.SIGTERM, signal.SIGKILL):
            try:
                if os.waitpid(self.pid, os.WNOHANG)[0]:
                    break
                os.kill(self.pid, sign)
            except (ChildProcessError, ProcessLookupError):
                break
            self.pump(1.5)
        try:
            os.close(self.fd)
        except OSError:
            pass


class Failed(Exception):
    pass


class Suite:
    def __init__(self, args: argparse.Namespace, url: str) -> None:
        self.args, self.url = args, url
        keep = {k: v for k, v in os.environ.items() if k in ("PATH", "LANG", "TMPDIR", "PULSE_HOME", "CFFIXED_USER_HOME", "USER", "LOGNAME", "SHELL",
                                                              "HTTPS_PROXY", "https_proxy", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS")}
        self.env = {
            **keep, "HOME": args.home, "TERM": "xterm-256color", "NO_PROXY": "127.0.0.1,localhost",
            "ANTHROPIC_BASE_URL": url, "ANTHROPIC_API_KEY": "pulse-script-key", "PULSE_SCRIPT_KEY": "pulse-script-key",
            "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "OPENCODE_DISABLE_AUTOUPDATE": "1",
            "OPENCODE_DISABLE_MODELS_FETCH": "1", "PI_OFFLINE": "1",
            "COPILOT_PROVIDER_BASE_URL": f"{url}/v1", "COPILOT_MODEL": "pulse-script", "COPILOT_OFFLINE": "true",
        }
        self.failed: list[str] = []
        self.setup()

    # What each agent asks on its first start, answered in its own files as a person would have.
    def setup(self) -> None:
        home = self.args.home
        self.project = os.path.join(self.args.work, "project")
        os.makedirs(self.project, exist_ok=True)
        self.write(self.project, "package.json", json.dumps({"name": "demo", "version": "1.0.0", "scripts": {"test": "sh check.sh"}}))
        self.write(self.project, "check.sh", 'case "$1" in fail) echo "1 test failed"; exit 1;; slow) sleep 14;; esac\necho "1 test passed"\n')
        for argv in (["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "start"]):
            subprocess.run(["git", "-C", self.project, *argv], check=True)
        where = os.path.realpath(self.project)
        trusted = {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}
        self.write(home, ".claude.json", json.dumps({
            "hasCompletedOnboarding": True, "theme": "dark", "bypassPermissionsModeAccepted": True,
            "customApiKeyResponses": {"approved": ["pulse-script-key"[-20:]], "rejected": []},
            "projects": {self.project: trusted, where: trusted},
        }))
        self.write(home, ".codex/config.toml", (
            'model = "pulse-script"\nmodel_provider = "script"\ncheck_for_update_on_startup = false\n'
            f'[model_providers.script]\nname = "script"\nbase_url = "{self.url}/v1"\nwire_api = "responses"\nenv_key = "PULSE_SCRIPT_KEY"\n'
            f'[projects."{where}"]\ntrust_level = "trusted"\n'
        ))
        self.write(home, ".config/opencode/opencode.json", json.dumps({
            "model": "script/pulse-script", "small_model": "script/pulse-script", "autoupdate": False, "share": "disabled",
            "provider": {"script": {"npm": "@ai-sdk/openai-compatible", "name": "script",
                                    "options": {"baseURL": f"{self.url}/v1", "apiKey": "x"},
                                    "models": {"pulse-script": {"name": "pulse-script"}}}},
        }))
        self.write(home, ".copilot/config.json", json.dumps({"trusted_folders": [self.project, where], "trustedFolders": [self.project, where]}))
        self.write(home, ".pi/agent/models.json", json.dumps({"providers": {"script": {
            "baseUrl": f"{self.url}/v1", "api": "openai-completions", "apiKey": "x", "models": [{"id": "pulse-script"}]}}}))

    @staticmethod
    def write(folder: str, name: str, text: str) -> None:
        path = os.path.join(folder, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as file:
            file.write(text)

    def argv(self, agent: str, prompt: str, ask: bool) -> list[str]:
        exe = os.path.join(self.args.bin, agent)
        return {
            "claude": [exe, *([] if ask else ["--allowedTools", "Bash"]), "--permission-mode", "default", prompt],
            "codex": [exe, "--dangerously-bypass-hook-trust", "--dangerously-bypass-approvals-and-sandbox", prompt],
            "opencode": [exe, "--prompt", prompt],
            "qwen": [exe, "--auth-type", "openai", "--openai-base-url", f"{self.url}/v1", "--openai-api-key", "x",
                     "--model", "pulse-script", "--approval-mode", "default" if ask else "yolo", "-i", prompt],
            "copilot": [exe, *([] if ask else ["--allow-all"]), "-i", prompt],
            "pi": [exe, "--provider", "script", "--model", "pulse-script", prompt],
        }[agent]

    def warm_up(self) -> None:
        """OpenCode fetches what its plugins need from npm on its first start, and shows nothing until it has."""
        # In the home folder: what it does here is not looked at.
        run = subprocess.Popen([os.path.join(self.args.bin, "opencode"), "run", "pulse:pass"], cwd=self.args.home, env=self.env,
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            run.wait(timeout=180)
        except subprocess.TimeoutExpired:
            os.killpg(run.pid, signal.SIGKILL)
            run.wait()

    def rows(self, agent: str) -> list[dict]:
        out = subprocess.run([self.args.launcher, "--status", "--json"], capture_output=True, text=True, timeout=20)
        try:
            state = json.loads(out.stdout)
        except json.JSONDecodeError:
            return []
        return [row for row in state.get("sessions", []) if row["agent"] == agent]

    def events(self) -> list[tuple]:
        path = os.path.join(self.env["PULSE_HOME"], "pulse.sqlite")
        try:
            with sqlite3.connect(f"file:{path}?mode=ro", uri=True) as db:
                return db.execute("select * from events order by seq").fetchall()
        except sqlite3.Error as error:
            return [(str(error),)]

    def until(self, agent: str, terminal: Terminal, before: set[str], what: str, test, seconds: float = 45) -> list[dict]:
        end, rows = time.time() + seconds, []
        while time.time() < end:
            terminal.pump(0.4)
            rows = [row for row in self.rows(agent) if row["key"] not in before]
            if test(rows):
                return rows
        raise Failed(f"{what}; Pulse says {[(r['status'], r.get('check')) for r in rows]}")

    def run(self, agent: str, name: str) -> None:
        before = {row["key"] for row in self.rows(agent)}
        seen = len(self.events())
        script = {"ask": "pass", "stopped": "hang", "queued": "wait", "background": "pass"}.get(name, name)
        prompt = f"pulse:{script}"
        argv = self.argv(agent, prompt, ask=name == "ask")
        if name == "background":
            argv = [argv[0], "--bg", *argv[1:]]
        began = time.time()
        terminal = Terminal(argv, self.project, self.env)
        want = lambda status, check=None: lambda rows: any(r["status"] == status and (check is None or r.get("check") == check) for r in rows)
        try:
            if name == "ask":
                self.until(agent, terminal, before, "its permission prompt is a wait", want("waiting"))
                terminal.pump(1)
                terminal.send(ENTER)
            if name == "stopped":
                self.until(agent, terminal, before, "its turn is running", want("working"))
                terminal.pump(3)
                terminal.send(ESC)
                if agent == "opencode":  # asks for it twice
                    terminal.pump(0.5)
                    terminal.send(ESC)
                self.until(agent, terminal, before, "a turn broken off is no longer running",
                           lambda rows: rows and not any(r["status"] in ("working", "failed", "ready") for r in rows), 20)
            elif name == "queued":
                self.until(agent, terminal, before, "its turn is running", want("working"))
                terminal.pump(3)
                terminal.send("pulse:fail")
                terminal.pump(0.6)
                terminal.send(TAB if agent == "codex" else ENTER)  # Codex: Enter joins the turn, Tab waits for its end
                self.until(agent, terminal, before, "both turns have a result",
                           lambda rows: sum(r["status"] == "ready" for r in rows) == 2 and want("ready", "npm test failed")(rows))
            else:
                check = {"fail": "npm test failed", "piped": "npm test ran"}.get(name, "npm test passed")
                self.until(agent, terminal, before, f"it is done, and says “{check}”", want("ready", check))
            print(f"ok   {agent} {name} ({time.time() - began:.0f} s)", flush=True)
        except Failed as error:
            self.failed.append(f"{agent} {name}")
            print(f"FAIL {agent} {name}: {error}")
            print("  its screen:\n" + "\n".join(f"  | {line}" for line in terminal.screen[-1500:].splitlines() if line.strip()))
            print("  its events:")
            for event in self.events()[seen:]:
                print("  ", str(event)[:330])
            sys.stdout.flush()
        finally:
            terminal.stop()
            if name == "background":
                listed = subprocess.run([argv[0], "agents", "--json", "--all"], capture_output=True, text=True, env=self.env, cwd=self.project, timeout=30)
                for job in re.findall(r'"id":\s*"([^"]+)"', listed.stdout):
                    subprocess.run([argv[0], "stop", job], capture_output=True, env=self.env, cwd=self.project, timeout=30)


RUNS = {
    "claude": ["pass", "fail", "fixed", "piped", "ask", "stopped", "queued", "background"],
    "codex": ["pass", "fail", "fixed", "piped", "long", "stopped", "queued"],
    "opencode": ["pass", "fail", "piped", "stopped"],
    "qwen": ["pass", "fail", "ask", "stopped"],
    "pi": ["pass", "fail", "stopped"],
    # Not "stopped": no hook says it, and the app reads it from Copilot's record (TranscriptEnricher.probeActiveRun).
    "copilot": ["pass", "fail", "piped", "ask"],
}


def main() -> int:
    parser = argparse.ArgumentParser()
    for name in ("bin", "launcher", "home", "work"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--agents", default=",".join(RUNS))
    parser.add_argument("--only", default="")
    args = parser.parse_args()
    suite = Suite(args, fake_model.start())
    only = set(filter(None, args.only.split(",")))
    for agent in args.agents.split(","):
        if not shutil.which(os.path.join(args.bin, agent)):
            suite.failed.append(f"{agent} is not installed")
            continue
        if agent == "opencode":
            suite.warm_up()
        for name in RUNS[agent]:
            if not only or name in only:
                suite.run(agent, name)
    print("agents e2e: " + ("FAILED: " + ", ".join(suite.failed) if suite.failed else "all ok"))
    return 1 if suite.failed else 0


if __name__ == "__main__":
    sys.exit(main())
