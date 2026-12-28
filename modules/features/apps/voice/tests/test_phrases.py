import unittest

from voice.phrases import Kind, parse

# What Parakeet really wrote for Wiktor's voice or a synthetic one.
CASES = [
    ("Hey Claude.", Kind.WAKE, ""),
    ("Hej Klaud", Kind.WAKE, ""),
    ("Hej Klot", Kind.WAKE, ""),
    ("Hei Cloud", Kind.WAKE, ""),
    ("Hej, Claud.", Kind.WAKE, ""),
    ("Ej, Claude", Kind.WAKE, ""),
    ("Хей Клод", Kind.WAKE, ""),
    ("Хей, Клавде.", Kind.WAKE, ""),
    ("Hey Claude, hey Cloud, Hey Claude.", Kind.WAKE, ""),
    ("Hej Claud, co mam dziś?", Kind.WAKE, "co mam dziś?"),
    ("Hej Klaudia, idziesz na obiad?", Kind.OTHER, "Hej Klaudia, idziesz na obiad?"),
    ("Hej, kod nie działa.", Kind.OTHER, "Hej, kod nie działa."),
    ("Hej kot nie działa.", Kind.OTHER, "Hej kot nie działa."),
    ("Zapisz to w chmurze w klaudzie.", Kind.OTHER, "Zapisz to w chmurze w klaudzie."),
    ("Mówię: hej Claude", Kind.OTHER, "Mówię: hej Claude"),
    ("Claude", Kind.OTHER, "Claude"),
    ("Dzięki to wszystko.", Kind.CLOSE, ""),
    ("Dzięki, to wszystko. Dzięki, to wszystko.", Kind.CLOSE, ""),
    ("Dzięki, to wszystko. Dzi, to wszystko.", Kind.CLOSE, ""),
    ("Hei Clauda", Kind.WAKE, ""),
    ("Hej Clot, wróć do poprzedniej.", Kind.WAKE, "wróć do poprzedniej."),
    ("Hej Kloc", Kind.WAKE, ""),
    ("Kej Klaudę.", Kind.WAKE, ""),
    ("Hej, klucze zostały", Kind.OTHER, "Hej, klucze zostały"),
    ("To wszystko, dzięki", Kind.CLOSE, ""),
    ("To wszystko trzeba zmienić", Kind.OTHER, "To wszystko trzeba zmienić"),
    ("Stop.", Kind.STOP, ""),
    ("Стоп, стоп.", Kind.STOP, ""),
    ("Stop loss ustaw niżej", Kind.OTHER, "Stop loss ustaw niżej"),
    ("Wróć do poprzedniej.", Kind.RESUME, ""),
    ("Wróć do poprzedniej rozmowy", Kind.RESUME, ""),
    ("Tak.", Kind.YES, ""),
    ("Так, так.", Kind.YES, ""),
    ("Tac", Kind.YES, ""),
    ("Tack.", Kind.YES, ""),
    ("Tuck.", Kind.YES, ""),
    # "Nie" comes out as these, so none of them may ever mean yes.
    ("Yeah.", Kind.OTHER, "Yeah."),
    ("Ja, tak, tak.", Kind.OTHER, "Ja, tak, tak."),
    ("Něk, tak.", Kind.OTHER, "Něk, tak."),
    ("Nine", Kind.OTHER, "Nine"),
    ("Tak, ale nie teraz", Kind.OTHER, "Tak, ale nie teraz"),
    ("", Kind.OTHER, ""),
]


class Phrases(unittest.TestCase):
    def test_cases(self):
        for text, kind, rest in CASES:
            with self.subTest(text):
                heard = parse(text)
                self.assertEqual((heard.kind, heard.rest), (kind, rest))
