import unittest

from voice.conversation import (
    Answer, Ask, Close, Conversation, Failed, Hush, Interrupt, Off, On, Open,
    Play, Say, Send, Sentence, Speech, SpeechStarted, Spoken, StartTimer, State,
    Timeout, TurnDone, CancelTimer,
)  # fmt: skip


class Talk(unittest.TestCase):
    def setUp(self):
        self.c = Conversation()

    def do(self, *events):
        """Everything done in answer to these events, without the timers."""
        out = [action for event in events for action in self.c.handle(event)]
        return [a for a in out if not isinstance(a, (StartTimer, CancelTimer))]

    def ask_question(self, text="która godzina"):
        return self.do(Speech("Hej Claude"), Speech(text), Timeout("question"))

    def state(self, want):
        self.assertIs(self.c.state, want)

    # waiting

    def test_only_the_wake_phrase_wakes(self):
        for text in ("co tam", "tak", "stop", "dzięki to wszystko", ""):
            self.assertEqual(self.c.handle(Speech(text)), [])
        self.state(State.WAITING)
        self.assertEqual(self.do(Speech("Hej Claude")), [Open(False), Play("listening")])
        self.state(State.LISTENING)

    # listening

    def test_question_is_sent_after_silence(self):
        self.do(Speech("Hej Claude"))
        self.assertIn(StartTimer("question", 0.8), self.c.handle(Speech("Która")))
        # Long enough for any speech, but never for good.
        self.assertEqual(self.c.handle(SpeechStarted()), [StartTimer("question", 30)])
        self.do(Speech("godzina?"))
        self.assertEqual(self.do(Timeout("question")), [Play("thinking"), Send("Która godzina?")])
        self.state(State.THINKING)

    def test_wake_and_question_in_one_breath(self):
        self.do(Speech("Hej Klaud, co mam dziś"), SpeechStarted(), Speech("na liście?"))
        self.assertEqual(self.do(Timeout("question"))[-1], Send("co mam dziś na liście?"))

    def test_closing_phrase(self):
        self.do(Speech("Hej Claude"))
        self.assertEqual(self.do(Speech("Dzięki, to wszystko.")), [Play("off"), Close()])
        self.state(State.WAITING)

    def test_silence_closes(self):
        self.assertIn(StartTimer("idle", 30), self.c.handle(Speech("Hej Claude")))
        self.assertEqual(self.do(Timeout("idle")), [Play("off"), Close()])
        self.state(State.WAITING)

    def test_speech_that_never_ends_still_ends_the_conversation(self):
        self.do(Speech("Hej Claude"))
        self.assertEqual(self.c.handle(SpeechStarted()), [StartTimer("idle", 60)])
        self.confirming()
        self.assertEqual(self.c.handle(SpeechStarted()), [StartTimer("confirm", 45)])

    def test_taking_a_question_back(self):
        self.do(Speech("Hej Claude, usuń listę"), Speech("Stop."), Speech("co na obiad?"))
        self.assertEqual(self.do(Timeout("question"))[-1], Send("co na obiad?"))
        self.c = Conversation()
        self.do(Speech("Hej Claude, usuń listę"))
        self.assertEqual(self.do(Speech("Dzięki, to wszystko")), [Play("off"), Close()])

    def test_that_is_all_may_end_an_order(self):
        self.do(Speech("Hej Claude, dopisz mleko i chleb."), Speech("To wszystko."))
        self.assertEqual(self.do(Timeout("question"))[-1], Send("dopisz mleko i chleb."))

    def test_its_own_last_words_are_not_a_question(self):
        self.ask_question()
        self.do(Sentence("Masz dziś trzy rzeczy na liście."), TurnDone(), Spoken())
        self.do(Speech("dziś trzy rzeczy na liście", overlap=True))
        self.assertEqual(self.do(Timeout("question")), [])
        # Speaking a moment too early is still heard.
        self.do(Speech("przeczytaj mi pierwszą", overlap=True))
        self.assertEqual(self.do(Timeout("question"))[-1], Send("przeczytaj mi pierwszą"))

    def test_a_cough_does_not_stop_the_idle_timer_for_good(self):
        self.do(Speech("Hej Claude"), SpeechStarted())
        self.assertIn(StartTimer("idle", 30), self.c.handle(Speech("")))

    def test_resume(self):
        self.do(Speech("Hej Claude"))
        self.assertEqual(self.do(Speech("Wróć do poprzedniej")), [Close(), Open(True), Play("listening")])
        self.state(State.LISTENING)
        self.do(Timeout("idle"))
        self.assertIn(Open(True), self.do(Speech("Hej Claude, wróć do poprzedniej")))

    # thinking and speaking

    def test_sentences_are_said_in_turn_then_it_listens(self):
        self.ask_question()
        self.assertEqual(self.do(Sentence("Jeden."), Sentence("Dwa.")), [Say("Jeden.")])
        self.state(State.SPEAKING)
        self.assertEqual(self.do(TurnDone(), Spoken()), [Say("Dwa.")])
        self.assertEqual(self.do(Spoken()), [Play("listening")])
        self.state(State.LISTENING)

    def test_waiting_for_the_next_sentence_is_thinking(self):
        self.ask_question()
        self.do(Sentence("Sprawdzam."), Spoken())
        self.state(State.THINKING)
        self.assertEqual(self.do(Timeout("still")), [Play("thinking")])

    def test_stop_while_thinking_and_while_speaking(self):
        self.ask_question()
        self.assertEqual(self.do(Speech("Stop.")), [Interrupt(), Play("listening")])
        self.ask_question()
        self.do(Sentence("Jeden."), Sentence("Dwa."))
        self.assertEqual(self.do(Speech("Stop", overlap=True)), [Hush(), Interrupt(), Play("listening")])
        self.state(State.LISTENING)
        self.assertEqual(self.do(Sentence("Spóźnione."), Spoken()), [])

    def test_stop_after_the_turn_only_hushes(self):
        self.ask_question()
        self.do(Sentence("Jeden."), TurnDone())
        self.assertEqual(self.do(Speech("Stop")), [Hush(), Play("listening")])

    def test_closing_while_speaking(self):
        self.ask_question()
        self.do(Sentence("Jeden."))
        self.assertEqual(self.do(Speech("Dzięki, to wszystko")), [Hush(), Play("off"), Close()])
        self.state(State.WAITING)

    def test_other_speech_is_ignored_while_it_talks(self):
        self.ask_question()
        self.assertEqual(self.do(Speech("coś tam")), [])
        self.do(Sentence("Jeden."))
        self.assertEqual(self.do(Speech("tak", overlap=True)), [])

    # confirming

    def test_asked_after_the_running_sentence(self):
        self.ask_question()
        self.assertEqual(self.do(Sentence("Zapisuję."), Ask("1", "Mogę?")), [Say("Zapisuję.")])
        self.assertEqual(self.do(Speech("Tak", overlap=True)), [])
        self.assertEqual(self.do(Spoken()), [Say("Mogę?")])
        self.assertEqual(self.do(Speech("Tak", overlap=True)), [])
        self.assertEqual(self.do(Spoken()), [Play("listening")])
        self.state(State.CONFIRMING)
        self.assertEqual(self.do(Speech("Tak.")), [Answer("1", True), Play("thinking")])
        self.state(State.THINKING)

    def confirming(self):
        self.ask_question()
        self.do(Ask("1", "Mogę?"), Spoken())

    def test_only_tak_allows(self):
        for text in ("Yeah.", "Nine", "Něk, tak.", "tak, ale nie teraz", "no dobra"):
            with self.subTest(text):
                self.c = Conversation()
                self.confirming()
                self.assertEqual(self.do(Speech(text))[0], Answer("1", False))

    def test_echo_of_the_question_never_answers_it(self):
        self.confirming()
        self.assertEqual(self.do(Speech("tak", overlap=True)), [])
        self.assertEqual(self.do(Speech("mogę", overlap=True)), [])
        self.state(State.CONFIRMING)

    def test_silence_means_no(self):
        self.ask_question()
        self.do(Ask("1", "Mogę?"))
        self.assertIn(StartTimer("confirm", 15), self.c.handle(Spoken()))
        self.assertEqual(self.do(Timeout("confirm"))[0], Answer("1", False))

    def test_second_question_waits_for_the_first(self):
        self.confirming()
        self.assertEqual(self.do(Ask("2", "A to?")), [])
        self.assertEqual(self.do(Speech("tak")), [Answer("1", True), Play("thinking"), Say("A to?")])
        self.do(Spoken())
        self.assertEqual(self.do(Speech("nie"))[0], Answer("2", False))

    def test_leaving_refuses_everything_open(self):
        for text in ("Dzięki, to wszystko", "stop"):
            with self.subTest(text):
                self.c = Conversation()
                self.confirming()
                self.do(Ask("2", "A to?"))
                self.assertEqual(self.do(Speech(text))[:2], [Answer("1", False), Answer("2", False)])

    def test_late_question_after_the_end_is_refused(self):
        self.ask_question()
        self.do(Speech("Dzięki, to wszystko"))
        self.assertEqual(self.do(Ask("1", "Mogę?")), [Answer("1", False)])

    def test_late_question_after_stop_is_refused(self):
        self.ask_question()
        self.do(Speech("Stop"))
        self.assertEqual(self.do(Ask("1", "Mogę?")), [Answer("1", False)])
        self.state(State.LISTENING)

    # failure and the switch

    def test_failure_is_said_then_it_listens(self):
        self.ask_question()
        self.assertEqual(self.do(Failed("Nie mam internetu.")), [Say("Nie mam internetu.")])
        self.assertEqual(self.do(Spoken()), [Play("listening")])

    def test_failure_while_listening(self):
        self.do(Speech("Hej Claude"))
        self.assertEqual(self.do(Failed("Nie działa.")), [Say("Nie działa.")])
        self.do(Spoken())
        self.state(State.LISTENING)

    def test_off_from_every_state(self):
        def speaking():
            self.ask_question()
            self.do(Sentence("Jeden."))

        for enter in (lambda: None, lambda: self.do(Speech("Hej Claude")), self.ask_question, speaking, self.confirming):
            self.c = Conversation()
            enter()
            was = self.c.state
            with self.subTest(was):
                self.assertEqual(Close() in self.do(Off()), was is not State.WAITING)
                self.assertEqual(self.c.handle(Speech("Hej Claude")), [])
                self.state(State.OFF)
                self.do(On())
                self.state(State.WAITING)
