#!/usr/bin/env python3
"""Serve a MyTerm source and its assets from a local directory."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
from urllib.parse import urlsplit


ASSET = re.compile(r"(?:source\.json|myterm\.png|MyTerm-ios-[0-9.]+-[0-9.]+\.ipa)\Z")


class SourceHandler(SimpleHTTPRequestHandler):
    extensions_map = {**SimpleHTTPRequestHandler.extensions_map,
                      ".ipa": "application/octet-stream", ".json": "application/json"}

    def send_head(self):
        try:
            asset = urlsplit(self.path).path.removeprefix("/")
        except ValueError:
            asset = ""
        path = Path(self.directory) / asset
        if not ASSET.fullmatch(asset) or path.is_symlink() or not path.is_file():
            self.send_error(404)
            return None
        return super().send_head()

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store-dir", type=Path, required=True)
    parser.add_argument("--bind", default="127.0.0.1", help="IPv4 address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8000)
    args = parser.parse_args()
    store = args.store_dir.resolve()
    if not (store / "source.json").is_file() or (store / "source.json").is_symlink():
        parser.error("The store must contain a source.json file. Run make_sidestore_source.py first.")
    handler = partial(SourceHandler, directory=store)
    try:
        with ThreadingHTTPServer((args.bind, args.port), handler) as server:
            print(f"Serving {store} at http://{args.bind}:{server.server_port}/source.json", flush=True)
            server.serve_forever()
    except KeyboardInterrupt:
        pass
    except (OverflowError, OSError) as error:
        parser.exit(1, f"Could not serve the source: {error}\n")
