import asyncio
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from claude_agent_sdk import AssistantMessage, ClaudeAgentOptions, ResultMessage, SystemMessage, UserMessage
from claude_agent_sdk._internal.query import Query
from claude_agent_sdk.types import StreamEvent

from voice import draw, screen, windows
from voice.brain import ERRORS, MEANWHILE, NO_CONNECTION, TROUBLE, Memory, Session, options
from voice.conversation import CUT_IN, Ask, Failed, Sentence, TurnDone
from voice.screen import Monitor

HAND = ("move", "click", "drag", "scroll")


def delta(text, parent=None):
    event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}
    return StreamEvent(uuid="u", session_id="s", event=event, parent_tool_use_id=parent)


def result(error=False):
    return ResultMessage(
        subtype="success", duration_ms=1, duration_api_ms=1, is_error=error, num_turns=1, session_id="abc"
    )


class FakeClient:
    """Answers each question with the next list of messages. "read" is the moment when
    Claude Code hands over what came in meanwhile, "wait" lasts until `go` or a stop."""

    turns = []
    broken = False
    gone = False
    model = None

    def __init__(self, options):
        self.options = options
        self.asked = []
        self.interrupted = self.go = asyncio.Event()
        self.unread = []
        self.cancelled = False
        self._query = self

    async def __aenter__(self):
        if FakeClient.broken:
            FakeClient.broken = False
            raise ConnectionError
        if FakeClient.gone and self.options.resume:
            raise RuntimeError("No conversation found with session ID: x")
        FakeClient.last = self
        self.resumed = self.options.resume
        return self

    async def __aexit__(self, *_):
        return False

    async def query(self, text):
        if isinstance(text, str):
            self.asked.append(text)
            return
        async for message in text:
            self.asked.append(message["message"]["content"])
            self.unread.append(message["uuid"])

    async def _send_control_request(self, request):
        self.cancelled = request == {"subtype": "interrupt", "cancel_queued": True}
        self.unread.clear()
        self.interrupted.set()

    async def interrupt(self):
        self.interrupted.set()

    async def set_model(self, model):
        if model == "gone":
            raise ValueError("no such model")
        self.model = model

    async def receive_response(self):
        for message in FakeClient.turns.pop(0):
            if message == "wait":
                await self.interrupted.wait()
                self.interrupted.clear()
            elif message == "read":
                for key in self.unread:
                    yield UserMessage("", uuid=key)
                self.unread.clear()
            else:
                yield message


class Brain(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()
        (self.tmp / "Projects").mkdir()
        home = mock.patch.dict(os.environ, HOME=str(self.tmp))
        home.start()
        self.addCleanup(home.stop)
        self.events = []
        FakeClient.turns, FakeClient.broken = [], False

    def memory(self, boot="first"):
        (self.tmp / "boot").write_text(boot + "\n")
        return Memory(self.tmp / "state", self.tmp / "boot")

    def start(self, *turns, resume=None):
        FakeClient.turns = list(turns)
        self.session = Session(
            self.events.append, ClaudeAgentOptions(cwd=self.tmp, resume=resume), self.memory(), FakeClient
        )
        self.addAsyncCleanup(self.session.close)

    async def say(self, text="pytanie"):
        self.session.send(text)
        await asyncio.sleep(0.02)

    async def test_streams_sentences(self):
        self.start([delta("Cześć. Co "), delta("słychać?"), delta("x", parent="t"), result()])
        await self.say()
        self.assertEqual(self.events, [Sentence("Cześć."), Sentence("Co słychać?"), TurnDone()])

    async def test_an_answer_to_something_typed_is_left_as_it_is(self):
        self.start([delta("Plik: /tmp/a_b. Raz.\n\nhttps://x.pl/"), delta("a?b"), result()])
        self.session.send("/clear", typed=True)
        await asyncio.sleep(0.02)
        self.assertEqual(FakeClient.last.asked, ["[Typed]\n/clear"])
        self.assertEqual(self.events, [Sentence("Plik: /tmp/a_b. Raz."), Sentence("https://x.pl/a?b"), TurnDone()])

    async def test_block_end_flushes_and_session_is_remembered(self):
        stop = StreamEvent(uuid="u", session_id="s", event={"type": "content_block_stop"})
        self.start([delta("Cześć"), stop, result()])
        await self.say()
        self.assertEqual(self.events, [Sentence("Cześć"), TurnDone()])
        self.assertEqual(self.memory().last, "abc")

    async def test_interrupted_turn_says_nothing_more_and_the_next_one_does(self):
        self.start([delta("Raz. "), "wait", delta("Dwa. "), result()], [delta("Trzy. "), result()])
        await self.say()
        await self.session.interrupt()
        await self.say("dalej")
        self.assertEqual(self.events, [Sentence("Raz."), Sentence("Trzy."), TurnDone()])

    async def remark(self, text):
        await self.session.remark(text)
        await asyncio.sleep(0.02)

    async def test_a_remark_goes_into_the_running_turn(self):
        self.start([delta("Sprawdzam. "), "wait", "read", delta("Masło też. "), result()], [result()])
        await self.say()
        await self.remark("i masło")
        client = FakeClient.last
        self.assertEqual(client.asked, ["pytanie", f"{MEANWHILE}\ni masło"])
        client.go.set()
        await asyncio.sleep(0.02)
        self.assertEqual(self.events, [Sentence("Sprawdzam."), Sentence("Masło też."), TurnDone()])
        self.assertEqual(len(FakeClient.turns), 1)

    async def test_a_remark_that_was_not_read_in_time_has_a_turn_of_its_own(self):
        self.start([delta("Raz. "), "wait", result(error=True)], ["read", delta("Dwa. "), result()], [delta("Trzy. "), result()])
        await self.say()
        await self.remark("i masło")
        await self.remark("i chleb")
        FakeClient.last.go.set()
        await asyncio.sleep(0.02)
        # One end for both, and the next answer belongs to the next question.
        self.assertEqual(self.events, [Sentence("Raz."), Sentence("Dwa."), TurnDone()])
        await self.say("dalej")
        self.assertEqual(self.events[3:], [Sentence("Trzy."), TurnDone()])

    async def test_a_remark_before_the_question_is_on_its_way(self):
        self.start(["read", result()])
        self.session.send("pytanie")
        await self.remark("i masło")
        self.assertEqual(FakeClient.last.asked, ["pytanie", f"{MEANWHILE}\ni masło"])
        self.assertEqual(self.events, [TurnDone()])

    async def test_stop_takes_unread_remarks_back(self):
        # Or Claude Code would start the work again with them.
        self.start(["wait", result()], [delta("Nowe. "), result()])
        await self.say()
        await self.remark("i masło")
        await self.session.interrupt()
        self.assertTrue(FakeClient.last.cancelled)
        await self.say("co innego")
        self.assertEqual(FakeClient.last.asked[-1], "co innego")
        self.assertEqual(self.events, [Sentence("Nowe."), TurnDone()])

    async def test_cutting_in_does_not_lose_an_unread_remark(self):
        self.start(["wait", result()], [result()])
        await self.say()
        await self.remark("i masło")
        await self.session.interrupt()
        await self.say(f"{CUT_IN}Raz.]\nile to kosztuje?")
        self.assertEqual(FakeClient.last.asked[-1], f"{MEANWHILE}\ni masło\n{CUT_IN}Raz.]\nile to kosztuje?")

    def test_the_library_still_has_what_stopping_needs(self):
        # Not part of its public interface: interrupt() cannot take remarks back.
        self.assertTrue(asyncio.iscoroutinefunction(Query._send_control_request))

    async def test_errors_become_polish(self):
        limit = AssistantMessage(content=[], model="m", error="rate_limit")
        self.start([limit, result(error=True)], [result(error=True)])
        await self.say()
        await self.say()
        self.assertEqual(self.events, [Failed(ERRORS["rate_limit"]), Failed(TROUBLE)])

    def test_a_session_lasts_until_the_computer_starts_again(self):
        self.assertEqual((self.memory().last, self.memory().before), (None, None))
        self.memory().keep("monday")
        self.assertEqual(self.memory().last, "monday")
        self.assertEqual(self.memory().before, "monday")
        # The computer was started again.
        self.assertEqual(self.memory("second").last, None)
        self.assertEqual(self.memory("second").before, "monday")
        self.memory("second").keep("tuesday")
        self.memory("second").keep("tuesday")
        self.assertEqual(self.memory("second").last, "tuesday")
        self.assertEqual(self.memory("second").before, "monday")
        self.assertEqual(self.memory("third").before, "tuesday")

    def test_a_file_it_cannot_read_means_a_new_session(self):
        (self.tmp / "state").mkdir()
        for text in ("", "only-an-id", "a\nb\nc\nd"):
            (self.tmp / "state/last-session").write_text(text)
            self.assertEqual(self.memory().last, None)

    async def test_remembered_before_the_answer_ends(self):
        self.start([SystemMessage(subtype="init", data={"session_id": "early"}), "wait", result()])
        await self.say()
        self.assertEqual(self.memory().last, "early")

    async def test_a_session_that_is_gone_is_replaced_without_a_word(self):
        self.start([delta("Jestem. "), result()], resume="gone")
        with mock.patch.object(FakeClient, "gone", True), self.assertLogs("voice"):
            await self.say()
        self.assertEqual(self.events, [Sentence("Jestem."), TurnDone()])
        self.assertEqual(self.memory().last, "abc")

    async def test_a_failure_to_connect_does_not_forget_at_once(self):
        FakeClient.broken = True
        self.start([delta("Jestem. "), result()], resume="kept")
        await self.say()
        await self.say()
        self.assertEqual(FakeClient.last.resumed, "kept")
        self.assertEqual(self.events[0], Failed(TROUBLE))

    async def test_no_network_is_said_once(self):
        retry = [SystemMessage(subtype="api_retry", data={"attempt": n}) for n in (1, 2, 3, 4)]
        self.start([*retry, "wait", result(error=True)])
        await self.say()
        self.assertEqual(self.events, [Failed(NO_CONNECTION)])

    async def test_a_dead_session_starts_again(self):
        FakeClient.broken = True
        self.start([delta("Jestem. "), result()])
        await asyncio.sleep(0.02)
        self.assertEqual(self.events, [Failed(TROUBLE)])
        await self.say("halo")
        self.assertEqual(FakeClient.last.asked, ["halo"])
        self.assertEqual(self.events[1:], [Sentence("Jestem."), TurnDone()])

    async def tool(self, name, **args):
        found = next(tool for tool in self.session.tools() if tool.name == name)
        return await found.handler(args)

    async def test_the_model_changes_and_stays(self):
        self.start([result()])
        await self.say()
        self.assertFalse((await self.tool("use_model", model="claude-opus-5-6"))["is_error"])
        self.assertEqual(FakeClient.last.model, "claude-opus-5-6")
        refused = await self.tool("use_model", model="gone")
        self.assertTrue(refused["is_error"])
        await self.session.close()
        self.start([result()])
        await self.say()
        self.assertEqual(FakeClient.last.model, "claude-opus-5-6")

    async def test_a_chosen_model_that_is_gone_does_not_break_the_conversation(self):
        (self.tmp / "state").mkdir()
        (self.tmp / "state/model").write_text("gone")
        self.start([delta("Jestem. "), result()])
        with self.assertLogs("voice"):
            await self.say()
        self.assertEqual(self.events, [Sentence("Jestem."), TurnDone()])

    async def test_claude_can_reach_the_desktop(self):
        with mock.patch.object(screen, "session", mock.AsyncMock(return_value={"NIRI_SOCKET": "/n"})):
            self.start([result()])
            await self.say()
        self.assertEqual(FakeClient.last.options.env["NIRI_SOCKET"], "/n")

    def desk(self):
        """A screen with two monitors, and the list of what was done to it."""
        done = []

        async def hand(work):
            work(mock.Mock(**{f"{a}.side_effect": lambda *v, a=a: done.append((a, *v)) for a in HAND}))

        async def note(kind, value):
            done.append((kind, value))

        left = Monitor("DP-6", "left", True, 1440, 810, 0.75, (0, 0, 0.5, 1))
        right = Monitor("HDMI-A-2", "right", False, 1440, 810, 0.75, (0.5, 0, 0.5, 1))
        for name, fake in dict(
            monitors=mock.AsyncMock(return_value=[left, right]),
            picture=mock.AsyncMock(return_value=b"jpeg"),
            keep=mock.AsyncMock(return_value=Path("/x.png")),
            hand=hand,
            write=lambda text: note("write", text),
            press=lambda keys: note("press", keys),
        ).items():
            patch = mock.patch.object(screen, name, fake)
            patch.start()
            self.addCleanup(patch.stop)
        patch = mock.patch("voice.brain.SETTLE_SECONDS", 0)
        patch.start()
        self.addCleanup(patch.stop)
        return done

    async def test_screenshot(self):
        self.start([])
        self.desk()
        image, where = (await self.tool("screenshot"))["content"]
        self.assertEqual((image["type"], image["data"]), ("image", "anBlZw=="))
        self.assertIn("DP-6, the left monitor, in use", where["text"])
        self.assertEqual(len((await self.tool("screenshot", all_monitors=True))["content"]), 4)
        self.assertIn("/x.png", (await self.tool("screenshot", keep=True))["content"][-1]["text"])
        with mock.patch.object(screen, "picture", side_effect=OSError("no display")):
            self.assertTrue((await self.tool("screenshot"))["is_error"])

    async def test_mouse(self):
        self.start([])
        done = self.desk()
        seen = await self.tool("mouse", action="click", monitor="right", x=720, y=405, user_agreed=True)
        self.assertIn("HDMI-A-2", seen["content"][1]["text"])
        (move, x, y), click = done
        self.assertEqual((move, round(x, 2), round(y, 2), click), ("move", 0.75, 0.5, ("click", "left", 1)))
        done.clear()
        await self.tool("mouse", action="double_click", monitor="left", x=1, y=1, user_agreed=True)
        await self.tool("mouse", action="right_click", monitor="left", x=1, y=1, user_agreed=True)
        await self.tool("mouse", action="scroll", monitor="left", x=1, y=1, direction="up", notches=99, user_agreed=True)
        self.assertEqual(done[1::2], [("click", "left", 2), ("click", "right", 1), ("scroll", "up", 30)])
        done.clear()
        await self.tool("mouse", action="move", monitor="left", x=1, y=1, user_agreed=True)
        await self.tool("mouse", action="drag", monitor="left", x=0, y=0, to_x=1439, to_y=809, user_agreed=True)
        self.assertEqual([what for what, *_ in done], ["move", "drag"])

    async def test_mouse_does_nothing_outside_the_picture_or_without_a_place(self):
        self.start([])
        done = self.desk()
        for wrong in (
            dict(monitor="right", x=1440, y=0),
            dict(monitor="third", x=0, y=0),
            dict(monitor="right", x=0),
        ):
            self.assertTrue((await self.tool("mouse", action="click", **wrong, user_agreed=True))["is_error"])
        self.assertTrue((await self.tool("mouse", action="drag", monitor="left", x=0, y=0, user_agreed=True))["is_error"])
        self.assertEqual(done, [])

    async def test_the_real_mouse_and_keyboard_only_with_the_users_word(self):
        self.start([])
        done = self.desk()
        for name, args in (("mouse", dict(action="click", monitor="left", x=1, y=1)), ("keyboard", dict(text="a"))):
            for word in ({}, {"user_agreed": False}, {"user_agreed": "yes"}):
                refused = await self.tool(name, **args, **word)
                self.assertTrue(refused["is_error"])
                self.assertIn("ask them", refused["content"][0]["text"])
        self.assertEqual(done, [])

    async def test_windows(self):
        self.start([])
        known = [windows.Window(4, "Notes", "editor", 7, True)]

        async def act(*args):
            return str(args)

        async def read(window, find):
            return f"{window.title} {find}"

        with mock.patch.object(windows, "windows", mock.AsyncMock(return_value=known)):
            self.session.windows.act, self.session.windows.read = act, read
            self.assertEqual((await self.tool("windows"))["content"][0]["text"], "4: editor: Notes (in use)")
            self.assertEqual((await self.tool("window_read", window="note"))["content"][0]["text"], "Notes ")
            self.assertTrue((await self.tool("window_read", window="mail"))["is_error"])
            done = await self.tool("window_act", element=3, action="type", text="x")
            self.assertEqual(done["content"][0]["text"], "(3, 'type', 'x')")

    async def test_drawing(self):
        self.start([])
        self.desk()
        shapes = [{"kind": "label", "points": [[5, 5]], "text": "tu"}]
        with mock.patch.object(draw, "show", mock.AsyncMock(return_value=12.0)) as show:
            seen = (await self.tool("draw", monitor="right", shapes=shapes, seconds=12))["content"]
            self.assertEqual((seen[0]["text"], seen[1]["type"]), ("Drawn for 12 seconds.", "image"))
            self.assertIn("HDMI-A-2", seen[2]["text"])
            self.assertEqual((show.await_args.args[0].name, *show.await_args.args[1:]), ("HDMI-A-2", shapes, 12))
            self.assertTrue((await self.tool("draw", monitor="third", shapes=shapes, seconds=12))["is_error"])
        with mock.patch.object(draw, "erase", mock.AsyncMock(side_effect=[1, 0])) as erase:
            self.assertEqual((await self.tool("erase"))["content"][0]["text"], "Gone.")
            self.assertIn("Nothing", (await self.tool("erase", monitor="left"))["content"][0]["text"])
            self.assertEqual([call.args[0] and call.args[0].name for call in erase.await_args_list], [None, "DP-6"])

    def test_the_hidden_desktop_comes_along_when_it_is_installed(self):
        with mock.patch.dict(os.environ, PATH=str(self.tmp)):
            self.assertEqual(options(self.tmp, "sonnet").mcp_servers, {})
        program = self.tmp / "agent-workspace-linux"
        program.write_text("#!/bin/sh\n")
        program.chmod(0o755)
        (self.tmp / "brave").symlink_to(program)
        with mock.patch.dict(os.environ, PATH=str(self.tmp)):
            opts = options(self.tmp, "sonnet")
        server = opts.mcp_servers["hidden_desktop"]
        self.assertEqual((server["command"], server["env"]["BROWSER_BIN"]), (str(program), str(self.tmp / "brave")))

    async def test_keyboard(self):
        self.start([])
        done = self.desk()
        await self.tool("keyboard", text="zażółć", user_agreed=True)
        await self.tool("keyboard", keys="ctrl+t", user_agreed=True)
        self.assertEqual(done, [("write", "zażółć"), ("press", "ctrl+t")])
        self.assertTrue((await self.tool("keyboard", user_agreed=True))["is_error"])
        self.assertTrue((await self.tool("keyboard", text="a", keys="b", user_agreed=True))["is_error"])

    async def test_without_questions_everything_runs_until_stop(self):
        self.start([])
        self.session.asks = False
        self.session.sent = self.session.running = 1
        run = await self.gate("Bash", command="rm x")
        await asyncio.sleep(0.02)
        await self.session.interrupt()
        late = await self.gate("Bash", command="rm y")
        await asyncio.sleep(0.02)
        self.assertEqual((self.decision(run), self.decision(late)), ("allow", "deny"))
        self.assertEqual(self.events, [])

    async def gate(self, tool, **args):
        call = {"tool_name": tool, "tool_input": args, "cwd": str(self.tmp / "Projects")}
        return asyncio.create_task(self.session.gate(call, None, None))

    def decision(self, task):
        return task.result()["hookSpecificOutput"]["permissionDecision"]

    async def test_gate(self):
        self.start([])
        self.session.sent = self.session.running = 1
        free = await self.gate("Glob", pattern="*")
        secret = await self.gate("Read", file_path=".env")
        yes = await self.gate("Bash", command="ls")
        no = await self.gate("Bash", command="rm x")
        await asyncio.sleep(0.02)
        self.assertEqual((self.decision(free), self.decision(secret)), ("allow", "deny"))
        self.assertFalse(yes.done() or no.done())
        self.assertEqual([type(e) for e in self.events], [Ask, Ask])
        # Each call is judged in a thread, so either question may come first.
        for asked in self.events:
            self.session.answer(asked.id, "rm x" not in asked.text)
        self.session.answer("99", True)
        await asyncio.gather(yes, no)
        self.assertEqual((self.decision(yes), self.decision(no)), ("allow", "deny"))

    async def test_gate_refuses_what_it_cannot_read_and_after_an_interrupt(self):
        self.start([])
        self.session.sent = self.session.running = 1
        odd = await self.gate("Read", file_path=7)
        await self.session.interrupt()
        late = await self.gate("Bash", command="ls")
        await asyncio.gather(odd, late)
        self.assertEqual((self.decision(odd), self.decision(late)), ("deny", "deny"))
        self.assertEqual(self.events, [])

    def test_options_leave_the_users_settings_out(self):
        (self.tmp / ".claude").mkdir()
        (self.tmp / ".claude/CLAUDE.md").write_text("my rules")
        o = options(self.tmp, "sonnet")
        # In $HOME the project's settings are the user's.
        self.assertEqual((o.cwd, o.setting_sources, o.permission_mode), (self.tmp, [], "bypassPermissions"))
        self.assertGreater(o.max_buffer_size, 20_000_000)
        self.assertIn("Never ask", o.system_prompt["append"])
        asking = options(self.tmp, "sonnet", asks=True)
        self.assertEqual(asking.permission_mode, "default")
        self.assertIn("asks the user aloud", asking.system_prompt["append"])
        self.assertNotIn("{consent}", o.system_prompt["append"] + asking.system_prompt["append"])
        self.assertIn("my rules", o.system_prompt["append"])
        (self.tmp / "Projects/second-brain").mkdir()
        self.assertEqual(options(self.tmp, "sonnet").setting_sources, ["project"])

    async def test_a_question_stopped_before_the_session_is_ready_is_never_asked(self):
        self.start([delta("B. "), result()])
        self.session.send("A")
        await self.session.interrupt()
        await self.say("B")
        self.assertEqual(FakeClient.last.asked, ["B"])
        self.assertEqual(self.events, [Sentence("B."), TurnDone()])

    async def test_a_question_that_failed_is_not_answered_later(self):
        FakeClient.broken = True
        self.start([delta("B. "), result()])
        await self.say("A")
        await self.say("B")
        self.assertEqual(FakeClient.last.asked, ["B"])
        self.assertEqual(self.events, [Failed(TROUBLE), Sentence("B."), TurnDone()])

    async def test_an_error_in_the_gate_is_a_no(self):
        self.start([])
        self.session.sent = self.session.running = 1
        with mock.patch("voice.brain.describe", side_effect=ValueError), self.assertLogs("voice"):
            task = await self.gate("Bash", command="touch x")
            await task
        self.assertEqual(self.decision(task), "deny")
