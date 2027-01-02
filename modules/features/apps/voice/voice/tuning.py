"""How speech is cut into pieces. The phone runs these too (phone/voice_phone.py), so
there is nothing here but numbers."""

# A pause this long ends a piece of speech. A question may have longer pauses:
# see conversation.QUESTION_SECONDS.
PAUSE_SECONDS = 0.4
# The defaults (0.5 and 0.25 s) lose "stop" and a lone "tak"; see notes.md.
SENSITIVITY = 0.35
SHORTEST_SECONDS = 0.05
# The detector cuts off the first consonant: "top" for "stop", "ey" for "hey".
LEAD_SECONDS = 0.25
LONGEST_SECONDS = 25
