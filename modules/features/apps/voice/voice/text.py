"""Cuts Claude's streamed answer into sentences that can be read aloud."""

import re

ABBREVIATIONS = {
    "np", "tzn", "tj", "m.in", "godz", "ul", "al", "dr", "prof", "mgr", "inż",
    "nr", "ok", "min", "sek", "str", "tys", "mln", "ww", "św",
}  # fmt: skip
END = re.compile(r"[.!?…]+[\"”»)*_]*(?=\s)|\n+")


def plain(text: str) -> str:
    """Without the Markdown and addresses that slip in despite the instructions."""
    text = re.sub(r"```.*?(```|$)", " ", text, flags=re.S)
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"https?://([\w.-]+)\S*", r"\1", text)
    text = re.sub(r"^\s*(#+|[-*•]|>)\s+", "", text, flags=re.M)
    text = re.sub(r"[*`#|]|(?<!\w)_|_(?!\w)", "", text)
    return " ".join(text.split())


class Paragraphs:
    """For an answer that is read, not heard: as it is, a paragraph at a time."""

    def __init__(self):
        self.buffer = ""

    def feed(self, text: str) -> list[str]:
        *done, self.buffer = (self.buffer + text).split("\n")
        return [line.rstrip() for line in done if line.strip()]

    def flush(self) -> list[str]:
        rest, self.buffer = self.buffer.rstrip(), ""
        return [rest] if rest.strip() else []


class Sentences:
    def __init__(self):
        self.buffer = ""

    def feed(self, text: str) -> list[str]:
        self.buffer += text
        done, start = [], 0
        # A code block is dropped whole, so wait for its end. A last backtick may
        # be the first of three.
        self.buffer = re.sub(r"```.*?```", "\n", self.buffer, flags=re.S)
        if "```" in self.buffer or self.buffer.endswith("`"):
            return []
        for match in END.finditer(self.buffer):
            head = self.buffer[start : match.end()]
            word = head.rstrip(" .\n").rsplit(maxsplit=1)[-1:] or [""]
            dot = match.group() == "."
            if dot and (word[0].lower().lstrip("(") in ABBREVIATIONS or word[0].isdigit()):
                # "o godz. 17", "28. grudnia". A number that really ends a
                # sentence is said together with the next one.
                continue
            done.append(head)
            start = match.end()
        self.buffer = self.buffer[start:]
        return [said for said in map(plain, done) if re.search(r"\w", said)]

    def flush(self) -> list[str]:
        rest, self.buffer = plain(self.buffer), ""
        return [rest] if re.search(r"\w", rest) else []
