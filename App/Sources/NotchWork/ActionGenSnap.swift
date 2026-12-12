import AppKit
import SwiftUI

/// 调试用：NOTCH_ACTGEN_SNAP=输出目录（同时设 NOTCH_HOME=临时目录，不碰真实动作）。
/// 无界面核对「说一句 → 判断方式 → 生成表单」：几种描述各生成什么、方式切换、脚本真跑一次只读命令，并在屏幕外渲染表单。
@MainActor
enum ActionGenSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = ActionStore.shared
        store.quiet = true
        Task { @MainActor in await go(dir, store); print("[actgen] done"); done() }
    }

    static func show(_ tag: String, _ g: ActionGenResult) {
        print("[actgen] \(tag)\n    方式=\(g.mode) 由=\(g.by) 名称=\(g.name) 图标=\(g.icon)\n    内容=\(g.text.replacingOccurrences(of: "\n", with: " ⏎ "))\n    参数=\(g.params.map { "\($0.key)(\($0.label)\($0.defaultValue.isEmpty ? "" : " 默认" + $0.defaultValue))" }) 工具=\(g.tools)\n    \(g.verdict)")
    }

    static func shot<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, _ name: String, _ dir: String) async {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: v.frame(width: w, height: h).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        await ActionSnap.wait(1.0)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }
        win.orderOut(nil)
    }

    static func draft(_ ask: String, _ g: ActionGenResult) -> ActionDraft {
        var d = ActionDraft(); d.ask = ask; d.apply(g); return d
    }

    static func go(_ dir: String, _ store: ActionStore) async {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        print("[actgen] 动作目录：\(store.dir)（临时）")
        // 临时脚本文件
        let bin = (dir as NSString).appendingPathComponent("bin"), look = (dir as NSString).appendingPathComponent("look-here")
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: look, withIntermediateDirectories: true)
        for n in ["a.txt", "b.txt"] { fm.createFile(atPath: (look as NSString).appendingPathComponent(n), contents: Data()) }
        let deploy = (bin as NSString).appendingPathComponent("deploy.sh")
        fm.createFile(atPath: deploy, contents: Data("#!/bin/zsh\necho deploy \"$1\"\n".utf8), attributes: [.posixPermissions: 0o755])
        let model = NotchModel(); model.tab = 4

        // 1) 带本机存在的脚本路径
        let a1 = "帮我执行 \(deploy)，参数是环境名"
        let g1 = await ActionGen.generate(a1); show("① 存在的脚本：\(a1)", g1)
        let a1b = "跑 python3 ~/Documents/个人工作台/bin/worktrack.py works"
        show("①b 带 ~ 的脚本路径（展开后存在）：\(a1b)", await ActionGen.generate(a1b))
        let a1c = "帮我执行 ~/bin/没有这个文件.sh"
        print("[actgen] ①c 脚本路径不存在：\(a1c) → 规则结果=\(ActionGen.rule(a1c).map { $0.mode } ?? "拿不准，交给 Kiro")")
        // 2) 一条直接命令
        let a2 = "跑 ls -la \(look)"
        let g2 = await ActionGen.generate(a2); show("② 直接命令：\(a2)", g2)
        let a2b = "跑 python3 ~/tools/clean.py --days 7"
        show("②b 命令带数字参数：\(a2b)", await ActionGen.generate(a2b))
        let a2c = "每次发版前跑一下 `npm run build && npm test`"
        show("②c 反引号命令：\(a2c)", await ActionGen.generate(a2c))
        let a2d = "执行 git push origin main"
        let g2d = await ActionGen.generate(a2d); show("②d 会对外写的命令：\(a2d)", g2d)
        print("[actgen]    自动勾「每次先确认」=\(draft(a2d, g2d).writes) 命中=\(draft(a2d, g2d).writeHits)")
        // 3) 需要判断的事
        let a3 = "每天看一下 demo-web 有没有没推送的提交"
        let g3 = await ActionGen.generate(a3); show("③ 需要判断：\(a3)", g3)
        print("[actgen]    自动勾「每次先确认」=\(draft(a3, g3).writes) 命中=\(draft(a3, g3).writeHits)")
        // 4) 模糊的说法：规则拿不准，查历史，再真问 Kiro
        let a4 = "清理一下下载目录里的安装包"
        print("[actgen] ④ 规则结果=\(ActionGen.rule(a4).map { $0.mode } ?? "拿不准，先查历史再问 Kiro")")
        let t0 = Date()
        let g4 = await ActionGen.generate(a4); show("④ 模糊说法（\(Int(Date().timeIntervalSince(t0))) 秒）：\(a4)", g4)
        print("[actgen]    Kiro 说会写=\(g4.writes)，表单里「每次先确认」=\(draft(a4, g4).writes)")
        // 4a) 历史里没跑过：先让 Kiro 只读看看、写成脚本；写不了才交给 AI
        for a in ["清理 ~/Downloads 里 30 天前的文件", "统计 demo-web 仓库今天的提交", "看下这个报错是什么原因"] {
            print("[actgen] ④a 规则结果=\(ActionGen.rule(a).map { $0.mode } ?? "拿不准，查历史再让 Kiro 写脚本")")
            let t = Date()
            let g = await ActionGen.generate(a)
            show("④a 没跑过（\(Int(Date().timeIntervalSince(t))) 秒）：\(a)", g)
            print("[actgen]    执行目录=\(g.cwd) 依据=\(g.basis) 会对外写=\(draft(a, g).writes) 命中=\(draft(a, g).writeHits) 切分支=\(g.branchRisk)")
        }
        for sc in ["git checkout feature_sit && make", "git switch main", "git checkout -- a.txt", "d=$(mktemp -d); git worktree add $d feature_sit; cd $d && git checkout -b x", "git log --since=midnight"] {
            print("[actgen] 切分支检查：\(sc) → \(ActionGen.switchesBranch(sc))")
        }
        // 4c) 固化成动作：真实候选「准备本地验证」（只读真实候选文件和 Kiro 历史）
        let realCand = NSHomeDirectory() + "/Documents/个人工作台/actions/.state/candidates.json"
        if let data = FileManager.default.contents(atPath: realCand),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let arr = o["candidates"],
           let cd = try? JSONSerialization.data(withJSONObject: arr), let cands = try? JSONDecoder().decode([ActionCandidate].self, from: cd),
           let pc = cands.first(where: { $0.title.contains("本地验证") }) {
            let t = Date()
            let ev = await ActionHistory.sessionCommands(sessions: pc.sessions, examples: pc.examples)
            print("[actgen] ④c 候选「\(pc.title)」找流程时建议=\(pc.mode)（\(pc.why)）；那几段对话里 AI 跑过的命令 \(ev.split(separator: "\n").count) 条（\(String(format: "%.1f", Date().timeIntervalSince(t))) 秒），开头：\(ev.prefix(300).replacingOccurrences(of: "\n", with: " | "))")
            let t2 = Date()
            let (g, _) = await ActionGen.judgeCandidate(pc)
            if let g { show("④c 固化时重新判断（\(Int(Date().timeIntervalSince(t2))) 秒）：\(pc.title)", g); print("[actgen]    执行目录=\(g.cwd) 切分支=\(g.branchRisk)") }
            else { print("[actgen] ④c 固化时重新判断：Kiro 没给出结果") }
        } else { print("[actgen] ④c 本机没有「准备本地验证」候选") }
        // 4d) 主人手动切到「直接跑脚本」：自动写脚本（本来判为交给 AI 的也要写出来）
        let a4d = "每天看一下 demo-web 有没有没推送的提交"
        let t4d = Date()
        switch await ActionGen.writeScript(a4d) {
        case .success(let g): show("④d 手动切到脚本、命令框空着（\(Int(Date().timeIntervalSince(t4d))) 秒）：\(a4d)", g); print("[actgen]    执行目录=\(g.cwd)")
        case .failure(let e): print("[actgen] ④d 手动切到脚本：没生成出（\(e.message)）")
        }
        // 4b) Kiro 失败：退回交给 AI
        let g4b = await ActionGen.generate(a4, history: { _ in nil }, kiro: { _ in .failure(ActionGen.GenError(message: "模拟失败")) })
        show("④b 历史没找到、Kiro 调用失败时", g4b)

        // 5) 查历史：主人以前在 Kiro 里反复让 AI 跑的打包脚本（真实历史，只读）
        let a5 = "打包灵基客户端，用 feature_sit 分支"
        print("[actgen] ⑤ 规则结果=\(ActionGen.rule(a5).map { $0.mode } ?? "拿不准，查历史")")
        let t5 = Date()
        let g5 = await ActionGen.generate(a5, kiro: { _ in .failure(ActionGen.GenError(message: "不该走到这里")) })
        show("⑤ 真实历史（\(String(format: "%.1f", Date().timeIntervalSince(t5))) 秒）：\(a5)", g5)
        print("[actgen]    执行目录=\(g5.cwd)")
        let a5b = "打包灵基客户端，用 feature_dev 分支"
        let g5b = await ActionGen.generate(a5b, kiro: { _ in .failure(ActionGen.GenError(message: "不该走到这里")) })
        show("⑤b 换个分支：\(a5b)", g5b); print("[actgen]    执行目录=\(g5b.cwd)")
        // 5c) 假历史：同一个脚本只差参数 → 参数化；带推送 → 勾「会对外写」；每次都不一样 → 没找到
        let fake = (dir as NSString).appendingPathComponent("fake-history")
        let sdir = (fake as NSString).appendingPathComponent("kiro/ws1")
        try? fm.createDirectory(atPath: sdir + "/sess_a", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: sdir + "/sess_b", withIntermediateDirectories: true)
        try? Data(#"{"title":"发布报表服务","workspacePaths":["/Users/x/Work/报表服务"]}"#.utf8).write(to: URL(fileURLWithPath: sdir + "/sess_a/session.json"))
        func call(_ ts: String, _ cmd: String, cwd: String = "") -> String {
            let args: [String: Any] = cwd.isEmpty ? ["command": cmd] : ["command": cmd, "cwd": cwd]
            let o: [String: Any] = ["timestamp": ts, "payload": ["type": "tool_call", "toolName": "execute_bash", "args": args, "status": "pending"]]
            return String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self)
        }
        let la = [call("2026-12-01T02:00:00Z", "cd /Users/x/Work/报表服务 && ./release.sh --env sit --tag v1.2.0 > /tmp/a.log 2>&1; tail -5 /tmp/a.log"),
                  call("2026-12-03T02:00:00Z", "cd /Users/x/Work/报表服务 && ./release.sh --env uat --tag v1.3.0 2>&1 | tail -20"),
                  call("2026-12-05T02:00:00Z", "./release.sh --env sit --tag v1.4.1", cwd: "/Users/x/Work/报表服务"),
                  call("2026-12-05T02:00:00Z", "grep -n release /Users/x/Work/报表服务/release.sh", cwd: "/Users/x/Work/报表服务")]
        let lb = [call("2026-12-02T02:00:00Z", "cd /Users/x/Work/报表服务 && git push origin feature_a"),
                  call("2026-12-04T02:00:00Z", "cd /Users/x/Work/报表服务 && git push origin feature_b")]
        try? Data(la.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: sdir + "/sess_a/messages.jsonl"))
        try? Data(lb.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: sdir + "/sess_b/messages.jsonl"))
        var roots = ActionHistory.Roots()
        roots.kiro = (fake as NSString).appendingPathComponent("kiro"); roots.codex = []; roots.claude = fake + "/none"; roots.worktrack = fake + "/none.json"
        for a in ["发布报表服务到 uat 环境，版本 v2.0.0", "推送报表服务的分支 feature_c", "清理报表服务的缓存"] {
            if let h = await ActionHistory.find(a, roots: roots) {
                let g = ActionGen.fromHistory(h, ask: a)
                show("⑤c 假历史：\(a)", g); print("[actgen]    执行目录=\(g.cwd) 会对外写=\(draft(a, g).writes) 命中=\(draft(a, g).writeHits)")
            } else { print("[actgen] ⑤c 假历史：\(a) → 历史里没找到固定命令") }
        }
        let g5d = await ActionGen.generate("清理报表服务的缓存", history: { await ActionHistory.find($0, roots: roots) }, kiro: { _ in .failure(ActionGen.GenError(message: "模拟失败")) })
        show("⑤d 历史没找到时的说明", g5d)

        // 方式切换：脚本 ↔ AI，两边内容各自保留，参数跟着变
        var sw = draft(a1, g1)
        let sScript = sw.text
        sw.switchMode("ai"); print("[actgen] 切到 AI：内容=\(sw.text)，参数=\(sw.params.map { $0.key })")
        sw.text += "\n环境：{{env}}"; sw.syncParams(); print("[actgen]   加 {{env}} 后参数=\(sw.params.map { $0.key })")
        sw.switchMode("script"); print("[actgen] 切回脚本：内容没变=\(sw.text == sScript)，参数=\(sw.params.map { $0.key })")

        // 保存 + 脚本真跑一次只读命令
        let d2 = draft(a2, g2)
        let c2 = store.create(d2)
        let saved = store.cards.first { $0.id == c2.id }!
        print("[actgen] 保存：mode=\(saved.mode) script=\(saved.script) ask=\(saved.ask) tools=\(saved.tools)")
        let t1 = Date()
        let rid = store.run(saved, values: [:])
        let r = await ActionSnap.waitRun(store, rid, max: 30)
        print("[actgen] 执行：状态=\(r?.status ?? "?") 方式=\(r?.mode ?? "?") 会话编号=\(r?.sessionId ?? "无（没经过 Kiro）") 用时=\(String(format: "%.2f", Date().timeIntervalSince(t1)))秒")
        print("[actgen]   输出：\((r?.fullText ?? "").replacingOccurrences(of: "\n", with: " | ").prefix(200))")
        // 编辑：方式还在，能切换、能重新生成
        var e = ActionDraft(saved)
        print("[actgen] 编辑打开：方式=\(e.mode) 描述=\(e.ask)")
        e.switchMode("ai"); store.update(e)
        let afterSwitch = store.cards.first { $0.id == c2.id }!
        print("[actgen] 编辑切到 AI 保存：mode=\(afterSwitch.mode) prompt=\(afterSwitch.prompt) script 留着=\(afterSwitch.script) tools=\(afterSwitch.tools)")
        // 固化候选：方式可改
        let candJSON = #"{"id":"count-files","title":"数文件","icon":"📊","prompt":"数一下 {{folder}} 里有几个文件","mode":"ai","why":"要看目录内容","writes":false,"params":[{"key":"folder","label":"目录","kind":"folder"}]}"#
        let cand = try! JSONDecoder().decode(ActionCandidate.self, from: Data(candJSON.utf8))
        store.candidates = [cand]
        await shot(CandidateEditView(candId: cand.id, model: model, store: store), 640, 760, "cand-form.png", dir)
        let sc = store.solidify(cand, name: "数文件", text: "ls -1 \"$P_folder\" | wc -l", writes: false, mode: "script", alt: cand.prompt)
        print("[actgen] 固化时改成脚本：mode=\(sc.mode) script=\(sc.script) prompt 留着=\(sc.prompt) tools=\(sc.tools)")

        // 截图
        await shot(ActionEditView(cardId: nil, model: model, store: store, initialAsk: a1), 640, 760, "1-ask.png", dir)
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: draft(a1, g1)), 640, 980, "2-script-file.png", dir)
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: draft(a2b, await ActionGen.generate(a2b))), 640, 980, "3-command.png", dir)
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: draft(a3, g3)), 640, 1100, "4-ai.png", dir)
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: draft(a4, g4)), 640, 1100, "5-kiro.png", dir)
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: draft(a5, g5)), 640, 1100, "7-history.png", dir)
        var empty = ActionDraft(); empty.ask = a5; empty.mode = "script"; empty.text = ""; empty.name = ""
        await shot(ActionEditView(cardId: nil, model: model, store: store, preset: empty), 640, 900, "8-history-button.png", dir)
        await shot(ActionEditView(cardId: c2.id, model: model, store: store), 640, 1100, "6-edit.png", dir)
        print("[actgen] 截图在 \(dir)")
    }
}
