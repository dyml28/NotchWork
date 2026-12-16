#!/usr/bin/env python3
"""「记忆」的无界面测试（全部用临时目录和演示数据，不碰真实数据）。

1. worktrack mem-*：查重、按主题归组、补场景、旧命令 q-add / q-search 的兼容
2. 桌宠里的记忆（NOTCH_MEMORY_TEST=unit）：查重、撤销、给总管和 bot 的常驻记忆、每晚整合合并记忆和撤销
3. notchctl memory：起一个只开后台入口的桌宠，逐个跑查和改的命令，核对数据文件

用法：先 cd App && swift build，再 python3 tests/test_memory.py
"""
import json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "App/.build/debug/NotchWork")
CLI = os.path.join(ROOT, "worktrack.py")
passed, failed = [], []


def check(name, cond, detail=""):
    (passed if cond else failed).append(name)
    print(("  ✓ " if cond else "  ✗ ") + name + ("" if cond or not detail else "  —— " + str(detail)[:400]))


DEMO = {
    "version": 1, "works": [], "conversations": [], "questions": [], "notes": [],
    "memGroups": [
        {"name": "偏好和规则", "desc": "主人的偏好、习惯和定下的做法", "always": True},
        {"name": "代码合并与分支", "desc": "建 MR、合分支、分支命名"},
        {"name": "Mac 使用问题", "desc": "macOS 系统层面的问题"},
    ],
    "memories": [
        {"id": "m00000000001", "group": "偏好和规则", "text": "示例工程合代码用 sit 分支", "from": "演示", "createdAt": "2026-01-01T10:00:00+08:00"},
        {"id": "m00000000002", "group": "代码合并与分支", "text": "示例仓库合 release 的源分支用 hotfix_<人>_<说明>_<日期> 命名", "from": "演示", "createdAt": "2026-01-01T10:00:00+08:00"},
        {"id": "m00000000003", "group": "Mac 使用问题", "text": "截图选区用 Command+Shift+4", "from": "演示", "createdAt": "2026-01-01T10:00:00+08:00"},
        {"id": "m00000000004", "group": "Mac 使用问题", "text": "截图时按空格可以切到截整个窗口", "from": "演示", "createdAt": "2026-01-02T10:00:00+08:00"},
    ],
    "memLog": [],
}


def make_home(tag):
    t = tempfile.mkdtemp(prefix=f"nw166-test-{tag}-", dir="/tmp")
    json.dump(DEMO, open(os.path.join(t, "data.json"), "w"), ensure_ascii=False, indent=1)
    os.makedirs(os.path.join(t, "bin"))
    shutil.copy2(os.path.join(ROOT, "notchctl"), os.path.join(t, "bin/notchctl"))
    os.makedirs(os.path.join(t, "assistant"))
    shutil.copytree(os.path.join(ROOT, "assistant/helpers"), os.path.join(t, "assistant/helpers"))
    shutil.copytree(os.path.join(ROOT, "assistant/caps"), os.path.join(t, "assistant/caps"))
    cl = os.path.join(t, "checklist.md")
    open(cl, "w").write("# 待测试清单\n\n## 待测试\n\n## 已测完\n")
    return t, cl


def wt(home, *a):
    return subprocess.run([sys.executable, CLI, *a], capture_output=True, text=True, env={**os.environ, "NOTCH_HOME": home})


def data(home):
    return json.load(open(os.path.join(home, "data.json")))


def test_worktrack():
    print("\n[worktrack 记忆命令]")
    home, _ = make_home("wt")
    try:
        r = wt(home, "mem-search", "sit")
        check("mem-search 找到相关的", r.returncode == 0 and "m00000000001" in r.stdout and "偏好和规则" in r.stdout, r.stdout + r.stderr)
        r = wt(home, "q-search", "截图")
        check("旧命令 q-search 还能用（查的是记忆）", r.returncode == 0 and "Command+Shift+4" in r.stdout, r.stdout)
        r = wt(home, "mem-add", "--group", "偏好和规则", "--text", "示例工程合代码用 sit 分支。")
        check("相近的旧记忆存在时不新增，报出那一条", r.returncode != 0 and "m00000000001" in r.stderr and len(data(home)["memories"]) == 4, r.stderr)
        r = wt(home, "mem-add", "--group", "没有这组", "--text", "某个全新的结论")
        check("没有的分组被拒，列出已有分组", r.returncode != 0 and "代码合并与分支" in r.stderr, r.stderr)
        r = wt(home, "mem-add", "--group", "待归类", "--text", "某个全新的结论", "--new-group", "--desc", "x")
        check("不建「待归类」", r.returncode != 0 and "杂物" in r.stderr, r.stderr)
        r = wt(home, "mem-add", "--group", "Mac 使用", "--text", "某个全新的结论", "--new-group", "--desc", "x")
        check("和已有分组太像被拒", r.returncode != 0 and "Mac 使用问题" in r.stderr, r.stderr)
        r = wt(home, "mem-add", "--group", "mac 使用问题", "--text", "访达里 Command+Shift+. 显示隐藏文件", "--source", "测试")
        d = data(home)
        check("分组名忽略大小写对上，正常新增", r.returncode == 0 and d["memories"][0]["group"] == "Mac 使用问题" and d["memories"][0]["from"] == "测试", r.stdout + r.stderr)
        check("新增记了一笔改动（可撤销）", d["memLog"][0]["kind"] == "add" and d["memLog"][0]["after"] == [d["memories"][0]["id"]])
        r = wt(home, "mem-update", "--id", "m00000000001", "--text", "示例工程平常合代码用 sit 分支；特殊情况会合 patch", "--scene", "特殊需求要直接上补丁时")
        m = next(x for x in data(home)["memories"] if x["id"] == "m00000000001")
        check("一次例外补成场景，不覆盖常规做法", r.returncode == 0 and m["text"].startswith("示例工程平常合代码用 sit") and m["scene"] == "特殊需求要直接上补丁时", r.stderr)
        check("改动前的样子记下了", data(home)["memLog"][0]["before"][0]["text"] == "示例工程合代码用 sit 分支")
        r = wt(home, "mem-update", "--id", "m00000000001", "--scene", "-")
        check("--scene - 去掉场景", "scene" not in next(x for x in data(home)["memories"] if x["id"] == "m00000000001"))
        r = wt(home, "q-add", "--q", "怎么查端口占用？", "--a", "lsof -i :端口号")
        check("旧命令 q-add 不给分组就不写，提示改用 mem-add", r.returncode != 0 and "mem-add" in r.stderr, r.stderr)
        r = wt(home, "q-add", "--q", "怎么查端口占用？", "--a", "lsof -i :端口号", "--group", "Mac 使用问题")
        check("旧命令 q-add 给了分组就按记忆写", r.returncode == 0 and data(home)["memories"][0]["text"] == "怎么查端口占用：lsof -i :端口号", r.stderr)
        r = wt(home, "mem-groups")
        check("mem-groups 列出分组和条数", "偏好和规则" in r.stdout and "每次都带上" in r.stdout and "条" in r.stdout, r.stdout)
        r = wt(home, "mem-delete", "--id", "m00000000003")
        check("mem-delete 删掉", r.returncode == 0 and not any(x["id"] == "m00000000003" for x in data(home)["memories"]))
    finally:
        shutil.rmtree(home, ignore_errors=True)


def test_app_unit():
    print("\n[桌宠里的记忆：查重、撤销、常驻记忆、每晚整合]")
    home, cl = make_home("unit")
    try:
        e = {**os.environ, "NOTCH_HOME": home, "NOTCH_CHECKLIST": cl, "NOTCH_MEMORY_TEST": "unit"}
        r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=120)
        for l in r.stdout.splitlines():
            if l.startswith("[PASS] "):
                check(l[7:], True)
            elif l.startswith("[FAIL] "):
                check(l[7:], False)
        check("桌宠记忆测试跑完", r.returncode == 0, r.stdout[-600:] + r.stderr[-300:])
    finally:
        shutil.rmtree(home, ignore_errors=True)


def ctl(home, *args):
    r = subprocess.run([os.path.join(home, "bin/notchctl"), "--home", home] + list(args), capture_output=True, text=True, timeout=60)
    try:
        return json.loads(r.stdout)
    except ValueError:
        return {"ok": False, "error": {"message": r.stdout[:200] + r.stderr[:200]}}


def test_hub():
    print("\n[notchctl memory]")
    home, cl = make_home("hub")
    e = {**os.environ, "NOTCH_HOME": home, "NOTCH_CHECKLIST": cl, "NOTCH_HUB_ONLY": "1"}
    log = open(os.path.join(home, "hub.log"), "w")
    p = subprocess.Popen([EXE], env=e, stdout=log, stderr=subprocess.STDOUT)
    try:
        for _ in range(100):
            if os.path.exists(os.path.join(home, "hub/hub.sock")):
                break
            time.sleep(0.1)
        time.sleep(0.3)
        j = ctl(home, "memory", "groups")
        g = {x["name"]: x for x in j.get("result", {}).get("groups", [])}
        check("memory groups 列出分组、条数、是否每次都带上", j.get("ok") and g["Mac 使用问题"]["count"] == 2 and g["偏好和规则"]["always"] is True, j)
        j = ctl(home, "memory", "search", "--q", "截图 窗口")
        ms = j.get("result", {}).get("memories", [])
        check("memory search 按命中词数排序", j.get("ok") and ms and ms[0]["id"] == "m00000000004", j)
        j = ctl(home, "memory", "list", "--group", "代码合并与分支")
        check("memory list --group", j.get("ok") and j["result"]["matched"] == 1, j)
        j = ctl(home, "memory", "add", "--group", "偏好和规则", "--text", "示例工程合代码用 sit 分支")
        check("重复的不新增，报出相近的那条", not j.get("ok") and "m00000000001" in j["error"]["message"], j)
        j = ctl(home, "memory", "add", "--group", "代码合并与分支", "--text", "示例仓库的 MR 标题要带需求编号", "--from", "测试")
        mid = j.get("result", {}).get("memory", {}).get("id", "")
        undo = j.get("result", {}).get("undo", "")
        check("memory add 新增，返回撤销编号", j.get("ok") and mid and undo, j)
        check("数据文件里有这条（和备忘、对话同一个文件）", any(x["id"] == mid for x in data(home)["memories"]))
        j = ctl(home, "memory", "update", "--id", "m00000000001", "--scene", "平常；特殊需求合 patch")
        check("memory update 补场景", j.get("ok") and j["result"]["memory"]["scene"] == "平常；特殊需求合 patch", j)
        j = ctl(home, "memory", "update", "--id", "m00000000001", "--scene")
        check("memory update --scene 不给值就去掉场景", j.get("ok") and j["result"]["memory"]["scene"] == "", j)
        j = ctl(home, "memory", "undo", "--id", undo)
        check("memory undo 撤销新增", j.get("ok") and not any(x["id"] == mid for x in data(home)["memories"]), j)
        r = wt(home, "mem-add", "--group", "Mac 使用问题", "--text", "强制退出应用用 Command+Option+Esc")
        j = ctl(home, "memory", "search", "--q", "强制退出")
        check("worktrack 写的，桌宠马上能查到", r.returncode == 0 and j.get("ok") and j["result"]["matched"] == 1, (r.stderr, j))
        j = ctl(home, "memory", "delete", "--id", "m00000000002")
        check("memory delete", j.get("ok") and not any(x["id"] == "m00000000002" for x in data(home)["memories"]), j)
        j = ctl(home, "bot", "list")
        bots = {x["key"]: x for x in j.get("result", {}).get("bots", [])}
        check("内置的记忆 bot 在名单里，能力是 memory", "memory" in bots and bots["memory"]["caps"] == ["memory"], j)
    finally:
        p.terminate()
        try:
            p.wait(5)
        except subprocess.TimeoutExpired:
            p.kill()
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    if not os.path.exists(EXE):
        sys.exit("先 cd App && swift build")
    test_worktrack()
    test_app_unit()
    test_hub()
    print(f"\n通过 {len(passed)} 项，失败 {len(failed)} 项")
    sys.exit(1 if failed else 0)
