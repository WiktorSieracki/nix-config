"""What a transcribed piece of speech means to the conversation."""

import enum
import re
from typing import NamedTuple

# Parakeet's spellings of each word, measured on real speech (see notes.md).
# To teach it another pronunciation, add a word here and a case to the test.
GREETING = {"hej", "hey", "hei", "ej", "gej", "kej"}
# claude, claud, cloud, klod, klot, clot, kloc, …; never "klaudia" or "kod".
CLAUDE = re.compile(r"[ck]l(a|o|au|ou|aw)[dtc]e?|[ck]laud[aę]|kloda|klavde")
YES = {"tak", "tac", "tack", "tuck"}
STOP = {"stop", "stój", "przestań", "cicho"}
CLOSE = {
    "dzięki to wszystko", "dzi to wszystko", "dziękuję to wszystko", "to wszystko dzięki",
    "to wszystko dziękuję", "to wszystko", "dzięki i to wszystko", "dzięki to tyle", "to tyle dzięki",
    "to tyle", "koniec rozmowy",
}  # fmt: skip
RESUME = {
    "wróć do poprzedniej", "wróć do poprzedniej rozmowy",
    "wróć do ostatniej", "wróć do ostatniej rozmowy",
}  # fmt: skip

# Nothing but a goodbye, with "Claude" wherever it likes. Thanks and "na razie" are
# also how a request goes on, so they count only with the name.
NAME = f"(?:{CLAUDE.pattern})"
THANKS = (
    r"(?:dzięki|dziękuję)(?: ci)?(?: (?:bardzo|wielkie|serdecznie|ślicznie))?(?: za (?:pomoc|wszystko))?"
    r"|na razie|pa"
)
FAREWELL = r"do (?:widzenia|usłyszenia|zobaczenia)|dobranoc|papa"
GOODBYE = re.compile(f"(?:(?:okej|ok|dobra|dobrze|no|super) )*(?:(?:{THANKS}|{FAREWELL}|{NAME}) )+")
NAMED = re.compile(f"(?:.* )?{NAME} .*")
ENDS = re.compile(f"(?:.* )?(?:{THANKS}|{FAREWELL}) .*")
FAREWELLS = re.compile(f"(?:.* )?(?:{FAREWELL}|pa pa) .*")

# Short words now and then come out in Cyrillic: "Так", "Хей Клод".
CYRILLIC = str.maketrans(
    "абвгдежзийклмнопрстуфхцчшыэ", "abvgdežzijklmnoprstufhcčšye"
)


class Kind(enum.Enum):
    WAKE = enum.auto()
    CLOSE = enum.auto()
    GOODBYE = enum.auto()
    STOP = enum.auto()
    RESUME = enum.auto()
    YES = enum.auto()
    OTHER = enum.auto()


class Heard(NamedTuple):
    kind: Kind
    rest: str


def _only(words: list[str], phrases: set[str]) -> bool:
    """Is this nothing but these phrases, said once or several times?"""
    choice = "|".join(sorted(phrases, key=len, reverse=True))
    return bool(re.fullmatch(f"((?:{choice}) )+", " ".join(words) + " "))


def _goodbye(words: str) -> bool:
    if not GOODBYE.fullmatch(words):
        return False
    return bool(FAREWELLS.fullmatch(words) or (NAMED.fullmatch(words) and ENDS.fullmatch(words)))


def parse(text: str) -> Heard:
    text = text.strip()
    found = [
        (m.group().lower().translate(CYRILLIC), m.end())
        for m in re.finditer(r"\w+", text)
    ]
    words = [word for word, _ in found]

    # The phrase may be said again when the first one seemed unheard.
    said = 0
    while (
        len(words) >= said + 2 and words[said] in GREETING and CLAUDE.fullmatch(words[said + 1])
    ):
        said += 2
    if said:
        return Heard(Kind.WAKE, text[found[said - 1][1] :].lstrip(" ,.!?;:-–—"))

    if words and all(word in YES for word in words):
        return Heard(Kind.YES, "")
    if words and all(word in STOP for word in words):
        return Heard(Kind.STOP, "")
    if _only([word for word in words if not CLAUDE.fullmatch(word)], CLOSE):
        return Heard(Kind.CLOSE, "")
    if _goodbye(" ".join(words) + " "):
        return Heard(Kind.GOODBYE, "")
    if _only(words, RESUME):
        return Heard(Kind.RESUME, "")
    return Heard(Kind.OTHER, text)
