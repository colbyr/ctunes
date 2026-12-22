#!/usr/bin/env python3
"""Take the bare App Store captures that scripts/store-frames.py frames.

Drives the booted simulators through the debug hooks (CLAUDE.md, "Debug-only
hooks") and saves each screen under app-store-listing/raw/<set>/:

    scripts/store-captures.py               # every set
    scripts/store-captures.py iphone-pro    # one
    scripts/store-captures.py --shot "album downloaded"   # one screen of each

It installs the simulator build from build/DerivedData (`make sim`) first.
Each simulator has to be booted and on the Demo Music library, with the
listeners "Me" and "The Kids" set up; the rating keys below are that
library's. The app signs in with the dev token from 1Password
(scripts/plex-token.sh), as `make sim-run-live` does. It plays at volume
zero. `album downloaded` pins the album on the simulator and
leaves it pinned, so the home screens taken after it carry its badge.

Two things the terminal can't do under Xcode 27:
  - the Duo's fold, set in DeviceHub before running. Open on its side this
    takes `open`, closed the portrait screens; the other half is
    skipped with a note.
  - the car's screen. No simulator shows one: DeviceHub's CarPlay wants a
    physical iPhone, and the simulated display powers on black. `carplay`
    is taken by hand: the screenshot button of CarPlay Simulator (Xcode's
    Additional Tools) with a phone attached, saved under raw/carplay/
    (`mixes.png`, `now playing.png`) and shared by every set.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "app-store-listing" / "raw"
APP = ROOT / "build/DerivedData/Build/Products/Debug-iphonesimulator/ctunes.app"
BUNDLE = "com.colbyr.ctunes"

# Demo Music, as `ratingKey|title|artist|artistKey`. What plays on every
# screen is the library's most colourful cover, since Now Playing takes its
# ground from the art.
NEITHER_AND_BOTH = "3598|Neither and Both|Brylie Christopher Oxley|3597"
# The downloaded album on the CarPlay slide: a cool cover, so it doesn't sit
# pink beside the car's screen.
SLOW_MOTION_DAYDREAM = "3749|Slow Motion Daydream|Joseph Sacco|3748"
# Not on disk before the shot: an album that is starts at once, and Autoplay
# then picks from the other downloads instead of the library.
A_GOOD_BOOK = "3568|A Good Book|Purrple Cat|3567"
MIX = "album:3749,3622,3598"  # Slow Motion Daydream, Soul Sighs, Neither and Both

ME = {"LISTENING": "Me"}
PLAYING = {"RESUME": "1", **ME}

# name, hooks, seconds to wait before the shot
Shot = tuple[str, dict[str, str], int]

# The sheet on the album the other screens resume: the iPhone's first slide,
# where the wider sets have it beside the library.
PLAYER: Shot = ("now playing", {"ALBUM": NEITHER_AND_BOTH, "AUTOPLAY": "1", "NOWPLAYING": "1", **ME}, 22)
HOME: Shot = ("home", PLAYING, 16)
LISTENERS: Shot = ("home with listeners", {"RESUME": "1", "LISTENING": "Me,The Kids"}, 16)
# With the picks' sheet up: the pool alone reads as the home screen.
BUILDER: Shot = ("mix builder", {"MIX": MIX, "MIX_REVIEW": "1", **ME}, 16)
# Up Next on the album's last tracks, Autoplay's own under them.
AUTOPLAY: Shot = ("autoplay", {"ALBUM": A_GOOD_BOOK, "AUTOPLAY": "tail", "NOWPLAYING": "queue", **ME}, 24)
# Drawn from what the simulator has analysed: play or pin every album there
# first (or copy an analysed simulator's Sonic.sqlite into it).
SOUND: Shot = ("sound analysis", {"SETTINGS": "sound", "RESUME": "1", **ME}, 16)
# The album's page with its files down, behind the car's screen on the
# last slide; on the iPad, beside the column playing it.
DOWNLOADED: Shot = ("album downloaded", {"ALBUM": SLOW_MOTION_DAYDREAM, "PIN": "1", **PLAYING}, 16)

SETS: dict[str, tuple[str, list[Shot]]] = {
    "iphone-pro": ("iPhone 18 Pro", [
        PLAYER, LISTENERS, BUILDER, SOUND, DOWNLOADED, AUTOPLAY,
    ]),
    "ipad": ("iPad Pro 13-inch (M5)", [
        HOME, LISTENERS, ("mix builder", {"RESUME": "1", "MIX": MIX, "MIX_REVIEW": "1", **ME}, 18),
        SOUND,
        # The column plays the album beside it, as the car's screen does.
        ("album downloaded", {"ALBUM": SLOW_MOTION_DAYDREAM, "AUTOPLAY": "1", **ME}, 20),
        AUTOPLAY,
    ]),
    "iphone-duo": ("iPhone Duo", [
        ("open", PLAYING, 16),
        LISTENERS, BUILDER, SOUND, DOWNLOADED, AUTOPLAY,
    ]),
}
# The Duo's two panels, as `simctl io enumerate` numbers them.
DUO_OUTER, DUO_INNER = "1", "3"


def simctl(*args: str, env: dict[str, str] | None = None, check: bool = True) -> str:
    result = subprocess.run(
        ["xcrun", "simctl", *args], capture_output=True, text=True,
        env={**os.environ, **(env or {})},
    )
    if check and result.returncode:
        sys.exit(f"simctl {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout


def booted(name: str) -> str:
    for line in simctl("list", "devices", "booted").splitlines():
        if line.strip().startswith(name + " ("):
            return line.split("(")[-2].split(")")[0]
    sys.exit(f"{name} is not booted")


def dev_token() -> str:
    result = subprocess.run(
        [str(ROOT / "scripts/plex-token.sh")], capture_output=True, text=True)
    if result.returncode or not result.stdout.strip():
        sys.exit(f"no dev token: {result.stderr.strip()}")
    return result.stdout.strip()


TOKEN = ""


def launch(udid: str, hooks: dict[str, str]) -> None:
    simctl("terminate", udid, BUNDLE, check=False)
    hooks = {"TOKEN": TOKEN, "ACCESS": "unlocked", "MUTE": "1", **hooks}
    # The arguments are defaults for this launch alone: a tester's clash ears
    # are not on anyone else's Up Next.
    simctl("launch", udid, BUNDLE, "-sonic.queueClashes", "NO",
           env={f"SIMCTL_CHILD_CTUNES_DEV_{k}": v for k, v in hooks.items()})


def duo_panel(udid: str) -> str:
    """The Duo panel the app is on. The other is black, and so for a moment
    is this one while the app launches, so wait for a loaded screen rather
    than read anything into a blank."""
    with tempfile.TemporaryDirectory() as tmp:
        probe = Path(tmp) / "probe.png"
        for _ in range(8):
            time.sleep(5)
            for display in (DUO_INNER, DUO_OUTER):
                if screenshot(udid, probe, display) and probe.stat().st_size > LOADED:
                    return display
    sys.exit("iphone-duo: the app is on neither panel")


def screenshot(udid: str, path: Path, display: str | None = None) -> bool:
    args = ["io", udid, "screenshot"]
    if display:
        args.append(f"--display={display}")
    try:
        # A display that is off can leave simctl waiting on it for good.
        result = subprocess.run(
            ["xcrun", "simctl", *args, str(path)], capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired:
        return False
    return result.returncode == 0


# A spinner or the sign-in page is mostly one colour and compresses to a few
# hundred KB; every loaded screen here is over 1.4 MB, but for the Sound
# Analysis page, which has no art and compresses like a spinner: look at it.
LOADED = 1_000_000


def take(udid: str, hooks: dict[str, str], wait: int, path: Path, display: str | None) -> None:
    """Launch with the hooks, wait, and save the screen, again from the launch
    while what it shows has not loaded: a simulator just booted, or a server
    busy with another one, can still be on the spinner."""
    draft = Path(tempfile.gettempdir()) / f"store-capture {path.parent.name} {path.name}"
    for _ in range(3):
        launch(udid, hooks)
        time.sleep(wait)
        if not screenshot(udid, draft, display):
            sys.exit(f"no screenshot for {path.stem}")
        if draft.stat().st_size > (0 if path.stem == SOUND[0] else LOADED):
            # Only now over the last one: a screen that never loaded must
            # not replace a good capture.
            shutil.move(draft, path)
            return
        print(f"{path.stem} had not loaded, taking it again", file=sys.stderr)
    sys.exit(f"{path.stem} never loaded: see {draft}")


def offline_store(udid: str) -> Path:
    return Path(simctl("get_app_container", udid, BUNDLE, "data").strip(),
                "Library/Application Support/ctunes/Offline")


def pinned(udid: str) -> bool:
    key = SLOW_MOTION_DAYDREAM.split("|")[0]
    return any(key in json.loads(manifest.read_text()).get("albums", {})
               for manifest in offline_store(udid).glob("*/manifest.json"))


def downloaded(udid: str) -> tuple[int, int]:
    """How many of the album's tracks are in the pinned folder, and how many
    it has. A file there is a whole one: the cache moves it in when done."""
    offline = offline_store(udid)
    have = want = 0
    for saved in offline.glob(f"*/albums/{SLOW_MOTION_DAYDREAM.split('|')[0]}.json"):
        for track in json.loads(saved.read_text()):
            # /library/parts/<id>/<stamp>/file.<ext>, kept as <id>-<stamp>.<ext>
            _, _, _, part, stamp, _ = track["Media"][0]["Part"][0]["key"].split("/")
            want += 1
            have += any(offline.glob(f"Tracks/*/{part}-{stamp}*"))
    return have, want


def download(name: str, udid: str) -> None:
    """Pin the album and wait for its files, so its page reads as downloaded
    rather than part way there."""
    for _ in range(4):
        if pinned(udid):
            break
        # The hook pins only when the server has answered by the time the
        # tracks load, and a saved copy under a minute old loads first and
        # is not asked for again. So let it age and launch again.
        launch(udid, {"ALBUM": SLOW_MOTION_DAYDREAM, "PIN": "1", **ME})
        time.sleep(35)
    else:
        sys.exit(f"{name}: the album would not pin")
    launch(udid, {"ALBUM": SLOW_MOTION_DAYDREAM, **ME})
    have = want = 0
    for _ in range(60):
        time.sleep(5)
        have, want = downloaded(udid)
        if want and have == want:
            return
    sys.exit(f"{name}: the album has not downloaded ({have} of {want} tracks)")


def capture(name: str, out: Path, only: list[str] | None = None) -> None:
    device, shots = SETS[name]
    if only:
        shots = [s for s in shots if s[0] in only]
    udid = booted(device)
    folder = out / name
    folder.mkdir(parents=True, exist_ok=True)
    simctl("status_bar", udid, "override", "--time", "9:41", "--batteryState", "charged",
           "--batteryLevel", "100", "--wifiBars", "3", "--cellularBars", "4")
    simctl("terminate", udid, BUNDLE, check=False)
    simctl("install", udid, str(APP))

    display = None
    if name == "iphone-duo":
        # Wake the app so the panel in use is drawing, then see which it is.
        launch(udid, ME)
        display = duo_panel(udid)
        is_open = display == DUO_INNER
        skipped = [s[0] for s in shots if (s[0] == "open") != is_open]
        shots = [s for s in shots if (s[0] == "open") == is_open]
        if skipped:
            print(f"{name}: the Duo is {'open' if is_open else 'closed'}; "
                  f"not taken: {', '.join(skipped)}", file=sys.stderr)

    if shots and not any("AUTOPLAY" in hooks for _, hooks, _ in shots[:1]):
        # Nothing to resume until the album has been started once, and a
        # start that never loaded leaves the last session's queue playing.
        with tempfile.TemporaryDirectory() as tmp:
            take(udid, {"ALBUM": NEITHER_AND_BOTH, "AUTOPLAY": "1", **ME}, 12,
                 Path(tmp) / "the album to resume.png", display)
    if any(shot == DOWNLOADED[0] for shot, _, _ in shots):
        download(name, udid)

    for shot, hooks, wait in shots:
        path = folder / f"{shot}.png"
        take(udid, hooks, wait, path, display)
        print(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path)

    # Leave the simulator as it was found: one listener, nothing playing.
    launch(udid, ME)
    time.sleep(3)
    simctl("terminate", udid, BUNDLE, check=False)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("sets", nargs="*", help=f"default: all of {', '.join(SETS)}")
    parser.add_argument("--shot", action="append", metavar="NAME",
                        help="only this screen, e.g. \"album downloaded\"; repeat for several")
    parser.add_argument("--out", type=Path, default=RAW)
    args = parser.parse_args()
    for name in args.sets or SETS:
        if name not in SETS:
            sys.exit(f"no set named {name}")
    for shot in args.shot or []:
        if not any(shot == s[0] for name in args.sets or SETS for s in SETS[name][1]):
            sys.exit(f"no screen named {shot}")
    if not APP.exists():
        sys.exit("no simulator build: run `make sim` first")
    global TOKEN
    TOKEN = dev_token()
    for name in args.sets or SETS:
        capture(name, args.out, args.shot)


if __name__ == "__main__":
    main()
