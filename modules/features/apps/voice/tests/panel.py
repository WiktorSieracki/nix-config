"""What the panel in the bar gets: prints the history, after sending a message if there is one."""

import json
import socket
import sys

with socket.socket(socket.AF_UNIX) as bar:
    bar.settimeout(30)
    bar.connect(sys.argv[1])
    lines = bar.makefile()
    bar.sendall(b"watch\n")
    entries = json.loads(lines.readline())["entries"]
    for text in sys.argv[2:]:
        bar.sendall(f"write {json.dumps(text)}\n".encode())
        while text not in [e["text"] for e in entries]:
            entries += [e for e in [json.loads(lines.readline()).get("entry")] if e]
print("\n".join(e["text"] for e in entries), end="")
