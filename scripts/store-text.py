#!/usr/bin/env python3
"""Put the listing text in app-store-listing/ on the version still being edited.

    scripts/store-text.py

Sets the en-US description, keywords, promotional text and What's New on the
editable version, and the name and subtitle on the app info that goes out with it.
Create the version first (`scripts/store-upload.py --new-version X.Y.Z`).
Signs in the way store-upload.py does, with the Admin key.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "store_upload", Path(__file__).resolve().parent / "store-upload.py")
su = importlib.util.module_from_spec(spec)
spec.loader.exec_module(su)

# The app info states that can still be edited are all but these.
LIVE = {"READY_FOR_DISTRIBUTION", "REPLACED_WITH_NEW_INFO"}


def read(name: str) -> str:
    return (su.LISTING / name).read_text().strip()


def main() -> None:
    connect = su.Connect()
    app = connect.get(f"/v1/apps?filter[bundleId]={su.BUNDLE_ID}")["data"][0]
    version = su.editable_version(connect, app["id"], None)
    print(f"editing {version['attributes']['versionString']}")
    for loc in connect.get(f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]:
        if loc["attributes"]["locale"] != "en-US":
            continue
        connect.call("PATCH", f"/v1/appStoreVersionLocalizations/{loc['id']}", {"data": {
            "type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": {
                "description": read("description.txt"),
                "keywords": read("keywords.txt"),
                "promotionalText": read("promotion.txt"),
                "whatsNew": read("whats-new.txt"),
            }}})
        print("description, keywords, promotional text and What's New set")

    infos = connect.get(f"/v1/apps/{app['id']}/appInfos")["data"]
    editable = [i for i in infos if i["attributes"].get("state") not in LIVE]
    if not editable:
        sys.exit("no app info open for editing, so the name and subtitle are unchanged")
    for loc in connect.get(f"/v1/appInfos/{editable[0]['id']}/appInfoLocalizations")["data"]:
        if loc["attributes"]["locale"] != "en-US":
            continue
        connect.call("PATCH", f"/v1/appInfoLocalizations/{loc['id']}", {"data": {
            "type": "appInfoLocalizations", "id": loc["id"],
            "attributes": {"name": read("name.txt"), "subtitle": read("subtitle.txt")}}})
        print(f"name and subtitle set: {read('name.txt')} | {read('subtitle.txt')}")


if __name__ == "__main__":
    main()
