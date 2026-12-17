from base64 import b64decode
import os
from pathlib import Path
import pty
import select
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "myterm-send"


class MyTermSendTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)

    def send(self, filename, tmux=False):
        env = dict(os.environ, TMUX="test" if tmux else "", TMUX_PANE="")
        return subprocess.run(
            [sys.executable, SCRIPT, "--", filename],
            cwd=self.folder, env=env, capture_output=True,
        )

    def test_sends_absolute_path_not_file_bytes(self):
        file = self.folder / "résumé with spaces.pdf"
        file.write_bytes(b"not in terminal output")
        for tmux in (False, True):
            with self.subTest(tmux=tmux):
                result = self.send(file.name, tmux=tmux)
                self.assertEqual(result.returncode, 0, result.stderr)
                prefix = b"\x1bPtmux;\x1b\x1b]7777;" if tmux else b"\x1b]7777;"
                suffix = b"\x07\x1b\\" if tmux else b"\x07"
                self.assertTrue(result.stdout.startswith(prefix))
                self.assertTrue(result.stdout.endswith(suffix))
                self.assertEqual(
                    b64decode(result.stdout[len(prefix):-len(suffix)], validate=True).decode(),
                    str(file.resolve()),
                )

    def test_refuses_missing_files_directories_and_control_characters(self):
        (self.folder / "line\nbreak").touch()
        for name in (".", "missing", "line\nbreak"):
            with self.subTest(name=name):
                result = self.send(name)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")

    def test_delivers_to_current_or_explicit_pane_instead_of_captured_stdout(self):
        file = self.folder / "report.pdf"
        file.touch()
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        tmux = self.folder / "tmux"
        tmux.write_text(
            '#!/bin/sh\n'
            '[ "$*" = "display-message -p -t %7 #{pane_tty}" ] || exit 1\n'
            'printf "%s\\n" "$TEST_TTY"\n'
        )
        tmux.chmod(0o700)
        prefix, suffix = b"\x1bPtmux;\x1b\x1b]7777;", b"\x07\x1b\\"
        env = dict(os.environ, PATH=f"{self.folder}:{os.defpath}", TEST_TTY=os.ttyname(slave))
        for args, tmux_pane in (([], "%7"), (["--pane", "%7"], "%5")):
            with self.subTest(args=args):
                completed = subprocess.run(
                    [sys.executable, SCRIPT, *args, file],
                    env=dict(env, TMUX="test", TMUX_PANE=tmux_pane), capture_output=True, check=True,
                )
                self.assertEqual(completed.stdout, b"")
                self.assertEqual(select.select([master], [], [], 2)[0], [master])
                request = os.read(master, 8192)
                self.assertTrue(request.startswith(prefix))
                self.assertTrue(request.endswith(suffix))
                self.assertEqual(b64decode(request[len(prefix):-len(suffix)]).decode(), str(file.resolve()))
