"""Exercise the pin updater against a local remote with no network access."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

UPDATER = Path(__file__).resolve().parents[1] / "python/private/update_pins.py"


class GitPinsTest(unittest.TestCase):
    def test_refresh(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            lock = root / "pins.json"

            def git(*args):
                return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

            def update(*branches):
                return subprocess.run(
                    [sys.executable, UPDATER, str(root), lock.name, json.dumps(branches)],
                    env={**os.environ, "BUILD_WORKSPACE_DIRECTORY": directory},
                    capture_output=True,
                    text=True,
                )

            git("init", "--quiet", "--initial-branch=3.13")
            commit = [
                "-c", "user.name=Test",
                "-c", "user.email=test@example.org",
                "commit", "--allow-empty", "--no-gpg-sign", "-m",
            ]
            git(*commit, "first")
            first = git("rev-parse", "HEAD")
            git("branch", "release/3.14")
            update("release/3.14", "3.13").check_returncode()
            self.assertEqual(json.loads(lock.read_text()), {"3.13": first, "release/3.14": first})

            git(*commit, "second")
            second = git("rev-parse", "HEAD")
            before = lock.read_bytes()
            result = update("3.13", "3.14")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("refs/heads/3.14", result.stderr)
            self.assertEqual(lock.read_bytes(), before)

            update("3.13", "release/3.14").check_returncode()
            self.assertEqual(json.loads(lock.read_text()), {"3.13": second, "release/3.14": first})
            self.assertIn("up to date", update("3.13", "release/3.14").stdout)


if __name__ == "__main__":
    unittest.main()
