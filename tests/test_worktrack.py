"""分组兜底的小测试：python3 tests/test_worktrack.py （用临时数据目录，不碰真实数据）"""
import json, os, subprocess, sys, tempfile, unittest

CLI = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "worktrack.py")
OLD = {"version": 1, "works": [{"name": n, "createdAt": "x"} for n in ("个人工作台桌宠App", "示例项目 demo-web", "Mac 使用问题")],
       "conversations": [], "questions": []}


class T(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp()
        json.dump(OLD, open(self.home + "/data.json", "w"), ensure_ascii=False)  # 旧数据：没有 desc / aliases
        self.run_cli("work-set", "--name", "个人工作台桌宠App", "--desc", "桌宠 NotchWork", "--alias", "NotchWork", "--alias", "桌宠")
        self.run_cli("work-set", "--name", "示例项目 demo-web", "--desc", "示例项目", "--alias", "demo-web")
        self.run_cli("work-set", "--name", "Mac 使用问题", "--desc", "电脑使用")

    def run_cli(self, *a):
        return subprocess.run([sys.executable, CLI, *a], capture_output=True, text=True, env={**os.environ, "NOTCH_HOME": self.home})

    def up(self, sess, work, *extra):
        return self.run_cli("upsert", "--tool", "T", "--session", sess, "--work", work, "--title", "t", *extra)

    def data(self):
        return json.load(open(self.home + "/data.json"))

    def test_alias_maps_to_official_name(self):
        for n in ("桌宠 NotchWork 迭代", "notchwork", " 桌宠 ", "NOTCH-WORK"):
            pass
        r = self.up("a", "notchwork"); self.assertEqual(r.returncode, 0, r.stderr); self.assertIn("个人工作台桌宠App", r.stdout)
        r = self.up("b", "Demo-Web"); self.assertEqual(r.returncode, 0); self.assertIn("示例项目 demo-web", r.stdout)

    def test_unknown_name_needs_new_work_and_desc(self):
        r = self.up("a", "周报整理"); self.assertNotEqual(r.returncode, 0); self.assertIn("Mac 使用问题", r.stderr)
        r = self.up("a", "周报整理", "--new-work"); self.assertNotEqual(r.returncode, 0)
        r = self.up("a", "周报整理", "--new-work", "--desc", "写周报"); self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.data()["works"][-1]["desc"], "写周报")

    def test_lookalike_blocked(self):
        for n, to in (("桌宠 NotchWork 迭代", "个人工作台桌宠App"), ("NotchWork 弹窗加大", "个人工作台桌宠App"),
                      ("示例项目 demo-web 平台", "示例项目 demo-web"), ("demo web 排查", "示例项目 demo-web"),
                      ("Mac 软件安装", "Mac 使用问题")):
            r = self.up("x", n, "--new-work", "--desc", "d")
            self.assertNotEqual(r.returncode, 0, n); self.assertIn(to, r.stderr, n)

    def test_different_not_blocked(self):
        for n in ("Docker 部署问题", "周报整理", "云之家机器人"):
            r = self.up("y" + n, n, "--new-work", "--desc", "d"); self.assertEqual(r.returncode, 0, n + r.stderr)
        r = self.up("z", "示例项目 demo-web"); self.assertEqual(r.returncode, 0)

    def test_merge_remembers_alias(self):
        self.up("a", "Mac 使用问题"); self.up("b", "周报整理", "--new-work", "--desc", "周报")
        self.assertEqual(self.run_cli("work-merge", "--from", "周报整理", "--to", "Mac 使用问题").returncode, 0)
        d = self.data(); self.assertNotIn("周报整理", [w["name"] for w in d["works"]])
        self.assertEqual({c["work"] for c in d["conversations"]}, {"Mac 使用问题"})
        r = self.up("c", "周报整理"); self.assertEqual(r.returncode, 0); self.assertIn("Mac 使用问题", r.stdout)

    def test_locked_stays(self):
        self.up("a", "Mac 使用问题")
        d = self.data(); d["conversations"][0]["workLocked"] = True; json.dump(d, open(self.home + "/data.json", "w"), ensure_ascii=False)
        r = self.up("a", "随便什么名字"); self.assertEqual(r.returncode, 0)
        self.assertEqual(self.data()["conversations"][0]["work"], "Mac 使用问题")

    def test_works_output(self):
        out = self.run_cli("works").stdout
        self.assertIn("同类事不管哪个项目都归一组", out.splitlines()[0]); self.assertIn("说明：桌宠 NotchWork", out); self.assertIn("别名：NotchWork、桌宠", out)


if __name__ == "__main__":
    unittest.main()
