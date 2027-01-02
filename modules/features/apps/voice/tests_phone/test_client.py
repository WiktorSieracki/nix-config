"""The phone's own rules, without sound or network."""

import tempfile
import unittest
from array import array
from pathlib import Path
from unittest import mock

import voice_phone as v


class Watching(unittest.TestCase):
    def rounds(self, watch, *rounds):
        return [watch.step(*r) for r in rounds]

    def test_listens_only_when_the_desktop_is_surely_off(self):
        off, on = (False, 80, False), (True, 80, False)
        said = self.rounds(v.Watch(), on, off, off, on, off, off, off, off, on)
        self.assertEqual([s == "listening" for s in said], [False] * 6 + [True, True, False])
        self.assertEqual(said[-1], "the desktop is on")

    def test_keeps_the_battery_for_turning_the_desktop_on(self):
        watch = v.Watch()
        watch.missed = v.MISSES
        said = self.rounds(watch, *[(False, level, False) for level in (31, 29, 31, 39, 40, 39)], (False, 5, True))
        self.assertEqual(
            [s == "listening" for s in said], [True, False, False, False, True, True, True]
        )

    def test_a_battery_it_cannot_read_counts_as_empty(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict("os.environ", VOICE_BATTERY=tmp):
            self.assertEqual(v.battery(), (0, False))
            for word, charging in (("Discharging", False), ("Charging", True), ("Not charging", True)):
                Path(tmp, "capacity").write_text("85\n")
                Path(tmp, "status").write_text(word + "\n")
                self.assertEqual(v.battery(), (85, charging))

    def test_a_server_that_is_down_is_asked_less_and_less(self):
        retry, started = v.Retry(), []
        for now in range(0, 3600, 10):
            if retry.due(now):  # it fails at once
                started.append(now)
        self.assertEqual(started[:2], [0, 10])
        self.assertLess(len(started), 20)
        # One that ran for an hour is started again at once.
        self.assertTrue(v.Retry().due(5))
        retry = v.Retry()
        retry.due(5)
        self.assertTrue(retry.due(3605))

    def test_speaks_to_the_tailnet_only(self):
        for address, good in (("100.104.96.59", True), ("192.168.0.5", False), ("89.167.89.171", False)):
            with self.subTest(address), mock.patch("socket.gethostbyname", return_value=address):
                with mock.patch("socket.create_connection") as connect:
                    if good:
                        v.Line()
                        self.assertEqual(connect.call_args.args[0][0], address)
                    else:
                        self.assertRaises(OSError, v.Line)
                        connect.assert_not_called()


class Running(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        # A listener that has started the sound server and then waits.
        listener = self.tmp / "listener.py"
        listener.write_text(
            "import subprocess, sys, time\n"
            f"child = subprocess.Popen(['sleep', '60'])\n"
            f"open({str(self.tmp / 'started')!r}, 'a').write(f'{{child.pid}} {{sys.argv[2]}}\\n')\n"
            "time.sleep(60)\n"
        )
        for name, value in dict(
            HERE=self.tmp, STATE=self.tmp / "state", __file__=str(listener), ROUND_SECONDS=0.3, let_go=lambda: None
        ).items():
            self.enterContext(mock.patch.object(v, name, value))

    def started(self):
        lines = (self.tmp / "started").read_text().split("\n")[:-1]
        return [(int(pid), period) for pid, period in map(str.split, lines)]

    def lives(self, pid):
        try:
            return "Z" not in Path(f"/proc/{pid}/stat").read_text().split(")")[1].split()[0]
        except OSError:
            return False

    def run_while(self, *desktop):
        """One round for each; then it is told to end."""
        with mock.patch.object(v, "battery", return_value=(80, False)):
            with mock.patch.object(v, "desktop_answers", side_effect=[*desktop, SystemExit]):
                self.assertRaises(SystemExit, v.run)

    def test_nothing_listens_once_the_desktop_is_on(self):
        alive = []

        def answers():
            for answer in (False, False, False, False, False, True, True):
                alive.append([self.lives(pid) for pid, _ in self.started()] if (self.tmp / "started").exists() else [])
                yield answer
            alive.append([self.lives(pid) for pid, _ in self.started()])
            raise SystemExit

        with mock.patch.object(v, "battery", return_value=(80, False)):
            with mock.patch.object(v, "desktop_answers", side_effect=answers()):
                self.assertRaises((SystemExit, RuntimeError), v.run)
        self.assertEqual(alive[2], [])
        self.assertEqual(alive[5], [True])
        self.assertEqual(alive[6], [False])
        self.assertEqual(v.STATE.read_text(), "the desktop is on\n")

    def test_ending_it_ends_the_listener_too(self):
        self.run_while(*[False] * 6)
        self.assertEqual([self.lives(pid) for pid, _ in self.started()], [False])

    def test_what_a_dead_listener_left_behind_lets_go_of_the_microphone(self):
        process = v.subprocess.Popen([v.sys.executable, v.__file__, "listen", "p"], start_new_session=True)
        while not (self.tmp / "started").exists() or not self.started():
            v.time.sleep(0.05)
        process.kill()
        process.wait()
        self.assertTrue(self.lives(self.started()[0][0]))
        v.stop(process)
        v.time.sleep(0.1)
        self.assertFalse(self.lives(self.started()[0][0]))


class Gates(unittest.TestCase):
    def setUp(self):
        self.given = []
        self.texts = []

        def transcribe(samples):
            self.given.append(len(samples) / v.RATE)
            return self.texts.pop(0)

        self.gate = v.Gate(transcribe)

    def hear(self, seconds, *texts):
        self.texts = list(texts)
        return self.gate.text(array("h", bytes(int(seconds * v.RATE) * 2)))

    def test_nothing_leaves_before_the_wake_phrase(self):
        self.assertIsNone(self.hear(1, "Daj mi klocek."))
        self.assertIsNone(self.hear(20, "W dzisiejszych wiadomościach"))
        # Of the television it only looks at the beginning.
        self.assertEqual(self.given, [1, v.WAKE_SECONDS])
        self.assertEqual(self.hear(1, "Hej Claude."), "Hej Claude.")
        self.assertEqual(self.hear(1, "Jaka pogoda?"), "Jaka pogoda?")

    def test_the_question_in_the_same_breath_comes_along(self):
        whole = "Hej Claude, jaka jutro będzie pogoda w Krakowie?"
        self.assertEqual(self.hear(4, "Hej Claude, jaka", whole), whole)

    def test_woken_also_when_the_whole_is_misheard(self):
        self.assertEqual(self.hear(4, "Hej Claude, jaka", "Tej klot, jaka pogoda?"), "Hej Claude, jaka")

    def test_shut_again_when_the_server_is_done(self):
        for word in ("waiting", "off"):
            self.hear(1, "Hej Claude.")
            self.gate.state("speaking")
            self.assertTrue(self.gate.open)
            self.gate.state(word)
            self.assertIsNone(self.hear(1, "Jaka pogoda?"))
