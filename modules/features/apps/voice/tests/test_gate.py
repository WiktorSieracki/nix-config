import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from voice.gate import Verdict, decide, describe

ALLOW, ASK, DENY = Verdict.ALLOW, Verdict.ASK, Verdict.DENY


class Gate(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        for d in (".ssh", ".claude", "Projects/brain"):
            (self.home / d).mkdir(parents=True)
        (self.home / ".ssh/id").write_text("key")
        self.cwd = self.home / "Projects/brain"
        (self.cwd / "link").symlink_to(self.home / ".ssh/id")
        old = os.environ.get("HOME")
        os.environ["HOME"] = str(self.home)
        self.addCleanup(lambda: os.environ.__setitem__("HOME", old or "/"))

    def check(self, want, tool, **args):
        with self.subTest(tool=tool, args=args):
            self.assertEqual(decide(tool, args, str(self.cwd)), want)

    def test_reading_is_free(self):
        self.check(ALLOW, "Read", file_path=str(self.cwd / "a.md"))
        self.check(ALLOW, "Read", file_path="a.md")
        self.check(ALLOW, "Grep", pattern="x")
        self.check(ALLOW, "Glob", pattern="**/*.md")
        self.check(ALLOW, "WebSearch", query="pogoda")

    def test_secrets_are_refused(self):
        for path in (
            "~/.ssh/id",
            str(self.home / ".ssh/id"),
            "../../.ssh/id",
            "link",
            "~/.claude/.credentials.json",
            "secrets.yaml",
            "secrets-vps.yaml",
            ".env",
            ".env.local",
            "/proc/self/environ",
        ):
            self.check(DENY, "Read", file_path=path)
        self.check(DENY, "Grep", pattern="x", path="~/.ssh")
        self.check(DENY, "Edit", file_path="~/.ssh/config")

    def test_other_names_for_keys_are_refused_too(self):
        for path in (
            "~/.claude/sandbox/.credentials.json", "~/.pi/agent/auth.json", "~/.npmrc",
            "~/.config/bruno/oauth2.json", "~/.bash_history", "prod.env", ".envrc", "server.key",
        ):  # fmt: skip
            self.check(DENY, "Read", file_path=path)

    def test_reading_outside_the_projects_asks(self):
        for path in ("~/.config/some-program/settings.json", "/etc/passwd", "~/a.md"):
            self.check(ASK, "Read", file_path=path)
        self.check(ALLOW, "Read", file_path="~/.config/nix-config/flake.nix")

    def test_searching_a_folder_with_a_secret_asks(self):
        (self.home / "Projects/app").mkdir()
        self.check(ALLOW, "Grep", pattern="KEY", path="~/Projects/app")
        (self.home / "Projects/app/.env").write_text("KEY=1")
        self.check(ASK, "Grep", pattern="KEY", path="~/Projects/app")
        self.check(ASK, "Grep", pattern="KEY", path="~/Projects")
        self.check(ALLOW, "Glob", pattern="*", path="~/Projects")

    def test_searching_above_secrets_asks(self):
        self.check(ASK, "Grep", pattern="x", path="~")
        self.check(ASK, "Grep", pattern="x", path="/")
        self.check(ASK, "Glob", pattern="/etc/*")
        self.check(ASK, "Glob", pattern="../../.ssh/*")
        self.check(ASK, "Glob", pattern="~/.ssh/*")

    def test_reading_the_todo_list_is_free(self):
        for command in ("td today", "td task list --project 'Dom i ogród'", "td upcoming 3 --json"):
            self.check(ALLOW, "Bash", command=command)

    def test_every_other_command_asks(self):
        for command in (
            "td task add x",
            "td stats vacation --on",
            "td stats",
            "td completed",
            "td today; rm x",
            "td today && rm x",
            "td today | sh",
            "td today $(id)",
            'td today "$(id)"',
            "td today `id`",
            "td today > x",
            "td today\nrm x",
            "td today --progress-jsonl /tmp/x",
            "td today --progress-jsonl=/tmp/x",
            "X=1 td today",
            "td",
            "td 'today",
            "ls",
            "",
        ):
            self.check(ASK, "Bash", command=command)

    def test_looking_at_threads_is_free(self):
        for command in (
            "t3 thread list --project ~/Projects/tracker --json",
            "t3 thread show abc-1 --messages 2",
            "t3 thread show mcp:launch:9ef --messages=2 --json",
        ):
            self.check(ALLOW, "Bash", command=command)
        for command in (
            "t3 thread start ~/Projects/tracker 'x'",
            "t3 thread send abc 'x'",
            "t3 thread configure abc --model x",
            "t3 thread list --base-dir /tmp/x",
            "t3 thread show abc --wizard",
            "t3 thread",
            "t3 pair",
            "t3 thread list; t3 pair",
            "t3 thread show 'a' $(id)",
        ):
            self.check(ASK, "Bash", command=command)

    def test_quotes_hide_nothing(self):
        self.check(ALLOW, "Bash", command="td task list --search 'co? gdzie; kiedy!'")
        for command in ("""td today 'a'; rm x 'b'""", 'td today "$(id)"', 'td today "a\\"; rm x"', "td today 'a"):
            self.check(ASK, "Bash", command=command)

    def test_a_background_read_asks(self):
        self.check(ASK, "Bash", command="td today", run_in_background=True)

    def test_everything_else_asks(self):
        self.check(ASK, "WebFetch", url="https://example.com/?q=1")
        self.check(ASK, "Edit", file_path="a.md")
        self.check(ASK, "Write", file_path="a.md")
        self.check(ASK, "mcp__gmail__send", to="x")
        self.check(ASK, "Skill", skill="x")
        self.check(ASK, "BrandNewTool")
        self.check(ASK, "Read")

    def test_description_names_the_real_thing(self):
        said = describe("Bash", {"command": "rm -r notes", "description": "List files"})
        self.assertIn("rm -r notes", said)
        self.assertNotIn("List files", said)
        self.assertIn("example.com", describe("WebFetch", {"url": "https://example.com/a"}))
        self.assertIn("a.md", describe("Edit", {"file_path": "/x/a.md"}))
        self.assertIn("send", describe("mcp__gmail__send", {"to": "ala@example.com"}))
        self.assertIn("ala@example.com", describe("mcp__gmail__send", {"to": "ala@example.com"}))

    def test_description_hides_nothing_that_matters(self):
        self.assertIn("nowa linia: rm x", describe("Bash", {"command": "echo ok # nic\nrm x"}))
        self.assertIn("moje notatki", describe("WebFetch", {"url": "https://a.b/x?d=moje%20notatki"}))
        self.assertIn("nowy tekst", describe("Edit", {"file_path": "/x/a.md", "new_string": "nowy tekst"}))
        self.assertIn("nowy tekst", describe("Write", {"file_path": "/x/a.md", "content": "nowy tekst"}))

    def test_starting_a_thread_in_plain_words(self):
        start = "t3 thread start ~/.config/nix-config "
        said = describe("Bash", {"command": start + "'Sprawdź, czy CI jest zielone.' --json"})
        self.assertEqual(said, "Chcę uruchomić wątek w projekcie nix-config: Sprawdź, czy CI jest zielone. Zgadzasz się?")
        said = describe("Bash", {"command": start + "--worktree origin/main --model opus 'Popraw test'"})
        self.assertIn("nix-config w osobnej kopii na modelu opus: Popraw test", said)

    def test_writing_to_a_thread_names_its_title(self):
        with mock.patch("voice.gate._thread_title", return_value="Czytnik linii"):
            said = describe("Bash", {"command": "t3 thread send abc 'Zrób to'"})
        self.assertEqual(said, "Chcę napisać do wątku „Czytnik linii”: Zrób to. Zgadzasz się?")

    def test_an_unusual_thread_command_is_read_as_it_is(self):
        with mock.patch("voice.gate._thread_title", return_value=None):
            for command in (
                "t3 thread start ~/Projects/x 'a'; rm y",
                "t3 thread start ~/Projects/x 'a' --base-dir /tmp/z",
                "t3 thread start ~/Projects/x -",
                "t3 thread start 1234 'a'",
                "t3 thread send abc 'a'",
                't3 thread start ~/Projects/x "$(cat y)"',
            ):
                self.assertIn("uruchomić polecenie: t3 thread", describe("Bash", {"command": command}))

    def test_the_task_of_a_thread_is_read_whole(self):
        task = "Popraw testy. " * 30
        said = describe("Bash", {"command": f"t3 thread start ~/Projects/x '{task}'"})
        self.assertIn(task.strip(), said)
        said = describe("Bash", {"command": f"t3 thread start ~/Projects/x '{task * 3}'"})
        self.assertIn("nie czytam", said)

    def test_a_long_command_says_that_it_is_cut(self):
        said = describe("Bash", {"command": "echo " + "a" * 900 + "; rm x"})
        self.assertLess(len(said), 500)
        self.assertIn("nie czytam", said)
