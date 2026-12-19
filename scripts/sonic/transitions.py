#!/usr/bin/env python3
"""Does the transition score know a sequenced album from a shuffled one?

Reads build/sonic/library.jsonl (library-features.py) and scores every pair
of tracks on the same album three ways, comparing the pairs the artist put
back to back with the album's other pairs, and with pairs from different
albums:

  ending -> key     the ending chord against the next track's key, the
                    key's tonic chord standing in after a fade (the app's)
  key -> key        the two keys' tonic chords alone
  ending -> start   the ending chord against the next track's first seconds

Then how far apart the two tracks sit in tempo, loudness, brightness and
activity, to see what a sequenced album does keep close.

    python3 scripts/sonic/transitions.py [--playlists]

--playlists scores the regular playlists in build/sonic/tracks.json too.
"""
import argparse
import json
import math
import random
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "build" / "sonic"
NOTES = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

ap = argparse.ArgumentParser()
ap.add_argument("--playlists", action="store_true")
args = ap.parse_args()


def weights(mode):
    third = 4 if mode == "major" else 3
    scale = {0, 2, 4, 5, 7, 9, 11} if mode == "major" else {0, 2, 3, 5, 7, 8, 10}
    return [1 if d == 0 else 0.8 if d == 7 else 0.6 if d == third else 0.25 if d in scale else -1 for d in range(12)]


def score(chroma, key):
    w = weights(key["mode"])
    return sum(chroma[pc] * w[(pc - key["tonic"]) % 12] for pc in range(12))


def triad(key):
    c = [0.0] * 12
    c[key["tonic"]] = 0.5
    c[(key["tonic"] + (4 if key["mode"] == "major" else 3)) % 12] = 0.25
    c[(key["tonic"] + 7) % 12] = 0.25
    return c


def ending_to_key(a, b):
    if not b.get("key"):
        return None
    if a["end"].get("chroma"):
        return score(a["end"]["chroma"], b["key"])
    return score(triad(a["key"]), b["key"]) if a.get("key") else None


def key_to_key(a, b):
    return score(triad(a["key"]), b["key"]) if a.get("key") and b.get("key") else None


def ending_to_start(a, b):
    x, y = a["end"].get("chroma"), b["start"].get("chroma")
    if not x or not y:
        return None
    dot = sum(p * q for p, q in zip(x, y))
    return dot / ((sum(p * p for p in x) * sum(q * q for q in y)) ** 0.5)


SCORES = {"ending -> key": ending_to_key, "key -> key": key_to_key, "ending -> start": ending_to_start}

albums = {}
for line in (ROOT / "library.jsonl").read_text().splitlines():
    d = json.loads(line)
    if d.get("features"):
        albums.setdefault(d["albumKey"], []).append(d)
for album in albums.values():
    album.sort(key=lambda d: (d["disc"] or 1, d["index"] or 0))

adjacent, same_album, other = [], [], []
rng = random.Random(3)
everything = [d for a in albums.values() for d in a]
for album in albums.values():
    for i, a in enumerate(album):
        for j, b in enumerate(album):
            if i == j:
                continue
            (adjacent if j == i + 1 else same_album).append((a["features"], b["features"]))
        for _ in range(4):
            b = rng.choice(everything)
            if b["albumKey"] != a["albumKey"]:
                other.append((a["features"], b["features"]))

print(f"{len(albums)} albums, {len(everything)} tracks: {len(adjacent)} back-to-back pairs, "
      f"{len(same_album)} other same-album pairs, {len(other)} pairs across albums\n")


def summarise(name, fn, pairs):
    values = sorted(v for v in (fn(a, b) for a, b in pairs) if v is not None)
    if not values:
        return None
    mean = sum(values) / len(values)
    return mean, values


for name, fn in SCORES.items():
    print(name)
    rows = {}
    for label, pairs in (("back to back", adjacent), ("same album", same_album), ("across albums", other)):
        mean, values = summarise(name, fn, pairs)
        rows[label] = values
        q = lambda p: values[int(p * (len(values) - 1))]
        print(f"   {label:14} n={len(values):5}  mean {mean:+.3f}  quartiles {q(.25):+.2f} {q(.5):+.2f} {q(.75):+.2f}")
    # How often a back-to-back pair outscores a random pair from the same album.
    a, b = rows["back to back"], rows["same album"]
    wins = sum(sum(1 for y in b if x > y) + 0.5 * sum(1 for y in b if x == y) for x in a) / (len(a) * len(b))
    c = rows["across albums"]
    wins2 = sum(sum(1 for y in c if x > y) for x in a) / (len(a) * len(c))
    print(f"   a back-to-back pair beats a same-album pair {wins:.0%} of the time, a cross-album pair {wins2:.0%}\n")


def tempo_gap(a, b):
    # Octaves apart, a doubling or halving counted as the same tempo.
    if not a.get("bpm") or not b.get("bpm"):
        return None
    return abs((math.log2(a["bpm"] / b["bpm"]) + 0.5) % 1 - 0.5)


def gap(field, log=False):
    def fn(a, b):
        x, y = a.get(field), b.get(field)
        if x is None or y is None or (log and (x <= 0 or y <= 0)):
            return None
        return abs(math.log2(x / y)) if log else abs(x - y)
    return fn


GAPS = {"tempo (octaves, folded)": tempo_gap, "loudness (LU)": gap("loudness"),
        "brightness (octaves)": gap("brightness", log=True), "activity (onsets/s)": gap("activity")}
print("how far apart, smaller is closer")
for name, fn in GAPS.items():
    rows = {}
    for label, pairs in (("back to back", adjacent), ("same album", same_album), ("across albums", other)):
        rows[label] = [v for v in (fn(a, b) for a, b in pairs) if v is not None]
    a, b, c = rows["back to back"], rows["same album"], rows["across albums"]
    closer = sum(sum(1 for y in b if x < y) + 0.5 * sum(1 for y in b if x == y) for x in a) / (len(a) * len(b))
    mean = lambda v: sum(v) / len(v)
    print(f"   {name:24} back to back {mean(a):.3f}  same album {mean(b):.3f}  across albums {mean(c):.3f}"
          f"   back to back is the closer {closer:.0%} of the time")
print()

# What the endings are, and which thresholds would colour what.
kinds = {}
for a, _ in adjacent:
    kinds[a["end"]["kind"]] = kinds.get(a["end"]["kind"], 0) + 1
print("endings before a next track:", kinds)
for low, high in ((0.0, 0.3), (-0.4, 0.3), (-0.5, 0.3), (-0.5, 0.4), (-0.6, 0.4)):
    def colours(pairs):
        v = [x for x in (ending_to_key(a, b) for a, b in pairs) if x is not None]
        return (sum(x >= high for x in v) / len(v), sum(low <= x < high for x in v) / len(v), sum(x < low for x in v) / len(v))
    g, y, r = colours(adjacent)
    g2, y2, r2 = colours(other)
    print(f"clash < {low:+.2f} <= neutral < {high:+.2f} <= smooth:   back to back {g:.0%} green {y:.0%} yellow {r:.0%} red"
          f"   across albums {g2:.0%} / {y2:.0%} / {r2:.0%}")

if args.playlists:
    manifest = json.loads((ROOT / "tracks.json").read_text())
    feats = {}
    for line in (ROOT / "features.jsonl").read_text().splitlines():
        d = json.loads(line)
        if d.get("features"):
            feats[Path(d["file"]).stem] = d["features"]
    names = {t["ratingKey"]: f"{t['artist']} / {t['title']}" for t in manifest["tracks"]}

    def keyname(f):
        return f"{NOTES[f['key']['tonic']]} {f['key']['mode']}" if f.get("key") else "no key"

    for p in manifest["playlists"]:
        print(f"\n{p['title']}")
        keys = [k for k in p["tracks"] if k in feats]
        for a, b in zip(keys, keys[1:]):
            s = ending_to_key(feats[a], feats[b])
            print(f"   {s:+.2f}  {names[a][:40]:40} ({feats[a]['end']['kind']}, {keyname(feats[a])}) -> {names[b][:36]:36} ({keyname(feats[b])})")
