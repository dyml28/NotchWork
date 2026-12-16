#!/usr/bin/env python3
"""个人工作台：对话登记 / 记忆 命令行。Kiro、灵基里的 AI 按全局规则调用它，刘海 App 读同一个文件。"""
import argparse, fcntl, json, os, re, sys, uuid
from datetime import datetime, timezone

# NOTCH_HOME 可以改数据目录（测试用），不设就是默认位置
HOME = os.environ.get("NOTCH_HOME") or os.path.expanduser("~/Documents/个人工作台")
DATA = os.path.join(HOME, "data.json")
LOCK = os.path.join(HOME, "data.json.lock")


def now():
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def empty():
    return {"version": 1, "works": [], "conversations": [], "questions": [], "memories": [], "memGroups": [], "memLog": []}


class Store:
    def __enter__(self):
        os.makedirs(HOME, exist_ok=True)
        self.lf = open(LOCK, "a")
        fcntl.flock(self.lf, fcntl.LOCK_EX)
        try:
            with open(DATA, encoding="utf-8") as f:
                self.d = json.load(f)
        except FileNotFoundError:
            self.d = empty()
        for k, v in empty().items():
            self.d.setdefault(k, v)
        return self

    def save(self):
        tmp = DATA + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(self.d, f, ensure_ascii=False, indent=2)
        os.replace(tmp, DATA)

    def __exit__(self, *a):
        fcntl.flock(self.lf, fcntl.LOCK_UN)
        self.lf.close()


STAGES = ("design", "todo", "dev", "test", "tested")
STAGE_LABEL = {"design": "设计中", "todo": "待开发", "dev": "开发中", "test": "待测试", "tested": "已测完"}


def conv_key(tool, session):
    return f"{tool}::{session}"


# ---------- 分组：名字、别名、相似判断 ----------

def norm(s):
    """忽略大小写、空格、标点"""
    return re.sub(r"[\W_]+", "", (s or "").lower())


STOP_TOKENS = {"app", "the", "and", "for", "bug", "api", "dev", "test"}


def tokens(s):
    """英文单词（至少 3 个字母），像 notchwork、devops 这种"""
    return {t for t in re.findall(r"[a-z0-9]+", (s or "").lower()) if len(t) >= 3 and t not in STOP_TOKENS}


def bigrams(n):
    return {n[i:i + 2] for i in range(len(n) - 1)} if len(n) >= 2 else {n}


DICE_LIMIT = 0.45


def similarity(name, w):
    """新名字和某个已有分组（名字+别名）有多像。返回 (分数, 原因)；分数 >= 1 就算太像。"""
    n = norm(name)
    best = (0.0, "")
    for label in [w["name"]] + list(w.get("aliases") or []):
        m = norm(label)
        if not n or not m:
            continue
        if min(len(n), len(m)) >= 2 and (n in m or m in n):
            return (3.0, f"和「{label}」重叠")
        if tokens(name) & tokens(label):
            sc = (2.0, f"都有「{sorted(tokens(name) & tokens(label))[0]}」")
            if sc[0] > best[0]:
                best = sc
            continue
        a, b = bigrams(n), bigrams(m)
        dice = 2 * len(a & b) / (len(a) + len(b))
        if dice >= DICE_LIMIT and dice + 1 > best[0]:
            best = (1.0 + dice, f"和「{label}」字面相近")
        elif dice > best[0] and best[0] < 1:
            best = (dice, "")
    return best


def find_work(d, name):
    """名字或别名一致（忽略大小写、空格、标点），返回那一组"""
    n = norm(name)
    if not n:
        return None
    for w in d["works"]:
        if norm(w["name"]) == n or any(norm(x) == n for x in (w.get("aliases") or [])):
            return w
    return None


def closest(d, name, k=3):
    r = sorted(((similarity(name, w), w) for w in d["works"]), key=lambda x: -x[0][0])
    return r[:k]


def fmt_work(w, hint=""):
    al = "、".join(w.get("aliases") or [])
    return f"  - {w['name']}：{w.get('desc') or '（没写说明）'}" + (f"（别名：{al}）" if al else "") + (f"  ← {hint}" if hint else "")


def ensure_work(d, name, desc=""):
    w = next((x for x in d["works"] if x["name"] == name), None)
    if w is None:
        w = {"name": name, "createdAt": now()}
        d["works"].append(w)
    if desc and not w.get("desc"):
        w["desc"] = desc
    return w


def resolve_work(d, name, new_work, desc):
    """AI 登记时给的工作名，落到正式的分组名上；不行就报错退出"""
    w = find_work(d, name)
    if w:
        if desc and not w.get("desc"):
            w["desc"] = desc
        return w["name"]
    near = closest(d, name)
    listing = "\n".join(fmt_work(x, r) for (sc, r), x in near) or "  （还没有分组）"
    if not new_work:
        sys.exit(f"没有叫「{name}」的分组，没有登记。\n"
                 f"按这个对话的内容，改用下面已有的分组之一（用它的正式名字）：\n{listing}\n"
                 f"确实都不合适，再加 --new-work --desc \"<这组管什么>\" 新建。")
    if not desc:
        sys.exit("新建分组必须同时给 --desc \"<这组管什么，一句话>\"，没有登记。")
    for (sc, r), x in near:
        if sc >= 1:
            sys.exit(f"「{name}」和已有分组「{x['name']}」太像了（{r}），没有登记。\n"
                     f"同类事归一组，请改用：--work \"{x['name']}\"。\n{fmt_work(x)}")
    d["works"].append({"name": name, "desc": desc, "aliases": [], "createdAt": now()})
    return name


def merge_work(d, old, to):
    """把 old 合并进 to：对话挪过去，旧名字和它的别名记进 to 的别名"""
    wo = next((x for x in d["works"] if x["name"] == old), None)
    wt = next((x for x in d["works"] if x["name"] == to), None)
    if wt is None or old == to:
        return False
    al = wt.setdefault("aliases", [])
    for x in [old] + list((wo or {}).get("aliases") or []):
        if x != to and norm(x) not in [norm(y) for y in al]:
            al.append(x)
    if wo and not wt.get("desc") and wo.get("desc"):
        wt["desc"] = wo["desc"]
    for c in d["conversations"]:
        if c.get("work") == old:
            c["work"] = to
            c["workLocked"] = True
    d["works"] = [x for x in d["works"] if x["name"] != old]
    return True


def cmd_works(a):
    with Store() as s:
        d = s.d
        names = [w["name"] for w in d["works"]]
        for c in d["conversations"]:
            if c.get("work") and c["work"] not in names:
                names.append(c["work"])
        if not names:
            print("（还没有分组。要新建就加 --new-work --desc \"<这组管什么>\"）")
            return
        print("按这个对话的内容挑一个；同类事不管哪个项目都归一组。")
        for n in names:
            w = next((x for x in d["works"] if x["name"] == n), {"name": n})
            cs = [c for c in d["conversations"] if c.get("work") == n]
            op = [c for c in cs if c["status"] == "open"]
            print(f"- {n}")
            print(f"  说明：{w.get('desc') or '（没写）'}")
            if w.get("aliases"):
                print("  别名：" + "、".join(w["aliases"]))
            if cs:
                print("  例：" + "；".join(c["title"] for c in (op or cs)[:3]))
            else:
                print("  例：（新建，还没有对话）")


def cmd_work_set(a):
    with Store() as s:
        w = next((x for x in s.d["works"] if x["name"] == a.name), None)
        if w is None:
            sys.exit(f"没有叫「{a.name}」的分组")
        if a.desc:
            w["desc"] = a.desc
        al = w.setdefault("aliases", [])
        for x in a.alias:
            if x != w["name"] and norm(x) not in [norm(y) for y in al]:
                al.append(x)
        s.save()
        print("已更新：" + w["name"])


def cmd_work_merge(a):
    with Store() as s:
        if not merge_work(s.d, a.src, a.to):
            sys.exit("合并失败：目标分组不存在，或两个名字一样")
        s.save()
        print(f"已把「{a.src}」合并进「{a.to}」")


def cmd_upsert(a):
    if a.who not in ("me", "ai") or a.size not in ("big", "small"):
        sys.exit("--who 只能是 me/ai，--size 只能是 big/small")
    if a.stage and a.stage not in STAGES:
        sys.exit("--stage 只能是 " + "/".join(STAGES))
    with Store() as s:
        d = s.d
        key = conv_key(a.tool, a.session)
        c = next((x for x in d["conversations"] if x["id"] == key), None)
        locked = bool(c and c.get("workLocked") and c.get("work"))
        # 用户手动挪过的对话，AI 改不回去，也不用再校验名字
        work = c["work"] if locked else resolve_work(d, a.work, a.new_work, a.desc)
        if c is None:
            c = {"id": key, "tool": a.tool, "session": a.session, "createdAt": now(), "workLocked": False}
            d["conversations"].insert(0, c)
        c["work"] = work
        ensure_work(d, work)
        c.update(title=a.title, next=a.next or "", who=a.who, size=a.size, updatedAt=now())
        # 需求阶段：只在这一轮有变化时传，没传就保持原样
        if a.stage:
            if c.get("stage") != a.stage:
                c["stage"], c["stageAt"] = a.stage, now()
        if a.item:
            c["item"] = a.item
        if a.test:
            c["testWhat"] = a.test
        if a.done:
            c["status"], c["doneAt"] = "done", now()
        else:
            c["status"] = "open"
            c.pop("doneAt", None)
            # 被每晚整合收起过的对话又有新动静：说明没做完，去掉「被收起」标记
            for k in ("foldedBy", "foldedWhy", "foldedAt"):
                c.pop(k, None)
        s.save()
        st = STAGE_LABEL.get(c.get("stage", ""), "")
        print(f"已登记：{c['work']} / {c['title']}（{'已结束' if a.done else '进行中'}{'，' + st if st else ''}）")


def cmd_done(a):
    with Store() as s:
        key = conv_key(a.tool, a.session)
        c = next((x for x in s.d["conversations"] if x["id"] == key), None)
        if not c:
            print("没有这个对话的登记")
            return
        c["status"], c["doneAt"], c["updatedAt"] = "done", now(), now()
        s.save()
        print("已结束：" + c["title"])


# ---------- 记忆（取代原来的问题库）：按主题分组，写之前查重，每次改动可撤销（和桌宠里同一套规则） ----------

DUP_LIMIT = 0.55
JUNK = ["待归类", "未分类", "其他", "其它", "杂项", "默认", "临时", "misc", "other"]


def new_id():
    return uuid.uuid4().hex[:12]


def same_thing(a, b):
    """两条记忆像不像（同一件事）"""
    x, y = norm(a), norm(b)
    if not x or not y:
        return False
    if min(len(x), len(y)) >= 8 and (x in y or y in x):
        return True
    p, q = unit_bigrams(a), unit_bigrams(b)
    return bool(p and q) and 2 * len(p & q) / (len(p) + len(q)) >= DUP_LIMIT


def unit_bigrams(s):
    """英文单词、数字整个算一个单位，汉字一个字一个单位，再两两相连（免得 Command、Shift 这种长单词把字面重合度撑高）"""
    u = re.findall(r"[a-z0-9]+|[^\W\d_a-z]", (s or "").lower())
    return {u[i] + "|" + u[i + 1] for i in range(len(u) - 1)} if len(u) >= 2 else set(u)


def mem_groups(d):
    gs = list(d.get("memGroups") or [])
    for m in d.get("memories") or []:
        if not any(g["name"] == m["group"] for g in gs):
            gs.append({"name": m["group"]})
    return gs


def find_group(d, name):
    n = norm(name)
    if not n:
        return None
    for g in mem_groups(d):
        if norm(g["name"]) == n or any(norm(x) == n for x in (g.get("aliases") or [])):
            return g
    return None


def fmt_groups(d):
    gs = mem_groups(d)
    if not gs:
        return "  （还没有分组）"
    return "\n".join(f"  - {g['name']}：{g.get('desc') or '（没写说明）'}" + ("（每次都带上）" if g.get("always") else "")
                     + f"，{sum(1 for m in d.get('memories') or [] if m['group'] == g['name'])} 条" for g in gs)


def resolve_group(d, name, new_group, desc):
    g = find_group(d, name)
    if g:
        return g["name"]
    if not new_group:
        sys.exit(f"没有叫「{name}」的记忆分组，没有写。\n按内容的主题改用下面已有的分组之一：\n{fmt_groups(d)}\n"
                 f"确实都不合适，再加 --new-group --desc \"<这组记什么>\" 新建。")
    if any(norm(x) == norm(name) for x in JUNK):
        sys.exit(f"不建「{name}」这种杂物分组：按主题归到已有分组，或起一个说明主题的名字。")
    if not desc:
        sys.exit("新建分组必须同时给 --desc \"<这组记什么，一句话>\"，没有写。")
    for g in mem_groups(d):
        sc, r = similarity(name, g)
        if sc >= 1:
            sys.exit(f"「{name}」和已有分组「{g['name']}」太像了（{r}），没有写。同类内容归一组，请改用：--group \"{g['name']}\"。")
    d.setdefault("memGroups", []).append({"name": name, "desc": desc, "aliases": [], "createdAt": now()})
    return name


def brief(s, n=60):
    t = " ".join((s or "").split())
    return t[:n] + "…" if len(t) > n else t


def mem_log(d, kind, text, before, after):
    e = {"id": new_id(), "at": now(), "kind": kind, "text": text, "before": before, "after": after}
    d["memLog"] = ([e] + list(d.get("memLog") or []))[:200]


def search_mem(d, kws):
    kws = [k.lower() for k in kws if k.strip()]
    hits = []
    for m in d.get("memories") or []:
        t = (m["group"] + " " + m["text"] + " " + (m.get("scene") or "")).lower()
        n = sum(1 for k in kws if k in t)
        if n:
            hits.append((n, m))
    hits.sort(key=lambda x: -x[0])
    return [m for _, m in hits]


def fmt_mem(m):
    sc = f"\n  适用：{m['scene']}" if m.get("scene") else ""
    body = m["text"].strip().replace("\n", "\n  ")
    return f"- [{m['id']}]（{m['group']}）{body}{sc}"


def cmd_mem_search(a):
    with Store() as s:
        hits = search_mem(s.d, a.keywords)
        if not hits:
            print("记忆里没有相关的")
        for m in hits[:a.limit]:
            print(fmt_mem(m))


def cmd_mem_groups(a):
    with Store() as s:
        print("记忆分组（按主题，同类内容归一组）：")
        print(fmt_groups(s.d))


def add_memory(s, group, text, scene, source, new_group, desc, force):
    d = s.d
    text = (text or "").strip()
    if not text:
        sys.exit("内容是空的，没有写。")
    if not force:
        near = [m for m in d.get("memories") or [] if same_thing(m["text"], text)]
        if near:
            sys.exit("已经有相近的记忆，没有新增。请用 mem-update 改那一条（补充内容或补适用场景）：\n"
                     + "\n".join(fmt_mem(m) for m in near[:3]) + "\n确实是另一件事再加 --force。")
    g = resolve_group(d, group, new_group, desc)
    m = {"id": new_id(), "group": g, "text": text, "createdAt": now()}
    if scene:
        m["scene"] = scene.strip()
    if source:
        m["from"] = source
    d.setdefault("memories", []).insert(0, m)
    mem_log(d, "add", "已记住：" + brief(text), [], [m["id"]])
    s.save()
    print(f"已记住（{g}）：{brief(text, 80)}")


def cmd_mem_add(a):
    with Store() as s:
        add_memory(s, a.group, a.text, a.scene, a.source, a.new_group, a.desc, a.force)


def cmd_mem_update(a):
    with Store() as s:
        d = s.d
        m = next((x for x in d.get("memories") or [] if x["id"] == a.id), None)
        if m is None:
            sys.exit(f"没有编号为 {a.id} 的记忆")
        before = dict(m)
        if a.text is not None:
            if not a.text.strip():
                sys.exit("内容不能改成空的；要去掉这条用 mem-delete")
            m["text"] = a.text.strip()
        if a.scene is not None:
            if a.scene.strip() in ("", "-"):
                m.pop("scene", None)
            else:
                m["scene"] = a.scene.strip()
        if a.group:
            m["group"] = resolve_group(d, a.group, a.new_group, a.desc)
        if m == before:
            print("没有变化")
            return
        m["updatedAt"] = now()
        mem_log(d, "update", "已更新记忆：" + brief(m["text"]), [before], [m["id"]])
        s.save()
        print(f"已更新（{m['group']}）：{brief(m['text'], 80)}")


def cmd_mem_delete(a):
    with Store() as s:
        d = s.d
        m = next((x for x in d.get("memories") or [] if x["id"] == a.id), None)
        if m is None:
            sys.exit(f"没有编号为 {a.id} 的记忆")
        d["memories"] = [x for x in d["memories"] if x["id"] != a.id]
        mem_log(d, "delete", "已删除记忆：" + brief(m["text"]), [m], [])
        s.save()
        print("已删除：" + brief(m["text"], 80))


def cmd_qsearch(a):
    """旧命令，兼容：等于 mem-search"""
    a.limit = 5
    cmd_mem_search(a)


def cmd_qadd(a):
    """旧命令，兼容：要给 --group，写入走和 mem-add 一样的查重和归组"""
    if not a.group:
        with Store() as s:
            sys.exit("问题库已并进记忆，没有写。改用：worktrack mem-add --group \"<分组>\" --text \"<整合过的结论>\"\n"
                     "写之前先 mem-search 看有没有相关的旧记忆（有就 mem-update）。已有分组：\n" + fmt_groups(s.d))
    q = a.q.strip().rstrip("？?")
    with Store() as s:
        add_memory(s, a.group, f"{q}：{a.a.strip()}", "", a.source, False, "", False)


BEGIN = "<!-- 个人工作台-对话跟进 开始 -->"
END = "<!-- 个人工作台-对话跟进 结束 -->"
KIRO_HINT = '直接写 `--session "$KIRO_SESSION_ID"`（Kiro 的环境变量，就是当前对话编号）。'
LINGEE_HINT = "这个对话第一次登记时，先跑 `worktrack new-id` 拿一个编号；之后这个对话里一直用同一个编号（在你之前跑过的命令里能找到）。"
TARGETS = [
    ("Kiro", "~/.kiro/steering/rules.md", KIRO_HINT),
    ("灵基 正式版", "~/.lingeebuild/config/AGENTS.md", LINGEE_HINT),
    ("灵基 Beta", "~/.lingeebuild-beta/config/AGENTS.md", LINGEE_HINT),
    ("灵基 DevOps", "~/.lingeebuild-devops/config/AGENTS.md", LINGEE_HINT),
]


def rule_text(tool, hint):
    tpl = os.path.join(os.path.dirname(os.path.abspath(__file__)), "rule-template.md")
    with open(tpl, encoding="utf-8") as f:
        return f.read().replace("{TOOL}", tool).replace("{SESSION_HINT}", hint).strip("\n")


def cmd_rules_status(a):
    out = []
    for name, path, _ in TARGETS:
        p = os.path.expanduser(path)
        try:
            ok = BEGIN in open(p, encoding="utf-8").read()
        except FileNotFoundError:
            ok = False
        out.append({"name": name, "path": path, "installed": ok, "parentExists": os.path.isdir(os.path.dirname(p))})
    print(json.dumps(out, ensure_ascii=False))


def cmd_install_rules(a):
    for name, path, hint in TARGETS:
        if a.target and a.target != name:
            continue
        p = os.path.expanduser(path)
        if not os.path.isdir(os.path.dirname(p)):
            print(f"跳过 {name}：没有 {os.path.dirname(path)}")
            continue
        try:
            old = open(p, encoding="utf-8").read()
        except FileNotFoundError:
            old = ""
        block = rule_text(name, hint)
        if BEGIN in old and END in old:
            i, j = old.index(BEGIN), old.index(END) + len(END)
            new = old[:i] + block + old[j:]
        else:
            new = old.rstrip("\n") + ("\n\n" if old.strip() else "") + block + "\n"
        with open(p, "w", encoding="utf-8") as f:
            f.write(new)
        print(f"已装好 {name}：{path}")


def main():
    p = argparse.ArgumentParser(prog="worktrack")
    sp = p.add_subparsers(dest="cmd", required=True)
    sp.add_parser("rules-status", help="看各工具有没有装规则").set_defaults(f=cmd_rules_status)
    ir = sp.add_parser("install-rules", help="把规则装进各工具")
    ir.add_argument("--target", default="")
    ir.set_defaults(f=cmd_install_rules)
    sp.add_parser("works", help="列出已有的分组（说明、别名、例子），给 AI 挑选用").set_defaults(f=cmd_works)
    ws = sp.add_parser("work-set", help="改分组说明、加别名")
    ws.add_argument("--name", required=True)
    ws.add_argument("--desc", default="")
    ws.add_argument("--alias", action="append", default=[])
    ws.set_defaults(f=cmd_work_set)
    wm = sp.add_parser("work-merge", help="把一个分组合并进另一个，旧名字记成别名")
    wm.add_argument("--from", dest="src", required=True)
    wm.add_argument("--to", required=True)
    wm.set_defaults(f=cmd_work_merge)
    sp.add_parser("new-id", help="生成一个对话编号").set_defaults(f=lambda a: print(uuid.uuid4().hex[:12]))
    u = sp.add_parser("upsert", help="登记或更新一个对话")
    for k in ("tool", "session", "work", "title"):
        u.add_argument("--" + k, required=True)
    u.add_argument("--next", default="")
    u.add_argument("--who", default="me")
    u.add_argument("--size", default="small")
    u.add_argument("--done", action="store_true")
    u.add_argument("--new-work", action="store_true", help="确实没有合适的分组时，新建一个（要同时给 --desc）")
    u.add_argument("--desc", default="", help="新分组管什么，一句话")
    u.add_argument("--stage", default="", help="design/todo/dev/test/tested")
    u.add_argument("--item", default="", help="这个需求是什么，带编号的一句话")
    u.add_argument("--test", default="", help="要测什么，一句话")
    u.set_defaults(f=cmd_upsert)
    dn = sp.add_parser("done", help="把对话标成已结束")
    dn.add_argument("--tool", required=True)
    dn.add_argument("--session", required=True)
    dn.set_defaults(f=cmd_done)
    ms = sp.add_parser("mem-search", help="按关键词查记忆")
    ms.add_argument("keywords", nargs="+")
    ms.add_argument("--limit", type=int, default=8)
    ms.set_defaults(f=cmd_mem_search)
    sp.add_parser("mem-groups", help="列出记忆分组").set_defaults(f=cmd_mem_groups)
    ma = sp.add_parser("mem-add", help="记一条（先查重，按主题归组）")
    ma.add_argument("--group", required=True)
    ma.add_argument("--text", required=True)
    ma.add_argument("--scene", default="", help="适用场景（例外、特殊情况写在这里）")
    ma.add_argument("--source", default="")
    ma.add_argument("--new-group", action="store_true")
    ma.add_argument("--desc", default="")
    ma.add_argument("--force", action="store_true", help="确实和相近的那条不是一件事")
    ma.set_defaults(f=cmd_mem_add)
    mu = sp.add_parser("mem-update", help="改一条记忆：补充内容、补场景、换分组")
    mu.add_argument("--id", required=True)
    mu.add_argument("--text", default=None, help="新的完整内容")
    mu.add_argument("--scene", default=None, help="适用场景；写 - 去掉")
    mu.add_argument("--group", default="")
    mu.add_argument("--new-group", action="store_true")
    mu.add_argument("--desc", default="")
    mu.set_defaults(f=cmd_mem_update)
    md = sp.add_parser("mem-delete", help="删一条记忆")
    md.add_argument("--id", required=True)
    md.set_defaults(f=cmd_mem_delete)
    qs = sp.add_parser("q-search", help="（旧命令）同 mem-search")
    qs.add_argument("keywords", nargs="+")
    qs.set_defaults(f=cmd_qsearch)
    qa = sp.add_parser("q-add", help="（旧命令）要给 --group，同 mem-add")
    qa.add_argument("--q", required=True)
    qa.add_argument("--a", required=True)
    qa.add_argument("--source", default="")
    qa.add_argument("--group", default="")
    qa.set_defaults(f=cmd_qadd)
    a = p.parse_args()
    a.f(a)


if __name__ == "__main__":
    main()
