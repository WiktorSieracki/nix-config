"""What was said, for the panel in the bar. A file on this computer and nothing else."""

import json
import logging
import os
import time
from pathlib import Path

log = logging.getLogger("voice")
MOST = 200


class History:
    def __init__(self, path: Path):
        self.path = path
        try:
            self.entries = [
                {"id": int(e["id"]), "time": int(e["time"]), "who": str(e["who"]), "text": str(e["text"])}
                for e in map(json.loads, path.read_text().splitlines())
            ]
        except FileNotFoundError:
            self.entries = []
        except (OSError, ValueError, KeyError, TypeError):
            log.warning("the history could not be read; starting a new one")
            self.entries = []

    def add(self, who: str, text: str) -> dict:
        number = self.entries[-1]["id"] + 1 if self.entries else 1
        self.entries.append({"id": number, "time": int(time.time()), "who": who, "text": text})
        del self.entries[:-MOST]
        self._keep()
        return self.entries[-1]

    def more(self, number: int, text: str) -> dict:
        """Goes on with an entry, which need not be the last: the user may type meanwhile."""
        entry = next(e for e in reversed(self.entries) if e["id"] == number)
        entry["text"] += text
        self._keep()
        return entry

    def _keep(self):
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            new = self.path.with_suffix(".new")
            # For nobody else on this computer.
            with open(os.open(new, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as file:
                file.writelines(json.dumps(e, ensure_ascii=False) + "\n" for e in self.entries)
            new.replace(self.path)
        except OSError as error:
            log.warning("the history was not saved: %s", type(error).__name__)
