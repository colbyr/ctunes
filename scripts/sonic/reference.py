#!/usr/bin/env python3
"""Reference answers for the analysis prototype from essentia, a well-known
audio analysis library: tempo (RhythmExtractor2013), key (KeyExtractor under
several profiles) and integrated loudness (LoudnessEBUR128), one JSON line per
file in build/sonic/reference.jsonl. Files already in it are skipped.

    build/sonic/venv/bin/python scripts/sonic/reference.py

The venv: python3.12 -m venv build/sonic/venv && build/sonic/venv/bin/pip
install "numpy<2" essentia. Not ground truth: a second opinion to agree or
disagree with.
"""
import json
import multiprocessing
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "build" / "sonic"
OUT = ROOT / "reference.jsonl"
NOTES = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
PROFILES = ["bgate", "edma", "temperley", "krumhansl", "shaath"]


def analyse(path):
    import essentia
    import essentia.standard as es

    essentia.log.warningActive = False
    try:
        audio = es.MonoLoader(filename=str(path), sampleRate=44100)()
        bpm, _, confidence, _, _ = es.RhythmExtractor2013(method="multifeature")(audio)
        keys = {}
        for profile in PROFILES:
            key, scale, strength = es.KeyExtractor(profileType=profile)(audio)
            tonic = NOTES.index({"Db": "C#", "D#": "Eb", "Gb": "F#", "G#": "Ab", "A#": "Bb"}.get(key, key))
            keys[profile] = {"tonic": tonic, "mode": scale, "strength": float(strength)}
        stereo, rate, _, _, _, _ = es.AudioLoader(filename=str(path))()
        if stereo.shape[1] == 1:
            stereo = stereo.repeat(2, axis=1)
        _, _, integrated, _ = es.LoudnessEBUR128(sampleRate=rate)(stereo[:, :2])
        return {
            "file": path.name, "bpm": float(bpm), "bpmConfidence": float(confidence),
            "keys": keys, "loudness": float(integrated),
        }
    except Exception as error:  # noqa: BLE001
        return {"file": path.name, "error": str(error)}


if __name__ == "__main__":
    done = set()
    if OUT.exists():
        done = {json.loads(line)["file"] for line in OUT.read_text().splitlines() if line.strip()}
    files = [p for p in sorted((ROOT / "tracks").iterdir()) if p.name not in done]
    print(f"{len(files)} to analyse, {len(done)} done", file=sys.stderr)
    with multiprocessing.Pool(max(1, multiprocessing.cpu_count() - 2)) as pool, OUT.open("a") as out:
        for n, result in enumerate(pool.imap_unordered(analyse, files), 1):
            out.write(json.dumps(result) + "\n")
            out.flush()
            print(f"\r{n}/{len(files)}", end="", file=sys.stderr)
    print(file=sys.stderr)
