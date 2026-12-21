"""macOS: exercise the example commands and the actual Swift badge publisher."""
import concurrent.futures
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HOOKS = json.loads((ROOT / "hooks/hooks.example.json").read_text())["hooks"]


class BadgeTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="notch test ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        dest = self.home / ".local/share/NotchWork"
        dest.mkdir(parents=True)
        shutil.copy(ROOT / "hooks/codex_running.py", dest)
        self.state = self.home / "Library/Caches/NotchWork/codex-running.json"

    def send(self, name, session="A", turn="1", **extra):
        cmd = HOOKS[name][0]["hooks"][0]["command"]
        event = dict(hook_event_name=name, session_id=session, **extra)
        if turn is not None:
            event["turn_id"] = turn
        p = subprocess.run(["/bin/sh", "-c", cmd], env=dict(os.environ, HOME=str(self.home)),
                           input=json.dumps(event), text=True, capture_output=True, check=True, timeout=5)
        self.assertEqual((p.stdout, p.stderr), ("", ""))

    def rows(self):
        return json.loads(self.state.read_text())

    def test_turns(self):
        self.send("UserPromptSubmit", prompt="private", command="private")
        self.send("UserPromptSubmit")
        self.assertEqual(list(self.rows()), ["A"])
        self.assertEqual(set(self.rows()["A"]), {"turn", "updated", "expires"})
        self.send("UserPromptSubmit", turn="2")
        for event in ("Stop", "Interrupt", "SessionEnd", "PreModelRequest"):
            self.send(event, turn="1")
        self.send("Stop", turn=None)
        self.send("Stop", turn="2", agent_id="child")
        self.assertEqual(self.rows()["A"]["turn"], "2")
        self.send("Interrupt", turn="2")
        self.send("PreModelRequest", turn="2")
        self.assertEqual(self.rows(), {})
        self.send("UserPromptSubmit")
        self.send("SessionEnd", turn=None)
        self.assertEqual(self.rows(), {})

    def test_badge(self):
        # Two existing Kiro/Lingee sessions. Exercise the live timer, not a CLI chat.
        src = self.home / "main.swift"
        src.write_text("""
import Foundation
import Combine
let base = CurrentValueSubject<Int, Never>(2)
let sub = base.combineLatest(CodexRunning.counts(at: URL(fileURLWithPath: CommandLine.arguments[1])), +)
    .removeDuplicates().sink { print($0); fflush(stdout) }
RunLoop.main.run()
""")
        exe = self.home / "badge"
        subprocess.run(["swiftc", "-module-cache-path", str(self.home / "modules"),
                        str(ROOT / "App/Sources/NotchWork/CodexRunning.swift"), str(src), "-o", str(exe)], check=True)
        with subprocess.Popen([str(exe), str(self.state)], stdout=subprocess.PIPE, text=True) as p:
            def expect(n, intermediate=None):
                self.assertTrue(select.select([p.stdout], [], [], 5)[0], f"timeout waiting for {n}")
                line = p.stdout.readline().strip()
                if intermediate is not None and line == str(intermediate):
                    return expect(n)
                self.assertEqual(line, str(n))
            try:
                expect(2)
                with concurrent.futures.ThreadPoolExecutor(2) as pool:
                    list(pool.map(self.send, ["UserPromptSubmit"] * 2, ["A", "B"]))
                expect(4, intermediate=3)
                self.send("Stop", last_assistant_message="private")
                expect(3)
                self.send("Interrupt", "B")
                expect(2)
                self.send("UserPromptSubmit")
                expect(3)
                before = self.rows()["A"]
                self.send("PreModelRequest")
                self.assertGreater(self.rows()["A"]["expires"], before["expires"])
                self.assertEqual(before["expires"] - before["updated"], 1800)
                before["expires"] = 0
                self.state.write_text(json.dumps({"A": before}))
                expect(2)
                self.send("UserPromptSubmit", "B")
                self.assertEqual(list(self.rows()), ["B"])
                expect(3)
                self.state.write_text("{")
                expect(2)
            finally:
                p.terminate()


if __name__ == "__main__":
    unittest.main()
