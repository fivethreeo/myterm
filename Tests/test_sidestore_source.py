from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
from threading import Thread
import unittest
from urllib.error import HTTPError
from urllib.request import urlopen
import zipfile

from scripts.make_sidestore_source import SOURCE_ID, publish
from scripts.publish_to_webeasy import BUNDLE_ID, ICON
from scripts.serve_sidestore_source import SourceHandler


class StandaloneSourceTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)
        self.store = self.folder / "store"
        self.ipa = self.folder / "MyTerm.ipa"

    def build(self, number):
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/MyTerm.app/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": BUNDLE_ID,
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": number,
                "MinimumOSVersion": "17.0",
            }))

    def test_create_update_and_serve_source(self):
        handler = partial(SourceHandler, directory=self.store)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            thread = Thread(target=server.serve_forever)
            thread.start()
            try:
                root = f"http://127.0.0.1:{server.server_port}"
                for build in ("1", "2"):
                    self.build(build)
                    url = publish(self.store, self.ipa, f"{root}/source.json")
                    with urlopen(url, timeout=3) as response:
                        self.assertEqual(response.headers.get_content_type(), "application/json")
                        self.assertEqual(response.headers["Cache-Control"], "no-cache")
                        catalog = json.load(response)
                    self.assertEqual(catalog["identifier"], SOURCE_ID)
                    self.assertEqual(catalog["sourceURL"], url)
                    app, = catalog["apps"]
                    version, = app["versions"]
                    self.assertEqual(version["buildVersion"], build)
                    with urlopen(version["downloadURL"], timeout=3) as response:
                        self.assertEqual(response.read(), self.ipa.read_bytes())
                    with urlopen(app["iconURL"], timeout=3) as response:
                        self.assertEqual(response.read(), ICON.read_bytes())
                (self.store / "notes.txt").write_text("not part of the source")
                (self.store / "MyTerm-ios-1.0-3.ipa").symlink_to(self.ipa)
                for path in ("/", "/notes.txt", "/MyTerm-ios-1.0-3.ipa"):
                    with self.assertRaises(HTTPError) as error:
                        urlopen(root + path, timeout=3)
                    self.assertEqual(error.exception.code, 404)
                    error.exception.close()
            finally:
                server.shutdown()
                thread.join(timeout=3)

    def test_refuses_to_replace_other_catalog(self):
        self.build("1")
        self.store.mkdir()
        catalog = self.store / "source.json"
        original = b'{"identifier":"some.other.source"}'
        catalog.write_bytes(original)
        with self.assertRaisesRegex(ValueError, "different source"):
            publish(self.store, self.ipa, "http://127.0.0.1:8000/source.json")
        self.assertEqual(catalog.read_bytes(), original)
        self.assertFalse((self.store / "myterm.png").exists())
