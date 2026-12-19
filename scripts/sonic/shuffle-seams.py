#!/usr/bin/env python3
"""How many rough handovers a shuffle has, and how many the repair in
SonicKit's Seams.swift takes out, over the tracks in build/sonic/library.jsonl
(library-features.py).

    python3 scripts/sonic/shuffle-seams.py [--runs 200]

A rough seam is a clash of key (the flow badge's red) or a jump of more than
6 LU in loudness. Prints the share of rough seams in a spread shuffle and
after the repair at a few reaches and drift caps, with only part of the
tracks analysed, and for Mix Albums (an album's last track into the next
one's first) taking the best of N album orders. The functions mirror
SpreadShuffle.swift, TrackTransition.swift and Seams.swift.
"""
import argparse
import json
import random
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "build" / "sonic"
ap = argparse.ArgumentParser()
ap.add_argument("--runs", type=int, default=200)
args = ap.parse_args()

tracks = []
for line in (ROOT / "library.jsonl").read_text().splitlines():
    row = json.loads(line)
    tracks.append(dict(row["features"], rk=row["ratingKey"], album=row["albumKey"], artist=row["artist"],
                       disc=row.get("disc") or 1, index=row.get("index") or 0, known=True))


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


def clash(a, b):
    if not b.get("key"):
        return False
    if a["end"].get("chroma"):
        return score(a["end"]["chroma"], b["key"]) < -0.5
    return bool(a.get("key")) and score(triad(a["key"]), b["key"]) < -0.5


def rough(a, b):
    if not a["known"] or not b["known"]:
        return False
    return clash(a, b) or abs(a["loudness"] - b["loudness"]) > 6


def spread(items, keys, rng):
    if not keys:
        items = items[:]
        rng.shuffle(items)
        return items
    order, groups = [], {}
    for item in items:
        k = item[keys[0]]
        if k not in groups:
            order.append(k)
            groups[k] = []
        groups[k].append(item)
    placed = []
    for k in order:
        inner = spread(groups[k], keys[1:], rng)
        spacing = 1 / len(inner)
        offset = rng.uniform(0, spacing)
        placed += [(offset + i * spacing + rng.uniform(-0.1, 0.1) * spacing, item) for i, item in enumerate(inner)]
    placed.sort(key=lambda p: p[0])
    return [p[1] for p in placed]


def repair(order, reach=4, drift=6, rough=rough):
    order = order[:]
    n = len(order)
    home = {id(t): i for i, t in enumerate(order)}

    def bad(i):
        return 0 <= i < n - 1 and rough(order[i], order[i + 1])

    def same(i):
        return 0 <= i < n - 1 and order[i]["artist"] == order[i + 1]["artist"]

    for i in range(n - 1):
        if not bad(i):
            continue
        for j in range(i + 2, min(i + 2 + reach, n)):
            if abs(home[id(order[j])] - (i + 1)) > drift or abs(home[id(order[i + 1])] - j) > drift:
                continue
            seams = {i, i + 1, j - 1, j}
            before, artists = sum(bad(s) for s in seams), sum(same(s) for s in seams)
            order[i + 1], order[j] = order[j], order[i + 1]
            if sum(bad(s) for s in seams) < before and not bad(i) and sum(same(s) for s in seams) <= artists:
                break
            order[i + 1], order[j] = order[j], order[i + 1]
    return order


def share(order, rough=rough):
    return sum(rough(a, b) for a, b in zip(order, order[1:])) / (len(order) - 1)


def mean(values):
    return statistics.mean(values)


print(f"{len(tracks)} tracks, {len({t['album'] for t in tracks})} albums, {len({t['artist'] for t in tracks})} artists\n")

print("shuffle, every track analysed")
for reach, drift in ((0, 0), (2, 6), (4, 6), (4, 999), (6, 6), (6, 999)):
    shares, furthest = [], 0
    for seed in range(args.runs):
        rng = random.Random(seed)
        base = spread(tracks, ["artist", "album"], rng)
        out = repair(base, reach, drift) if reach else base
        shares.append(share(out))
        place = {id(t): i for i, t in enumerate(base)}
        furthest = max(furthest, max(abs(place[id(t)] - i) for i, t in enumerate(out)))
    label = "plain" if not reach else f"reach {reach}, drift {'any' if drift > 99 else drift}"
    print(f"  {label:22s} rough {mean(shares):5.1%}  furthest a track moved {furthest}")

print("\nshuffle, part of the tracks analysed (reach 4, drift 6)")
for coverage in (1.0, 0.5, 0.25):
    plain, mended = [], []
    for seed in range(args.runs):
        rng = random.Random(seed)
        for t in tracks:
            t["known"] = rng.random() < coverage
        base = spread(tracks, ["artist", "album"], rng)
        plain.append(share(base))
        mended.append(share(repair(base)))
    print(f"  {coverage:4.0%} analysed: rough {mean(plain):5.1%} -> {mean(mended):5.1%}")
for t in tracks:
    t["known"] = True

albums = {}
for t in tracks:
    albums.setdefault(t["album"], []).append(t)
units = []
for key, members in albums.items():
    members.sort(key=lambda t: (t["disc"], t["index"]))
    units.append({"artist": members[0]["artist"], "first": members[0], "last": members[-1]})


def album_rough(a, b):
    return rough(a["last"], b["first"])


print(f"\nMix Albums, {len(units)} albums: the last track into the next album's first")
for orders in (1, 16, 200):
    chosen, mended = [], []
    for seed in range(args.runs):
        rng = random.Random(seed)
        best = min((spread(units, ["artist"], rng) for _ in range(orders)), key=lambda o: share(o, album_rough))
        chosen.append(share(best, album_rough))
        mended.append(share(repair(best, rough=album_rough), album_rough))
    print(f"  best of {orders:3d} orders: rough {mean(chosen):5.1%}, then repaired {mean(mended):5.1%}")
