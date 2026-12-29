"""`voice serve` is the service; `voice on|off|toggle|status|erase` talks to it."""

import asyncio
import logging
import os
import socket
import sys
from pathlib import Path

SOCKET = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "voice.sock"


def ask(word: str) -> str:
    with socket.socket(socket.AF_UNIX) as s:
        s.connect(str(SOCKET))
        s.sendall(f"{word}\n".encode())
        return s.makefile().readline().strip()


def main():
    word = sys.argv[1] if len(sys.argv) == 2 else ""
    if word == "serve":
        # Ours, not for the programs Claude starts.
        os.environ.pop("PYTHONPATH", None)
        from .service import serve

        # The SDK's own messages may quote the conversation.
        logging.basicConfig(level=logging.ERROR, format="%(message)s")
        logging.getLogger("voice").setLevel(logging.INFO)
        logging.getLogger("claude_agent_sdk").setLevel(logging.CRITICAL)
        asyncio.run(serve(SOCKET, Path(os.environ["VOICE_MODELS"])))
    elif word in ("on", "off", "toggle", "status", "erase"):
        try:
            if word == "toggle":
                word = "on" if ask("status") == "off" else "off"
            print(ask(word))
        except OSError:
            sys.exit("The voice service is not running: systemctl --user status voice")
    else:
        sys.exit("Usage: voice on|off|toggle|status|erase")


main()
