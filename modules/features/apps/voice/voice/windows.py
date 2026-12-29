"""Reads, presses and fills in the user's open windows without their mouse.

Through AT-SPI, the interface of screen readers: a program is asked over D-Bus to
do what its button does. Nothing here can reach the mouse, the keyboard or the
focus, so the user goes on working meanwhile.
"""

import asyncio
import json
from dataclasses import dataclass, replace

from dbus_fast import BusType, DBusError, Message, MessageType, Variant
from dbus_fast.aio import MessageBus

from . import screen

# One program that hangs must not hold up the conversation.
SECONDS = 3
SECONDS_TO_READ = 15
AT_ONCE = 64
MOST_ACTIONS = 4
MOST_ELEMENTS = 6000
MOST_LINES = 250
LONGEST = 200
# A page needs a moment to react.
SETTLE_SECONDS = 0.7

A11Y = "org.a11y.atspi."
ROOT = "/org/a11y/atspi/accessible/root"
CHECKED, EDITABLE, EXPANDED, SELECTED, SENSITIVE, SHOWING, VISIBLE = 4, 7, 10, 23, 24, 25, 30
SHOWN_STATES = {CHECKED: "checked", EXPANDED: "expanded", SELECTED: "selected"}
# These do not do what a click does. `doDefault` is Chromium's word for "nothing".
NOT_A_CLICK = {"showContextMenu", "doDefault", "clickAncestor", "scrollBackward", "scrollForward", "scrollUp", "scrollDown"}
# Firefox gives nearly every box a click.
BOXES = {"frame", "internal frame", "scroll pane", "panel", "filler", "tool bar", "page tab list", "menu bar", "separator"}
# Worth a line even when nobody named them.
NAMELESS = {"button", "toggle button", "check box", "radio button", "combo box", "entry", "password text", "slider"}
PAGES = {"internal frame", "document web"}
SECRET_ROLE = "password text"

Reference = tuple[str, str]


@dataclass(frozen=True)
class Window:
    id: int
    title: str
    app: str
    pid: int
    in_use: bool


@dataclass(frozen=True)
class Element:
    reference: Reference
    role: str
    name: str
    states: frozenset[int]
    does: tuple[str, ...]
    takes_text: bool
    text: str = ""

    @property
    def usable(self) -> bool:
        if not (self.does or self.takes_text) or self.role == "static":
            return False
        return bool(self.name) or self.role in NAMELESS


async def windows() -> list[Window]:
    env = await screen.desktop()
    found = json.loads(await screen.run("niri", "msg", "-j", "windows", env=env))
    return [
        Window(w["id"], w.get("title") or "", w.get("app_id") or "", w.get("pid") or 0, w["is_focused"]) for w in found
    ]


async def choose(which: str) -> Window:
    """By id, or by a part of the title or the program's name."""
    known = await windows()
    wanted = str(which).strip().lower()
    fit = [w for w in known if str(w.id) == wanted]
    fit = fit or [w for w in known if wanted and wanted in f"{w.app} {w.title}".lower()]
    if len(fit) != 1:
        raise ValueError(f"{'more than one window fits' if fit else 'no window fits'} {which!r}; take an id:\n{listed(fit or known)}")
    return fit[0]


def listed(known: list[Window]) -> str:
    return "\n".join(f"{w.id}: {w.app}: {w.title}{' (in use)' if w.in_use else ''}" for w in known)


class Windows:
    """One connection. Elements keep their number for as long as it lives."""

    def __init__(self):
        self.bus: MessageBus | None = None
        self.numbers: dict[Reference, int] = {}
        self.elements: dict[int, tuple[Window, Element]] = {}

    async def connect(self):
        if self.bus and self.bus.connected:
            return
        session = await MessageBus(bus_type=BusType.SESSION).connect()
        try:
            # Programs look at this when they start; without it they show nothing.
            on = Message(
                destination="org.a11y.Bus", path="/org/a11y/bus", interface="org.freedesktop.DBus.Properties",
                member="Set", signature="ssv", body=["org.a11y.Status", "IsEnabled", Variant("b", True)],
            )  # fmt: skip
            await asyncio.wait_for(session.call(on), SECONDS)
            where = Message(destination="org.a11y.Bus", path="/org/a11y/bus", interface="org.a11y.Bus", member="GetAddress")
            reply = await asyncio.wait_for(session.call(where), SECONDS)
        finally:
            session.disconnect()
        if reply.message_type is MessageType.ERROR:
            raise OSError("the accessibility bus is not running")
        self.bus = await MessageBus(bus_address=reply.body[0]).connect()

    async def call(self, to: Reference, interface: str, member: str, signature: str = "", *body):
        name, path = to
        message = Message(
            destination=name, path=path, interface=interface, member=member, signature=signature, body=list(body)
        )
        try:
            reply = await asyncio.wait_for(self.bus.call(message), SECONDS)
        except TimeoutError:
            raise OSError("the program did not answer") from None
        except (DBusError, EOFError) as error:
            raise OSError(str(error)) from None
        if reply.message_type is MessageType.ERROR:
            raise OSError(f"the program refused: {reply.body[0] if reply.body else reply.error_name}")
        return reply.body[0] if reply.body else None

    async def children(self, of: Reference) -> list[Reference]:
        return [(name, path) for name, path in await self.call(of, A11Y + "Accessible", "GetChildren")]

    async def program(self, pid: int) -> Reference | None:
        """The program behind a window, by its process."""
        daemon = ("org.freedesktop.DBus", "/org/freedesktop/DBus")
        for app in await self.children((A11Y + "Registry", ROOT)):
            try:
                if await self.call(daemon, daemon[0], "GetConnectionUnixProcessID", "s", app[0]) == pid:
                    return app
            except OSError:
                continue  # It has just closed.
        return None

    async def name(self, of: Reference) -> str:
        found = await self.call(of, "org.freedesktop.DBus.Properties", "Get", "ss", A11Y + "Accessible", "Name")
        return found.value or ""

    async def frame(self, window: Window) -> Reference:
        app = await self.program(window.pid)
        frames = await self.children(app) if app else []
        if len(frames) > 1:
            names = [await self.name(f) for f in frames]
            frames = [f for f, name in zip(frames, names, strict=True) if name and name == window.title] or frames
        if not frames:
            raise OSError(f"{window.app} does not show its elements; it can only be used with the mouse")
        if len(frames) > 1:
            raise OSError(f"{window.app} has several windows with this title and they cannot be told apart")
        return frames[0]

    async def actions(self, of: Reference) -> tuple[str, ...]:
        # GetActions would take one call, but its names are translated or empty.
        count = await self.call(of, "org.freedesktop.DBus.Properties", "Get", "ss", A11Y + "Action", "NActions")
        some = range(min(count.value, MOST_ACTIONS))
        return tuple(await asyncio.gather(*(self.call(of, A11Y + "Action", "GetName", "i", n) for n in some)))

    async def element(self, at: Reference) -> Element:
        role, name, states, interfaces = await asyncio.gather(
            self.call(at, A11Y + "Accessible", "GetRoleName"),
            self.name(at),
            self.call(at, A11Y + "Accessible", "GetState"),
            self.call(at, A11Y + "Accessible", "GetInterfaces"),
        )
        low, high = (*states, 0, 0)[:2]
        on = frozenset(n for n in range(64) if (low | high << 32) >> n & 1)
        does, text = (), ""
        if A11Y + "Action" in interfaces:
            does = await self.actions(at)
            if role in BOXES or NOT_A_CLICK.issuperset(does):
                does = ()
        if EDITABLE in on and role != SECRET_ROLE and A11Y + "Text" in interfaces:
            text = await self.call(at, A11Y + "Text", "GetText", "ii", 0, -1)
        return Element(at, role, name, on, does, A11Y + "EditableText" in interfaces and EDITABLE in on, text)

    async def tree(self, window: Window) -> list[Element]:
        """What is in the window, in reading order."""
        await self.connect()
        free, count = asyncio.Semaphore(AT_ONCE), 0

        async def walk(at: Reference, in_list: bool = False) -> list[Element]:
            nonlocal count
            count += 1
            if count > MOST_ELEMENTS:
                return []
            try:
                async with free:
                    element = await self.element(at)
                # Such as the pages behind other tabs. The options of a closed
                # list can be picked all the same.
                hidden = VISIBLE not in element.states or (element.role in PAGES and SHOWING not in element.states)
                if hidden and not in_list:
                    return []
                async with free:
                    below = await self.children(at)
            except OSError:
                return []  # It went away while we looked.
            inside = await asyncio.gather(*(walk(child, in_list or element.role == "combo box") for child in below))
            inside = [e for part in inside for e in part]
            if element.does and not element.name:
                element = replace(element, name=next((e.name for e in inside if e.name), ""))
            return [element, *inside]

        try:
            return await asyncio.wait_for(walk(await self.frame(window)), SECONDS_TO_READ)
        except TimeoutError:
            raise OSError(f"{window.app} answers too slowly") from None

    def number(self, window: Window, element: Element) -> int:
        number = self.numbers.setdefault(element.reference, len(self.numbers) + 1)
        self.elements[number] = window, element
        return number

    def lines(self, window: Window, elements: list[Element]) -> list[str]:
        """What a person would read there. What can be used comes with its number."""
        lines, last = [], ""
        for element in elements:
            name = _short(element.name)
            if element.usable:
                words = [f"[{self.number(window, element)}] {element.role} “{name}”"]
                words += [word for state, word in SHOWN_STATES.items() if state in element.states]
                if SENSITIVE not in element.states:
                    words.append("disabled")
                if element.text:
                    words.append(f"holds “{_short(element.text)}”")
                lines.append(", ".join(words))
            # A text is often the name of what it stands in as well.
            elif name and name not in last:
                lines.append(name)
            last = name or last
        return lines

    async def read(self, window: Window, find: str = "") -> str:
        lines = self.lines(window, await self.tree(window))
        if find:
            lines = [line for line in lines if find.lower() in line.lower()]
        rest = len(lines) - MOST_LINES
        more = f"\n{rest} more lines; use `find`." if rest > 0 else ""
        return "\n".join(lines[:MOST_LINES]) + more or "Nothing there."

    async def act(self, number: int, action: str, text: str = "") -> str:
        """Does one thing to one element and tells what changed in its window."""
        if number not in self.elements:
            raise ValueError(f"there is no element {number}; read the window first")
        window, element = self.elements[number]
        await self.connect()
        before = await self.tree(window)
        # Look again: a page may have put something else there since.
        now = next((e for e in before if e.reference == element.reference), None)
        if not now or (now.role, now.name) != (element.role, element.name):
            raise ValueError("this element is gone or has changed; read the window again")
        seen = set(self.lines(window, before))
        open_before = await windows()
        if action != "scroll" and SENSITIVE not in now.states:
            raise ValueError("this element is disabled")
        if action == "press":
            await self.press(now)
        elif action == "type":
            await self.type(now, text)
        elif action == "scroll":
            if not await self.call(now.reference, A11Y + "Component", "ScrollTo", "u", 6):
                raise OSError("the program did not scroll there")
        else:
            raise ValueError(f"no action {action}")
        await asyncio.sleep(SETTLE_SECONDS)
        news = await self.give_back(open_before)
        try:
            new = [line for line in self.lines(window, await self.tree(window)) if line not in seen]
        except OSError:
            return "\n".join(["Done. The window has closed.", *news])
        cut = [f"{len(new) - MOST_LINES} more lines."] if len(new) > MOST_LINES else []
        return "\n".join(["Done.", *news, "New in the window:" if new else "Nothing new to read.", *new[:MOST_LINES], *cut])

    async def press(self, element: Element):
        which = next((n for n, name in enumerate(element.does) if name not in NOT_A_CLICK), None)
        if which is None:
            raise ValueError("this element cannot be pressed")
        if not await self.call(element.reference, A11Y + "Action", "DoAction", "i", which):
            raise OSError("the program did not press it")

    async def type(self, element: Element, text: str):
        """Replaces what the field holds."""
        if not element.takes_text:
            raise ValueError("this program does not let its fields be filled in without the keyboard")
        if not await self.call(element.reference, A11Y + "EditableText", "SetTextContents", "s", text):
            raise OSError("the program did not take the text")

    async def give_back(self, before: list[Window]) -> list[str]:
        """niri focuses a window that opens. If ours did, the user gets theirs back."""
        old, now = {w.id for w in before}, await windows()
        new = [w for w in now if w.id not in old]
        used = next((w for w in before if w.in_use), None)
        if used and any(w.in_use for w in new) and any(w.id == used.id for w in now):
            env = await screen.desktop()
            await screen.run("niri", "msg", "action", "focus-window", "--id", str(used.id), env=env)
        return [f"A new window opened: {listed([w])}" for w in new]

    def close(self):
        if self.bus:
            self.bus.disconnect()


def _short(text: str) -> str:
    text = " ".join(text.replace("\ufffc", " ").split())
    return text if len(text) <= LONGEST else text[:LONGEST] + "…"
