#!/usr/bin/env python3
"""Add a MyTerm IPA to an existing locally hosted Webeasy store."""

import argparse
from datetime import datetime, timezone
import ipaddress
import json
from pathlib import Path
import plistlib
import re
import tempfile
from urllib.parse import urlsplit
import zipfile


BUNDLE_ID = "io.github.fivethreeo.myterm"
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){0,2}\Z")
ICON = (Path(__file__).resolve().parents[1]
        / "MyTerm/Assets.xcassets/AppIcon.appiconset/AppIcon.png")


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temporary = Path(handle.name)
        try:
            handle.write(data)
            handle.close()
            temporary.chmod(0o644)
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def source_base_url(source_url):
    url = urlsplit(source_url)
    is_local = False
    if url.scheme == "http" and url.hostname:
        try:
            is_local = ipaddress.ip_address(url.hostname).is_private
        except ValueError:
            is_local = url.hostname == "localhost"
    if ((url.scheme != "https" and not is_local) or not url.hostname or url.username
            or url.password or url.query or url.fragment or not url.path.endswith("/source.json")):
        raise ValueError("Expected an HTTPS or local development source URL.")
    return source_url.removesuffix("/source.json")


def publish_app(store, ipa, source, original, *, prevent_downgrade=False):
    source_path = store / "source.json"
    source_url = source["sourceURL"]
    base_url = source_base_url(source_url)
    ipa_bytes = ipa.read_bytes()
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read("Payload/MyTerm.app/Info.plist"))
        has_native_share = "Payload/MyTerm.app/PlugIns/MyTermShare.appex/Info.plist" in archive.namelist()
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise ValueError("The IPA does not contain the MyTerm bundle.")
    version, build, minimum_os = (info[key] for key in
                                  ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"))
    if not all(isinstance(value, str) and VERSION.fullmatch(value)
               for value in (version, build, minimum_os)):
        raise ValueError("The IPA has invalid version metadata.")

    ipa_name = f"MyTerm-ios-{version}-{build}.ipa"
    icon_name = "myterm.png"
    app = {
        "name": "MyTerm",
        "bundleIdentifier": BUNDLE_ID,
        "developerName": "fivethreeo",
        "subtitle": "A minimal SSH terminal.",
        "localizedDescription": "Connect over SSH using a password or an OpenSSH Ed25519 key. "
                                "Customize the compact, scrollable terminal key bar.",
        "iconURL": f"{base_url}/{icon_name}",
        "category": "utilities",
        "versions": [{
            "version": version,
            "buildVersion": build,
            "date": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "downloadURL": f"{base_url}/{ipa_name}",
            "size": len(ipa_bytes),
            "minOSVersion": minimum_os,
        }],
        "appPermissions": {
            "entitlements": ["com.apple.security.application-groups"] if has_native_share else [],
            "privacy": {key: value for key, value in info.items()
                        if key.endswith("UsageDescription") and isinstance(value, str)},
        },
    }

    apps = source["apps"]
    for index, item in enumerate(apps):
        if item["bundleIdentifier"] == BUNDLE_ID:
            if item.get("versions"):
                current = item["versions"][0]
                if prevent_downgrade and version_order(current) > version_order(app["versions"][0]):
                    raise ValueError(f"The source already has a newer MyTerm IPA (build {current.get('buildVersion', 'unknown')}).")
                if current.get("downloadURL") == app["versions"][0]["downloadURL"]:
                    app["versions"][0]["date"] = current["date"]
            apps[index] = app
            break
    else:
        apps.append(app)

    destination = store / ipa_name
    if destination.exists() and destination.read_bytes() != ipa_bytes:
        raise ValueError("A different IPA already uses this version and build number.")
    icon_bytes = ICON.read_bytes()
    if not destination.exists():
        atomic_write(destination, ipa_bytes)
    atomic_write(store / icon_name, icon_bytes)
    if read_existing_source(source_path) != original:
        raise ValueError("The source changed during publication. Run again to merge the newer source.")
    atomic_write(source_path, (json.dumps(source, indent=2) + "\n").encode())
    return source_url


def version_order(metadata):
    def components(value):
        if not isinstance(value, str) or not VERSION.fullmatch(value):
            return ()
        parts = tuple(map(int, value.split(".")))
        return parts + (0,) * (3 - len(parts))

    return components(metadata.get("version")), components(metadata.get("buildVersion"))


def read_existing_source(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def publish(store, ipa, *, prevent_downgrade=False):
    original = (store / "source.json").read_bytes()
    source = json.loads(original)
    if source.get("identifier") != "no.webeasy.store":
        raise ValueError("This is not a Webeasy source.")
    if not any(item["bundleIdentifier"] == "no.webeasy.app" for item in source["apps"]):
        raise ValueError("The source does not contain Webeasy.")
    return publish_app(store, ipa, source, original, prevent_downgrade=prevent_downgrade)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store-dir", type=Path, required=True)
    parser.add_argument("--ipa", type=Path, required=True)
    args = parser.parse_args()
    try:
        print(publish(args.store_dir, args.ipa))
    except (ValueError, KeyError, OSError, zipfile.BadZipFile) as error:
        parser.exit(1, f"Could not publish MyTerm: {error}\n")
