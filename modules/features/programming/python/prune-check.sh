#!/usr/bin/env bash
# Feature-test fixture for the uv-cache-prune timer: a wheel served from
# localhost, entries in use and unused, then assertions.
# Usage: prune-check.sh setup | hold | busy | pruned
set -euo pipefail

W="$HOME/prune-check"
C="$HOME/.cache/uv"
LINKS=http://127.0.0.1:8907/
export UV_PYTHON_DOWNLOADS=never

serve() {
  python3 -m http.server 8907 --bind 127.0.0.1 --directory "$W/wheels" >/dev/null 2>&1 &
  SERVER=$!
  trap 'kill $SERVER' EXIT
  until (exec 3<>/dev/tcp/127.0.0.1/8907) 2>/dev/null; do sleep 0.2; done
}

wheel() {
  mkdir -p "$W/wheels"
  python3 - "$W/wheels" <<'PY'
import sys, zipfile
files = {
    "kept.py": "MARKER = 'kept'\n",
    "kept-1.0.dist-info/METADATA": "Metadata-Version: 2.1\nName: kept\nVersion: 1.0\n",
    "kept-1.0.dist-info/WHEEL": "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
}
with zipfile.ZipFile(f"{sys.argv[1]}/kept-1.0-py3-none-any.whl", "w") as z:
    for name, body in files.items():
        z.writestr(name, body)
    z.writestr("kept-1.0.dist-info/RECORD", "".join(f"{n},,\n" for n in files))
PY
}

install() {
  uv venv -q "$1" --python "$(command -v python3)"
  uv pip install -q --no-index --python "$1/bin/python" --find-links "$LINKS" kept==1.0 "${@:2}"
}

marker() { "$1/bin/python" -c 'import kept; print(kept.MARKER)'; }

setup() {
  wheel
  serve
  install "$W/venv"
  # What an older uv and a removed package leave behind.
  mkdir -p "$C/wheels-v0" "$C/archive-v0/orphan"
  echo old >"$C/wheels-v0/entry"
  echo old >"$C/archive-v0/orphan/file"
}

# A long-running `uv run`, like an MCP server started through uvx.
hold() {
  uv run -q --no-project --no-index --offline --find-links "$W/wheels" --with kept==1.0 \
    python -c 'import sys, time; open(sys.argv[1], "w"); time.sleep(600)' "$W/holding"
}

# The prune ran while `hold` was up: nothing may be gone yet.
busy() {
  test -e "$C/archive-v0/orphan/file"
  test -n "$(ls "$C/environments-v2")"
}

pruned() {
  test ! -e "$C/wheels-v0"
  test ! -e "$C/archive-v0/orphan"
  test "$(marker "$W/venv")" = kept
  # No server from here on: the next install comes from the cache.
  install "$W/venv2" --offline
  test "$(marker "$W/venv2")" = kept
}

"$1"
