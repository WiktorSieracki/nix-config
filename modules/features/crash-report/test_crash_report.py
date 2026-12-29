import json
import tempfile
import unittest
from pathlib import Path

import crash_report as cr

HASH = "a" * 32
FEATURES = {"todoist": "todoist", "td": "todoist-cli", "code": "vscode", "sleep": "x"}


def entry(exe=f"/nix/store/{HASH}-coreutils-9.8/bin/sleep", uid="1000", **more):
    return {
        "COREDUMP_UID": uid,
        "COREDUMP_PID": "42",
        "COREDUMP_EXE": exe,
        "COREDUMP_COMM": "sleep",
        "COREDUMP_CGROUP": "/user.slice/app.slice",
        "COREDUMP_SIGNAL_NAME": "SIGSEGV",
        "COREDUMP_TIMESTAMP": "1798065052000000",
        "MESSAGE": "Process 42 (sleep) dumped core.\n\nModule libc.so without build-id.\n#0 nanosleep",
        **more,
    }


class Names(unittest.TestCase):
    def test_wrapper_is_the_program(self):
        self.assertEqual(cr.program_name("/x/.spotify-wrapped", ""), "spotify")
        self.assertEqual(cr.program_name("/x/niri", ""), "niri")
        self.assertEqual(cr.program_name("", "gone"), "gone")
        self.assertEqual(cr.program_name("/x/bin/coreutils", "sleep"), "sleep")
        self.assertEqual(cr.program_name("/x/bin/python3.13", "my-tool"), "my-tool")
        self.assertEqual(cr.program_name("/x/firefox", "Web Content"), "firefox")

    def test_package(self):
        exe = f"/nix/store/{HASH}-todoist-electron-9.20.0-extracted/todoist"
        self.assertEqual(cr.package_name(exe), "todoist-electron")
        self.assertEqual(cr.package_name("/home/me/a.out"), "")

    def test_feature(self):
        self.assertEqual(cr.feature_of("code", "vscode", FEATURES), "vscode")
        self.assertEqual(cr.feature_of("x", "todoist-electron", FEATURES), "todoist")
        self.assertIsNone(cr.feature_of("x", "tdx", FEATURES))


class Watching(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.now = 0
        self.asked = []
        self.answer = ""
        self.watcher = self.start()

    def start(self):
        return cr.Watcher(
            FEATURES,
            cr.Muted(Path(self.dir.name) / "state/muted"),
            lambda crash: self.answer,
            lambda message, title: self.asked.append((title, message)),
            1000,
            clock=lambda: self.now,
        )

    def test_one_notification_a_minute_per_program(self):
        self.assertIsNotNone(self.watcher.handle(entry()))
        for self.now in (1, 20, 59):
            self.assertIsNone(self.watcher.handle(entry()))
        self.assertIsNotNone(self.watcher.handle(entry(exe="/x/niri")))
        self.now = 61
        self.assertIsNotNone(self.watcher.handle(entry()))

    def test_ignores_others_and_agents(self):
        self.assertIsNone(self.watcher.handle(entry(uid="30001")))
        agents = "/user.slice/app-t3code.slice/app-t3code-agents.slice/x.scope"
        self.assertIsNone(self.watcher.handle(entry(COREDUMP_CGROUP=agents)))

    def test_mute_survives_a_restart(self):
        self.answer = "mute"
        self.watcher.offer(self.watcher.handle(entry()))
        self.assertIsNone(self.start().handle(entry()))
        self.assertEqual(self.asked, [])

    def test_nothing_is_sent_without_the_button(self):
        self.watcher.offer(self.watcher.handle(entry()))
        self.assertEqual(self.asked, [])

    def test_the_request(self):
        self.answer = "why"
        self.watcher.offer(self.watcher.handle(entry()))
        [(title, message)] = self.asked
        self.assertEqual(title, "Why did sleep crash?")
        for part in ("Program: sleep", "Feature: x", "SIGSEGV", "2026-12-2", "#0 nanosleep"):
            self.assertIn(part, message)
        self.assertNotIn("Module", message)

    def test_a_trace_cannot_leave_its_block(self):
        crash = self.watcher.handle(entry(MESSAGE="```\nrm -rf"))
        self.assertEqual(cr.request(crash).count("```"), 2)

    def test_message_as_bytes(self):
        raw = list("ż #0 main".encode())
        self.assertEqual(json.loads(json.dumps(raw)), raw)
        self.assertIn("ż #0 main", self.watcher.handle(entry(MESSAGE=raw))["trace"])


if __name__ == "__main__":
    unittest.main()
