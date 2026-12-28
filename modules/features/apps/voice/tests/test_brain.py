import asyncio
import tempfile
import unittest
from pathlib import Path

from claude_agent_sdk import AssistantMessage, ClaudeAgentOptions, ResultMessage, SystemMessage
from claude_agent_sdk.types import StreamEvent

from voice.brain import ERRORS, NO_CONNECTION, TROUBLE, Session, options
from voice.conversation import Ask, Failed, Sentence, TurnDone


def delta(text, parent=None):
    event = {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}
    return StreamEvent(uuid="u", session_id="s", event=event, parent_tool_use_id=parent)


def result(error=False):
    return ResultMessage(
        subtype="success", duration_ms=1, duration_api_ms=1, is_error=error, num_turns=1, session_id="abc"
    )


class FakeClient:
    """Answers each question with the next list of messages."""

    turns = []
    broken = False

    def __init__(self, options):
        self.options = options
        self.asked = []
        self.interrupted = asyncio.Event()

    async def __aenter__(self):
        if FakeClient.broken:
            FakeClient.broken = False
            raise ConnectionError
        FakeClient.last = self
        return self

    async def __aexit__(self, *_):
        return False

    async def query(self, text):
        self.asked.append(text)

    async def interrupt(self):
        self.interrupted.set()

    async def receive_response(self):
        for message in FakeClient.turns.pop(0):
            if message == "wait":
                await self.interrupted.wait()
            else:
                yield message


class Brain(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.events = []
        FakeClient.turns, FakeClient.broken = [], False

    def start(self, *turns):
        FakeClient.turns = list(turns)
        self.session = Session(
            self.events.append, ClaudeAgentOptions(cwd=self.tmp), self.tmp / "state/last", FakeClient
        )
        self.addAsyncCleanup(self.session.close)

    async def say(self, text="pytanie"):
        self.session.inbox.put_nowait(text)
        await asyncio.sleep(0.02)

    async def test_streams_sentences(self):
        self.start([delta("Cześć. Co "), delta("słychać?"), delta("x", parent="t"), result()])
        await self.say()
        self.assertEqual(self.events, [Sentence("Cześć."), Sentence("Co słychać?"), TurnDone()])

    async def test_block_end_flushes_and_session_is_remembered(self):
        stop = StreamEvent(uuid="u", session_id="s", event={"type": "content_block_stop"})
        self.start([delta("Cześć"), stop, result()])
        await self.say()
        self.assertEqual(self.events, [Sentence("Cześć"), TurnDone()])
        self.assertEqual((self.tmp / "state/last").read_text(), "abc")

    async def test_interrupted_turn_says_nothing_more_and_the_next_one_does(self):
        self.start([delta("Raz. "), "wait", delta("Dwa. "), result()], [delta("Trzy. "), result()])
        await self.say()
        await self.session.interrupt()
        await self.say("dalej")
        self.assertEqual(self.events, [Sentence("Raz."), Sentence("Trzy."), TurnDone()])

    async def test_errors_become_polish(self):
        limit = AssistantMessage(content=[], model="m", error="rate_limit")
        self.start([limit, result(error=True)], [result(error=True)])
        await self.say()
        await self.say()
        self.assertEqual(self.events, [Failed(ERRORS["rate_limit"]), Failed(TROUBLE)])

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

    async def gate(self, tool, **args):
        call = {"tool_name": tool, "tool_input": args, "cwd": str(self.tmp)}
        return asyncio.create_task(self.session.gate(call, None, None))

    def decision(self, task):
        return task.result()["hookSpecificOutput"]["permissionDecision"]

    async def test_gate(self):
        self.start([])
        free = await self.gate("Read", file_path="a.md")
        secret = await self.gate("Read", file_path=".env")
        yes = await self.gate("Bash", command="ls")
        no = await self.gate("Bash", command="rm x")
        await asyncio.sleep(0.02)
        self.assertEqual((self.decision(free), self.decision(secret)), ("allow", "deny"))
        self.assertFalse(yes.done() or no.done())
        self.assertEqual([type(e) for e in self.events], [Ask, Ask])
        self.session.answer(self.events[1].id, False)
        self.session.answer(self.events[0].id, True)
        self.session.answer("99", True)
        await asyncio.gather(yes, no)
        self.assertEqual((self.decision(yes), self.decision(no)), ("allow", "deny"))

    async def test_gate_refuses_what_it_cannot_read_and_after_an_interrupt(self):
        self.start([])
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
        self.assertEqual((o.setting_sources, o.permission_mode), (["project"], "default"))
        self.assertIn("my rules", o.system_prompt["append"])
        self.assertEqual(o.cwd, self.tmp)
