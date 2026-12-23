import datetime as dt
import json
import os
import shutil
import time
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import code_report as report


class CodeReportTests(unittest.TestCase):
    def test_worktrees_and_branches(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            repo = root / "repo"
            repo.mkdir()
            def git(*args):
                return subprocess.check_output(["git", "-C", str(repo), *args])
            git("init", "-q", "-b", "main")
            git("config", "user.name", "Tester")
            git("config", "user.email", "test@example.com")
            git("config", "commit.gpgsign", "false")
            git("commit", "-q", "--allow-empty", "-m", "published")
            git("update-ref", "refs/remotes/origin/main", "HEAD")
            git("commit", "-q", "--allow-empty", "-m", "pending")
            day = dt.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
            git("commit", "-q", "--allow-empty", "--author=Other <other@example.com>", "-m", "other author")
            daily = report.collect_daily({1: (repo, "repo"), 2: (repo, "clone")}, day, [])
            self.assertEqual(sorted(r["title"] for r in daily), ["pending", "published"])
            git("worktree", "add", "-q", "-b", "other", str(root / "second"))
            for tree in (repo, root / "second"):
                (tree / "new file").write_text("test")
            git("add", "new file")
            warnings = []
            rows, repos, trees = report.local(report.discover([root, repo], warnings), warnings)
            self.assertEqual((len(repos), trees, warnings), (1, 2, []))
            self.assertEqual(sorted(x["title"] for x in report.dedup(rows * 2)),
                             ["new file", "new file", "other author", "pending"])

    def test_cloud_failure_and_daily_replace(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(report, "HOME", Path(tmp)), \
                patch.object(report, "cloud", side_effect=lambda *_: iter(())):
            folder = Path(tmp) / "code-reports"
            folder.mkdir()
            (folder / "roots.json").write_text("[]")
            report.main()
            def offline(*args):
                raise OSError("offline")
                yield
            report.cloud.side_effect = offline
            report.main()
            files = list(folder.glob("????-??-??.json"))
            self.assertEqual(len(files), 1)
            self.assertEqual(len(json.loads(files[0].read_text())["warnings"]), 4)

    @unittest.skipUnless(os.environ.get("NOTCH_TEST_EXE"), "set NOTCH_TEST_EXE for Hub integration")
    def test_feature_query(self):
        import test_hub as hub
        with tempfile.TemporaryDirectory(dir="/tmp") as home:
            folder = Path(home) / "code-reports"
            folder.mkdir()
            (Path(home) / "bin").mkdir()
            shutil.copy2(Path(report.__file__).with_name("notchctl"), Path(home) / "bin")
            rows, hints = [], []
            day = "2026-12-21"
            for kind, project, stamp in [("merged", "ios", day+"T12:00:00"),
                                        ("merged", "web", day+"T11:00:00"),
                                        ("ahead", "web", "2026-12-20T11:00:00")]:
                rows.append(dict(kind=kind, repo=project, time=stamp, branch="dev", title="export", ref="abc"))
                hints.append(dict(kind=kind, project=project, branch="dev", subject="export"))
            rows[0].update(branch="dev → release/ios", url="https://git.kingdee.com/a/ios/-/merge_requests/7", ref="!7")
            hints[0]["branch"] = rows[0]["branch"]
            rows[1].update(targetBranch="main", url="https://github.com/a/web/pull/2", ref="#2")
            raw = dict(date=day, updated=day, repositories=2, trees=2, warnings=[], rows=rows)
            index = dict(hints=hints, labels={str(i): ["一键导出日报"] for i in range(3)})
            (folder / (day+".json")).write_text(json.dumps(raw))
            (folder / (day+".features.json")).write_text(json.dumps(index))
            proc = subprocess.Popen([os.environ["NOTCH_TEST_EXE"]],
                                    env=dict(hub.env_for(home), NOTCH_HUB_ONLY="1"))
            try:
                for _ in range(100):
                    if (Path(home) / "hub/hub.sock").exists():
                        break
                    time.sleep(0.1)
                today = hub.res(hub.ctl(home, "code", "list", "--today"))
                self.assertEqual(today["counts"], {"merged": 1})
                self.assertEqual(today["total"], 1)
                self.assertEqual(today["rows"][0]["title"], "一键导出日报")
                requests = today["rows"][0]["requests"]
                self.assertEqual({r["ref"]: r["targetBranch"] for r in requests},
                                 {"!7": "release/ios", "#2": "main"})
                self.assertNotIn("dev", json.dumps(requests))
                all_days = hub.res(hub.ctl(home, "code", "list", "--q", "导出"))
                self.assertEqual(all_days["total"], 1)
                self.assertEqual(all_days["counts"], {"merged": 1, "ahead": 1})
                self.assertEqual(hub.res(hub.ctl(home, "code", "list", "--kind", "dirty"))["total"], 0)
                self.assertTrue(today["complete"])
                # Simulate an interrupted job and a reordered snapshot.
                index["labels"] = {"0": ["一键导出日报"]}
                (folder / (day+".features.json")).write_text(json.dumps(index))
                raw["rows"].reverse()
                raw["commits"] = [dict(rows[0], kind="commit")]
                (folder / (day+".json")).write_text(json.dumps(raw))
                partial = hub.res(hub.ctl(home, "code", "list", "--today"))
                self.assertFalse(partial["complete"])
                self.assertEqual(partial["rows"][0]["projects"], ["ios"])
                self.assertEqual(partial["commitCount"], 1)
                (folder / (day+".features.json")).unlink()
                self.assertFalse(hub.res(hub.ctl(home, "code", "list"))["complete"])
                self.assertEqual(hub.res(hub.ctl(home, "code", "raw", "--today"))["total"], 2)
                self.assertEqual(hub.res(hub.ctl(home, "code", "raw", "--kind", "commit"))["total"], 1)
            finally:
                proc.terminate()
                proc.wait(timeout=10)

    def test_github_target(self):
        day = dt.datetime(2026, 12, 21)
        pr = dict(html_url="https://github.com/a/web/pull/2", number=2,
                  updated_at="2026-12-21T08:00:00Z", title="export")
        search = json.dumps(dict(incomplete_results=False, items=[pr]))
        for result, expected in [("main\n", "main"), (subprocess.CalledProcessError(1, "gh"), None)]:
            with patch.object(report, "run", side_effect=["user", search, result]) as run:
                row, = report.cloud("github.com", False, day)
                self.assertEqual(row["targetBranch"], expected)
                self.assertEqual(run.call_args.args[-3:], ("repos/a/web/pulls/2", "--jq", ".base.ref"))

    def test_merge_and_local_day(self):
        day = dt.datetime(2026, 12, 21)
        mr = dict(iid=7, web_url="https://git.kingdee.com/team/app/-/merge_requests/7",
                  source_branch="dev", target_branch="main", title="example",
                  merged_at=day.astimezone(dt.timezone.utc).isoformat())
        old = dict(mr, iid=6, merged_at=(day - dt.timedelta(seconds=1)).astimezone().isoformat())
        with patch.object(report, "run", return_value=json.dumps([mr, old])):
            merged = list(report.cloud(report.HOST, True, day))
        self.assertEqual(len(merged), 1)
        self.assertEqual(merged[0]["targetBranch"], "main")
        self.assertEqual(report.dedup(merged + [dict(merged[0], kind="open")]), merged)
        self.assertEqual(report.identity("git@git.kingdee.com:team/app.git", ""), merged[0]["repo"])
        self.assertEqual(report.identity("https://user:secret@git.kingdee.com/team/app.git", ""), merged[0]["repo"])


if __name__ == "__main__":
    unittest.main()
