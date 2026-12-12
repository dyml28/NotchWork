#!/usr/bin/env python3
"""给「找可固化的流程」准备素材：把历史对话里「我发的话」整理成一份小文件，AI 只读这份文件。
只读：不改 ~/.kiro/sessions，也不改 data.json。
用法：actions_digest.py --out digest.md [--data data.json] [--actions-dir 目录] [--max-sessions 300]
"""
import argparse, collections, glob, json, os, re, sys, time

SKIP_PREFIX = ("You are working inside Orca", "You are responding", "You are a memory", "For this turn",
               "<session_context>", "=== TASK", "【桌宠后台", "[Orca", "────", "[Kiro Crew")
# 系统注入的方括号标签，如 [RUNTIME]、[SESSION CONTEXT -- ...]、[Your SOUL.md ...]
INJECT = re.compile(r"^\[(RUNTIME|CURRENT USER|SESSION|RESOURCES|AGENT SYSTEM|LIVE STEERING|V2 |Your )")


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(c.get("text", "") for c in content if isinstance(c, dict))
    return ""


def clean(t):
    t = re.sub(r"<[^>]{1,40}>", " ", t)          # 去掉 <tag> 之类的包装
    t = re.sub(r"\s+", " ", t).strip()
    return t


def sessions(root, limit):
    files = glob.glob(os.path.join(root, "*", "sess_*", "messages.jsonl"))
    files.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    return files[:limit]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--data", default=os.path.expanduser("~/Documents/个人工作台/data.json"))
    ap.add_argument("--actions-dir", default=os.path.expanduser("~/Documents/个人工作台/actions"))
    ap.add_argument("--root", default=os.path.expanduser("~/.kiro/sessions"))
    ap.add_argument("--max-sessions", type=int, default=300)
    ap.add_argument("--budget", type=int, default=120000, help="素材最多多少字")
    a = ap.parse_args()

    blocks, starts, total = [], collections.Counter(), 0
    seen = set()
    nmsg = 0
    for f in sessions(a.root, a.max_sessions):
        sdir = os.path.dirname(f)
        title, cwd = "", ""
        try:
            sj = json.load(open(os.path.join(sdir, "session.json")))
            title = sj.get("title", "")
            cwd = (sj.get("workspacePaths") or [""])[0]
        except Exception:
            pass
        msgs = []
        try:
            with open(f, errors="ignore") as fh:
                for line in fh:
                    if '"type":"user"' not in line:
                        continue
                    try:
                        d = json.loads(line)
                    except Exception:
                        continue
                    p = d.get("payload", {})
                    if p.get("type") != "user":
                        continue
                    t = clean(text_of(p.get("content")))
                    if not t or t.startswith(SKIP_PREFIX) or INJECT.match(t):
                        continue
                    msgs.append((d.get("timestamp", "")[:16].replace("T", " "), t))
        except Exception:
            continue
        if not msgs:
            continue
        lines = []
        for ts, t in msgs[:12]:
            key = t[:60]
            if key in seen:
                starts[key[:24]] += 1
                continue
            seen.add(key)
            starts[key[:24]] += 1
            nmsg += 1
            lines.append(f"- [{ts}] {t[:320]}")
        if not lines:
            continue
        block = f"### {title or '(无标题)'}  · {os.path.basename(cwd) or '-'}  · 对话 {os.path.basename(sdir)}\n" + "\n".join(lines) + "\n"
        if total + len(block) > a.budget:
            break
        total += len(block)
        blocks.append(block)

    out = ["# 历史对话素材（只含我发给 AI 的话，已截短）\n"]
    out.append(f"共 {len(blocks)} 个对话、{nmsg} 条不重复的话。越靠前越新。\n")
    rep = [(k, n) for k, n in starts.most_common(40) if n >= 2]
    if rep:
        out.append("## 开头相同的话出现次数（重复的事多半在这里）\n")
        out += [f"- 「{k}…」 × {n}" for k, n in rep]
        out.append("")

    # 对话登记
    try:
        d = json.load(open(a.data))
        convs = sorted(d.get("conversations", []), key=lambda c: c.get("updatedAt", ""), reverse=True)[:80]
        out.append("\n## 对话登记（工作 / 标题）\n")
        for c in convs:
            out.append(f"- {c.get('work','')} / {c.get('title','')}")
    except Exception:
        out.append("\n## 对话登记\n（读不到 data.json）")

    # 已固化的动作和执行记录
    out.append("\n## 已固化的动作与最近执行\n")
    cards = []
    a_dir = a.actions_dir
    for p in sorted(glob.glob(os.path.join(a.actions_dir, "*.json"))):
        try:
            cards.append(json.load(open(p)))
        except Exception:
            pass
    hist = []
    try:
        hist = json.load(open(os.path.join(a.actions_dir, ".state", "history.json")))
    except Exception:
        pass
    if not cards:
        out.append("（还没有固化的动作）")
    for c in cards:
        out.append(f"### 动作 id={c.get('id')} 名称={c.get('name')}\n提示词：{c.get('prompt','')[:400]}")
        rs = [r for r in hist if r.get("cardId") == c.get("id")][:8]
        if not rs:
            out.append("执行记录：无")
        else:
            fails = sum(1 for r in rs if r.get("status") == "failed")
            asks = sum(1 for r in rs if r.get("status") == "needsReply")
            fu = sum(int(r.get("followUps") or 0) for r in rs)
            out.append(f"最近 {len(rs)} 次：失败 {fails} 次、做完还在问我 {asks} 次、事后追问共 {fu} 次（点了「完成」的记录也算在内）")
        for r in rs:
            out.append(f"- {r.get('startedAt','')[:16]} {r.get('status')} 追问{int(r.get('followUps') or 0)}次 {str(r.get('summary',''))[:120]}")
        # 参数记录：每个参数填过的值和次数、最近几次整组参数
        try:
            pm = json.load(open(os.path.join(a_dir, ".state", "params", f"{c.get('id')}.json")))
        except Exception:
            pm = None
        pnames = {x.get("key"): x.get("label", "") for x in c.get("params", [])}
        out.append("参数：" + "；".join(f"{k}={v}" for k, v in pnames.items()) if pnames else "参数：无")
        if pm:
            for k, lst in (pm.get("values") or {}).items():
                top = sorted(lst, key=lambda x: -x.get("count", 0))[:6]
                out.append(f"参数记录 {k}（{pnames.get(k,'')}）：" + "、".join(f"「{x['value'][:40]}」" + ("（原话提取，没真用过）" if x.get('seeded') and x['count']<=1 else f"×{x['count'] - (1 if x.get('seeded') else 0)}") for x in top))
            for r in (pm.get("runs") or [])[-6:]:
                out.append("  最近一次整组：" + "，".join(f"{k}={str(v)[:30]}" for k, v in r.get("values", {}).items()))
            if pm.get("pinned"):
                out.append("  已固定的常用组合：" + str(pm["pinned"])[:200])
        if c.get("params"):
            dv = {x.get("key"): x.get("default") for x in c.get("params", []) if x.get("default")}
            if dv:
                out.append(f"  已设的默认值：{dv}")

    # 忽略名单
    try:
        ign = json.load(open(os.path.join(a.actions_dir, ".state", "ignored.json")))
        if ign:
            out.append("\n## 主人已忽略的候选（不要再推荐）\n" + "\n".join(f"- {x}" for x in ign))
    except Exception:
        pass

    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    open(a.out, "w").write("\n".join(out) + "\n\n" + "\n".join(blocks))
    print(f"ok sessions={len(blocks)} messages={nmsg} bytes={os.path.getsize(a.out)}")


if __name__ == "__main__":
    main()
