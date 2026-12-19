#!/usr/bin/env python3
"""Run the sonic CLI over the fetched sample and compare it with essentia's
answers (scripts/sonic/reference.py): tempo, key and loudness.

    swift build -c release --product sonic
    python3 scripts/sonic/compare.py [--list]

Writes build/sonic/features.jsonl. Agreement, not accuracy: essentia is a
second opinion, and where the two differ someone has to listen.
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
ROOT = REPO / "build" / "sonic"
NOTES = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

ap = argparse.ArgumentParser()
ap.add_argument("--list", action="store_true", help="print every disagreement")
args = ap.parse_args()

manifest = json.loads((ROOT / "tracks.json").read_text())
tracks = {Path(t["file"]).name: t for t in manifest["tracks"]}
files = [str(ROOT / t["file"]) for t in manifest["tracks"]]

out = subprocess.run(
    [str(REPO / ".build/release/sonic"), *files],
    check=True, capture_output=True, text=True,
).stdout
(ROOT / "features.jsonl").write_text(out)
ours = {}
seconds = []
for line in out.splitlines():
    d = json.loads(line)
    seconds.append(d["seconds"])
    if d.get("features"):
        ours[Path(d["file"]).name] = d["features"]
    else:
        print("failed:", d["file"], d.get("error"), file=sys.stderr)
ref = {}
for line in (ROOT / "reference.jsonl").read_text().splitlines():
    d = json.loads(line)
    if "error" not in d:
        ref[d["file"]] = d

both = sorted(set(ours) & set(ref))
print(f"{len(ours)} analysed ({sum(seconds) / len(seconds):.2f}s each on one core), {len(both)} with a reference\n")


def name(key):
    return f"{NOTES[key['tonic']]} {key['mode']}"


def label(f):
    t = tracks[f]
    return f"{t['artist']} / {t['title']}"[:60]


# Tempo: the same within 4%, or the same pulse counted at another level.
same = octave = 0
off = []
for f in both:
    a, b = ours[f].get("bpm"), ref[f]["bpm"]
    if not a or not b:
        off.append((f, a, b))
        continue
    ratio = a / b
    if abs(ratio - 1) < 0.04:
        same += 1
    elif any(abs(ratio - r) < 0.04 * r for r in (2, 0.5, 3, 1 / 3, 1.5, 2 / 3)):
        octave += 1
        off.append((f, a, b))
    else:
        off.append((f, a, b))
print(f"tempo: {same}/{len(both)} within 4%, {octave} more at double, half or triple time, "
      f"{len(both) - same - octave} unrelated")
if args.list:
    for f, a, b in off:
        print(f"   {label(f):60}  ours {a and round(a, 1)}  ({ours[f].get('bpmConfidence', 0):.2f})  essentia {round(b, 1)} ({ref[f]['bpmConfidence']:.1f})")


# Key: MIREX's weights. Same 1, a fifth apart 0.5, relative 0.3, parallel 0.2.
def relation(a, b):
    if a["tonic"] == b["tonic"] and a["mode"] == b["mode"]:
        return "same"
    if a["mode"] == b["mode"] and (a["tonic"] - b["tonic"]) % 12 in (5, 7):
        return "fifth"
    if a["mode"] != b["mode"]:
        major, minor = (a, b) if a["mode"] == "major" else (b, a)
        if (major["tonic"] - minor["tonic"]) % 12 == 3:
            return "relative"
        if a["tonic"] == b["tonic"]:
            return "parallel"
    return "other"


WEIGHT = {"same": 1, "fifth": 0.5, "relative": 0.3, "parallel": 0.2, "other": 0}
print()
keyed = [f for f in both if ours[f].get("key")]
for profile in ["bgate", "edma", "temperley", "krumhansl", "shaath"]:
    counts = {}
    for f in keyed:
        r = relation(ours[f]["key"], ref[f]["keys"][profile])
        counts[r] = counts.get(r, 0) + 1
    score = sum(WEIGHT[r] * n for r, n in counts.items()) / len(keyed)
    print(f"key vs essentia {profile:10} same {counts.get('same', 0):3}  fifth {counts.get('fifth', 0):3}  "
          f"relative {counts.get('relative', 0):3}  parallel {counts.get('parallel', 0):3}  other {counts.get('other', 0):3}"
          f"   weighted {score:.2f}")
# How much essentia's own profiles agree with each other, for scale.
pairs = [("bgate", "edma"), ("bgate", "krumhansl"), ("edma", "shaath")]
for a, b in pairs:
    n = sum(relation(ref[f]["keys"][a], ref[f]["keys"][b]) == "same" for f in both)
    print(f"   essentia {a} vs essentia {b}: same {n}/{len(both)}")
# The tracks essentia is sure of: its three main profiles agree.
sure = [f for f in keyed if len({(ref[f]["keys"][p]["tonic"], ref[f]["keys"][p]["mode"]) for p in ("bgate", "edma", "krumhansl")}) == 1]
n = sum(relation(ours[f]["key"], ref[f]["keys"]["bgate"]) == "same" for f in sure)
print(f"   where essentia's bgate, edma and krumhansl agree: ours the same on {n}/{len(sure)}")
if args.list:
    for f in keyed:
        r = relation(ours[f]["key"], ref[f]["keys"]["bgate"])
        if r != "same":
            others = " ".join(f"{p}={name(ref[f]['keys'][p])}" for p in ["bgate", "edma", "krumhansl"])
            print(f"   {label(f):60}  ours {name(ours[f]['key'])} ({ours[f]['keyStrength']:.2f})  {r:8}  {others}")

print()
# essentia's loader misreads some 24-bit FLACs and answers above 0 LUFS,
# which no file can be: those are left out.
sane = [f for f in both if ours[f].get("loudness") is not None and ref[f]["loudness"] < 0]
diffs = [ours[f]["loudness"] - ref[f]["loudness"] for f in sane]
print(f"loudness: mean difference {sum(diffs) / len(diffs):+.2f} LU, largest {max(diffs, key=abs):+.2f}, "
      f"{sum(abs(d) < 0.5 for d in diffs)}/{len(diffs)} within 0.5 "
      f"({len(both) - len(sane)} left out where essentia answers above 0 LUFS)")
if args.list:
    for f in sane:
        d = ours[f]["loudness"] - ref[f]["loudness"]
        if abs(d) >= 0.5:
            print(f"   {label(f):60}  ours {ours[f]['loudness']:.1f}  essentia {ref[f]['loudness']:.1f}")

print()
for edge, kinds in (("start", ["cold", "gradual"]), ("end", ["cold", "ringOut", "fade"])):
    print(edge + ":", "  ".join(f"{k} {sum(ours[f][edge]['kind'] == k for f in ours)}" for k in kinds))
