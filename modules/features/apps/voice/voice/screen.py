"""A picture of the user's screen, for Claude to look at and to keep."""

import asyncio
import json
import os
from datetime import datetime
from pathlib import Path

# A monitor that is asleep may never deliver a picture.
SECONDS = 10


async def _run(*command: str, env: dict | None = None) -> bytes:
    process = await asyncio.create_subprocess_exec(
        *command,
        env=env,
        stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        out, err = await asyncio.wait_for(process.communicate(), SECONDS)
    except TimeoutError:
        process.kill()
        await process.wait()
        raise OSError(f"{command[0]} did not answer") from None
    if process.returncode:
        raise OSError(err.decode(errors="replace").strip()[:300] or f"{command[0]} failed")
    return out


async def _session() -> dict[str, str]:
    """The service starts before the graphical session, so its own variables are too old."""
    lines = (await _run("systemctl", "--user", "show-environment")).decode().splitlines()
    now = dict(line.split("=", 1) for line in lines if "=" in line)
    names = ("WAYLAND_DISPLAY", "NIRI_SOCKET")
    return {**os.environ, **{name: now[name] for name in names if name in now}}


async def capture(everything: bool = False, keep: bool = False) -> tuple[bytes, Path | None]:
    """The monitor in use, or all of them, as a JPEG; and where a PNG of it was kept."""
    env = await _session()
    output = []
    if not everything:
        try:
            name = json.loads(await _run("niri", "msg", "-j", "focused-output", env=env))["name"]
            output = ["-o", name]
        except (OSError, ValueError, KeyError, TypeError):
            pass  # Not niri: take all monitors.
    # A PNG of a game takes megabytes, and Claude has to wait for them.
    picture = await _run("grim", "-t", "jpeg", "-q", "85", *output, "-", env=env)
    if not keep:
        return picture, None
    # The name niri gives its own.
    folder = Path.home() / "Pictures/Screenshots"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"Screenshot from {datetime.now():%Y-%m-%d %H-%M-%S}.png"
    await _run("grim", *output, str(path), env=env)
    return picture, path
