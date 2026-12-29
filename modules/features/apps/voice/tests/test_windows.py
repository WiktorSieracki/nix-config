import unittest
from unittest import mock

from voice import windows
from voice.windows import A11Y, CHECKED, EDITABLE, SENSITIVE, SHOWING, VISIBLE, Element, Window, Windows

NOTES = Window(4, "Notes", "editor", 7, False)
GAME = Window(5, "Game", "game", 8, True)
ON = (SENSITIVE, SHOWING, VISIBLE)


class Program:
    """A program on the bus: elements by path, as (role, name, states, actions, text, children)."""

    def __init__(self):
        self.done, self.after = [], lambda: None
        self.tree = {
            "frame": ("frame", "Notes", ON, ["click"], None, ["save", "off", "name", "secret", "agree", "tab", "pick", "card"]),
            "save": ("button", "Save", ON, ["showContextMenu", "press"], None, []),
            "off": ("button", "Send", (SHOWING, VISIBLE), ["press"], None, []),
            "name": ("entry", "Name", (*ON, EDITABLE), ["activate"], "Ala", []),
            "secret": ("password text", "Password", (*ON, EDITABLE), ["activate"], "hunter2", []),
            "agree": ("check box", "Agree", (*ON, CHECKED), ["check"], None, []),
            "tab": ("document web", "Other tab", (SENSITIVE, VISIBLE), [], None, ["behind"]),
            "behind": ("button", "Behind", ON, ["press"], None, []),
            "pick": ("combo box", "Colour", ON, ["open"], None, ["menu"]),
            "menu": ("menu", "", (SENSITIVE,), ["doDefault"], None, ["red"]),
            "red": ("menu item", "Red", (SENSITIVE,), ["select"], None, []),
            "card": ("section", "", ON, ["click"], None, ["words"]),
            "words": ("static", "Open me", ON, ["clickAncestor"], None, []),
        }

    async def call(self, to, interface, member, signature="", *body):
        path = to[1]
        if path not in self.tree:
            raise OSError("gone")
        role, name, states, actions, text, children = self.tree[path]
        match member:
            case "GetChildren":
                return [("app", child) for child in children]
            case "Get":
                return mock.Mock(value=name if body[1] == "Name" else len(actions))
            case "GetRoleName":
                return role
            case "GetName":
                return actions[body[0]]
            case "GetState":
                bits = sum(1 << n for n in states)
                return [bits & 0xFFFFFFFF, bits >> 32]
            case "GetInterfaces":
                return [A11Y + i for i in (["Action"] * bool(actions) + ["Text", "EditableText"] * (text is not None))]
            case "GetText":
                assert role != "password text", "a password was read"
                return text
        self.done.append((path, member, *body))
        self.after()
        return True


class Reading(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.program, self.open = Program(), [NOTES, GAME]
        self.windows = Windows()
        self.windows.call = self.program.call
        self.windows.connect = mock.AsyncMock()
        self.windows.frame = mock.AsyncMock(return_value=("app", "frame"))
        self.run_ = mock.AsyncMock(return_value=b"")
        for where, name, value in (
            (windows, "windows", lambda: self.now()),
            (windows, "SETTLE_SECONDS", 0),
            (windows.screen, "desktop", mock.AsyncMock(return_value={})),
            (windows.screen, "run", self.run_),
        ):
            patch = mock.patch.object(where, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    async def now(self):
        return self.open

    async def test_what_a_person_would_read(self):
        self.assertEqual(
            (await self.windows.read(NOTES)).splitlines(),
            [
                "Notes",
                "[1] button “Save”",
                "[2] button “Send”, disabled",
                "[3] entry “Name”, holds “Ala”",
                "[4] password text “Password”",
                "[5] check box “Agree”, checked",
                "[6] combo box “Colour”",
                "[7] menu item “Red”",
                "[8] section “Open me”",
            ],
        )
        self.assertEqual(await self.windows.read(NOTES, "agree"), "[5] check box “Agree”, checked")
        self.assertEqual(await self.windows.read(NOTES, "nowhere"), "Nothing there.")

    async def test_a_long_window_says_so(self):
        with mock.patch.object(windows, "MOST_LINES", 2):
            self.assertIn("7 more lines", await self.windows.read(NOTES))

    async def test_press_and_type(self):
        await self.windows.read(NOTES)

        def saved():
            self.program.tree["words"] = ("static", "Saved", ON, [], None, [])

        self.program.after = saved
        self.assertIn("“Saved”", await self.windows.act(1, "press"))
        self.assertIn("Nothing new", await self.windows.act(3, "type", "Ola"))
        # Not the first action, which would open a context menu.
        self.assertEqual(self.program.done, [("save", "DoAction", 1), ("name", "SetTextContents", "Ola")])
        # Nothing was focused.
        self.run_.assert_not_awaited()

    async def test_refuses_what_it_cannot_or_should_not_do(self):
        await self.windows.read(NOTES)
        for number, action in ((99, "press"), (2, "press"), (1, "type"), (1, "smash")):
            with self.assertRaises(ValueError):
                await self.windows.act(number, action)
        # The page has put another button in its place.
        self.program.tree["save"] = ("button", "Delete all", ON, ["press"], None, [])
        with self.assertRaisesRegex(ValueError, "changed"):
            await self.windows.act(1, "press")
        del self.program.tree["name"]
        with self.assertRaisesRegex(ValueError, "gone"):
            await self.windows.act(3, "type", "x")
        self.assertEqual(self.program.done, [])

    async def test_a_window_that_opens_does_not_keep_the_focus(self):
        await self.windows.read(NOTES)

        def opens():
            self.open = [NOTES, Window(5, "Game", "game", 8, False), Window(6, "Print", "editor", 7, True)]

        self.program.after = opens
        self.assertIn("6: editor: Print", await self.windows.act(1, "press"))
        self.assertEqual(self.run_.await_args.args, ("niri", "msg", "action", "focus-window", "--id", "5"))

    async def test_choice_of_a_window(self):
        self.assertEqual(await windows.choose("4"), NOTES)
        self.assertEqual(await windows.choose("notes"), NOTES)
        for which in ("e", "mail", ""):
            with self.assertRaisesRegex(ValueError, "4: editor: Notes"):
                await windows.choose(which)

    def test_a_box_is_no_button(self):
        box = Element(("app", "x"), "section", "", frozenset(ON), ("click",), False)
        self.assertFalse(box.usable)
