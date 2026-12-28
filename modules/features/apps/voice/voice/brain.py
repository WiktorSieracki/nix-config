"""Claude Code itself: one session per conversation, through the Claude Agent SDK."""

import asyncio
import contextlib
import itertools
import logging
import shutil
from pathlib import Path

from claude_agent_sdk import (
    AssistantMessage,
    ClaudeAgentOptions,
    ClaudeSDKClient,
    HookMatcher,
    ResultMessage,
    SystemMessage,
)
from claude_agent_sdk.types import StreamEvent

from .conversation import CONFIRM_SECONDS, Ask, Failed, Sentence, TurnDone
from .gate import Verdict, decide, describe
from .text import Sentences

log = logging.getLogger("voice")

INSTRUCTIONS = """
# This is a spoken conversation

The user talks to you through a headset and hears your answer read aloud. They
see no screen, so everything they need has to be in your words.

- Answer in Polish, in one to three short sentences. Say more only when asked.
- Write for the ear: no Markdown, lists, code, file paths, links or emoji. Write
  numbers and abbreviations the way they are spoken.
- What you hear comes from speech recognition. Read past small mistakes; when the
  meaning is unclear, ask one short question instead of guessing.
- Before slow work, say in a few words what you are checking.
- Reading files, searching the web and reading the to-do list run at once. The
  program around you asks the user aloud about everything else, so do not ask
  first yourself. When they refuse, do not try another way to do the same thing.
- The to-do list is Todoist, through the `td` command: `td today`,
  `td task list`, `td task add`. Run one plain command at a time, without pipes.
"""

# These need a screen or keep working after the conversation is over.
NOT_BY_VOICE = [
    "AskUserQuestion", "EnterPlanMode", "ExitPlanMode", "Agent", "Task",
    "Workflow", "CronCreate", "ScheduleWakeup", "Monitor",
]  # fmt: skip

TROUBLE = "Coś poszło nie tak i nie mam odpowiedzi."
ERRORS = {
    "rate_limit": "Skończył się limit użycia Claude, spróbuj później.",
    "billing_error": "Claude odmawia z powodu płatności.",
    "authentication_failed": "Claude Code nie jest zalogowany.",
}
NO_CONNECTION = "Nie mogę się połączyć z Claude."
# Claude Code tries again for minutes; nobody waits that long in silence.
RETRIES = 3


class Session:
    """A conversation. It connects at once, while the user is still talking."""

    def __init__(self, emit, options: ClaudeAgentOptions, state: Path, client=ClaudeSDKClient):
        self.emit = emit
        self.options = options
        self.state = state
        self.make_client = client
        self.client = None
        self.inbox = asyncio.Queue()
        self.asked: dict[str, asyncio.Future] = {}
        self.ids = itertools.count(1)
        self.muted = False
        options.hooks = {
            # The timeout covers the sentence before the question, the question
            # and the time to answer.
            "PreToolUse": [HookMatcher(hooks=[self.gate], timeout=CONFIRM_SECONDS + 600)]
        }
        self.task = asyncio.create_task(self.run())

    async def run(self):
        text = None
        while True:
            try:
                async with self.make_client(self.options) as self.client:
                    while True:
                        text = text or await self.inbox.get()
                        await self.turn(text)
                        text = None
            except Exception as error:
                log.warning("the session failed: %s", type(error).__name__)
                self.say(Failed(TROUBLE))
            text = await self.inbox.get()

    def say(self, event):
        if not self.muted:
            self.emit(event)

    async def turn(self, text: str):
        self.muted = False
        sentences, failed = Sentences(), None
        await self.client.query(text)
        async for message in self.client.receive_response():
            match message:
                case StreamEvent(parent_tool_use_id=None, event={"type": "content_block_delta", "delta": {"text": part}}):
                    self.say_all(sentences.feed(part))
                case StreamEvent(parent_tool_use_id=None, event={"type": "content_block_stop"}):
                    self.say_all(sentences.flush())
                case AssistantMessage(error=str(error)):
                    failed = ERRORS.get(error, TROUBLE)
                case SystemMessage(subtype="api_retry", data=data) if data.get("attempt", 0) >= RETRIES:
                    self.say(Failed(NO_CONNECTION))
                    await self.interrupt()
                case ResultMessage():
                    self.say_all(sentences.flush())
                    self.remember(message.session_id)
                    if message.is_error and not failed:
                        failed = TROUBLE
        self.say(Failed(failed) if failed else TurnDone())

    def say_all(self, sentences: list[str]):
        for sentence in sentences:
            self.say(Sentence(sentence))

    def remember(self, session_id: str):
        self.options.resume = session_id
        self.state.parent.mkdir(parents=True, exist_ok=True)
        self.state.write_text(session_id)

    async def gate(self, call, _id, _context):
        tool, args = call["tool_name"], call["tool_input"]
        verdict = Verdict.DENY
        # Whatever breaks here, the answer must not be yes.
        with contextlib.suppress(Exception):
            verdict = decide(tool, args, call.get("cwd") or str(self.options.cwd))
        reason = "This path holds secrets; it is never read in a spoken conversation."
        if verdict is Verdict.ASK:
            reason = "The user said no."
            if not self.muted and await self.ask(describe(tool, args)):
                verdict = Verdict.ALLOW
        return {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "allow" if verdict is Verdict.ALLOW else "deny",
                "permissionDecisionReason": "" if verdict is Verdict.ALLOW else reason,
            }
        }

    async def ask(self, text: str) -> bool:
        key = str(next(self.ids))
        self.asked[key] = asyncio.get_running_loop().create_future()
        self.emit(Ask(key, text))
        try:
            return await self.asked[key]
        finally:
            del self.asked[key]

    def answer(self, key: str, allowed: bool):
        if key in self.asked and not self.asked[key].done():
            self.asked[key].set_result(allowed)

    async def interrupt(self):
        """Stop the running turn; what it still says goes nowhere."""
        self.muted = True
        if self.client:
            with contextlib.suppress(Exception):
                await self.client.interrupt()

    async def close(self):
        self.muted = True
        self.task.cancel()
        with contextlib.suppress(asyncio.CancelledError, Exception):
            await self.task


def options(home: Path, model: str, resume: str | None = None) -> ClaudeAgentOptions:
    brain = home / "Projects/second-brain"
    instructions = home / ".claude/CLAUDE.md"
    own = instructions.read_text() if instructions.is_file() else ""
    return ClaudeAgentOptions(
        cli_path=shutil.which("claude"),
        model=model,
        cwd=brain if brain.is_dir() else home,
        resume=resume,
        # Not the user's settings: they may allow everything, and their hooks
        # and plugins are made for coding. The instructions still come along.
        setting_sources=["project"],
        permission_mode="default",
        disallowed_tools=NOT_BY_VOICE,
        include_partial_messages=True,
        system_prompt={"type": "preset", "preset": "claude_code", "append": own + INSTRUCTIONS},
    )
