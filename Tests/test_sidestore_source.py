from contextlib import ExitStack
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import plistlib
from subprocess import CalledProcessError, CompletedProcess
from tempfile import TemporaryDirectory
from threading import Thread
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.request import urlopen
import zipfile

from scripts.make_sidestore_source import SOURCE_ID, publish
from scripts.publish_ipa import ARTIFACT, main as publish_ipa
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

    def test_builds_locally_and_refuses_older_github_artifact(self):
        source_url = "http://127.0.0.1:8000/source.json"
        args = ["--store-dir", str(self.store), "--source-url", source_url]
        self.build("10")
        with patch("scripts.publish_ipa.build_local", return_value=self.ipa) as build:
            publish_ipa(args + ["--build-number", "10"])
            build.assert_called_once_with("10")
        catalog = self.store / "source.json"
        before = catalog.read_bytes()
        self.build("9")

        def download(command, *, check):
            self.assertTrue(check)
            self.assertEqual(command[1:4], ["run", "download", "123"])
            self.assertIn(ARTIFACT, command)
            destination = command[command.index("--dir") + 1]
            (destination / "MyTerm.ipa").write_bytes(self.ipa.read_bytes())

        with ExitStack() as stack:
            stack.enter_context(patch("scripts.publish_ipa.shutil.which", return_value="gh"))
            runs = stack.enter_context(patch("scripts.publish_ipa.subprocess.check_output",
                                             return_value='[{"databaseId": 123}]'))
            stack.enter_context(patch("scripts.publish_ipa.subprocess.run", side_effect=download))
            stderr = stack.enter_context(patch("sys.stderr"))
            result = stack.enter_context(self.assertRaises(SystemExit))
            publish_ipa(args + ["--github", "latest"])
        self.assertEqual(result.exception.code, 1)
        self.assertIn("--status", runs.call_args.args[0])
        self.assertIn("newer MyTerm IPA", "".join(call.args[0] for call in stderr.write.call_args_list))
        self.assertEqual(catalog.read_bytes(), before)

    def test_waits_for_dispatched_run_and_publishes_only_on_success(self):
        source_url = "http://127.0.0.1:8000/source.json"
        args = ["--store-dir", str(self.store), "--source-url", source_url, "--github"]
        self.build("11")
        for succeeds in (False, True):
            with self.subTest(succeeds=succeeds), ExitStack() as stack:
                dispatch = stack.enter_context(patch(
                    "scripts.publish_ipa.subprocess.check_output",
                    return_value='{"workflow_run_id": 456, "html_url": "https://github.com/actions/runs/456"}',
                ))
                stack.enter_context(patch("scripts.publish_ipa.shutil.which", return_value="gh"))
                stack.enter_context(patch("scripts.publish_ipa.time.sleep"))
                probes = 0

                def run(command, *, check=False, capture_output=False, text=False):
                    nonlocal probes
                    if command[2] == "view":
                        self.assertTrue(capture_output and text)
                        probes += 1
                        if probes == 1:
                            return CompletedProcess(command, 1, "", "HTTP 404: Not Found")
                        return CompletedProcess(command, 0, '{"status":"queued"}', "")
                    self.assertTrue(check)
                    if command[2] == "watch":
                        self.assertIn("--exit-status", command)
                        if not succeeds:
                            raise CalledProcessError(1, command)
                    else:
                        destination = command[command.index("--dir") + 1]
                        (destination / "MyTerm.ipa").write_bytes(self.ipa.read_bytes())

                commands = stack.enter_context(patch("scripts.publish_ipa.subprocess.run", side_effect=run))
                if not succeeds:
                    stack.enter_context(patch("sys.stderr"))
                    stack.enter_context(self.assertRaises(SystemExit))
                publish_ipa(args)
            dispatch.assert_called_once()
            self.assertTrue(dispatch.call_args.args[0][2].endswith("/build-ios.yml/dispatches"))
            expected = [["run", "view", "456"]] * 2 + [["run", "watch", "456"]]
            if succeeds:
                expected.append(["run", "download", "456"])
            self.assertEqual([call.args[0][1:4] for call in commands.call_args_list], expected)
            self.assertEqual((self.store / "source.json").exists(), succeeds)
        catalog = json.loads((self.store / "source.json").read_bytes())
        self.assertEqual(catalog["apps"][0]["versions"][0]["buildVersion"], "11")
