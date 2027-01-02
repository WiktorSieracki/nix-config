#!/data/data/com.termux/files/usr/bin/sh
# Termux:Boot starts this with the phone. Android promises the microphone only to an app
# whose window was open once, hence the window (needs "Appear on top" for Termux).
termux-wake-lock
am start -n com.termux/.app.TermuxActivity > /dev/null
sleep 5
cd ~/voice-phone && exec python3 voice_phone.py run > log 2>&1
