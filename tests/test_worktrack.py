"""验证退役命令不能再登记对话或修改全局规则。"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CLI = Path(__file__).resolve().parents[1] / "worktrack.py"


class WorktrackTest(unittest.TestCase):
    def test_retired_commands(self):
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, NOTCH_HOME=home)
            for cmd in ("works", "work-set", "work-merge", "upsert", "new-id", "done",
                        "rules-status", "install-rules"):
                with self.subTest(command=cmd):
                    result = subprocess.run([sys.executable, CLI, cmd], env=env,
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode, 2)
                    self.assertIn("invalid choice", result.stderr)
            self.assertFalse(list(Path(home).iterdir()))


if __name__ == "__main__":
    unittest.main()
