#!/usr/bin/env python3
"""Analyse whole albums of the Music library without keeping the audio: each
album's files are downloaded, run through the sonic CLI and deleted, and the
features land in build/sonic/library.jsonl, one track per line with its
album and position. Resumable: albums already in the file are skipped, and a
file in build/sonic/tracks/ (fetch-tracks.py) is used instead of fetched.

    swift build -c release --product sonic
    python3 scripts/sonic/library-features.py [--albums 60] [--section 3]

Read-only on the server. An album is ~250 MB of originals in transit.
"""
import argparse
import json
import random
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "plex-probe"))
from plexprobe import OUT, discover, get  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
ROOT = OUT.parent / "sonic"
RESULT = ROOT / "library.jsonl"

ap = argparse.ArgumentParser()
ap.add_argument("--albums", type=int, default=0, help="stop after this many (0: every album)")
ap.add_argument("--section", default="3")
args = ap.parse_args()

srv, base = discover()
st, _, body = get(base + f"/library/sections/{args.section}/all?type=10", timeout=60)
if st != 200:
    sys.exit(f"tracks: {st}")
by_album = {}
for t in json.loads(body)["MediaContainer"]["Metadata"]:
    if t.get("Media"):
        by_album.setdefault(t.get("parentRatingKey"), []).append(t)

done = set()
if RESULT.exists():
    done = {json.loads(line)["albumKey"] for line in RESULT.read_text().splitlines() if line.strip()}
# Albums of at least four tracks under twenty minutes each, in a fixed order.
order = sorted(k for k, a in by_album.items() if len(a) >= 4)
random.Random(11).shuffle(order)
if args.albums:
    order = order[: args.albums]
todo = [k for k in order if k not in done]
print(f"{len(todo)} albums to do, {len(order) - len(todo)} done", file=sys.stderr)


def fetch(track, folder):
    part = track["Media"][0]["Part"][0]
    ext = part["key"].rsplit(".", 1)[-1]
    kept = ROOT / "tracks" / f"{track['ratingKey']}.{ext}"
    if kept.exists():
        return kept
    path = folder / f"{track['ratingKey']}.{ext}"
    # One at a time, and again on a short read: over the remote address two
    # downloads at once were cut off mid-file or answered 503, on and off.
    for _ in range(3):
        st, _, data = get(base + part["key"], timeout=600)
        if st == 200:
            path.write_bytes(data)
            return path
    return None


for n, key in enumerate(todo, 1):
    album = sorted(by_album[key], key=lambda t: (t.get("parentIndex", 1), t.get("index", 0)))
    folder = ROOT / "tmp" / key
    folder.mkdir(parents=True, exist_ok=True)
    try:
        paths = [fetch(t, folder) for t in album]
        if not all(paths):
            print(f"\n{album[0].get('parentTitle')}: a track would not download, album skipped", file=sys.stderr)
            continue
        have = list(zip(album, paths))
        out = subprocess.run(
            [str(REPO / ".build/release/sonic"), *[str(p) for _, p in have]],
            check=True, capture_output=True, text=True,
        ).stdout
        with RESULT.open("a") as result:
            for (t, _), line in zip(have, out.splitlines()):
                features = json.loads(line).get("features")
                result.write(json.dumps({
                    "ratingKey": t["ratingKey"], "albumKey": key, "artist": t.get("grandparentTitle"),
                    "album": t.get("parentTitle"), "disc": t.get("parentIndex", 1), "index": t.get("index"),
                    "title": t["title"], "features": features,
                }, ensure_ascii=False) + "\n")
    finally:
        shutil.rmtree(folder, ignore_errors=True)
    print(f"\r{n}/{len(todo)} {album[0].get('parentTitle', '')[:40]:40}", end="", file=sys.stderr)
print(file=sys.stderr)
