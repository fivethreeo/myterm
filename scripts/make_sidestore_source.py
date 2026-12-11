#!/usr/bin/env python3
"""Create or update a standalone SideStore source for MyTerm."""

import argparse
import json
from pathlib import Path
import zipfile

if __package__:
    from .publish_to_webeasy import BUNDLE_ID, publish_app, read_existing_source, source_base_url
else:
    from publish_to_webeasy import BUNDLE_ID, publish_app, read_existing_source, source_base_url


SOURCE_ID = f"{BUNDLE_ID}.source"


def publish(store, ipa, source_url, *, prevent_downgrade=False):
    base_url = source_base_url(source_url)
    original = read_existing_source(store / "source.json")
    if original is None:
        source = {"name": "MyTerm", "identifier": SOURCE_ID, "apps": [], "news": []}
    else:
        source = json.loads(original)
        if source.get("identifier") != SOURCE_ID:
            raise ValueError("This directory already contains a different source.")
    source.update(sourceURL=source_url, iconURL=f"{base_url}/myterm.png")
    store.mkdir(parents=True, exist_ok=True)
    return publish_app(store, ipa, source, original, prevent_downgrade=prevent_downgrade)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store-dir", type=Path, required=True)
    parser.add_argument("--ipa", type=Path, required=True)
    parser.add_argument("--source-url", required=True, help="Full URL including /source.json, as seen by the iPhone")
    args = parser.parse_args()
    try:
        print(publish(args.store_dir, args.ipa, args.source_url))
    except (ValueError, KeyError, OSError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Could not publish MyTerm: {error}\n")
