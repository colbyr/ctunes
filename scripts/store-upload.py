#!/usr/bin/env python3
"""Put the framed App Store screenshots on the listing in App Store Connect.

    scripts/store-upload.py              # what the listing holds now, and what would go up
    scripts/store-upload.py --upload     # replace each set's screenshots
    scripts/store-upload.py --upload iphone-pro
    scripts/store-upload.py --new-version 1.2.0   # when none is open yet

Reads the slides store-frames.py wrote (`--out app-store-listing`) from
app-store-listing/<set>/ in name order and replaces the screenshots of the
matching slot on the version that is still editable, in every localization.
A version on sale can't be edited: `--new-version` creates the next one,
which starts with the last one's text and screenshots and is submitted to
nobody. A set is replaced whole, the old ones deleted first: a slot holds
ten, so the new can't go up beside them. A run that fails part way leaves
that set short; run it again.

Signs in with the Admin team key in 1Password ("Apple App Store Connect
(Admin)", read through scripts/op-read.sh): the Developer key the feedback
script uses is a 403 on anything that edits the listing. Override the item
with ASC_OP_ITEM.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LISTING = ROOT / "app-store-listing"
# "Apple App Store Connect (Admin)" in the Apple Developer vault.
ITEM = os.environ.get("ASC_OP_ITEM", "pvymsahqhzxz6eqyq6v6f3cg3u")
OP_READ = ROOT / "scripts" / "op-read.sh"
BUNDLE_ID = "com.colbyr.ctunes"
API = "https://api.appstoreconnect.apple.com"

# The listing's slot for each folder of slides.
SLOTS = {
    "iphone-pro": "APP_IPHONE_61",
    # Takes the outer display's portrait size and the inner one's landscape.
    "iphone-duo": "APP_IPHONE_DUO",
    "ipad": "APP_IPAD_PRO_3GEN_129",
}
# The states a version's listing can still be edited in.
EDITABLE = {
    "PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED",
    "METADATA_REJECTED", "INVALID_BINARY",
}


def op_read(field: str) -> bytes:
    result = subprocess.run([str(OP_READ), ITEM, field], capture_output=True)
    if result.returncode != 0:
        sys.exit(result.stderr.decode().strip())
    return result.stdout


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der: bytes) -> bytes:
    """openssl emits DER SEQUENCE { r, s }; a JWT wants r || s, 32 bytes each."""
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    raw = b""
    for _ in range(2):
        length = der[i + 1]
        raw += der[i + 2 : i + 2 + length].lstrip(b"\0").rjust(32, b"\0")
        i += 2 + length
    return raw


def make_token() -> str:
    key_id = op_read("username").decode().strip()
    issuer = op_read("Issuer").decode().strip()
    key = op_read(f"AuthKey_{key_id}.p8")
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}
    message = b64url(json.dumps(header).encode()) + "." + b64url(json.dumps(payload).encode())
    # The key goes in on stdin, so the message is what takes the file.
    with tempfile.NamedTemporaryFile() as f:
        f.write(message.encode())
        f.flush()
        der = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", "/dev/stdin", f.name],
            input=key, capture_output=True, check=True,
        ).stdout
    return message + "." + b64url(raw_signature(der))


class Connect:
    def __init__(self) -> None:
        self.token = make_token()

    def call(self, method: str, path: str, body: dict | None = None) -> dict:
        request = urllib.request.Request(
            API + path, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": f"Bearer {self.token}", "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request) as response:
                text = response.read()
                return json.loads(text) if text else {}
        except urllib.error.HTTPError as error:
            sys.exit(f"{error.code} {method} {path}\n{error.read().decode()}")

    def get(self, path: str) -> dict:
        return self.call("GET", path)


def slides(name: str) -> list[Path]:
    return sorted((LISTING / name).glob("*.png"))


def editable_version(connect: Connect, app_id: str, new: str | None) -> dict:
    versions = connect.get(
        f"/v1/apps/{app_id}/appStoreVersions?filter[platform]=IOS&limit=20")["data"]
    for version in versions:
        a = version["attributes"]
        print(f"version {a['versionString']}: {a.get('appStoreState')}")
    open_ones = [v for v in versions if v["attributes"].get("appStoreState") in EDITABLE]
    if open_ones:
        return open_ones[0]
    if new is None:
        sys.exit("no version whose listing can be edited: pass --new-version <x.y.z> to create the next")
    if any(v["attributes"]["versionString"] == new for v in versions):
        sys.exit(f"version {new} exists and can't be edited")
    print(f"creating version {new}")
    return connect.call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": "IOS", "versionString": new},
        "relationships": {"app": {"data": {"type": "apps", "id": app_id}}},
    }})["data"]


def sets_of(connect: Connect, localization_id: str) -> dict[str, dict]:
    """Each slot's screenshot set, its screenshots listed in order."""
    body = connect.get(
        f"/v1/appStoreVersionLocalizations/{localization_id}/appScreenshotSets"
        "?include=appScreenshots&limit=50&limit[appScreenshots]=50")
    shots = {s["id"]: s for s in body.get("included", []) if s["type"] == "appScreenshots"}
    found = {}
    for item in body["data"]:
        ids = [s["id"] for s in item["relationships"]["appScreenshots"]["data"]]
        item["shots"] = [shots[i] for i in ids if i in shots]
        found[item["attributes"]["screenshotDisplayType"]] = item
    return found


def upload(connect: Connect, set_id: str, path: Path) -> str:
    data = path.read_bytes()
    made = connect.call("POST", "/v1/appScreenshots", {"data": {
        "type": "appScreenshots",
        "attributes": {"fileName": path.name, "fileSize": len(data)},
        "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": set_id}}},
    }})["data"]
    for part in made["attributes"]["uploadOperations"]:
        chunk = data[part["offset"] : part["offset"] + part["length"]]
        request = urllib.request.Request(
            part["url"], method=part["method"], data=chunk,
            headers={h["name"]: h["value"] for h in part["requestHeaders"]})
        try:
            urllib.request.urlopen(request).read()
        except urllib.error.HTTPError as error:
            sys.exit(f"{error.code} uploading {path.name}\n{error.read().decode()}")
    connect.call("PATCH", f"/v1/appScreenshots/{made['id']}", {"data": {
        "type": "appScreenshots", "id": made["id"],
        "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()},
    }})
    return made["id"]


def settle(connect: Connect, ids: list[str]) -> None:
    """Wait for Apple to take each upload; a size it won't have fails here."""
    waiting = set(ids)
    for _ in range(40):
        for shot_id in sorted(waiting):
            a = connect.get(f"/v1/appScreenshots/{shot_id}")["data"]["attributes"]
            state = (a.get("assetDeliveryState") or {}).get("state")
            if state == "COMPLETE":
                waiting.discard(shot_id)
            elif state == "FAILED":
                errors = (a.get("assetDeliveryState") or {}).get("errors")
                sys.exit(f"{a['fileName']} was refused: {errors}")
        if not waiting:
            return
        time.sleep(3)
    sys.exit(f"{len(waiting)} screenshots still processing after two minutes")


def replace(connect: Connect, localization_id: str, slot: str, existing: dict | None, files: list[Path]) -> None:
    if existing is None:
        existing = connect.call("POST", "/v1/appScreenshotSets", {"data": {
            "type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": slot},
            "relationships": {"appStoreVersionLocalization": {
                "data": {"type": "appStoreVersionLocalizations", "id": localization_id}}},
        }})["data"]
        existing["shots"] = []
    for shot in existing["shots"]:
        connect.call("DELETE", f"/v1/appScreenshots/{shot['id']}")
        print(f"    gone {shot['attributes']['fileName']}")
    new = []
    for path in files:
        new.append(upload(connect, existing["id"], path))
        print(f"    up   {path.name}")
    settle(connect, new)
    connect.call("PATCH", f"/v1/appScreenshotSets/{existing['id']}/relationships/appScreenshots", {
        "data": [{"type": "appScreenshots", "id": i} for i in new]})


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("sets", nargs="*", help=f"default: all of {', '.join(SLOTS)}")
    parser.add_argument("--upload", action="store_true", help="replace the screenshots; without it, only look")
    parser.add_argument("--new-version", metavar="X.Y.Z",
                        help="create this version when none is open for editing")
    args = parser.parse_args()
    names = args.sets or list(SLOTS)
    for name in names:
        if name not in SLOTS:
            sys.exit(f"no set named {name}")
        if not slides(name):
            sys.exit(f"no slides in {LISTING / name}: run scripts/store-frames.py --out app-store-listing")

    connect = Connect()
    apps = connect.get(f"/v1/apps?filter[bundleId]={BUNDLE_ID}&fields[apps]=name")["data"]
    if not apps:
        sys.exit(f"no app with bundle id {BUNDLE_ID}")
    version = editable_version(connect, apps[0]["id"], args.new_version)
    print(f"editing {version['attributes']['versionString']}")
    localizations = connect.get(
        f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]
    for localization in localizations:
        print(f"{localization['attributes']['locale']}")
        found = sets_of(connect, localization["id"])
        for slot in sorted(set(found) - set(SLOTS.values())):
            print(f"  {slot}: {len(found[slot]['shots'])} on the listing, no folder here, left alone")
        for name in names:
            slot = SLOTS[name]
            existing = found.get(slot)
            now = [s["attributes"]["fileName"] for s in existing["shots"]] if existing else []
            files = slides(name)
            print(f"  {slot} ({name}): {len(now)} on the listing, {len(files)} here")
            for line in now:
                print(f"    has  {line}")
            if args.upload:
                replace(connect, localization["id"], slot, existing, files)
            else:
                for path in files:
                    print(f"    new  {path.name}")


if __name__ == "__main__":
    main()
