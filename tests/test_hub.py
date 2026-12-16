#!/usr/bin/env python3
"""桌宠后台入口 + 命令行 notchctl 的无界面测试。

用主人真实数据的副本（复制到临时目录），起一个只开后台入口、不显示小龙的桌宠（NOTCH_HUB_ONLY=1），
然后逐个功能跑读和写的命令。会发到别的 AI 对话的写操作（回复对话、给进行中的会话发消息/停止/授权）
在测试模式下只记进 dryrun 文件，不真发；AI 待办只回答演示事项（NOTCH_FAKE_TODO）。

用法：python3 tests/test_hub.py            跑命令行测试
      python3 tests/test_hub.py --keep     跑完不删临时目录
      python3 tests/test_hub.py --e2e kiro|lingee   再用真实底层跑「助手」页签的两句话（只读一句、写一句）
      python3 tests/test_hub.py --chain kiro|lingee 用真实底层跑一次 bot 叫 bot（对话 bot 叫备忘 bot）
      python3 tests/test_hub.py --runtime kiro|lingee  总管和 bot 各用各的 AI / 模型：总管用这个底层的指定模型，对话 bot 单独用另一个 AI，备忘 bot 选了用不了的退回总管
      python3 tests/test_hub.py --build            真实灵基 Build（只读）：bot 用 Build、总管挑智能体；总管自己用 Build 不指定智能体
      python3 tests/test_hub.py --yzj kiro|lingee   假的云之家 + 真实总管：自己发给自己的一句话交给总管、结果发回、不把发回的当指令
跑命令行测试时也会跑「助手」的无 AI 检查（NOTCH_ASSIST_TEST=unit：bot 名单读取、调用链、授权），
和「工作项」页签的无 AI 检查（NOTCH_WORKITEMS_TEST=unit，演示数据，不连 Linky），
以及云之家自聊入口的无 AI 检查（NOTCH_YZJ_TEST=unit，假的 yzj-cli，不连云之家）。
"""
import hashlib, json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "App/.build/debug/NotchWork")
REAL = os.path.expanduser("~/Documents/个人工作台")
REAL_CHECKLIST = os.path.expanduser("~/Documents/待测试清单.md")

passed, failed = [], []


def check(name, cond, detail=""):
    (passed if cond else failed).append(name)
    print(("  ✓ " if cond else "  ✗ ") + name + ("" if cond or not detail else "  —— " + str(detail)[:400]))


def sha(p):
    try:
        return hashlib.sha256(open(p, "rb").read()).hexdigest()
    except OSError:
        return ""


def make_home():
    t = tempfile.mkdtemp(prefix="nw146-test-", dir="/tmp")
    for f in ["data.json", "topics.json"]:
        if os.path.exists(os.path.join(REAL, f)):
            shutil.copy2(os.path.join(REAL, f), t)
    for d in ["actions"]:
        if os.path.isdir(os.path.join(REAL, d)):
            shutil.copytree(os.path.join(REAL, d), os.path.join(t, d))
    os.makedirs(os.path.join(t, "bin"))
    shutil.copy2(os.path.join(ROOT, "notchctl"), os.path.join(t, "bin/notchctl"))
    shutil.copy2(os.path.join(ROOT, "workitems.py"), os.path.join(t, "bin/workitems.py"))
    os.makedirs(os.path.join(t, "assistant"))
    shutil.copytree(os.path.join(ROOT, "assistant/helpers"), os.path.join(t, "assistant/helpers"))
    shutil.copytree(os.path.join(ROOT, "assistant/caps"), os.path.join(t, "assistant/caps"))
    cl = os.path.join(t, "checklist.md")
    if os.path.exists(REAL_CHECKLIST):
        shutil.copy2(REAL_CHECKLIST, cl)
    # 保证有一条可勾的测试行
    text = open(cl).read() if os.path.exists(cl) else "# 待测试清单\n\n## 待测试\n\n## 已测完\n"
    line = "- [ ] 2026-12-12 NW146TEST 测试用的一行，勾掉看看"
    text = text.replace("## 待测试\n", "## 待测试\n" + line + "\n", 1)
    open(cl, "w").write(text)
    return t, cl


def env_for(home, cl):
    e = dict(os.environ)
    e.update({"NOTCH_HOME": home, "NOTCH_CHECKLIST": cl, "NOTCH_HUB_DRYRUN": os.path.join(home, "dryrun.jsonl"),
              "NOTCH_FAKE_TODO": "1", "NOTCH_TODO_DRYRUN": os.path.join(home, "todo-dryrun.txt")})
    return e


def reset_debug_defaults():
    # 只清调试版自己的记录（NotchWork 这个域），不碰装好的桌宠（com.dyml.notchwork）
    for k in ["aiTodoReplied", "aiTodoDrafts", "aiTodoConfirmed"]:
        subprocess.run(["defaults", "delete", "NotchWork", k], capture_output=True)


def start_hub(home, cl):
    e = env_for(home, cl)
    e["NOTCH_HUB_ONLY"] = "1"
    log = open(os.path.join(home, "hub.log"), "w")
    p = subprocess.Popen([EXE], env=e, stdout=log, stderr=subprocess.STDOUT)
    sock = os.path.join(home, "hub/hub.sock")
    for _ in range(100):
        if os.path.exists(sock):
            break
        time.sleep(0.1)
    time.sleep(0.3)
    return p


def ctl(home, *args, timeout=120):
    r = subprocess.run([os.path.join(home, "bin/notchctl"), "--home", home] + list(args), capture_output=True, text=True, timeout=timeout)
    try:
        j = json.loads(r.stdout)
    except ValueError:
        j = {"ok": False, "error": {"message": "输出不是 JSON：" + r.stdout[:200] + r.stderr[:200]}}
    return j


def ok(j):
    return j.get("ok") is True


def res(j):
    return j.get("result", {})


def err(j):
    return (j.get("error") or {}).get("message", "")


def test_cli(home, cl):
    real_data, real_cl = sha(os.path.join(REAL, "data.json")), sha(REAL_CHECKLIST)
    print("\n[基础]")
    check("ping 通", ok(ctl(home, "ping")) and res(ctl(home, "ping")).get("home") == home)
    # 暗号不对要拒绝
    tok = os.path.join(home, "hub/token")
    good = open(tok).read()
    open(tok, "w").write("0" * 64)
    j = ctl(home, "ping")
    open(tok, "w").write(good)
    check("暗号不对会拒绝", not ok(j) and "暗号" in err(j), j)
    st = os.stat(os.path.join(home, "hub"))
    check("后台入口目录只有自己能进（0700）", (st.st_mode & 0o777) == 0o700, oct(st.st_mode))
    check("暗号文件只有自己能读（0600）", (os.stat(tok).st_mode & 0o777) == 0o600)
    j = ctl(home, "nope", "list")
    check("不认识的功能给出可用列表", not ok(j) and "todo" in err(j), j)
    j = ctl(home, "note", "fly")
    check("不认识的命令给出可用列表", not ok(j) and "add" in err(j), j)

    print("\n[AI 待办]")
    j = ctl(home, "todo", "list", "--refresh", timeout=60)
    items = res(j).get("items", [])
    demo = next((x for x in items if x["id"] == "orca:演示:1"), None)
    check("todo list 能列出（含演示事项）", ok(j) and demo is not None, j)
    if demo:
        check("事项里带问题和选项", len(demo["questions"]) == 2 and demo["questions"][0]["options"][0]["label"] == "先补")
        j = ctl(home, "todo", "answer", "--id", "orca:演示:1", "--answer", "先补", "--index", "1", timeout=60)
        check("只答第一个问题：先记下，不发", ok(j) and res(j).get("sent") is False, j)
        j = ctl(home, "todo", "answer", "--id", "orca:演示:1", "--answer", "已有空间覆盖、异常回滚", timeout=60)
        check("答完剩下的多选题：一起发出", ok(j) and res(j).get("sent") is True, j)
        sent = open(os.path.join(home, "todo-dryrun.txt")).read() if os.path.exists(os.path.join(home, "todo-dryrun.txt")) else ""
        check("合成的回复和界面上一样（两个问题都在）", "先补" in sent and "已有空间覆盖、异常回滚" in sent, sent)
        j = ctl(home, "todo", "list", timeout=60)
        r = res(j)
        d2 = next((x for x in r.get("items", []) if x["id"] == "orca:演示:1"), None)
        check("回复过的事项仍在列表里，标成已回复", d2 is not None and d2.get("replied") is True, j)
        check("计数按「需要你」的事项条数算，回复过的也算", r.get("needsYou") == r.get("count") == len(r.get("items", [])) and r.get("replied", 0) >= 1, r)
        j = ctl(home, "todo", "answer", "--id", "orca:演示:1", "--answer", "再答一次")
        check("回复过再答：不加 --again 会被拦下", not ok(j) and "--again" in err(j), j)
        j = ctl(home, "todo", "answer", "--id", "orca:演示:1", "--answer", "先合并", "--answer", "并发保存", "--again", timeout=60)
        sent2 = open(os.path.join(home, "todo-dryrun.txt")).read()
        check("加 --again 可以再回复一次，覆盖本地记录", ok(j) and res(j).get("sent") is True and "先合并" in sent2
              and res(j)["item"]["questions"][0]["answered"] == "先合并", j)
    real_items = [x for x in items if x["id"] != "orca:演示:1"]
    if real_items:
        j = ctl(home, "todo", "answer", "--id", real_items[0]["id"], "--answer", "不要发")
        check("测试模式下不回答真实事项", not ok(j) and "测试模式" in err(j), j)

    print("\n[备忘]")
    j = ctl(home, "note", "add", "--text", "nw146 测试备忘 第一版")
    nid = res(j).get("note", {}).get("id")
    check("note add 新建", ok(j) and nid, j)
    j = ctl(home, "note", "list", "--q", "nw146 第一版")
    check("note list --q 搜得到（多个词都要包含）", ok(j) and res(j)["matched"] == 1 and res(j)["notes"][0]["id"] == nid, j)
    j = ctl(home, "note", "edit", "--id", nid, "--text", "nw146 测试备忘 改过了")
    check("note edit 修改", ok(j) and res(j)["note"]["text"] == "nw146 测试备忘 改过了", j)
    d = json.load(open(os.path.join(home, "data.json")))
    check("修改写进了测试数据副本", any(n["id"] == nid and n["text"] == "nw146 测试备忘 改过了" for n in d.get("notes", [])))
    j = ctl(home, "note", "delete", "--id", nid)
    check("note delete 删除", ok(j) and res(j)["deleted"] == nid, j)
    j = ctl(home, "note", "list", "--q", "nw146")
    check("删掉后搜不到了", ok(j) and res(j)["matched"] == 0, j)
    check("note add 缺内容会报错", not ok(ctl(home, "note", "add")))

    print("\n[对话 / 待测]")
    j = ctl(home, "conv", "list")
    convs = res(j).get("conversations", [])
    check("conv list 列出进行中的对话", ok(j) and res(j)["open"] == len(convs), j)
    j = ctl(home, "conv", "list", "--waiting")
    check("conv list --waiting 只有等我的", ok(j) and all(c["who"] == "等我" for c in res(j)["conversations"]), j)
    j = ctl(home, "conv", "topics", "--kind", "test")
    check("conv topics 列出主题卡片", ok(j) and "cards" in res(j), j)
    j = ctl(home, "conv", "tests")
    tests = res(j).get("tests", [])
    mine = next((x for x in tests if "NW146TEST" in x["text"]), None)
    check("conv tests 列出待测（含测试行）", ok(j) and mine is not None, j)
    if mine:
        j = ctl(home, "conv", "tested", "--id", mine["id"])
        text = open(cl).read()
        check("conv tested 勾掉：挪到「已测完」并写日期", ok(j) and "- [x] 2026-12-12 NW146TEST" in text and "测完）" in text, j)
    if convs:
        c = convs[-1]
        j = ctl(home, "conv", "end", "--id", c["id"])
        d = json.load(open(os.path.join(home, "data.json")))
        check("conv end 标结束（写进副本）", ok(j) and any(x["id"] == c["id"] and x["status"] == "done" for x in d["conversations"]), j)
    # 回复：找一条能回复的，测试模式下只记 dryrun
    replied = None
    reasons = []
    for c in convs[:-1][:12]:
        j = ctl(home, "conv", "reply", "--id", c["id"], "--text", "nw146 测试回复（不该真发）", timeout=60)
        if ok(j) and res(j).get("dryRun"):
            replied = c; break
        reasons.append(err(j))
    if replied:
        dr = open(os.path.join(home, "dryrun.jsonl")).read()
        check("conv reply 走到了发送这一步（测试模式只记下，没真发）", "nw146 测试回复" in dr)
    else:
        check("conv reply 不能回复时给出原因", all(reasons), reasons[:3])
    j = ctl(home, "conv", "reply", "--id", "000000000000", "--text", "x")
    check("conv reply 对话不存在会报错", not ok(j))

    print("\n[进行中]")
    j = ctl(home, "run", "list", timeout=60)
    sess = res(j).get("sessions", [])
    check("run list 列出在跑的会话", ok(j) and res(j)["count"] == len(sess), j)
    for cmd in [["send", "--text", "x"], ["stop"], ["perms"], ["allow", "--perm", "x"]]:
        j = ctl(home, "run", cmd[0], "--id", "kiro:sess_不存在", *cmd[1:], timeout=60)
        check("run %s：会话不存在时报错" % cmd[0], not ok(j) and "不在跑" in err(j), j)
    kiro = next((s for s in sess if not s["canControl"]), None)
    if kiro:
        j = ctl(home, "run", "send", "--id", kiro["id"], "--text", "x", timeout=60)
        check("run send：Kiro 会话说明只能看", not ok(j) and "只能看" in err(j), j)
        j = ctl(home, "run", "messages", "--id", kiro["id"], timeout=60)
        check("run messages 读主人发过的话", ok(j) and "messages" in res(j), j)
    lg = next((s for s in sess if s["canControl"]), None)
    if lg:
        j = ctl(home, "run", "send", "--id", lg["id"], "--text", "nw146 测试", timeout=60)
        check("run send：灵基会话走到发送这一步（只记 dryrun）", ok(j) and res(j).get("dryRun"), j)
    else:
        print("  · 现在没有在跑的灵基会话，send/stop/allow 的正常路径没法测")

    print("\n[动作]")
    j = ctl(home, "action", "list")
    check("action list 列出动作", ok(j) and isinstance(res(j).get("actions"), list), j)
    j = ctl(home, "action", "create", "--script", "echo nw146-hello-$P_who", "--name", "测试动作146")
    aid = res(j).get("created", {}).get("id")
    check("action create --script 新建脚本动作（自动识别参数）", ok(j) and aid and res(j)["created"]["params"] == ["who"], j)
    j = ctl(home, "action", "run", "--id", aid, "--param", "who=小龙", "--wait", "30", timeout=60)
    run = res(j).get("run", {})
    check("action run 带参数跑完", ok(j) and run.get("status") == "做完了" and "nw146-hello-小龙" in run.get("output", ""), j)
    j = ctl(home, "action", "status", "--run", run.get("runId", "x"))
    check("action status 查结果", ok(j) and res(j)["run"]["runId"] == run.get("runId"), j)
    j = ctl(home, "action", "create", "--ask", "执行 echo nw146-ask", timeout=120)
    aid2 = res(j).get("created", {}).get("id")
    check("action create --ask 一句话新建（规则判断为脚本）", ok(j) and aid2 and res(j)["created"]["mode"] == "直接跑脚本", j)
    for a in [aid, aid2]:
        if a:
            j = ctl(home, "action", "delete", "--id", a)
            check("action delete 删除 " + a, ok(j), j)
    check("删掉后动作文件没了", not os.path.exists(os.path.join(home, "actions", (aid or "x") + ".json")))


    print("\n[没碰真实数据]")
    rd = open(os.path.join(REAL, "data.json")).read()
    check("真实数据里没有测试备忘", "nw146 测试备忘" not in rd)
    check("真实待测清单没变", sha(REAL_CHECKLIST) == real_cl)
    _ = real_data


def e2e(backend):
    """真实底层跑两句话：只读一句、写一句（在测试数据副本上新建一条备忘再删掉）"""
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_ASSIST_TEST"] = backend
    e["NOTCH_ASSIST_PROMPTS"] = "我有几条待测？||帮我记一条备忘：nw146 端到端测试，然后把这条备忘删掉"
    e["NOTCH_ASSIST_SNAP"] = home
    print("\n[助手 · %s] 测试目录 %s" % (backend, home))
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=1800)
    print(r.stdout[-8000:])
    out = r.stdout
    check(backend + "：第一句分派给对话 bot", "bot[conv]" in out, out[-500:])
    check(backend + "：第一句调到了 conv tests", "notchctl conv tests" in out)
    check(backend + "：第二句分派给备忘 bot", "bot[note]" in out)
    check(backend + "：调了 note add 和 note delete", "notchctl note add" in out and "notchctl note delete" in out)
    d = json.load(open(os.path.join(home, "data.json")))
    check(backend + "：测试备忘最后已删掉", not any("nw146 端到端" in n["text"] for n in d.get("notes", [])))
    check(backend + "：没有出确认卡", "确认卡" not in out)
    check(backend + "：总管有汇报", "总管：" in out)
    print("  截图：" + os.path.join(home, "assist-%s.png" % backend))
    return home


def unit():
    """不跑 AI：bot 名单读取、调用链拒绝绕圈和超层数、授权判断、bot ask 令牌校验"""
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_ASSIST_TEST"] = "unit"
    print("\n[助手 · 无 AI 检查]")
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=120)
    print(r.stdout[-6000:])
    check("助手 unit 全部通过", r.returncode == 0 and "全部通过" in r.stdout, r.stdout[-400:] + r.stderr[-400:])
    shutil.rmtree(home, ignore_errors=True)


def workitems_unit():
    """不连 Linky、不跑 AI：工作项页签的同步流程、结论解析、失败原因、notchctl issue（演示数据）"""
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_WORKITEMS_TEST"] = "unit"
    e["NOTCH_WORKITEMS_FAKE"] = "1"
    print("\n[工作项 · 无 AI 检查]")
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=180)
    print(r.stdout[-5000:])
    check("工作项 unit 全部通过", r.returncode == 0 and "全部通过" in r.stdout, r.stdout[-400:] + r.stderr[-400:])
    shutil.rmtree(home, ignore_errors=True)


def yzj(mode):
    """云之家自聊入口：假的 yzj-cli（不连云之家）。unit 用假总管；kiro / lingee 用真总管跑一句"""
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_YZJ_TEST"] = mode
    print("\n[云之家自聊 · %s] 测试目录 %s" % (mode, home))
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=1800 if mode != "unit" else 180)
    print(r.stdout[-8000:])
    check("云之家自聊 %s 全部通过" % mode, r.returncode == 0 and "全部通过" in r.stdout, r.stdout[-400:] + r.stderr[-400:])
    if mode == "unit":
        shutil.rmtree(home, ignore_errors=True)
    return home


def chain(backend):
    """真实底层：总管交给对话 bot，对话 bot 用 bot ask 叫备忘 bot 记一条备忘（在测试数据副本上）"""
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_ASSIST_TEST"] = backend
    e["NOTCH_ASSIST_PROMPTS"] = "数一下我现在有几条待测，记成一条备忘，开头写「nw158 待测数」||我有几条待测？"
    e["NOTCH_ASSIST_SNAP"] = home
    print("\n[助手 · %s · bot 叫 bot] 测试目录 %s" % (backend, home))
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=1800)
    print(r.stdout[-8000:])
    out = r.stdout
    turns = out.split("[assist] ===== ")
    first, second = (turns[1] if len(turns) > 1 else ""), (turns[2] if len(turns) > 2 else "")
    check(backend + "：要别人帮忙时叫了（第一句里有 bot ask）", "notchctl bot ask" in first, first[-600:])
    check(backend + "：自己就能做完的不叫别人（第二句没有 bot ask）", "bot[" in second and "notchctl bot ask" not in second, second[-600:])
    check(backend + "：总管交给对话 bot 或备忘 bot", "bot[conv] " in first or "bot[note] " in first, out[-500:])
    check(backend + "：被叫的 bot 卡片记着是谁叫的", "（被 conv 叫来）" in first or "（被 note 叫来）" in first)
    check(backend + "：bot ask 自动允许、没出确认卡", "确认卡" not in out)
    d = json.load(open(os.path.join(home, "data.json")))
    check(backend + "：备忘确实记上了", any("nw158" in n["text"] for n in d.get("notes", [])))
    check(backend + "：总管有汇报", "总管：" in out)
    print("  截图：" + os.path.join(home, "assist-%s.png" % backend))
    return home


def runtime(backend):
    """真实底层：总管用 backend 的一个指定模型；对话 bot 单独选另一个 AI 的指定模型；备忘 bot 选了用不了的 AI，退回总管并在卡片上说一句"""
    other = "lingee" if backend == "kiro" else "kiro"
    boss_model = {"kiro": "claude-haiku-4.5", "lingee": "fast"}[backend]
    bot_model = {"kiro": "claude-haiku-4.5", "lingee": "fast"}[other]
    home, cl = make_home()
    e = env_for(home, cl)
    e["NOTCH_ASSIST_TEST"] = backend
    e["NOTCH_ASSIST_MODEL"] = boss_model
    e["NOTCH_ASSIST_BOTRT"] = "conv=%s:%s,note=gemini" % (other, bot_model)
    e["NOTCH_ASSIST_PROMPTS"] = "我有几条待测？||记一条备忘：nw165 选模型测试，然后把这条备忘删掉"
    print("\n[助手 · %s · 各用各的 AI 和模型] 测试目录 %s" % (backend, home))
    r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=1800)
    print(r.stdout[-8000:])
    out = r.stdout
    check(backend + "：总管用指定模型回答", "〔%s · %s〕" % (backend, boss_model) in out, out[-500:])
    check(backend + "：对话 bot 用它自己选的 AI 和模型", "bot[conv] done 用 %s · %s（它自己选的）" % (other, bot_model) in out, out[-800:])
    check(backend + "：对话 bot 调到了 conv tests", "notchctl conv tests" in out)
    check(backend + "：备忘 bot 选的用不了，退回总管的 AI 和模型", "bot[note] done 用 %s · %s（跟随总管）" % (backend, boss_model) in out, out[-800:])
    check(backend + "：退回时卡片上有提示", "卡片提示：选的 gemini 现在用不了" in out)
    check(backend + "：没有换不成模型的提示", "换不成模型" not in out)
    d = json.load(open(os.path.join(home, "data.json")))
    check(backend + "：测试备忘最后已删掉", not any("nw165" in n["text"] for n in d.get("notes", [])))
    return home


def build():
    """真实灵基 Build（只读问题）：① 总管用 Kiro、备忘 bot 选 Build，总管替它挑 Build 智能体并写理由；② 总管自己用 Build（不指定智能体 = 第一个已装的）直接回答"""
    out_all = ""
    for boss, botrt, prompt in [("kiro", "note=build", "列出我最近 3 条备忘的开头一句（只看，不要改任何东西）"),
                                ("build", "", "用一句话介绍你自己")]:
        home, cl = make_home()
        e = env_for(home, cl)
        e["NOTCH_ASSIST_TEST"] = boss
        e["NOTCH_ASSIST_BOTRT"] = botrt
        e["NOTCH_ASSIST_PROMPTS"] = prompt
        e["NOTCH_ASSIST_SNAP"] = home
        print("\n[助手 · 总管 %s · %s] 测试目录 %s" % (boss, botrt or "bot 跟随总管", home))
        r = subprocess.run([EXE], env=e, capture_output=True, text=True, timeout=1800)
        print(r.stdout[-6000:])
        out_all += r.stdout
        if boss == "kiro":
            check("Build：备忘 bot 在 Build 上做完", "bot[note] done 用 build" in r.stdout, r.stdout[-800:])
            check("Build：总管替它挑了智能体并写了理由", "Build 智能体：" in r.stdout and "理由：" in r.stdout, r.stdout[-800:])
        else:
            check("Build：总管自己用 Build 直接回答（用默认智能体）", "〔build · 默认 · 智能体" in r.stdout and "出错" not in r.stdout, r.stdout[-800:])
        shutil.rmtree(home, ignore_errors=True)
    return out_all


def main():
    keep = "--keep" in sys.argv
    if "--e2e" in sys.argv:
        b = sys.argv[sys.argv.index("--e2e") + 1]
        e2e(b)
    elif "--chain" in sys.argv:
        chain(sys.argv[sys.argv.index("--chain") + 1])
    elif "--runtime" in sys.argv:
        runtime(sys.argv[sys.argv.index("--runtime") + 1])
    elif "--build" in sys.argv:
        build()
    elif "--yzj" in sys.argv:
        yzj(sys.argv[sys.argv.index("--yzj") + 1])
    else:
        reset_debug_defaults()
        home, cl = make_home()
        print("测试目录：" + home)
        p = start_hub(home, cl)
        try:
            test_cli(home, cl)
            unit()
            workitems_unit()
            yzj("unit")
        finally:
            p.terminate()
            try: p.wait(5)
            except Exception: p.kill()
        if not keep and not failed:
            shutil.rmtree(home, ignore_errors=True)
    print("\n通过 %d 项，失败 %d 项" % (len(passed), len(failed)))
    if failed:
        print("失败：" + "；".join(failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
