# Puts the phone's part of the voice assistant on the phone, or brings it up to date.
# $BUNDLE and $MODELS come from voice-phone.nix.
phone=${VOICE_PHONE:-galaxy-a71}
on_phone() { "${VOICE_SSH:-ssh}" -o ConnectTimeout=15 -p 8022 "$phone" "$@"; }

if [ "${1:-}" = "--help" ]; then
  echo "usage: voice-phone-install"
  echo "  Installs to ~/voice-phone on $phone over ssh. What only a hand on the"
  echo "  phone can do is in modules/features/apps/voice/phone/notes.md."
  exit 0
fi

on_phone 'command -v python3 > /dev/null && command -v pulseaudio > /dev/null || pkg install -y python pulseaudio'

# The models are 670 MB and hardly ever change.
on_phone 'mkdir -p ~/voice-phone ~/.termux/boot'
if [ "$(on_phone 'cat ~/voice-phone/models/id 2> /dev/null' || true)" != "$MODELS" ]; then
  echo "copying the models, this takes a few minutes"
  on_phone 'rm -rf ~/voice-phone/models'
  tar --dereference --mode=u+w -C "$MODELS" -c . | on_phone 'mkdir ~/voice-phone/models && tar -x -C ~/voice-phone/models'
  # Last, so that a copy that broke off is made again.
  on_phone "echo $MODELS > ~/voice-phone/models/id"
fi

# The old one goes first: a library that is in use must not change.
# shellcheck disable=SC2016
on_phone 'if flock -n ~/voice-phone/lock true 2> /dev/null; then :; else kill "$(cat ~/voice-phone/lock)"; sleep 4; fi'
tar --dereference --mode=u+w -C "$BUNDLE" -c . | on_phone 'tar -x -C ~/voice-phone && install -m 700 ~/voice-phone/boot.sh ~/.termux/boot/voice-phone'
on_phone 'cd ~/voice-phone && python3 voice_phone.py check' || {
  echo "see \"Setting up the phone\" in modules/features/apps/voice/phone/notes.md" >&2
  exit 1
}
on_phone 'nohup sh ~/.termux/boot/voice-phone > /dev/null 2>&1 < /dev/null &'
echo "installed and running"
