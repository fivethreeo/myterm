import json
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest
import zipfile

from scripts.publish_to_webeasy import BUNDLE_ID, ICON, publish


class PublishTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)
        self.catalog = self.folder / "source.json"
        self.original = {
            "identifier": "no.webeasy.store",
            "sourceURL": "http://192.168.1.2:4173/host/store/source.json",
            "apps": [{"bundleIdentifier": "no.webeasy.app", "name": "Webeasy"},
                     {"bundleIdentifier": "com.burakgon.openscreens", "name": "OpenScreens"}],
            "news": ["unchanged"],
        }
        self.catalog.write_text(json.dumps(self.original))
        self.ipa = self.folder / "build.ipa"

    def build(self, number, bundle=BUNDLE_ID, share=False):
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr("Payload/MyTerm.app/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": bundle,
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": number,
                "MinimumOSVersion": "17.0",
            }))
            if share:
                archive.writestr(
                    "Payload/MyTerm.app/PlugIns/MyTermShare.appex/Info.plist",
                    plistlib.dumps({"NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"}}),
                )

    def test_publishes_and_updates_only_myterm(self):
        for build in ("1", "2"):
            self.build(build)
            self.assertEqual(publish(self.folder, self.ipa), self.original["sourceURL"])
            source = json.loads(self.catalog.read_bytes())
            self.assertEqual(source["apps"][:-1], self.original["apps"])
            self.assertEqual(source["news"], self.original["news"])
            myterm = source["apps"][-1]
            self.assertEqual(myterm["bundleIdentifier"], BUNDLE_ID)
            version, = myterm["versions"]
            self.assertEqual(version["buildVersion"], build)
            self.assertEqual(version["size"], self.ipa.stat().st_size)
            download = self.folder / version["downloadURL"].rsplit("/", 1)[-1]
            self.assertEqual(download.read_bytes(), self.ipa.read_bytes())
        self.assertEqual((self.folder / "myterm.png").read_bytes(), ICON.read_bytes())
        self.assertTrue((self.folder / "MyTerm-ios-1.0-1.ipa").is_file())

    def test_lists_app_group_when_the_share_extension_is_present(self):
        self.build("1", share=True)
        publish(self.folder, self.ipa)
        app = json.loads(self.catalog.read_bytes())["apps"][-1]
        self.assertEqual(app["appPermissions"]["entitlements"], ["com.apple.security.application-groups"])

    def test_wrong_bundle_leaves_catalog_untouched(self):
        self.build("1", bundle="no.webeasy.app")
        before = self.catalog.read_bytes()
        with self.assertRaisesRegex(ValueError, "does not contain the MyTerm bundle"):
            publish(self.folder, self.ipa)
        self.assertEqual(self.catalog.read_bytes(), before)
        self.assertFalse((self.folder / "myterm.png").exists())
