import AppKit
import SwiftUI

/// 调试用：NOTCH_ACT_SNAP=输出目录（同时要设 NOTCH_HOME=临时目录，不碰真实数据）。
/// 不弹任何窗口、不接管键鼠：用程序走一遍「动作卡 → 执行 → 记录 → 接着聊 → 找候选 → 固化」，并在屏幕外渲染成图。
/// 只跑只读动作；会对外写的演示动作只渲染确认页，绝不执行。
@MainActor
enum ActionSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = ActionStore.shared
        store.quiet = true
        Task { @MainActor in
            await go(dir, store)
            print("[actsnap] done"); done()
        }
    }

    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    static func shot(_ model: NotchModel, _ w: CGFloat, _ h: CGFloat, _ name: String, _ dir: String) async {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        await wait(1.0)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }
        win.orderOut(nil)
    }

    static func waitRun(_ store: ActionStore, _ id: String, max: Double = 300) async -> ActionRun? {
        var t = 0.0
        while t < max {
            if let r = store.runs.first(where: { $0.id == id }), !r.isRunning { return r }
            await wait(1); t += 1
        }
        return store.runs.first { $0.id == id }
    }

    static func go(_ dir: String, _ store: ActionStore) async {
        let fm = FileManager.default
        print("[actsnap] 动作目录：\(store.dir)")
        // 1) 动作卡：写三张演示卡到临时目录
        var a = ActionCard(id: "list-dir", name: "看看目录")
        a.icon = "📂"; a.prompt = "列出目录 {{folder}} 里有哪些文件，用一句话告诉我，最多列 5 个文件名。"
        a.params = [ActionParam(key: "folder", label: "要看的目录", kind: "folder", required: true)]
        a.cwd = "{{folder}}"; a.tools = ["fs_read", "grep", "glob"]; a.writes = false
        var b = ActionCard(id: "push-demo", name: "推送代码（演示）")
        b.icon = "🚀"; b.prompt = "把 {{folder}} 里已提交的代码推送到远端，并告诉我推了几个提交。"
        b.params = [ActionParam(key: "folder", label: "仓库目录", kind: "folder", required: true)]
        b.cwd = "{{folder}}"; b.tools = ["fs_read", "execute_bash"]; b.writes = true; b.writesNote = "会把本地提交推送到远端仓库（演示卡，验证时不会执行）"
        var c = ActionCard(id: "echo-script", name: "统计文件数")
        c.icon = "number.circle"; c.mode = "script"; c.script = "ls -1 \"$P_folder\" | wc -l | tr -d ' '"
        c.params = [ActionParam(key: "folder", label: "目录", kind: "folder", required: true)]; c.tools = []; c.writes = false
        var d = ActionCard(id: "clip-summary", name: "总结剪贴板")
        d.icon = "📋"; d.prompt = "用两句话总结下面这段内容：\n{{text}}"
        d.params = [ActionParam(key: "text", label: "要总结的内容", kind: "clipboard")]; d.tools = []; d.writes = false
        var e = ActionCard(id: "status-demo", name: "改缺陷状态（演示）")
        e.icon = "🔁"; e.prompt = "把我名下状态为「待处理」的缺陷全部改成「待验证」，并各写一句说明。"; e.tools = ["execute_bash"]
        e.writes = true; e.writesNote = "会修改灵基里缺陷的状态（演示卡，验证时不会执行）"
        for x in [a, b, c, d, e] { store.save(x) }
        print("[actsnap] 读到 \(store.cards.count) 张动作卡：" + store.cards.map { $0.name }.joined(separator: "、"))

        // 2) 只读 AI 动作：真的调 kiro-cli；同一个动作再跑一次，新的取代旧的显示
        let rid0 = store.run(a, values: ["folder": "/tmp/kt"])
        let r0 = await waitRun(store, rid0)
        print("[actsnap] 第一次：status=\(r0?.status ?? "-") sessionId=\(r0?.sessionId ?? "nil") 摘要：\(r0?.summary ?? "")")
        let rid = store.run(a, values: ["folder": "/tmp/kt"])
        let r = await waitRun(store, rid)
        print("[actsnap] 第二次：status=\(r?.status ?? "-") sessionId=\(r?.sessionId ?? "nil")")
        print("[actsnap] 面板上只显示最新一次：latest 是第二次=\(store.latest(a)?.id == rid)，第一次已自动标完成=\(store.run(byId: rid0)?.isDone == true)，历史里两条都在=\(store.runs.filter { $0.cardId == a.id }.count == 2)")

        // 3) 脚本动作：没有对话，只能完成 / 重新跑
        let r2 = await waitRun(store, store.run(c, values: ["folder": "/tmp/kt"]))
        print("[actsnap] 脚本动作：status=\(r2?.status ?? "-") hasChat=\(r2?.hasChat ?? true)（应为 false）")

        // 4) 读 Kiro 自己的对话记录
        guard let r = r, let sid = r.sessionId else { print("[actsnap] 没有对话编号，后面的追问验证跳过"); return }
        let t1 = ActionTranscript.load(sid)
        print("[actsnap] 读 Kiro 记录（\(ActionTranscript.file(sid))）：\(t1.map { "\($0.count) 条" } ?? "读不到")")
        for m in t1 ?? [] { print("    \(m.role)：\(m.text.prefix(60).replacingOccurrences(of: "\n", with: " "))｜工具 \(m.steps.count) 个\(m.steps.first.map { "（\($0.name)：\($0.detail.prefix(40))）" } ?? "")") }

        // 5) 继续追问：只读工具，在后台接着同一个对话
        store.followUp(rid, "刚才那个目录里，名字最长的文件是哪个？只回答文件名。")
        print("[actsnap] 追问发出：busy=\(store.chatBusy.contains(rid)) pending=\(store.chatPending[rid] ?? "-")")
        var w = 0
        while store.chatBusy.contains(rid), w < 240 { await wait(1); w += 1 }
        let t2 = ActionTranscript.load(sid) ?? []
        print("[actsnap] 追问回答完：用时 \(w) 秒，错误=\(store.chatError[rid] ?? "无")，followUps=\(store.run(byId: rid)?.followUps ?? 0)，Kiro 记录现在 \(t2.count) 条（追问前 \(t1?.count ?? 0)）")
        print("    最后一问一答：\(t2.suffix(2).map { "\($0.role)：\($0.text.prefix(50))" })")
        print("    应用自己存的兜底对话：\(store.run(byId: rid)?.turns?.count ?? 0) 条")
        // 追问只用允许的工具：这个卡只有 fs_read/grep/glob，看有没有出现 shell 类工具
        let usedShell = t2.flatMap { $0.steps }.contains { $0.name == "shell" && !$0.failed }
        print("[actsnap] 追问时有没有跑成功的 shell：\(usedShell)（应为 false）")

        // 6) 兜底：编号读不到时
        var fake = r; fake.sessionId = "no-such-session"
        print("[actsnap] 兜底：Kiro 记录读不到=\(ActionTranscript.load("no-such-session") == nil)，应用自存对话 \(ActionTranscript.fallback(fake).count) 条")

        // 7) 失败路径 + 找候选 + 固化（沿用）
        var bad = ActionCard(id: "bad-script", name: "故意失败（演示）"); bad.mode = "script"; bad.script = "echo 出错了 >&2; exit 3"; bad.tools = []
        store.save(bad)
        let r3 = await waitRun(store, store.run(bad, values: [:]))
        print("[actsnap] 失败路径：status=\(r3?.status ?? "-") 摘要：\(r3?.summary ?? "")")

        // 8) 渲染：先让面板里各动作都有「最新一次」
        let rb = await waitRun(store, store.run(d, values: ["text": "这是剪贴板里的一段话"]))   // 总结剪贴板（AI，tools 为空）
        print("[actsnap] 无工具动作：status=\(rb?.status ?? "-")")
        let demoJ = #"{"candidates":[{"id":"commit-code","title":"提交代码","icon":"🚀","what":"检查改动、生成提交说明并提交，再推送","count":6,"examples":["把这次改的提交一下","commit 然后 push"],"prompt":"检查 {{repo}} 的未提交改动，生成中文提交说明并提交，再推送到远端。","params":[{"key":"repo","label":"仓库目录","kind":"folder"}],"mode":"ai","why":"提交说明要读改动内容再写","writes":true,"writesNote":"会推送到远端","tools":["fs_read","execute_bash"]}],"improvements":[]}"#
        if let res = ActionStore.parseDiscover(demoJ) { store.candidates = res.candidates }
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m1 = NotchModel(); m1.tab = 4
        await shot(m1, 560, 760, "act2-tab.png", dir)
        do { let m4 = NotchModel(); m4.tab = 4; m4.detail = "actrun:" + r.id; await shot(m4, 720, 560, "act2-run-detail.png", dir) }

        // 追问窗口（客户端窗口里的页面）
        func shotChat(_ rid: String, _ name: String) async {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 880, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .aqua)
            let host = NSHostingView(rootView: ActionChatView(runId: rid, store: store, back: nil).frame(width: 880, height: 640).background(Color(nsColor: .windowBackgroundColor)))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            await wait(1.5)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            }
            win.orderOut(nil)
        }
        await shotChat(rid, "act2-chat.png")
        // 「正在回答」状态：只改显示状态，不真的发
        store.chatBusy.insert(rid); store.chatPending[rid] = "再帮我数一下一共有几个文件"
        await shotChat(rid, "act2-chat-busy.png")
        store.chatBusy.remove(rid); store.chatPending[rid] = nil

        // 9) 完成：不再显示，历史还在
        store.markDone(rid)
        print("[actsnap] 点完成后：面板上 latest=\(store.latest(a) == nil ? "无（不再显示）" : "仍显示")，历史里仍有这条=\(store.run(byId: rid) != nil)")
        let hist = (try? Data(contentsOf: URL(fileURLWithPath: (store.stateDir as NSString).appendingPathComponent("history.json")))) ?? Data()
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let saved = (try? dec.decode([ActionRun].self, from: hist)) ?? []
        print("[actsnap] 历史文件：共 \(saved.count) 条，其中还没完成 \(saved.filter { !$0.isDone }.count) 条（重启后这些会继续显示），已完成 \(saved.filter { $0.isDone }.count) 条（保留，不显示）；追问次数 \(saved.first { $0.id == rid }?.followUps ?? 0)")
        let m5 = NotchModel(); m5.tab = 4
        await shot(m5, 560, 760, "act2-tab-after-done.png", dir)
    }
}

/// 调试用：NOTCH_PARAM_SNAP=输出目录（同时设 NOTCH_HOME=临时目录）。
/// 无界面走一遍「参数记忆」：记录、排序、拆分、常用组合、默认值、删除、固化时提取初始值、AI 建议；并渲染表单截图。只跑只读动作。
@MainActor
enum ParamSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = ActionStore.shared
        store.quiet = true
        Task { @MainActor in await go(dir, store); print("[paramsnap] done"); done() }
    }

    static func go(_ dir: String, _ store: ActionStore) async {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let env = ProcessInfo.processInfo.environment

        // A) 固化时从历史原话里提取初始值：用真实的「找可固化的流程」跑一遍（动作目录里先不放任何动作）
        print("[paramsnap] 动作卡数量（应为 0）：\(store.cards.count)")
        let t0 = Date()
        store.discover()
        while store.discovering { await ActionSnap.wait(2) }
        print("[paramsnap] 找候选：\(Int(Date().timeIntervalSince(t0))) 秒，错误=\(store.discoverError ?? "无")，候选 \(store.candidates.count) 个")
        for c in store.candidates {
            print("  - \(c.title)｜参数 \(c.params.map { "\($0.key)\($0.multi == true ? "(多值)" : "")" })")
            for (k, v) in c.values.sorted(by: { $0.key < $1.key }) { print("      提取的 \(k)：\(v)") }
        }
        let pick = store.candidates.first { $0.title.contains("合并") || $0.title.contains("未推送") || $0.title.contains("改动") || $0.id.contains("unpush") || $0.id.contains("merge") } ?? store.candidates.first
        if let cand = pick {
            let card = store.solidify(cand, name: cand.title, text: cand.prompt, writes: cand.writes)
            print("[paramsnap] 固化「\(card.name)」后各参数的初始选项：")
            for p in card.params { print("    \(p.key)：\(store.ranked(card, p.key).map { $0.value })") }
        }

        // B) 真实的「查未合并改动」动作卡 + AI 看参数记录给建议：把真卡放进来，再找一遍
        if let src = env["NOTCH_REAL_CARD"], let d = fm.contents(atPath: src), let real = try? JSONDecoder().decode(ActionCard.self, from: d) {
            store.save(real)
            let t1 = Date()
            store.discover()
            while store.discovering { await ActionSnap.wait(2) }
            print("[paramsnap] 带真实动作卡再找一遍：\(Int(Date().timeIntervalSince(t1))) 秒，错误=\(store.discoverError ?? "无")，参数建议 \(store.paramSuggestions.count) 条")
            for s in store.paramSuggestions { print("    \(s.kind)｜\(s.reason)｜\(s.param ?? "")=\(s.value ?? "")｜\(s.values ?? [:])｜\(s.seeds ?? [:])") }
            if let s = store.paramSuggestions.first(where: { $0.kind == "seed" }) {
                store.adopt(s)
                print("[paramsnap] 采用「补充常用值」后，真实卡各参数选项：")
                for p in real.params { print("    \(p.key)：\(store.ranked(real, p.key).map { $0.value })") }
            }
            store.delete(real); store.memCache[real.id] = nil
        }

        // C) 记忆逻辑：演示卡（只读，无工具），先真跑一次确认执行时会记
        var c = ActionCard(id: "demo-merge", name: "查未合并改动（演示）")
        c.icon = "🔍"; c.tools = []; c.writes = false
        c.prompt = "把下面的内容原样复述一遍，不要做别的：仓库 {{repos}}；分支 {{branch}}；最近 {{days}} 天；备注 {{note}}"
        c.params = [ActionParam(key: "repos", label: "要检查的仓库路径（多个用逗号分隔）"), ActionParam(key: "branch", label: "要查看合并记录的分支"),
                    ActionParam(key: "days", label: "查看最近几天", kind: "choice", options: ["1", "2", "3", "7"]),
                    ActionParam(key: "note", label: "备注", required: false)]
        store.save(c)
        let v1 = ["repos": "/tmp/nw/demo-web,/tmp/nw/demo-build", "branch": "feature_sit", "days": "3", "note": ""]
        let rid = store.run(c, values: v1)
        let r = await ActionSnap.waitRun(store, rid, max: 180)
        print("[paramsnap] 真跑一次：status=\(r?.status ?? "-") 摘要=\(r?.summary.prefix(60) ?? "")")
        print("[paramsnap] 执行后 repos 被拆成单个记下：\(store.ranked(c, "repos").map { "\($0.value)×\($0.count)" })，branch：\(store.ranked(c, "branch").map { "\($0.value)×\($0.count)" })")
        store.recordParams(c, v1)   // 第二次同样的一组
        print("[paramsnap] 同一组用两次后，常用组合：\(store.combos(c).map { "\($0.text)（\($0.count) 次）" })")
        store.recordParams(c, ["repos": "/tmp/nw/demo-build, /tmp/nw/notchwork", "branch": "master", "days": "7", "note": ""])
        let longNote = String(repeating: "这是一段手动输入的很长的备注内容，也要被记住并且能点选。", count: 6)
        store.recordParams(c, ["repos": "/tmp/nw/notchwork", "branch": "feature_sit", "days": "3", "note": longNote])
        print("[paramsnap] 再用几次后 repos 排序（多×近）：\(store.ranked(c, "repos").map { "\(ActionStore.shortValue($0.value))×\($0.count)" })")
        print("[paramsnap] branch 排序：\(store.ranked(c, "branch").map { "\($0.value)×\($0.count)" })，长备注被记下：\(store.ranked(c, "note").first.map { "\($0.value.count) 字，选项显示「\(ActionStore.shortValue($0.value))」" } ?? "没有")")
        // 近的比多的靠前？造一个很久以前用过很多次的值
        var m = store.memory(c)
        m.values["branch"]?.append(ParamValue(value: "old_branch", count: 5, last: Date().addingTimeInterval(-86400 * 60)))
        store.saveMemory(c, m)
        print("[paramsnap] 60 天前用过 5 次的 old_branch 排在：\(store.ranked(c, "branch").map { $0.value })")
        print("[paramsnap] 打开表单的默认值（上一次用的）：\(store.initialValues(c).mapValues { $0.prefix(20) })")
        store.removeValue(c, key: "branch", value: "old_branch")
        print("[paramsnap] 删掉选项后 branch：\(store.ranked(c, "branch").map { $0.value })")
        // 常用组合需要用过两次以上
        print("[paramsnap] 常用组合：\(store.combos(c).map { "\($0.text)（\($0.count) 次）" })")
        // 建议：设默认值 / 固定组合 / 补充常用值（走校验）
        let sugg: [ParamSuggestion] = [
            ParamSuggestion(cardId: c.id, kind: "default", reason: "最近 4 次里 3 次都填 feature_sit", param: "branch", value: "feature_sit"),
            ParamSuggestion(cardId: c.id, kind: "combo", reason: "notchwork 和 master 每次都一起出现", values: ["repos": "/tmp/nw/notchwork", "branch": "master"]),
            ParamSuggestion(cardId: c.id, kind: "seed", reason: "原话里还出现过 release_2.0", seeds: ["branch": ["release_2.0", "feature_sit"]]),
            ParamSuggestion(cardId: c.id, kind: "default", reason: "编造的参数", param: "nope", value: "x")]
        store.paramSuggestions = sugg.compactMap { store.validSuggestion($0) }
        print("[paramsnap] 4 条建议过校验后剩 \(store.paramSuggestions.count) 条（编造参数的那条被丢掉；seed 里已有的 feature_sit 被去重：\(store.paramSuggestions.last?.seeds ?? [:])）")

        // 渲染：表单（上一次的值已填好、常用组合、常用值）；面板上的建议
        let m1 = NotchModel(); m1.tab = 4; m1.detail = "actform:demo-merge"
        await ActionSnap.shot(m1, 640, 820, "param-form.png", dir)
        let m2 = NotchModel(); m2.tab = 4
        await ActionSnap.shot(m2, 560, 820, "param-tab.png", dir)
        // 采用：默认值 / 固定组合
        for s in store.paramSuggestions where s.kind != "seed" { store.adopt(s) }
        if let cc = store.cards.first(where: { $0.id == "demo-merge" }) {
            print("[paramsnap] 采用后：branch 默认值=\(cc.params.first { $0.key == "branch" }?.defaultValue ?? "无")，固定的组合=\(store.memory(cc).pinned)；表单默认=\(store.initialValues(cc)["branch"] ?? "")")
        }
        // 存储位置
        let f = (store.stateDir as NSString).appendingPathComponent("params/demo-merge.json")
        print("[paramsnap] 参数记录文件：\(f)（\(fm.fileExists(atPath: f) ? "存在" : "缺失")，\((try? Data(contentsOf: URL(fileURLWithPath: f)))?.count ?? 0) 字节）")
        // 卡文件里没有混进记忆
        let cardTxt = (try? String(contentsOfFile: (store.dir as NSString).appendingPathComponent("demo-merge.json"), encoding: .utf8)) ?? ""
        print("[paramsnap] 动作卡里没有混进记忆：\(!cardTxt.contains("feature_sit") || cardTxt.contains("\"default\""))（只有采用后的默认值）")
    }
}
