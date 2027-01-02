import unittest

from voice.conversation import (
    BYE, Answer, Ask, Close, Conversation, Failed, Hush, Interrupt, Off, On, Open,
    Play, Remark, Say, Send, Sentence, Speech, SpeechStarted, Spoken, StartTimer, State,
    Timeout, TurnDone, CancelTimer, Write, Written,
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

    def goodbye(self, text="Dzięki, Claude."):
        """Said, and then the silence that shows that nothing else follows."""
        return self.do(SpeechStarted(), Speech(text), Timeout("question"))

    def state(self, want):
        self.assertIs(self.c.state, want)

    # waiting

    def test_only_the_wake_phrase_wakes(self):
        for text in ("co tam", "tak", "stop", "dzięki to wszystko", ""):
            self.assertEqual(self.c.handle(Speech(text)), [])
        self.state(State.WAITING)
        self.assertEqual(self.do(Speech("Hej Claude")), [Open(False), Play("listening")])
        self.state(State.LISTENING)

    # typing

    def test_typed_makes_no_sound_and_wakes_nothing(self):
        for rest in (State.WAITING, State.OFF):
            self.c = Conversation(state=rest)
            self.assertEqual(self.do(Written("ile to 2+2")), [Open(False), Send("ile to 2+2", True)])
            self.state(State.THINKING)
            self.assertEqual(self.do(Speech("stop"), Speech("to wszystko"), Timeout("still")), [])
            self.assertEqual(self.do(Sentence("4"), TurnDone()), [Write("4"), Close()])
            self.state(rest)

    def test_typed_in_a_conversation_goes_on_with_it(self):
        self.do(Speech("Hej Claude"))
        self.assertEqual(self.do(Written("a")), [Send("a", True)])
        self.assertEqual(self.do(Sentence("b"), TurnDone()), [Write("b")])
        self.state(State.LISTENING)
        self.assertIn(StartTimer("idle", 30), self.c.handle(Written("c")) + self.c.handle(TurnDone()))
        self.assertEqual(self.do(Speech("d"), Timeout("question")), [Play("thinking"), Send("d")])
        self.assertEqual(self.do(Sentence("e")), [Say("e")])

    def test_typed_waits_for_the_question_and_the_answer(self):
        self.do(Speech("Hej Claude"), Speech("raz"))
        self.assertEqual(self.do(Written("dwa"), Written("trzy")), [])
        self.assertEqual(self.do(Timeout("question")), [Play("thinking"), Send("raz")])
        self.assertEqual(self.do(Sentence("R"), TurnDone()), [Say("R")])
        self.assertEqual(self.do(Spoken()), [Send("dwa", True)])
        self.assertEqual(self.do(TurnDone()), [Send("trzy", True)])
        self.assertEqual(self.do(TurnDone()), [])
        self.state(State.LISTENING)

    def test_typed_is_not_lost_when_the_conversation_ends(self):
        self.do(Speech("Hej Claude"), Speech("raz"), Timeout("question"), Written("dwa"))
        self.do(Speech("to wszystko"))
        self.assertEqual(self.do(Spoken()), [Play("off"), Open(False), Send("dwa", True)])
        self.do(TurnDone())
        self.state(State.WAITING)

    def test_waking_while_it_writes(self):
        self.do(Written("a"))
        self.assertEqual(self.do(Speech("Hej Claude, która godzina?")), [Play("thinking")])
        self.assertEqual(self.do(Sentence("b"), TurnDone()), [Write("b"), Send("która godzina?")])
        self.assertEqual(self.do(Sentence("Piąta."), TurnDone(), Spoken()), [Say("Piąta."), Play("listening")])
        self.do(Speech("to wszystko"), Spoken(), Written("a"), Speech("Hej Claude"))
        self.assertEqual(self.do(TurnDone()), [Play("listening")])
        self.state(State.LISTENING)

    def test_switching_the_microphone_leaves_the_typed_turn_alone(self):
        self.do(Written("a"))
        self.assertEqual(self.do(Off()), [])
        self.assertEqual(self.do(Speech("Hej Claude")), [])
        self.assertEqual(self.do(On(), Off(), Sentence("b"), TurnDone()), [Write("b"), Close()])
        self.state(State.OFF)

    def test_typed_stop(self):
        self.assertEqual(self.do(Written("stop")), [])
        self.assertEqual(self.do(Written("a"), Written("b"), Written("stop"))[-2:], [Interrupt(), Close()])
        self.state(State.WAITING)
        self.ask_question()
        self.assertEqual(self.do(Sentence("x"), Written("stop")), [Say("x"), Hush(), Interrupt()])
        self.state(State.LISTENING)

    def test_a_question_about_consent_is_written_and_answered_there(self):
        self.do(Written("a"))
        self.assertEqual(self.do(Ask("1", "Usunąć?"), Ask("2", "I to?")), [Write("Usunąć?")])
        self.assertEqual(self.do(Speech("tak")), [])
        self.assertEqual(self.do(Written("tak")), [Answer("1", True), Write("I to?")])
        self.assertEqual(self.do(Timeout("confirm")), [Answer("2", False)])
        self.assertEqual(self.do(Failed("Błąd.")), [Write("Błąd."), Close()])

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
        self.assertEqual(self.do(Speech("Dzięki, to wszystko.")), [Close(), Say(BYE)])
        self.assertEqual(self.do(Spoken()), [Play("off")])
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
        self.assertEqual(self.do(Speech("Dzięki, to wszystko")), [Close(), Say(BYE)])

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
        self.assertEqual(self.do(Speech("Dzięki, to wszystko")), [Hush(), Close(), Say(BYE)])
        self.assertEqual(self.do(Spoken()), [Play("off")])
        self.state(State.WAITING)

    # a remark while it works

    def test_a_remark_reaches_the_work_and_stops_nothing(self):
        self.ask_question("dopisz mleko")
        self.assertEqual(self.do(SpeechStarted(), Speech("I jeszcze masło,")), [])
        self.assertIn(StartTimer("question", 0.8), self.c.handle(Speech("ale bez soli.")))
        self.assertEqual(self.do(Timeout("question")), [Play("thinking"), Remark("I jeszcze masło, ale bez soli.")])
        self.state(State.THINKING)
        self.assertEqual(self.do(Speech("A chleb razowy."), Timeout("question"))[-1], Remark("A chleb razowy."))
        self.assertEqual(self.do(Sentence("Dopisałem."), TurnDone()), [Say("Dopisałem.")])
        self.assertEqual(self.do(Spoken()), [Play("listening")])

    def test_noise_does_nothing_while_it_works(self):
        for text in ("", "Mhm.", "Uh-huh.", "Tak, tak.", "Yeah.", "No dobra.", "Oh.", "Ja.", "Mm, ja.", "Ага.", "Kot."):
            with self.subTest(text):
                self.c = Conversation()
                self.ask_question()
                self.assertEqual(self.do(SpeechStarted(), Speech(text), Timeout("question")), [])
                self.state(State.THINKING)
                self.assertEqual(self.do(Sentence("Piąta.")), [Say("Piąta.")])

    def test_one_word_counts_with_the_name(self):
        self.ask_question()
        self.assertEqual(self.do(Speech("Hej Claude, taniej."), Timeout("question")), [Play("thinking"), Remark("taniej.")])

    def test_it_does_not_talk_over_a_remark(self):
        self.ask_question()
        self.assertEqual(self.do(SpeechStarted(), Sentence("Sprawdzam."), Timeout("still")), [])
        self.assertEqual(self.do(Speech("tylko do stu złotych")), [])
        self.assertEqual(self.do(Timeout("question")), [Play("thinking"), Remark("tylko do stu złotych"), Say("Sprawdzam.")])
        # A cough holds it up for as long as it lasts, a noise without an end not for good.
        for end in (Speech(""), Timeout("question")):
            self.c = Conversation()
            self.ask_question()
            self.assertIn(StartTimer("question", 10), self.c.handle(SpeechStarted()))
            self.assertEqual(self.do(Sentence("Sprawdzam.")), [])
            self.assertEqual(self.do(end), [Say("Sprawdzam.")])

    def test_a_remark_that_comes_too_late_is_the_next_question(self):
        self.ask_question()
        self.assertEqual(self.do(SpeechStarted(), Sentence("Piąta."), TurnDone(), Speech("a w Tokio?")), [])
        self.assertEqual(self.do(Timeout("question")), [Play("thinking"), Say("Piąta.")])
        self.assertEqual(self.do(Spoken()), [Send("a w Tokio?")])
        # Nor does silence wait for it when there is nothing to say.
        self.assertEqual(self.do(SpeechStarted(), TurnDone()), [])
        self.assertEqual(self.do(Speech("")), [Play("listening")])

    def test_stop_and_goodbye_after_a_remark(self):
        self.ask_question()
        self.do(Speech("tylko do stu złotych"))
        self.assertEqual(self.do(Speech("Stop.")), [Interrupt(), Play("listening")])
        self.assertEqual(self.do(Timeout("question")), [])
        for stop in ("Hej Claude, stop.", "stop"):
            self.ask_question()
            self.do(Speech("tylko do stu złotych"), Timeout("question"))
            self.assertEqual(self.do(Speech(stop)), [Interrupt(), Play("listening")])
        # "That is all" and thanks after a remark belong to it.
        self.ask_question()
        self.assertEqual(self.do(Speech("dopisz też masło"), Speech("To wszystko."), Timeout("question"))[-1], Remark("dopisz też masło"))
        self.assertEqual(self.do(Speech("i razowy chleb"), Speech("Dzięki, Claude."), Timeout("question"))[-1], Remark("i razowy chleb"))
        self.do(TurnDone())
        self.state(State.LISTENING)
        # A remark after the goodbye takes the goodbye back.
        self.ask_question()
        self.do(Speech("Dzięki, Claude."), Speech("i razowy chleb"), Timeout("question"), TurnDone())
        self.state(State.LISTENING)

    def test_a_remark_to_something_typed_waits_and_is_answered_aloud(self):
        self.do(Speech("Hej Claude"), Written("a"))
        self.assertEqual(self.do(Speech("a co jutro?"), Timeout("question")), [Play("thinking")])
        self.assertEqual(self.do(Sentence("b"), TurnDone()), [Write("b"), Send("a co jutro?")])
        self.assertEqual(self.do(Sentence("Nic.")), [Say("Nic.")])

    # cutting in

    def talking(self):
        self.ask_question()
        self.do(Sentence("Masz dziś trzy rzeczy na liście."), Sentence("Pierwsza to trening."))

    def test_cutting_in(self):
        self.talking()
        self.assertEqual(self.c.handle(SpeechStarted()), [StartTimer("cut", 0.7)])
        self.assertEqual(self.do(Timeout("cut")), [Hush()])
        # Still talking: nothing more is said over the user.
        self.assertEqual(self.do(Spoken(), Sentence("Druga to zakupy.")), [])
        self.assertEqual(self.do(Speech("czekaj, a co jutro?", overlap=True)), [Interrupt()])
        self.state(State.LISTENING)
        self.do(SpeechStarted(), Speech("tylko rano"))
        self.assertEqual(
            self.do(Timeout("question"))[-1],
            Send("[I cut in while you were saying: Masz dziś trzy rzeczy na liście.]\nczekaj, a co jutro? tylko rano"),
        )
        self.do(Sentence("Jutro nic."), TurnDone(), Spoken(), Speech("super, dzięki za to"))
        self.assertEqual(self.do(Timeout("question"))[-1], Send("super, dzięki za to"))

    def test_cutting_in_with_a_word_or_two(self):
        self.talking()
        self.assertEqual(self.do(SpeechStarted(), Speech("a jutro?", overlap=True)), [Hush(), Interrupt()])
        self.state(State.LISTENING)

    def test_cutting_in_after_the_whole_answer_is_there(self):
        self.talking()
        self.assertEqual(self.do(TurnDone(), Speech("a co jutro?", overlap=True)), [Hush()])
        self.state(State.LISTENING)

    def test_cutting_in_between_two_sentences(self):
        self.ask_question()
        self.do(Sentence("Sprawdzam pocztę w skrzynce."), SpeechStarted(), Spoken())
        self.state(State.THINKING)
        # Its own voice, then the user's: the work goes on with the remark.
        self.assertEqual(self.do(Speech("pocztę w skrzynce", overlap=True), Timeout("question")), [])
        self.assertEqual(self.do(Speech("nie to, kalendarz", overlap=True), Timeout("question"))[-1], Remark("nie to, kalendarz"))
        self.state(State.THINKING)

    def test_a_nod_or_a_cough_does_not_cut_in(self):
        for text in ("mhm", "Tak, tak.", "no dobra", "Yeah.", "", "Uh-huh.", "Uh oh.", "Mm-hmm.", "MKM.", "Ага.", "Эх.", "Aha"):
            with self.subTest(text):
                self.c = Conversation()
                self.talking()
                self.assertEqual(self.do(SpeechStarted(), Speech(text, overlap=True)), [])
                self.assertIn(CancelTimer("cut"), self.c.handle(Speech(text, overlap=True)))

    def test_short_words_that_do_cut_in(self):
        for text in ("Nie.", "Czekaj.", "Dalej.", "A jutro?", "Czemu?", "Kto to?", "Głośniej."):
            with self.subTest(text):
                self.c = Conversation()
                self.talking()
                self.assertIn(Interrupt(), self.do(SpeechStarted(), Speech(text, overlap=True)))

    def test_a_long_noise_only_repeats_the_sentence(self):
        self.talking()
        self.do(SpeechStarted(), Timeout("cut"))
        self.assertEqual(self.do(Speech("", overlap=True)), [Say("Masz dziś trzy rzeczy na liście.")])
        self.assertEqual(self.do(Spoken()), [Say("Pierwsza to trening.")])
        # And one that never ends does not leave it silent.
        self.do(SpeechStarted(), Timeout("cut"))
        self.assertEqual(self.do(Timeout("cut")), [Say("Pierwsza to trening.")])

    def test_on_speakers_it_does_not_cut_itself_off(self):
        self.talking()
        self.do(SpeechStarted(), Timeout("cut"))
        self.assertEqual(self.do(Speech("dziś trzy rzeczy na", overlap=True)), [Say("Masz dziś trzy rzeczy na liście.")])
        self.assertEqual(self.c.handle(SpeechStarted()), [])
        self.assertEqual(self.do(Speech("czekaj, a co jutro?", overlap=True)), [Hush(), Interrupt()])

    def test_stop_and_goodbye_after_it_fell_silent(self):
        self.talking()
        self.do(SpeechStarted(), Timeout("cut"))
        self.assertEqual(self.do(Speech("stop", overlap=True)), [Interrupt(), Play("listening")])
        self.c = Conversation()
        self.talking()
        self.do(SpeechStarted(), Timeout("cut"))
        self.assertEqual(self.do(Speech("Dzięki, to wszystko", overlap=True)), [Close(), Say(BYE)])

    def test_a_question_about_consent_is_not_cut(self):
        self.ask_question()
        self.do(Ask("1", "Mogę?"))
        self.assertEqual(self.c.handle(SpeechStarted()), [])
        self.assertEqual(self.do(Timeout("cut"), Speech("czekaj, co to jest?", overlap=True)), [])
        self.do(Spoken())
        self.state(State.CONFIRMING)

    # saying goodbye

    def test_goodbye_gets_a_short_answer_and_then_it_waits(self):
        for text in ("Dzięki, Claude.", "Dzięki cloud.", "dzięki klaud", "Dzięki, kloda.", "Do widzenia."):
            with self.subTest(text):
                self.c = Conversation()
                self.do(Speech("Hej Claude"))
                self.assertEqual(self.goodbye(text), [Close(), Say(BYE)])
                self.assertEqual(self.do(Spoken()), [Play("off")])
                self.state(State.WAITING)
                self.assertEqual(self.do(SpeechStarted(), Speech("a jaka jutro pogoda?"), Timeout("question")), [])
                self.assertEqual(self.do(Speech("Hej Claude")), [Open(False), Play("listening")])

    def test_thanks_around_a_request_do_not_end_it(self):
        # In one breath.
        for text in ("Dopisz mleko, dzięki Claude.", "Dzięki Claude, a teraz dopisz mleko."):
            self.c = Conversation()
            self.do(Speech("Hej Claude"))
            self.assertEqual(self.goodbye(text), [Play("thinking"), Send(text)])
        # With a pause after the thanks.
        self.c = Conversation()
        self.do(Speech("Hej Claude"))
        self.assertIn(StartTimer("question", 0.8), self.c.handle(Speech("Dzięki, Claude.")))
        self.assertEqual(self.c.handle(SpeechStarted()), [StartTimer("question", 30)])
        self.assertEqual(self.do(Speech("A dopisz mleko."), Timeout("question")), [Play("thinking"), Send("A dopisz mleko.")])
        # With a pause before them.
        self.c = Conversation()
        self.do(Speech("Hej Claude, dopisz mleko."))
        self.assertEqual(self.goodbye(), [Play("thinking"), Send("dopisz mleko.")])
        self.do(Sentence("Jest."), TurnDone(), Spoken())
        self.state(State.LISTENING)

    def test_a_cough_after_the_goodbye_changes_nothing(self):
        self.do(Speech("Hej Claude"), Speech("Dzięki, Claude."), SpeechStarted())
        self.assertIn(StartTimer("question", 0.8), self.c.handle(Speech("")))
        self.assertEqual(self.do(Timeout("question")), [Close(), Say(BYE)])

    def test_goodbye_cuts_in(self):
        for early in (False, True):  # Before and after it fell silent by itself.
            with self.subTest(early):
                self.c = Conversation()
                self.talking()
                silent = self.do(SpeechStarted(), *([Timeout("cut")] if early else []))
                out = self.do(Speech("Dzięki, cloud.", overlap=True))
                self.assertEqual(silent + out, [Hush(), Interrupt()])
                # Nothing of the old answer comes any more.
                self.assertEqual(self.do(Spoken(), Sentence("Druga to zakupy."), TurnDone()), [])
                self.assertEqual(self.do(Timeout("question")), [Close(), Say(BYE)])
                self.assertEqual(self.do(Spoken()), [Play("off")])
                self.state(State.WAITING)

    def test_thanks_and_a_question_cut_in(self):
        self.talking()
        self.do(SpeechStarted(), Speech("Dzięki, Claude.", overlap=True), SpeechStarted(), Speech("A co jutro?"))
        sent = self.do(Timeout("question"))[-1]
        self.assertEqual(sent, Send("[I cut in while you were saying: Masz dziś trzy rzeczy na liście.]\nA co jutro?"))

    def test_goodbye_while_it_works_lets_it_finish(self):
        self.ask_question("dopisz mleko")
        self.assertEqual(self.do(Speech("Dzięki, Claude.")), [])
        self.assertEqual(self.do(Sentence("Dopisałem."), TurnDone()), [Say("Dopisałem.")])
        self.assertEqual(self.do(Spoken()), [Close(), Say(BYE)])
        self.do(Spoken())
        self.state(State.WAITING)
        # Unless the user changes their mind.
        for more in ("stop", "a masło?"):
            self.ask_question("dopisz mleko")
            self.do(Speech("Dzięki, Claude."), Sentence("Dopisałem."), Speech(more, overlap=True))
            self.state(State.LISTENING)
            self.assertNotIn(Close(), self.do(Timeout("question")))
            self.do(Off(), On())

    def test_goodbye_to_a_question_about_consent_refuses_it(self):
        self.confirming()
        self.assertEqual(self.do(Speech("Dzięki, Claude.")), [Answer("1", False), Close(), Say(BYE)])

    def leaving(self):
        self.c = Conversation()
        self.do(Speech("Hej Claude"))
        self.goodbye()

    def test_while_it_says_goodbye(self):
        self.leaving()
        # Its own voice, a last word, late news: it neither stops nor starts anything.
        self.assertEqual(self.c.handle(SpeechStarted()), [])
        self.assertEqual(self.do(Speech("na razie", overlap=True), Speech("a jutro?", overlap=True), Sentence("x"), TurnDone()), [])
        self.assertEqual(self.do(Ask("1", "Mogę?")), [Answer("1", False)])
        self.assertEqual(self.do(Spoken()), [Play("off")])
        for end, state in ((Speech("stop"), State.WAITING), (Written("stop"), State.WAITING), (Off(), State.OFF)):
            self.leaving()
            self.assertEqual(self.do(end), [Hush(), Play("off")])
            self.state(state)
        self.leaving()
        self.assertEqual(self.do(Speech("Hej Claude", overlap=True)), [Hush(), Open(False), Play("listening")])
        self.leaving()
        self.assertEqual(self.do(Written("a")), [])
        self.assertEqual(self.do(Spoken()), [Play("off"), Open(False), Send("a", True)])

    def test_goodbye_while_it_writes(self):
        self.do(Speech("Hej Claude"), Written("a"))
        self.assertEqual(self.do(Speech("Dzięki, Claude."), Sentence("b"), TurnDone()), [Write("b"), Close(), Say(BYE)])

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
