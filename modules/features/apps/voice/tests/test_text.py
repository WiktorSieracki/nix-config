import unittest

from voice.text import Sentences


def cut(text, size=3):
    s, out = Sentences(), []
    for i in range(0, len(text), size):
        out += s.feed(text[i : i + size])
    return out + s.flush()


class Cutting(unittest.TestCase):
    def test_sentences(self):
        self.assertEqual(cut("Cześć. Masz trzy rzeczy! Tak? Koniec"), ["Cześć.", "Masz trzy rzeczy!", "Tak?", "Koniec"])

    def test_first_sentence_does_not_wait_for_the_second(self):
        self.assertEqual(Sentences().feed("Cześć. "), ["Cześć."])

    def test_times_dates_and_abbreviations_stay_whole(self):
        for text in ("Trening o 17.30 i kolacja.", "Spotkanie o godz. 17 w biurze.", "To 28. grudnia, np. rano."):
            self.assertEqual(cut(text), [text])

    def test_markdown_is_not_read(self):
        self.assertEqual(cut("## Lista\n- **Mleko**\n- `chleb`\n"), ["Lista", "Mleko", "chleb"])
        self.assertEqual(cut("Zobacz [stronę](https://a.b/c). Dalej."), ["Zobacz stronę.", "Dalej."])
        self.assertEqual(cut("Oto kod:\n```py\nx = 1. \nrm y\n```\nGotowe."), ["Oto kod:", "Gotowe."])
        self.assertEqual(cut("Plik o_mnie jest na https://example.com/a?b=c teraz."), ["Plik o_mnie jest na example.com teraz."])
        self.assertEqual(cut("---\n"), [])
