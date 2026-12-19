#!/usr/bin/env python3
"""Download a sample of the Music library's original files for the analysis
prototype, into build/sonic/tracks/ (gitignored), with build/sonic/tracks.json
describing them.

    python3 scripts/sonic/fetch-tracks.py [--count 160] [--albums 6] [--section 3]

The sample is the same on every run (seeded): every track of the regular
playlists, `--albums` whole albums so real album sequencing can be scored, and
two per album at random until there are `--count`. Read-only on the server.
"""
import argparse
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "plex-probe"))
from plexprobe import OUT, discover, get  # noqa: E402

DEST = OUT.parent / "sonic"

ap = argparse.ArgumentParser()
ap.add_argument("--count", type=int, default=160)
ap.add_argument("--albums", type=int, default=6)
ap.add_argument("--section", default="3")
ap.add_argument("--all", action="store_true", help="every track in the section")
args = ap.parse_args()

srv, base = discover()


def items(path, timeout=60):
    st, _, body = get(base + path, timeout=timeout)
    if st != 200:
        sys.exit(f"{path}: {st}")
    return json.loads(body)["MediaContainer"].get("Metadata", [])


tracks = {t["ratingKey"]: t for t in items(f"/library/sections/{args.section}/all?type=10") if t.get("Media")}
playlists = []
for p in items(f"/playlists?playlistType=audio&sectionID={args.section}"):
    if p.get("smart"):
        continue
    keys = [t["ratingKey"] for t in items(f"/playlists/{p['ratingKey']}/items") if t["ratingKey"] in tracks]
    playlists.append({"ratingKey": p["ratingKey"], "title": p["title"], "tracks": keys})

rng = random.Random(7)
chosen = []
seen = set()


def take(key):
    if key not in seen:
        seen.add(key)
        chosen.append(key)


for p in playlists:
    for key in p["tracks"]:
        take(key)

by_album = {}
for t in tracks.values():
    by_album.setdefault(t.get("parentRatingKey"), []).append(t)
for album in by_album.values():
    album.sort(key=lambda t: (t.get("parentIndex", 1), t.get("index", 0)))

if args.all:
    for album in by_album.values():
        for t in album:
            take(t["ratingKey"])
else:
    # Whole albums: ones with 8 to 14 tracks, so a dozen fit the budget.
    whole = [k for k, a in sorted(by_album.items()) if 8 <= len(a) <= 14]
    rng.shuffle(whole)
    for k in whole[: args.albums]:
        for t in by_album[k]:
            take(t["ratingKey"])
    rest = sorted(by_album)
    rng.shuffle(rest)
    for k in rest:
        if len(chosen) >= args.count:
            break
        for t in rng.sample(by_album[k], min(2, len(by_album[k]))):
            take(t["ratingKey"])

(DEST / "tracks").mkdir(parents=True, exist_ok=True)
manifest = {"server": srv["name"], "section": args.section, "playlists": playlists, "tracks": []}
total = 0
for n, key in enumerate(chosen, 1):
    t = tracks[key]
    part = t["Media"][0]["Part"][0]
    ext = part["key"].rsplit(".", 1)[-1]
    path = DEST / "tracks" / f"{key}.{ext}"
    if not path.exists() or path.stat().st_size == 0:
        st, _, body = get(base + part["key"], timeout=300)
        if st != 200:
            print(f"  {key}: {st}, skipped", file=sys.stderr)
            continue
        path.write_bytes(body)
    total += path.stat().st_size
    manifest["tracks"].append({
        "ratingKey": key,
        "file": str(path.relative_to(DEST)),
        "title": t["title"],
        "artist": t.get("grandparentTitle"),
        "album": t.get("parentTitle"),
        "albumKey": t.get("parentRatingKey"),
        "disc": t.get("parentIndex", 1),
        "index": t.get("index"),
        "duration": (t.get("duration") or 0) / 1000,
        "guid": t.get("guid"),
        "container": part.get("container"),
    })
    print(f"\r{n}/{len(chosen)}  {total / 1e9:.2f} GB", end="", file=sys.stderr)
print(file=sys.stderr)
(DEST / "tracks.json").write_text(json.dumps(manifest, indent=1, ensure_ascii=False))
print(f"{len(manifest['tracks'])} tracks, {total / 1e9:.2f} GB in {DEST / 'tracks'}")
