#!/usr/bin/env python3
"""How many rough handovers a shuffle has, and how many the repair in
SonicKit's Seams.swift takes out, over the tracks in build/sonic/library.jsonl
(library-features.py).

    python3 scripts/sonic/shuffle-seams.py [--runs 200] [--synthetic N]

A rough seam is a clash of key (the ear's amber) or a jump of more than
6 LU in loudness (its gray), counted apart: the repair puts the key first.
Prints the share of each in a spread shuffle and after the repair at a few
reaches, drift caps and pass counts, with only part of the tracks analysed,
and for Mix Albums (an album's last track into the next one's first) taking
the best of N album orders. The functions mirror SpreadShuffle.swift,
TrackTransition.swift and Seams.swift.

--synthetic N makes N tracks up when the library file isn't there: keys
weighted to the common ones, an ending on the tonic chord or another of the
scale's, loudness spread so a random pair jumps about as often as the real
library's (18%), and one artist with 30% of the tracks, as a favorites list
has. It says how the repairs compare, not what a real library scores.
"""
import argparse
import json
import random
import statistics
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "build" / "sonic"
ap = argparse.ArgumentParser()
ap.add_argument("--runs", type=int, default=200)
ap.add_argument("--synthetic", type=int, default=0, metavar="N")
args = ap.parse_args()

KEY_COST = 4
SWAY = 0.4


def synthetic(n, rng, artists=40, top=0.3):
    shares = [top] + [1 / (i + 1) for i in range(1, artists)]
    keys = [{"tonic": t, "mode": m} for t in range(12) for m in ("major", "minor")]
    common = [3 if (k["mode"] == "major" and k["tonic"] in (0, 2, 4, 7, 9)) or (k["mode"] == "minor" and k["tonic"] in (4, 9, 11))
              else 1 for k in keys]
    rest = sum(shares[1:])
    shares = [top] + [s * (1 - top) / rest for s in shares[1:]]
    made = []
    for i in range(n):
        key = rng.choices(keys, common)[0]
        root = key["tonic"] if rng.random() < 0.6 else (key["tonic"] + rng.choice([2, 5, 7, 9])) % 12
        chroma = [abs(rng.gauss(0, 0.03)) for _ in range(12)]
        chroma[root] += 0.5
        chroma[(root + (4 if key["mode"] == "major" else 3)) % 12] += 0.25
        chroma[(root + 7) % 12] += 0.25
        total = sum(chroma)
        artist = rng.choices(range(artists), shares)[0]
        made.append(dict(key=key, end={"chroma": [c / total for c in chroma]}, loudness=rng.gauss(-10, 3.2), rk=i,
                         album=f"{artist}/{rng.randrange(4)}", artist=artist, disc=1, index=i, known=True))
    return made


tracks = []
if args.synthetic:
    tracks = synthetic(args.synthetic, random.Random(1))
else:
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


def jump(a, b):
    return abs(a["loudness"] - b["loudness"]) > 6


def cost(a, b):
    if not a["known"] or not b["known"]:
        return 0
    return KEY_COST * clash(a, b) + jump(a, b)


def rough(a, b):
    return cost(a, b) > 0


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
        gaps = [rng.uniform(1 - SWAY, 1 + SWAY) for _ in inner]
        position = rng.uniform(0, gaps[0])
        for i, item in enumerate(inner):
            if i > 0:
                position += gaps[i]
            placed.append((position / sum(gaps), item))
    placed.sort(key=lambda p: p[0])
    return [p[1] for p in placed]


def first_cut(order, reach=4, drift=6, rough=rough):
    """The repair until 2026-12-19: one pass, the incoming track only."""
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


def repair(order, reach=8, drift=12, passes=4, cost=cost):
    order = order[:]
    n = len(order)
    home = {id(t): i for i, t in enumerate(order)}

    def at(i):
        return cost(order[i], order[i + 1]) if 0 <= i < n - 1 else 0

    def same(i):
        return 0 <= i < n - 1 and order[i]["artist"] == order[i + 1]["artist"]

    for _ in range(passes):
        moved = False
        for seam in range(n - 1):
            if not at(seam):
                continue
            best = None
            for a in (seam + 1, seam):
                if a == 0:
                    continue
                for b in range(max(1, a - reach), min(n - 1, a + reach) + 1):
                    if b == a or abs(home[id(order[b])] - a) > drift or abs(home[id(order[a])] - b) > drift:
                        continue
                    seams = {a - 1, a, b - 1, b}
                    before, artists = sum(at(s) for s in seams), sum(same(s) for s in seams)
                    order[a], order[b] = order[b], order[a]
                    gain, apart = before - sum(at(s) for s in seams), sum(same(s) for s in seams) <= artists
                    order[a], order[b] = order[b], order[a]
                    if gain > 0 and apart and (best is None or (gain, -abs(a - b)) > (best[0], -abs(best[1] - best[2]))):
                        best = (gain, a, b)
            if best:
                _, a, b = best
                order[a], order[b] = order[b], order[a]
                moved = True
        if not moved:
            break
    return order


def share(order, rough=rough):
    return sum(rough(a, b) for a, b in zip(order, order[1:])) / (len(order) - 1)


def known(test):
    return lambda a, b: a["known"] and b["known"] and test(a, b)


def mean(values):
    return statistics.mean(values)


print(f"{len(tracks)} tracks, {len({t['album'] for t in tracks})} albums, {len({t['artist'] for t in tracks})} artists\n")

print("shuffle, every track analysed")
ROWS = (
    ("plain", lambda o: o),
    ("first cut, reach 4, drift 6", first_cut),
    ("reach 4, drift 6, 4 passes", lambda o: repair(o, 4, 6)),
    ("reach 8, drift 12, 1 pass", lambda o: repair(o, passes=1)),
    ("reach 8, drift 12, 4 passes", repair),
    ("reach 12, drift 16, 4 passes", lambda o: repair(o, 12, 16)),
)
for label, mend in ROWS:
    keys, jumps, artists, furthest = [], [], [], 0
    for seed in range(args.runs):
        rng = random.Random(seed)
        base = spread(tracks, ["artist", "album"], rng)
        out = mend(base)
        keys.append(share(out, clash))
        jumps.append(share(out, jump))
        artists.append(share(out, lambda a, b: a["artist"] == b["artist"]))
        place = {id(t): i for i, t in enumerate(base)}
        furthest = max(furthest, max(abs(place[id(t)] - i) for i, t in enumerate(out)))
    print(f"  {label:28s} key {mean(keys):5.1%}  loudness {mean(jumps):5.1%}  one artist twice {mean(artists):5.1%}"
          f"  furthest a track moved {furthest}")

print("\nshuffle, part of the tracks analysed (reach 8, drift 12, 4 passes): key clashes the phone can see")
for coverage in (1.0, 0.5, 0.25):
    plain, mended = [], []
    for seed in range(args.runs):
        rng = random.Random(seed)
        for t in tracks:
            t["known"] = rng.random() < coverage
        base = spread(tracks, ["artist", "album"], rng)
        plain.append(share(base, known(clash)))
        mended.append(share(repair(base), known(clash)))
    print(f"  {coverage:4.0%} analysed: key {mean(plain):5.1%} -> {mean(mended):5.1%}")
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


def album_cost(a, b):
    return cost(a["last"], b["first"])


print(f"\nMix Albums, {len(units)} albums: the last track into the next album's first")
for orders in (1, 16, 200):
    chosen, mended = [], []
    for seed in range(args.runs):
        rng = random.Random(seed)
        best = min((spread(units, ["artist"], rng) for _ in range(orders)), key=lambda o: share(o, album_rough))
        chosen.append(share(best, album_rough))
        mended.append(share(repair(best, cost=album_cost), album_rough))
    print(f"  best of {orders:3d} orders: rough {mean(chosen):5.1%}, then repaired {mean(mended):5.1%}")
