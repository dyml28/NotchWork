#!/usr/bin/env python3
"""workitems.py：桌宠「工作项」页签的查询脚本。只读 Linky，不改任何东西。

用法：
  workitems.py collect --out <目录> [--linky <linky 路径>] [--fake]
  workitems.py launch --code <编号> [--ws <工作区 id>] [--out <目录>] [--dry-run]
  workitems.py progress --task <任务 id> [--code <编号>]

做的事（全部用本机 linky 命令行，只读）：
  1. 查两遍：处理人是我的、创建人是我的（所有能看到的工作区，含个人工作区），按工作项去重，标「我处理」「我提的」。
  2. 去掉已经结束的：状态分类是「完成」（发布完成、已完成、验证通过、确认不处理、已失效……）或状态是「已取消」。
  3. 每条再查：详情（字段里的各个时间、描述摘要、关联、产物）、流转记录、评论、关联的 Build 任务。
  4. 压成一份「事实」写进 <目录>/facts.json，交给工作项 bot 判断进度。进展写在 <目录>/progress.txt。
--fake：不连 Linky，写一份演示用的通用示例（测试和截图用）。

launch 是「一键执行」：给这条工作项建 Build 任务（已经挂着没做完的任务就直接用它），再让本机 Build 执行，
  这是唯一会写 Linky 的命令。第一次执行要指定智能体团队：先看 linky build options，没有就用主人以前跑过的
  Build 任务用的团队（从 <目录>/facts.json 里找）。--dry-run 只做只读的查询，把要跑的写命令列出来，不真建不真跑。
progress 查一个 Build 任务现在到哪个阶段了（只读）。
launch / progress 的 stdout 是一行 JSON。

退出码：0 成功；4 Linky 没登录；1 其它错误。失败时 stdout 是 {"error": "原因"}。
"""
import json, os, re, shutil, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

TYPES = "requirement,user_story,bug,task"
TYPE_NAMES = {"requirement": "需求", "user_story": "用户故事", "bug": "缺陷", "task": "任务"}
EXPORT_TIMEOUT = 420
CALL_TIMEOUT = 60
# 页面和导出文件里不用的时间字段（创建、修改时间单独给）
SKIP_DATES = {"gf_createtime", "gf_modifytime"}


class Fail(Exception):
    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.code = code


def find_linky(given):
    for p in [given, os.environ.get("LINKY_BIN"), os.path.expanduser("~/.linky/bin/linky"), shutil.which("linky")]:
        if p and os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    raise Fail("本机没找到 linky 命令行（~/.linky/bin/linky）：先装好 Linky 命令行并登录")


def app_url():
    """Linky 网页地址：只读 linky 配置里的 app_url 一项"""
    try:
        c = json.load(open(os.path.expanduser("~/.linky/config.json")))
        u = c.get("app_url") or c.get("server_url") or ""
    except (OSError, ValueError):
        u = ""
    return (u or "https://linky.kingdee.com").rstrip("/")


class Progress:
    def __init__(self, out):
        self.path = os.path.join(out, "progress.txt")

    def say(self, text):
        """几个线程同时写：各用各的临时文件，写不成就算了（进展只是给人看的）"""
        tmp = "%s.%d.%d.tmp" % (self.path, os.getpid(), threading.get_ident())
        try:
            with open(tmp, "w") as f:
                f.write(text)
            os.replace(tmp, self.path)
        except OSError:
            pass


def last_error(stderr):
    """linky 失败时 stderr 最后一行是结构化错误"""
    for line in reversed((stderr or "").strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                e = json.loads(line).get("error") or {}
                return e.get("code", ""), e.get("message", "") or line
            except ValueError:
                pass
    tail = (stderr or "").strip().splitlines()
    return "", tail[-1] if tail else ""


def login_problem(code, msg, rc):
    return rc == 4 or "login" in (code or "").lower() or "unauthor" in (code or "").lower() or "登录" in (msg or "")


def run_json(linky, args, timeout=CALL_TIMEOUT, why="桌宠工作项页签同步（只读）"):
    r = subprocess.run([linky] + args + ["--user-prompt", why], capture_output=True, text=True, timeout=timeout)
    if r.returncode not in (0, 3):
        code, msg = last_error(r.stderr)
        if login_problem(code, msg, r.returncode):
            raise Fail("Linky 没登录或登录过期：在终端跑一次 linky login 再同步", 4)
        raise Fail(msg or "linky %s 失败（退出码 %d）" % (" ".join(args[:2]), r.returncode))
    try:
        return json.loads(r.stdout)
    except ValueError:
        raise Fail("linky %s 的输出看不懂" % " ".join(args[:2]))


def export(linky, flt, out):
    """后台跑一次导出，返回进程"""
    args = [linky, "issue", "export", "--type", TYPES, "--all-visible", "--include-personal",
            "--filter", flt, "--omit-rich-text", "--out-dir", out, "--force", "--user-prompt", "桌宠工作项页签同步（只读）"]
    return subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def wait_export(p, what):
    try:
        so, se = p.communicate(timeout=EXPORT_TIMEOUT)
    except subprocess.TimeoutExpired:
        p.kill()
        raise Fail("查「%s」超过 %d 分钟没查完" % (what, EXPORT_TIMEOUT // 60))
    if p.returncode != 0:
        code, msg = last_error(se)
        if login_problem(code, msg, p.returncode):
            raise Fail("Linky 没登录或登录过期：在终端跑一次 linky login 再同步", 4)
        raise Fail("查「%s」失败：%s" % (what, msg or "退出码 %d" % p.returncode))
    try:
        summary = json.loads(so.strip().splitlines()[-1])
    except (ValueError, IndexError):
        summary = {}
    if summary and not summary.get("complete", True):
        raise Fail("查「%s」没查全（Linky 返回不完整），稍后再同步一次" % what)


def read_rows(d):
    rows = []
    for t in TYPES.split(","):
        p = os.path.join(d, t + ".jsonl")
        if os.path.exists(p):
            for line in open(p):
                line = line.strip()
                if line:
                    rows.append(json.loads(line))
    return rows


def finished(status):
    return (status or {}).get("category") == "done" or (status or {}).get("key") == "cancelled"


def clip(s, n):
    s = re.sub(r"<[^>]+>", "", s or "")
    s = re.sub(r"\s+", " ", s).strip()
    return s if len(s) <= n else s[:n] + "…"


def day(s):
    return (s or "")[:16].replace("T", " ")


def details(linky, row):
    """一条工作项的详细事实；某一块查不到就记进 warnings，其余照常"""
    code = row["code"]
    f = {"warnings": []}
    try:
        s = run_json(linky, ["issue", "show", row["id"], "--workspace-id", row["workspace"]["id"], "--output", "json"])
        f["typeName"] = s.get("type_name") or ""
        f["desc"] = clip((s.get("description") or {}).get("excerpt", ""), 600)
        dates = []
        for x in s.get("fields") or []:
            if x.get("field_type") in ("date", "datetime") and x.get("value") and x.get("key") not in SKIP_DATES:
                dates.append("%s %s" % (x.get("name"), day(str(x.get("value")))))
        f["dates"] = dates[:12]
        rel = s.get("relations") or {}
        rl = []
        if rel.get("parent"):
            p = rel["parent"]
            rl.append("父：%s %s（%s）" % (p.get("code", ""), clip(p.get("title", ""), 30), p.get("status_label", "")))
        for k, label in (("children", "子"), ("related", "关联")):
            for x in (rel.get(k) or [])[:8]:
                rl.append("%s：%s %s（%s·%s）" % (label, x.get("code", ""), clip(x.get("title", ""), 30), x.get("type_name", ""), x.get("status_label", "")))
        f["relations"] = rl
        f["artifacts"] = [a.get("name", "") for a in ((s.get("artifacts") or {}).get("items") or [])][:8]
        ccount = (s.get("comments") or {}).get("count") or 0
    except Fail as e:
        if e.code == 4:
            raise
        f["warnings"].append("详情没查到：" + str(e)[:120])
        ccount = 0
    try:
        t = run_json(linky, ["issue", "transitions", row["id"], "--workspace-id", row["workspace"]["id"], "--output", "json"])
        tl = []
        for x in (t.get("items") or [])[-10:]:
            fr = (x.get("from_status") or {}).get("name") or "新建"
            to = (x.get("to_status") or {}).get("name") or ""
            who = (x.get("operator") or {}).get("name") or ""
            c = clip(x.get("comment", ""), 80)
            tl.append("%s %s→%s %s%s" % (day(x.get("created_at")), fr, to, who, "：" + c if c else ""))
        f["transitions"] = tl
    except Fail as e:
        if e.code == 4:
            raise
        f["warnings"].append("流转记录没查到：" + str(e)[:120])
    if ccount:
        try:
            cs = run_json(linky, ["issue", "comment", "list", row["id"], "--workspace-id", row["workspace"]["id"], "--output", "json"])
            items = cs if isinstance(cs, list) else (cs.get("items") or cs.get("comments") or [])
            f["comments"] = ["%s %s" % (day(c.get("created_at")), clip(c.get("content", ""), 220)) for c in items[-5:]]
        except Fail as e:
            if e.code == 4:
                raise
            f["warnings"].append("评论没查到：" + str(e)[:120])
    try:
        b = run_json(linky, ["build", "task", "list", "--issue", code, "--json"])
        bl = []
        for x in (b.get("tasks") or [])[:5]:
            bl.append("%s %s（%s/%s）%s" % (x.get("build_issue_code") or "", clip(x.get("title", ""), 30), x.get("status") or "", x.get("state") or "",
                                           ("结束：" + str(x.get("end_reason") or day(x.get("ended_at")))) if x.get("ended_at") else ""))
        f["build"] = bl
    except Fail as e:
        if e.code == 4:
            raise
        f["warnings"].append("Build 任务没查到：" + str(e)[:120])
    if not f["warnings"]:
        f.pop("warnings")
    return f


def base(row, roles, url):
    ws = row.get("workspace") or {}
    return {
        "id": row["id"], "code": row["code"], "title": row.get("title", ""),
        "type": row.get("type", ""), "typeName": TYPE_NAMES.get(row.get("type", ""), row.get("type", "")),
        "workspace": ws.get("name", ""), "workspaceId": ws.get("id", ""),
        "status": (row.get("status") or {}).get("name", ""), "statusCategory": (row.get("status") or {}).get("category", ""),
        "mine": "a" in roles, "created": "c" in roles,
        "assignee": (row.get("assignee") or {}).get("name", ""), "creator": (row.get("creator") or {}).get("name", ""),
        "createdAt": day(row.get("created_at")), "updatedAt": day(row.get("updated_at")),
        "url": "%s/ui/issues/%s?wsId=%s" % (url, row["id"], ws.get("id", "")),
    }


def collect(out, linky_path):
    prog = Progress(out)
    linky = find_linky(linky_path)
    url = app_url()
    tmp = tempfile.mkdtemp(prefix="exp-", dir=out)
    try:
        prog.say("正在查 Linky：处理人是我的、我提的（大约 1 分钟）")
        pa = export(linky, "assignee_id:current_user", os.path.join(tmp, "a"))
        pc = export(linky, "gf_creator:current_user", os.path.join(tmp, "c"))
        wait_export(pa, "处理人是我的")
        wait_export(pc, "我提的")
        merged = {}
        for d, flag in (("a", "a"), ("c", "c")):
            for r in read_rows(os.path.join(tmp, d)):
                merged.setdefault(r["id"], (r, set()))[1].add(flag)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    kept, excluded = [], {}
    for r, roles in merged.values():
        if finished(r.get("status")):
            n = (r.get("status") or {}).get("name", "")
            excluded[n] = excluded.get(n, 0) + 1
        else:
            kept.append((r, roles))
    kept.sort(key=lambda x: x[0].get("updated_at") or "", reverse=True)
    items = []
    done = [0]

    def one(x):
        r, roles = x
        it = base(r, roles, url)
        it.update(details(linky, r))
        done[0] += 1
        prog.say("正在查每条的流转、评论和 Build 任务（%d/%d）" % (done[0], len(kept)))
        return it

    prog.say("正在查每条的流转、评论和 Build 任务（0/%d）" % len(kept))
    with ThreadPoolExecutor(6) as ex:
        items = list(ex.map(one, kept))
    return {
        "syncedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "total": len(merged), "excluded": excluded, "items": items,
        "notes": ["没查代码：linky 命令行没有查 DevContext codegraph 的命令，进度只按 Linky 里的记录判断"],
    }


def fake():
    now = time.strftime("%Y-%m-%d %H:%M")
    def it(code, title, typ, st, cat, mine, created, **kw):
        d = {"id": "demo-" + code, "code": code, "title": title, "type": typ, "typeName": TYPE_NAMES[typ], "workspace": "示例工作区", "workspaceId": "demo-ws",
             "status": st, "statusCategory": cat, "mine": mine, "created": created, "assignee": "我" if mine else "同事", "creator": "我" if created else "同事",
             "createdAt": "2026-12-01 10:00", "updatedAt": now, "url": "https://linky.example.com/ui/issues/demo-" + code, "desc": "示例描述",
             "dates": [], "relations": [], "artifacts": [], "transitions": [], "build": []}
        d.update(kw)
        return d
    return {"syncedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "total": 5, "excluded": {"发布完成": 1}, "notes": ["演示数据"], "items": [
        it("US-2026-000101", "导出报表支持按月份筛选", "user_story", "提测完成", "in_progress", True, True,
           dates=["提测完成时间 2026-12-10 18:00"], transitions=["2026-12-05 10:00 计划→开发进行中 我", "2026-12-10 18:00 开发进行中→提测完成 我"],
           comments=["2026-12-10 18:01 已合入 feature_sit，提交 1a2b3c4"]),
        it("US-2026-000102", "登录页加记住账号", "user_story", "开发进行中", "in_progress", True, False,
           transitions=["2026-12-12 09:00 计划→开发进行中 我"], build=["T1000001 登录页加记住账号（running/executing）"]),
        it("BG-2026-000201", "保存时偶发提示网络错误", "bug", "待处理", "initial", False, True),
        it("RQ-2026-000301", "首页加待办卡片", "requirement", "开发中", "in_progress", True, True,
           relations=["关联：US-2026-000101 导出报表支持按月份筛选（用户故事·提测完成）"]),
        it("BG-2026-000202", "列表滚动到底不再加载", "bug", "修复完成", "in_progress", True, False,
           comments=["2026-12-11 15:00 【处理意见】已修复并推送 feature_dev"]),
    ]}


# ---------- 一键执行：建 Build 任务并让本机 Build 执行 ----------
STAGE_NAMES = {"requirements": "需求", "design": "设计", "test-design": "测试设计", "implementation": "开发",
               "deployment": "部署", "test-execution": "测试", "knowledge-archive": "归档"}
STAGE_STATES = {"completed": "已完成", "running": "进行中", "in_progress": "进行中", "executing": "进行中", "started": "进行中",
                "pending": "待开始", "ready": "待开始", "created": "待开始", "blocked": "卡住了", "failed": "失败",
                "cancelled": "已取消", "waiting_review": "等审核", "reviewing": "审核中", "submitted": "已提交"}
LAUNCH_WHY = "桌宠工作项页签：主人点了一键执行"


def open_task(linky, code):
    """这条工作项挂着的、还没结束的 Build 任务（没有就 None）"""
    b = run_json(linky, ["build", "task", "list", "--issue", code, "--json"], why=LAUNCH_WHY)
    live = [t for t in (b.get("tasks") or []) if not t.get("ended_at")]
    cur = b.get("active_build_issue_id") or b.get("current_build_issue_id")
    for t in live:
        if t.get("build_issue_id") == cur or t.get("task_id") == cur:
            return t
    return live[0] if live else None


def progress_of(linky, task, code=None):
    args = ["build", "task", "progress", task, "--json"] + (["--issue", code] if code else [])
    return run_json(linky, args, why=LAUNCH_WHY)


def summarize(p):
    """进度压成一句：现在在哪个阶段、什么状态"""
    t = p.get("task") or {}
    stages = ((p.get("plan") or {}).get("stages") or [])
    if not stages:
        return {"text": "还没开始执行（%s）" % STAGE_STATES.get(t.get("status", ""), t.get("status", "") or "未知"), "plan": False, "team": (p.get("team") or {}).get("teamId", "")}
    names = ["、".join(STAGE_NAMES.get(x, x) for x in (s.get("stageIds") or [])) for s in stages]
    sts = [s.get("status", "") for s in stages]
    i = next((k for k, v in enumerate(sts) if v != "completed"), None)
    if i is None:
        text = "全部 %d 个阶段已完成" % len(stages)
    else:
        text = "第 %d/%d 阶段「%s」%s" % (i + 1, len(stages), names[i], STAGE_STATES.get(sts[i], sts[i] or "未知"))
    if t.get("status") == "blocked" and "卡住" not in text:
        text += "（任务卡住了，到 Linky 里看原因）"
    return {"text": text, "plan": True, "team": (p.get("team") or {}).get("teamId", "")}


def find_team(linky, ws, out):
    """第一次执行要指定智能体团队：先看 Build 能选的，再看主人以前跑过的任务用的哪个"""
    args = ["build", "options", "--json"] + (["--workspace-id", ws] if ws else [])
    try:
        o = run_json(linky, args, why=LAUNCH_WHY)
        teams = ((o.get("task") or {}).get("expert_teams") or {}).get("items") or []
        for x in teams:
            tid = x.get("id") or x.get("team_id") or x.get("teamId") or x.get("expert_team_id")
            if tid:
                return tid, "Build 能选的智能体团队"
    except Fail as e:
        if e.code == 4:
            raise
    try:
        facts = json.load(open(os.path.join(out, "facts.json")))
    except (OSError, ValueError):
        facts = {}
    tried = 0
    for it in facts.get("items") or []:
        for b in it.get("build") or []:
            m = re.match(r"(T\d+)", b or "")
            if not m or tried >= 4:
                continue
            tried += 1
            try:
                tid = (progress_of(linky, m.group(1), it["code"]).get("team") or {}).get("teamId")
            except Fail as e:
                if e.code == 4:
                    raise
                continue
            if tid:
                return tid, "以前跑过的 Build 任务用的团队"
    return None, ""


def launch(code, ws, out, dry):
    linky = find_linky(None)
    plan = []
    t = open_task(linky, code)
    if t:
        task = t.get("build_issue_code") or t.get("task_id")
        plan.append("用这条工作项上还没做完的 Build 任务 %s" % (t.get("build_issue_code") or task))
    else:
        args = ["build", "task", "create", "--issue", code, "--json"]
        plan.append("linky " + " ".join(args))
        if dry:
            task = None
        else:
            run_json(linky, args, timeout=120, why=LAUNCH_WHY)
            t = open_task(linky, code)
            if not t:
                raise Fail("Build 任务建了，但没查到新任务，到 Linky 里看一下")
            task = t.get("build_issue_code") or t.get("task_id")
    has_plan = False
    if task:
        has_plan = summarize(progress_of(linky, task, code))["plan"]
    team, src = (None, "")
    if not has_plan:
        team, src = find_team(linky, ws, out)
    run = ["build", "task", "run", task or "<新建的任务>", "--issue", code, "--wait", "--timeout", "90s", "--json"] + (["--team", team] if team else [])
    plan.append("linky " + " ".join(run))
    if dry:
        return {"ok": True, "dryRun": True, "commands": plan, "task": (t or {}).get("build_issue_code", ""), "team": team or "", "teamFrom": src}
    if not has_plan and not team:
        raise Fail("第一次执行要选智能体团队，但 Build 里没有能选的团队，也没找到以前用过的：先在 Linky 网页里给这条建一次任务")
    r = run_json(linky, run, timeout=150, why=LAUNCH_WHY)
    started = (r.get("status") or r.get("state") or "") if isinstance(r, dict) else ""
    try:
        prog = summarize(progress_of(linky, task, code))["text"]
    except Fail:
        prog = ""
    return {"ok": True, "task": task, "started": started, "progress": prog, "commands": plan}


def progress_cmd(task, code):
    linky = find_linky(None)
    return {"ok": True, "progress": summarize(progress_of(linky, task, code))["text"]}


def opt(argv, k):
    return argv[argv.index(k) + 1] if k in argv and argv.index(k) + 1 < len(argv) else None


def main(argv):
    if len(argv) >= 2 and argv[1] in ("launch", "progress"):
        try:
            if argv[1] == "launch":
                if not opt(argv, "--code"):
                    print(__doc__); return 2
                o = launch(opt(argv, "--code"), opt(argv, "--ws"), opt(argv, "--out") or ".", "--dry-run" in argv)
            else:
                if not opt(argv, "--task"):
                    print(__doc__); return 2
                o = progress_cmd(opt(argv, "--task"), opt(argv, "--code"))
        except Fail as e:
            print(json.dumps({"error": str(e)}, ensure_ascii=False)); return e.code
        except subprocess.TimeoutExpired:
            print(json.dumps({"error": "linky 命令超时没回应，稍后再试"}, ensure_ascii=False)); return 1
        except Exception as e:
            print(json.dumps({"error": "脚本出错：%s" % e}, ensure_ascii=False)); return 1
        print(json.dumps(o, ensure_ascii=False))
        return 0
    if len(argv) < 2 or argv[1] != "collect" or "--out" not in argv:
        print(__doc__)
        return 2
    out = argv[argv.index("--out") + 1]
    linky = argv[argv.index("--linky") + 1] if "--linky" in argv else None
    os.makedirs(out, exist_ok=True)
    try:
        facts = fake() if ("--fake" in argv or os.environ.get("NOTCH_WORKITEMS_FAKE") == "1") else collect(out, linky)
    except Fail as e:
        print(json.dumps({"error": str(e)}, ensure_ascii=False))
        return e.code
    except subprocess.TimeoutExpired:
        print(json.dumps({"error": "linky 命令超时没回应，稍后再同步一次"}, ensure_ascii=False))
        return 1
    except Exception as e:  # 兜底：把原因交回去显示在页签上
        print(json.dumps({"error": "查询脚本出错：%s" % e}, ensure_ascii=False))
        return 1
    p = os.path.join(out, "facts.json")
    with open(p + ".tmp", "w") as f:
        json.dump(facts, f, ensure_ascii=False, indent=1)
    os.replace(p + ".tmp", p)
    print(json.dumps({"ok": True, "items": len(facts["items"]), "total": facts["total"]}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
