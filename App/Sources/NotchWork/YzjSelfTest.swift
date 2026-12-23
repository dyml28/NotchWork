import Foundation

/// 测试用：NOTCH_YZJ_TEST=unit|kiro|lingee，必须配合 NOTCH_HOME 指到临时目录。不连真实云之家：
/// 在测试目录里放一个假的 yzj-cli（Python 脚本，消息存在 fake-yzj.json 里，记下每次调用），桌宠只找得到它。
///   unit：总管换成假的，检查认出自聊对话（会话列表翻页）、第一次以最后一条为起点、只收文字、跳过自己发的（按编号，没拿到编号按原文；以前带【桌宠】开头的旧消息也跳过），发回的不带固定开头、
///         排队按顺序、简单的只发一条结果、总管判断要转交的先回「收到，处理中」（不贴原话）再发结果、总管迟迟没做完时兜底补发「收到」、长结果截断并用 Markdown、失败发原因、限流按 15/30/60 秒拉长等待、成功就恢复、且不漏消息、
///         读超时 10 秒且下一轮照常查、发消息占着锁时检查不被跳过、日志记用时/结果/延迟/等待且不记内容、「上次查询」状态、
///         登录过期停下给提示、重启后接着游标读（没做完的再做、做完的不重做）、开关关掉不查、关掉时正在做的做完排队的丢掉、重新打开只收之后的。
///   kiro / lingee：总管用真的（这个底层），跑通「读到新消息 → 交给总管 → 结果发回 → 下一轮跳过自己发的」。
@MainActor
enum YzjSelfTest {
    static var fails = 0
    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { fails += 1 }
        print((ok ? "  ✓ " : "  ✗ ") + name + (ok || detail.isEmpty ? "" : "  —— " + detail))
    }

    static var home = ""
    static func failOf(_ r: Result<[String: Any], YzjFail>) -> YzjFail? { if case .failure(let f) = r { return f }; return nil }
    static var fakeFile: String { (home as NSString).appendingPathComponent("fake-yzj.json") }

    static let script = """
    #!/usr/bin/env python3
    import json, sys
    P = "__FILE__"
    st = json.load(open(P))
    a = sys.argv[1:]
    st["calls"].append(" ".join(a[:3]))
    def save(): json.dump(st, open(P, "w"), ensure_ascii=False)
    def opt(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    if st.get("auth"):
        save(); sys.stderr.write(json.dumps({"success": False, "error": {"type": "authentication", "message": "登录已过期"}})); sys.exit(3)
    if st.get("rateAfter", 0) > 0 and a[:3] == ["im", "message", "list"]:
        st["rateAfter"] -= 1; save()
    elif st.get("rateAfter", 0) == 0 and "rateAfter" in st and a[:3] == ["im", "message", "list"]:
        del st["rateAfter"]; st["rate"] = 1
    if st.get("rate", 0) > 0:
        st["rate"] -= 1; save()
        sys.stderr.write(json.dumps({"success": False, "error": {"type": "api", "subtype": "rate_limit", "code": 10000429, "message": "请求过于频繁"}}, ensure_ascii=False)); sys.exit(1)
    def t(n): return "2026-12-16 15:%02d:%02d.000" % (n // 60, n % 60)
    out = None
    if a[:3] == ["im", "group", "recent"]:
        p = int(opt("--page", "1"))
        if p == 1:
            out = {"list": [{"groupId": "u1-u2", "groupType": 1, "groupName": "同事"}, {"groupId": "g9", "groupType": 2, "groupName": "群"}], "more": True}
        else:
            out = {"list": [{"groupId": "me-me", "groupType": 1, "groupName": "我自己"}], "more": False}
    elif a[:3] == ["im", "message", "list"]:
        ms = st["msgs"]; n = int(opt("--limit", "10"))
        if opt("--type") == "newest":
            l = ms[-n:]
            l = l[-1:] + l[:-1]   # 故意打乱顺序：云之家返回的也不一定按时间
            out = {"list": l, "more": len(ms) > n}
        else:
            ids = [m["msgId"] for m in ms]; i = ids.index(opt("--msg-id")) + 1
            out = {"list": ms[i:i + n], "more": len(ms) > i + n}
    elif a[:3] == ["im", "message", "send"]:
        st["seq"] += 1
        m = {"msgId": "s%d" % st["seq"], "msgType": opt("--msg-type"), "content": opt("--content"), "fromOpenId": "me", "sendTime": t(st["seq"])}
        rid = opt("--reply-msg-id")
        if rid:
            src = next((x for x in st["msgs"] if x["msgId"] == rid), {})
            root = ((src.get("param") or {}).get("replyRootMsgId")) or rid
            m["param"] = {"replyMsgId": rid, "replyRootMsgId": root, "replySummary": (src.get("content") or "")[:20]}
        st["msgs"].append(m); st["sent"].append(m)
        out = {} if st.get("noId") else {"msgId": m["msgId"]}
    elif a[:2] == ["file", "download"]:
        import os
        f = st.get("files", {}).get(opt("--id"))
        if not f:
            save(); sys.stderr.write(json.dumps({"success": False, "error": {"type": "api", "message": "文件不存在"}}, ensure_ascii=False)); sys.exit(1)
        d = opt("--output"); os.makedirs(d, exist_ok=True)
        open(os.path.join(d, f["name"]), "w").write(f["content"])
        save(); print("downloaded %d bytes to %s" % (len(f["content"]), os.path.join(d, f["name"]))); sys.exit(0)
    else:
        save(); sys.stderr.write("unknown"); sys.exit(2)
    save()
    print(json.dumps({"success": True, "data": out}, ensure_ascii=False))
    """

    static func read() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: fakeFile)))) as? [String: Any] ?? [:]
    }
    static func write(_ j: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: j) { try? d.write(to: URL(fileURLWithPath: fakeFile)) }
    }
    /// 主人在云之家里发一条
    /// replyTo：引用回复哪条（param 里带上 replyMsgId、replyRootMsgId、replySummary，和云之家一样）
    static func say(_ text: String, type: String = "text", replyTo: String? = nil, root: String? = nil, summary: String? = nil) {
        var j = read()
        var seq = (j["seq"] as? Int) ?? 0
        seq += 1
        var ms = (j["msgs"] as? [[String: Any]]) ?? []
        var m: [String: Any] = ["msgId": "m\(seq)", "msgType": type, "content": text, "fromOpenId": "me", "sendTime": String(format: "2026-12-16 15:%02d:%02d.000", seq / 60, seq % 60)]
        if let r = replyTo {
            let src = ms.first { ($0["msgId"] as? String) == r }
            let srcRoot = ((src?["param"] as? [String: Any])?["replyRootMsgId"] as? String) ?? r
            m["param"] = ["replyMsgId": r, "replyRootMsgId": root ?? srcRoot, "replySummary": summary ?? String(((src?["content"] as? String) ?? "").prefix(20))]
        }
        ms.append(m)
        j["seq"] = seq; j["msgs"] = ms
        write(j)
    }
    /// 主人发一个附件（转发来的文件、图片）：param 里带 file_id、name、size，和云之家一样；ok=false 时下载会失败
    /// text 不为空时发成带文字的富文本
    @discardableResult
    static func sayFile(_ name: String, _ content: String, text: String? = nil, size: Int? = nil, ok: Bool = true) -> String {
        var j = read()
        var seq = (j["seq"] as? Int) ?? 0
        seq += 1
        let fid = "f\(seq)"
        var ms = (j["msgs"] as? [[String: Any]]) ?? []
        let ext = (name as NSString).pathExtension
        let file: [String: Any] = ["file_id": fid, "name": name, "ext": ext, "size": "\(size ?? content.utf8.count)", "ftype": 0]
        var m: [String: Any] = ["msgId": "m\(seq)", "fromOpenId": "me", "sendTime": String(format: "2026-12-16 15:%02d:%02d.000", seq / 60, seq % 60)]
        if let t = text { m["msgType"] = "richText"; m["content"] = t + " [图片]"; m["param"] = ["images": [file]] }
        else { m["msgType"] = "file"; m["content"] = "[文件] " + name; m["param"] = file }
        ms.append(m)
        var files = (j["files"] as? [String: Any]) ?? [:]
        if ok { files[fid] = ["name": name, "content": content] }
        j["seq"] = seq; j["msgs"] = ms; j["files"] = files
        write(j)
        return "m\(seq)"
    }
    static var lastId: String { ((read()["msgs"] as? [[String: Any]])?.last?["msgId"] as? String) ?? "" }
    static var calls: [String] { (read()["calls"] as? [String]) ?? [] }
    static var sent: [[String: Any]] { (read()["sent"] as? [[String: Any]]) ?? [] }
    static func set(_ k: String, _ v: Any) { var j = read(); j[k] = v; write(j) }

    static func setup(only: Bool = true) {
        let bin = (home as NSString).appendingPathComponent("fakebin")
        try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let exe = (bin as NSString).appendingPathComponent("yzj-cli")
        try? script.replacingOccurrences(of: "__FILE__", with: fakeFile).write(toFile: exe, atomically: true, encoding: .utf8)
        chmod(exe, 0o755)
        write(["calls": [], "sent": [], "seq": 2, "auth": false, "rate": 0,
               "msgs": [["msgId": "m1", "msgType": "text", "content": "很早以前的一句", "fromOpenId": "me", "sendTime": "2026-12-16 15:00:01.000"],
                        ["msgId": "m2", "msgType": "other", "content": "安全提示", "fromOpenId": "me", "sendTime": "2026-12-16 15:00:02.000"]]])
        // unit 只找得到假的；真总管要找得到本机的 AI，假的 yzj-cli 排在最前面
        ToolFinder.setTestDirs([bin], only: only)
        ToolSwitch.memory = [:]
        YzjSelfChat.memoryEnabled = true
    }

    /// 等它闲下来（没在处理、没在排队）
    static func idle(_ y: YzjSelfChat, _ t: TimeInterval = 20) async {
        _ = await Hub.wait(t) { !y.working && y.queued == 0 }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard let h = env["NOTCH_HOME"], h.hasPrefix("/tmp") || h.hasPrefix("/private") || h.contains("/T/") else {
            print("[yzj] 要把 NOTCH_HOME 指到临时目录再跑"); done(2); return
        }
        home = h
        YzjLog.memory = []
        ActionStore.shared.quiet = true
        TopicStore.shared.paused = true
        setup(only: mode == "unit" || mode == "todo")
        Task {
            if mode == "todo" { await todoTest() } else if mode == "unit" { await unit() } else { await real(mode) }
            print(fails == 0 ? "[yzj] 全部通过" : "[yzj] 有 \(fails) 项没过")
            done(fails == 0 ? 0 : 1)
        }
    }

    static func todoTest() async {
        func notice(_ number: Int, _ event: String) -> YzjTodo {
            let it = TodoItem(id: "orca:test:\(number)", source: "Orca", owner: "test", number: number,
                              title: "测试", eventId: event, gist: "", decisions: [
                                TodoDecision(question: "怎么处理？", replies: [TodoReply(label: "继续", recommended: true)])
                              ], replyTarget: "chat")
            return YzjTodo(key: AITodoStore.sendKey(it), quote: .todo(it), title: it.title)
        }
        var list = [notice(1, "a"), notice(2, "b")]
        var received = [String]()
        func make() -> YzjSelfChat {
            let y = YzjSelfChat()
            y.todoSource = { list }
            y.handler = { text, thread, bg, _, _, _ in
                received.append(text + (bg ?? ""))
                return (true, "已处理", nil)
            }
            return y
        }
        let y = make()
        await y.tick(); await y.tick(); await y.tick(); await idle(y)
        check("两条分别发，带推荐项且不自答", sent.count == 2 && received.isEmpty && (sent.first?["content"] as? String)?.contains("继续（推荐）") == true)
        guard let id = sent.first?["msgId"] as? String else { return }
        let z = make()
        await z.tick()
        check("重启不重发", sent.count == 2)
        say("选推荐", replyTo: id)
        await z.tick(); await idle(z)
        check("引用第一条准确交给总管", received.count == 1 && received.first?.contains("orca:test:1") == true && sent.count == 3)
        list[0] = notice(1, "new")
        set("noId", true)
        await z.tick()
        check("新一轮重新提醒", sent.count == 4)
        let latest = sent.last?["msgId"] as? String
        say("选推荐", replyTo: id)
        await z.tick(); await idle(z)
        check("旧引用不执行", received.count == 1 && (sent.last?["content"] as? String)?.contains("没有执行") == true)
        say("分析一下", replyTo: latest)
        await z.tick(); await idle(z)
        check("无发送编号时按摘要定位", received.count == 2 && received.last?.contains("orca:test:1") == true)
    }

    static func unit() async {
        print("[yzj] 解析")
        let rate = YzjSelfChat.classify(code: 1, out: Data(), err: Data(#"{"error":{"type":"api","subtype":"rate_limit","code":10000429,"message":"请求过于频繁"}}"#.utf8))
        check("限流信封认成限流", failOf(rate) == .rateLimit)
        check("只有文字「请求过于频繁」也认成限流", failOf(YzjSelfChat.classify(code: 1, out: Data(), err: Data("请求过于频繁".utf8))) == .rateLimit)
        check("登录过期认出来", failOf(YzjSelfChat.classify(code: 3, out: Data(), err: Data())) == .auth)
        if case .success = YzjSelfChat.classify(code: 0, out: Data(#"{"success":true,"data":{}}"#.utf8), err: Data()) { check("成功的认成成功", true) } else { check("成功的认成成功", false) }
        check("两段一样的私聊是自聊", YzjSelfChat.isSelfChat(["groupId": "ab-ab", "groupType": 1]))
        check("两个人的私聊不是", !YzjSelfChat.isSelfChat(["groupId": "ab-cd", "groupType": 1]))
        check("群不是", !YzjSelfChat.isSelfChat(["groupId": "ab-ab", "groupType": 2]))
        let long = YzjSelfChat.fit(String(repeating: "长", count: 3000))
        check("太长的截断并提示去应用里看", long.count < 1600 && long.contains(appName + "「助手」页签里看全文") && !long.contains("桌宠"))
        check("总管分派里写了 quick 的认成马上有结果", AssistantStore.isQuick(#"{"tasks":[{"bot":"conv","task":"查进行中的对话"}],"quick":true}"#)
              && !AssistantStore.isQuick(#"{"tasks":[{"bot":"conv","task":"改三条"}]}"#) && !AssistantStore.isQuick("随便一句"))
        check("给总管的说明里写了怎么判断要不要先回「收到」", AssistantStore.yzjNote.contains("\"quick\":true") && AssistantStore.yzjNote.contains("收到，处理中"))
        check("多行的用 Markdown 发", YzjSelfChat.looksMarkdown("一\n二") && !YzjSelfChat.looksMarkdown("一句话"))

        var got: [String] = []
        var threads: [String] = []
        var bgs: [String?] = []
        var fns: [String?] = []
        var block = false
        var shift: TimeInterval = 0
        var judged = 0
        var judgeSays: String? = "否"
        var bossJudged: [Bool] = []
        var notes: [String] = []
        func make() -> YzjSelfChat {
            let y = YzjSelfChat()
            y.now = { Date().addingTimeInterval(shift) }
            y.judge = { _ in judged += 1; return judgeSays }
            y.seeImage = { _ in .success("图里是一个报错弹窗，写着：连接超时") }
            y.handler = { text, th, bg, files, j, long in
                got.append(text); threads.append(th); bgs.append(bg); fns.append(files); bossJudged.append(j != nil); notes.append(j?.note ?? "")
                // 总管顺带判断接话：说「接着 / 追问」的接着这个对话，说「前一个」的接着前一个，其余算新问题
                let tp: String? = j == nil || text.contains("接着") || text.contains("追问") ? nil : text.contains("前一个") ? "prev" : "new"
                func out(_ ok: Bool, _ t: String) -> (ok: Bool, text: String, topic: String?) { (ok, t, tp) }
                if text.contains("要文件") { return out(true, "请把日志文件发我，我看一下") }
                if text.contains("问我") { return out(true, "要改成测试中还是已完成？") }
                if block { while block { try? await Task.sleep(nanoseconds: 100_000_000) } }
                try? await Task.sleep(nanoseconds: 100_000_000)
                // 「转交」：总管判断要交给 bot 做、得等一会儿；「慢」：总管没给判断但做了很久
                if text.contains("转交") { long() }
                try? await Task.sleep(nanoseconds: text.contains("慢") ? 1_200_000_000 : 200_000_000)
                if text.contains("失败") { return out(false, "测试用的失败原因") }
                if text.contains("长") { return out(true, "第一行\n" + String(repeating: "很长的结果", count: 600)) }
                return out(true, "做好了：" + text)
            }
            y.ackDelay = 0.8
            y.attachWait = 2
            return y
        }

        print("[yzj] 第一次打开")
        let y = make()
        await y.tick()
        check("会话列表翻到第 2 页找到自聊", y.state.groupId == "me-me", y.state.groupId ?? "nil")
        check("以当时最后一条为起点，不处理以前的", y.state.cursor == "m2" && got.isEmpty, y.state.cursor ?? "nil")
        let n0 = calls.count
        await y.tick()
        check("没新消息时只发一个请求，不再刷会话列表", calls.count == n0 + 1 && calls.last == "im message list", calls.suffix(2).joined(separator: " | "))

        print("[yzj] 小灵与独立监听共用开关")
        var probes = 0
        var signal = YzjSecretary.latest("m2")
        y.secretaryProbe = { group in
            probes += 1
            check("只检查自己的会话", group == "me-me")
            return signal
        }
        let beforeProbe = calls.count
        await y.tick(); await y.tick()
        check("小灵快照未变，不查 CLI", probes == 2 && calls.count == beforeProbe && y.status.contains("小灵"))
        signal = .limited
        await y.tick()
        check("小灵限流时不追加 CLI 请求", calls.count == beforeProbe && y.status.contains("限流"))
        signal = .independent
        await y.tick()
        check("小灵退出，立即恢复原有查询", calls.count == beforeProbe + 1 && y.status.contains("独立"))
        let stamp = Date()
        let ok = YzjSecretary.Status(provider: "cli", ready: true, issue: "", last_poll: stamp.timeIntervalSince1970)
        check("正常同步时返回编号", ok.signal(now: stamp, latest: "m2") == .latest("m2"))
        check("同步过期恢复独立查询", ok.signal(now: stamp.addingTimeInterval(91), latest: "m2") == .independent)
        let limited = YzjSecretary.Status(provider: "cli", ready: false, issue: "10000429", last_poll: 0)
        check("识别小灵的限流状态", limited.signal(now: stamp, latest: "m2") == .limited)
        YzjSelfChat.memoryEnabled = false
        await y.tick()
        YzjSelfChat.memoryEnabled = true
        ToolSwitch.memory = ["yzj-cli": false]
        await y.tick()
        ToolSwitch.memory = [:]
        check("任一开关关闭，既不探测小灵也不调用 CLI", probes == 4 && calls.count == beforeProbe + 1)
        signal = .latest("m2")
        await y.tick()
        check("小灵重新启动后停止空查", calls.count == beforeProbe + 1)
        print("[yzj] 读到新消息")
        say("帮我记一条备忘：买牛奶")
        say("[文件]", type: "file")
        say("系统提示", type: "other")
        say("【桌宠】以前版本发回的旧消息")
        let lastIdBeforeReply = Self.lastId
        signal = .latest(lastIdBeforeReply)
        await y.tick()
        await idle(y)
        check("文字消息交给总管，文件、系统提示、以前带【桌宠】开头的旧消息跳过", got == ["帮我记一条备忘：买牛奶"], got.joined(separator: " | "))
        check("小灵编号变化后拉齐连续消息", y.state.cursor == lastIdBeforeReply)
        y.secretaryProbe = { _ in .independent }
        let s1 = sent.map { ($0["content"] as? String) ?? "" }
        check("简单的只发一条，直接给结果，不先回「收到」", s1 == ["做好了：帮我记一条备忘：买牛奶"], s1.joined(separator: " | "))
        check("发回的消息不带任何固定开头，也没有「桌宠」字样", s1.allSatisfy { !$0.hasPrefix("【") && !$0.contains("桌宠") }, s1.joined(separator: " | "))
        check("发出去的编号都记下了", y.state.sent == sent.compactMap { $0["msgId"] as? String })
        await y.tick()
        await idle(y)
        check("下一轮读到自己发的那条（没有开头，靠编号认出），跳过，不当指令", got.count == 1 && sent.count == 1, got.joined(separator: " | "))

        print("[yzj] 要不要先回「收到」")
        say("转交：帮我把这三条需求都改成测试中")
        await y.tick(); await idle(y)
        let sa = sent.suffix(2).map { ($0["content"] as? String) ?? "" }
        check("总管判断要转交：先回「收到，处理中」（不贴原话），再发结果", sent.count == 3 && sa == ["收到，处理中", "做好了：转交：帮我把这三条需求都改成测试中"], sa.joined(separator: " | "))
        say("慢慢想的一句")
        await y.tick(); await idle(y)
        let sb = sent.suffix(2).map { ($0["content"] as? String) ?? "" }
        check("总管没判断要转交、但超过兜底时间还没做完：补发「收到，处理中」，再发结果", sent.count == 5 && sb == ["收到，处理中", "做好了：慢慢想的一句"], sb.joined(separator: " | "))
        await y.tick(); await idle(y)
        check("发回的「收到」和结果都跳过，不当指令", got.count == 3 && sent.count == 5, got.joined(separator: " | "))
        got.removeAll { $0.hasPrefix("转交：帮我把") || $0 == "慢慢想的一句" }
        check("游标推到最新一条", y.state.cursor == (read()["msgs"] as? [[String: Any]])?.last?["msgId"] as? String, y.state.cursor ?? "")

        print("[yzj] 发出去没拿到编号")
        set("noId", true)
        say("没拿到编号也别当指令")
        await y.tick(); await idle(y)
        set("noId", false)
        let gn = got.count, sn = sent.count
        await y.tick(); await idle(y)
        check("发回的消息没有开头、也没拿到编号：按发过的原文认出，不当成新指令", gn == 2 && got.count == gn && sent.count == sn && sn == 6, "got=\(got.count) sent=\(sent.count)")
        got.removeAll { $0 == "没拿到编号也别当指令" }

        print("[yzj] 排队")
        say("第一件")
        say("第二件")
        say("这次会失败")
        await y.tick()
        check("同一时间只做一条，其余排队", y.working && y.queued == 2, "working=\(y.working) queued=\(y.queued)")
        await idle(y)
        check("按顺序一条条做完", got.suffix(3) == ["第一件", "第二件", "这次会失败"], got.joined(separator: " | "))
        let last = (sent.last?["content"] as? String) ?? ""
        check("失败时发回原因", last.contains("没做成：测试用的失败原因"), last)

        print("[yzj] 一次来了不止一页")
        let g0 = got.count
        for i in 1...23 { say("连发第 \(i) 条") }
        let nl = calls.count
        await y.tick()
        let listCalls = calls[nl...].filter { $0 == "im message list" }.count
        check("一次检查里往后翻页直到没有更多（23 条翻 3 页）", listCalls == 3, "翻了 \(listCalls) 页")
        check("翻到的都排上了队", y.queued + (y.working ? 1 : 0) == 23, "queued=\(y.queued)")
        await idle(y, 60)
        check("23 条按发送顺序一条条做完，一条不漏", Array(got[g0...]) == (1...23).map { "连发第 \($0) 条" }, got[g0...].joined(separator: " | "))

        await y.tick(); await idle(y)   // 先把上面发回去的几十条「自己发的」读过去
        check("自己发回的几十条一次翻完、都跳过", got.count == g0 + 23)
        print("[yzj] 翻页中途限流")
        let g1 = got.count
        for i in 1...15 { say("限流翻页第 \(i) 条") }
        set("rateAfter", 1)
        await y.tick()
        let w = y.working, q = y.queued
        check("第 2 页限流：第 1 页的照常排队", q + (w ? 1 : 0) == 10 && y.status.contains("请求太频繁"), "queued=\(q) working=\(w) \(y.status)")
        y.clearWait()   // 不真等
        await idle(y, 60)
        check("限流前读到的 10 条照常做完", got.count == g1 + 10, "\(got.count - g1)")
        await y.tick(); await idle(y, 60)
        check("等完后接着翻，后面 5 条也做了，顺序不乱", Array(got[g1...]) == (1...15).map { "限流翻页第 \($0) 条" }, got[g1...].joined(separator: " | "))

        print("[yzj] 引用回复：接着聊还是新任务")
        shift += 3600
        say("转交：帮我查一下进行中的对话")
        let a1 = lastId
        await y.tick(); await idle(y)
        let t1 = threads.last ?? ""
        check("不引用的开新对话", t1 == a1, t1)
        let tail = sent.suffix(2)
        check("「收到」和结果都引用主人那条发", tail.allSatisfy { (($0["param"] as? [String: Any])?["replyMsgId"] as? String) == a1 })
        let res1 = (tail.last?["msgId"] as? String) ?? ""
        check("发回的「收到」和结果都记在这个对话下", tail.allSatisfy { y.thread(of: ($0["msgId"] as? String) ?? "") == a1 })
        await y.tick(); await idle(y)
        say("其中最久的是哪条？", replyTo: res1)
        await y.tick(); await idle(y)
        check("引用桌宠的结果：接着那个对话聊", threads.last == a1 && bgs.last! == nil, threads.last ?? "")
        let a2 = lastId
        await y.tick(); await idle(y)
        say("再补充一句", replyTo: a1)
        await y.tick(); await idle(y)
        check("引用自己之前的指令：也接着那个对话", threads.last == a1)
        await y.tick(); await idle(y)
        say("只认得开头那条", replyTo: "不认识的编号", root: a1)
        await y.tick(); await idle(y)
        check("直接回复的那条不认得、开头那条认得：按开头那条接着聊", threads.last == a1)
        await y.tick(); await idle(y)
        say("新的事：记个备忘")
        let b1 = lastId
        await y.tick(); await idle(y)
        check("明说换话题的，开新对话", threads.last == b1 && b1 != a1 && bossJudged.last == false)
        await y.tick(); await idle(y)
        say("这条以前的你看看", replyTo: "m1", summary: "很早以前的一句")
        let c1 = lastId
        await y.tick(); await idle(y)
        check("引用桌宠没处理过的旧消息：开新对话，带上被引用的摘要", threads.last == c1 && bgs.last! == "很早以前的一句", "\(threads.last ?? "") \(String(describing: bgs.last))")
        _ = a2
        await y.tick(); await idle(y)

        print("[yzj] 页签里同一个对话放在一起")
        let ms: [AsstMsg] = [AsstMsg(role: .user, text: "A1", thread: "a"), AsstMsg(role: .boss, text: "A1 结果", thread: "a"),
                             AsstMsg(role: .user, text: "B1", thread: "b"), AsstMsg(role: .boss, text: "B1 结果", thread: "b"),
                             AsstMsg(role: .user, text: "页签里说的"), AsstMsg(role: .user, text: "A2", thread: "a", followUp: true), AsstMsg(role: .boss, text: "A2 结果", thread: "a")]
        let order = AssistantStore.grouped(ms).map(\.text)
        check("A 的两轮排在一起，B 和页签里说的跟在后面", order == ["A1", "A1 结果", "A2", "A2 结果", "B1", "B1 结果", "页签里说的"], order.joined(separator: ","))

        print("[yzj] 附件")
        let fdir = YzjSelfChat.filesDir
        func filesLeft() -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: fdir)) ?? []).filter { $0.contains(".") } }
        // 1. 很久没聊、单独发来的附件：不回，只存
        shift += 3600
        YzjLog.memory = []
        let g0a = got.count, s0a = sent.count, j0 = judged
        let fm1 = sayFile("方案.md", "# 改造方案\n先查缓存再查库")
        await y.tick(); await idle(y)
        check("单独发来的附件：不交给总管、不回任何消息", got.count == g0a && sent.count == s0a, "got=\(got.count - g0a) sent=\(sent.count - s0a)")
        check("最近没在聊：不问 AI，直接存着", judged == j0)
        check("附件下载到数据目录、保留原名", FileManager.default.fileExists(atPath: (fdir as NSString).appendingPathComponent(fm1 + "/方案.md")), filesLeft().joined(separator: ","))
        check("记作待用附件", y.waiting(y.now()).map(\.name) == ["方案.md"], "\(y.waiting(y.now()).map(\.name))")
        let lga = (YzjLog.memory ?? []).joined()
        check("日志记了附件下载用时和结果，不记文件名和内容", lga.contains("附件下载 ") && lga.contains("ms 成功 大小=") && !lga.contains("方案") && !lga.contains("先查缓存"), lga)
        await y.tick(); await idle(y)
        // 2. 之后说要做什么：带上待用附件
        say("看下这个改造方案合理吗")
        await y.tick(); await idle(y)
        let fa = fns.last ?? nil
        check("之后发文字：连同待用附件一起交给总管（带内容和本机位置）", got.last == "看下这个改造方案合理吗" && (fa ?? "").contains("方案.md") && (fa ?? "").contains("先查缓存再查库") && (fa ?? "").contains("之前单独发来"), fa ?? "nil")
        check("这次有结果发回", (sent.last?["content"] as? String) == "做好了：看下这个改造方案合理吗")
        check("用过的附件不再算待用，本机文件清掉", y.waiting(y.now()).isEmpty && !FileManager.default.fileExists(atPath: (fdir as NSString).appendingPathComponent(fm1 + "/方案.md")), filesLeft().joined(separator: ","))
        await y.tick(); await idle(y)
        say("另一件事：记个备忘")
        await y.tick(); await idle(y)
        check("用过一次的附件下一句不再自动带上", got.last == "另一件事：记个备忘" && fns.last! == nil)
        await y.tick(); await idle(y)
        // 3. 引用某条附件消息：只用被引用的那个（文件清掉了就重下）
        say("这个方案再看一遍", replyTo: fm1, summary: "[文件] 方案.md")
        await y.tick(); await idle(y)
        check("引用附件消息：用被引用的那个，本机没有了就按编号重下", ((fns.last ?? nil) ?? "").contains("先查缓存再查库") && !((fns.last ?? nil) ?? "").contains("之前单独发来"), (fns.last ?? nil) ?? "nil")
        await y.tick(); await idle(y)
        // 4. 刚要过附件：发来就直接接着处理
        let j1 = judged
        say("要文件：帮我看看报错日志")
        let askId = lastId
        await y.tick(); await idle(y)
        let s1a = sent.count
        sayFile("err.log", "ERROR 连接超时")
        await y.tick(); await idle(y)
        let fb = (fns.last ?? nil) ?? ""
        check("上一条回复在要文件：附件发来直接接着那件事处理", got.last == "（发来了附件：「err.log」）" && threads.last == askId && fb.contains("ERROR 连接超时") && !fb.contains("之前单独发来"), "\(got.last ?? "") \(threads.last ?? "")")
        check("按规则判断，不多问一次 AI", judged == j1)
        check("处理完发回结果（只一条）", sent.count == s1a + 1, "\(sent.count - s1a)")
        await y.tick(); await idle(y)
        // 5. 带文字的附件：直接结合附件处理
        shift += 3600
        sayFile("截图.png", "PNGDATA", text: "看下这个报错")
        await y.tick(); await idle(y)
        let fc = (fns.last ?? nil) ?? ""
        check("带文字的附件：直接交给总管，图片附上看图转述", got.last == "看下这个报错" && fc.contains("截图.png") && fc.contains("连接超时") && fc.contains("这次带了附件"), "\(got.last ?? "") \(fc)")
        await y.tick(); await idle(y)
        // 6. 最近在聊、又没明说：问 AI；AI 说不是就存着不回
        let j2 = judged, s2 = sent.count, g2 = got.count
        judgeSays = "否"
        sayFile("随手.txt", "随手存的")
        await y.tick(); await idle(y)
        check("刚聊过又没明说：问一次 AI，判断不是就存着、不回", judged == j2 + 1 && sent.count == s2 && got.count == g2, "judged=\(judged - j2) sent=\(sent.count - s2)")
        judgeSays = "A"
        sayFile("接着.txt", "接着用的")
        await y.tick(); await idle(y)
        check("AI 判断是接着前面的：直接处理", got.last == "（发来了附件：「接着.txt」）" && ((fns.last ?? nil) ?? "").contains("接着用的"), got.last ?? "")
        judgeSays = "否"
        await y.tick(); await idle(y)
        // 7. 过期不带
        shift += 4 * 3600
        say("新的事：查下进行中的对话")
        await y.tick(); await idle(y)
        check("超过 3 小时的待用附件不再自动带上", got.last == "新的事：查下进行中的对话" && fns.last! == nil, (fns.last ?? nil) ?? "nil")
        check("过期的本机文件清掉", !filesLeft().contains { $0.hasSuffix("随手.txt") }, filesLeft().joined(separator: ","))
        await y.tick(); await idle(y)
        // 8. 下载失败、太大、读不了：用到时在回复里说一句
        shift += 3600
        let sf = sent.count
        sayFile("坏的.pdf", "", ok: false)
        sayFile("大视频.mp4", "x", size: 40 * 1024 * 1024)
        sayFile("数据.bin", "AB\u{0}CD")
        await y.tick(); await idle(y)
        check("这几个刚发来时都不回", sent.count == sf)
        say("把刚才几个文件整理一下")
        await y.tick(); await idle(y)
        let lastR = (sent.last?["content"] as? String) ?? ""
        check("用到时回复末尾说清原因：下载失败、太大、读不了", lastR.contains("「坏的.pdf」下载失败") && lastR.contains("「大视频.mp4」有 40.0 MB") && lastR.contains("「数据.bin」这类文件"), lastR)
        check("太大的没去下载", !filesLeft().contains { $0.hasSuffix("大视频.mp4") })
        await y.tick(); await idle(y)
        check("读附件内容的规则：文字类直接读、扩展名认图片", YzjSelfChat.textExt.contains("md") && YzjSelfChat.imageExt.contains("png"))
        check("认得出回复在要文件", YzjSelfChat.asksForFile("请把文件发我") && YzjSelfChat.asksForFile("把截图贴过来看看") && !YzjSelfChat.asksForFile("做好了：备忘已记"))
        print("[yzj] 连着发的文字和附件算一件事")
        shift += 4 * 3600
        await y.tick(); await idle(y)
        // 先文字后附件，同一次读到
        var g = got.count, sn0 = sent.count
        say("你看下这个改造方案是否合理")
        let tA = lastId
        sayFile("方案A.md", "方案A的内容")
        await y.tick(); await idle(y)
        check("先文字后附件、同一次读到：只交给总管一次，带着附件", got.count == g + 1 && got.last == "你看下这个改造方案是否合理" && ((fns.last ?? nil) ?? "").contains("方案A的内容"), got[g...].joined(separator: " | "))
        check("只回一次，引用那句文字", sent.count == sn0 + 1 && ((sent.last?["param"] as? [String: Any])?["replyMsgId"] as? String) == tA, "\(sent.count - sn0)")
        await y.tick(); await idle(y)
        // 先附件后文字，同一次读到
        g = got.count; sn0 = sent.count
        sayFile("方案B.md", "方案B的内容")
        say("帮我评估下合不合理")
        let tB = lastId
        await y.tick(); await idle(y)
        check("先附件后文字、同一次读到：只交给总管一次，带着附件", got.count == g + 1 && got.last == "帮我评估下合不合理" && ((fns.last ?? nil) ?? "").contains("方案B的内容") && !((fns.last ?? nil) ?? "").contains("之前单独发来"), got[g...].joined(separator: " | "))
        check("只回一次，引用那句文字", sent.count == sn0 + 1 && ((sent.last?["param"] as? [String: Any])?["replyMsgId"] as? String) == tB, "\(sent.count - sn0)")
        check("附件用过就不算待用", y.waiting(y.now()).isEmpty)
        await y.tick(); await idle(y)
        // 文字先到，附件下一次读取才到
        g = got.count; sn0 = sent.count
        YzjLog.memory = []
        say("看下这个文件")
        await y.tick()
        try? await Task.sleep(nanoseconds: 500_000_000)
        check("文字在说附件、附件还没到：先等着，不交给总管", got.count == g)
        sayFile("方案C.md", "方案C的内容")
        await y.tick(); await idle(y)
        check("附件下一次读取才到：等到了合成一件事，只交给总管一次", got.count == g + 1 && got.last == "看下这个文件" && ((fns.last ?? nil) ?? "").contains("方案C的内容"), got[g...].joined(separator: " | "))
        check("只回一次", sent.count == sn0 + 1, "\(sent.count - sn0)")
        check("日志记了等附件和合并", (YzjLog.memory ?? []).joined().contains("等附件 ") && (YzjLog.memory ?? []).joined().contains("到了，合成一件事"))
        await y.tick(); await idle(y)
        // 说了附件但一直没来：等一小会儿照常处理
        g = got.count
        let tw = Date()
        say("帮我看下这个方案")
        await y.tick(); await idle(y)
        let waited = Date().timeIntervalSince(tw)
        check("说了附件但没来：短等后照常交给总管（不带附件）", got.count == g + 1 && fns.last! == nil && waited >= 2 && waited < 6, "等了 \(waited) 秒")
        await y.tick(); await idle(y)
        // 普通消息不等
        YzjLog.memory = []
        let tn = Date()
        say("我有几条进行中的对话？")
        await y.tick(); await idle(y)
        check("普通消息不等附件，不变慢", !(YzjLog.memory ?? []).joined().contains("等附件") && Date().timeIntervalSince(tn) < 1.5, "\(Date().timeIntervalSince(tn))")
        // 两句文字连着发，不合并
        g = got.count
        say("第一句话")
        say("第二句话")
        await y.tick(); await idle(y)
        check("连着发的两句文字仍是两件事", Array(got[g...]) == ["第一句话", "第二句话"], got[g...].joined(separator: " | "))
        await y.tick(); await idle(y)
        check("能认出文字在说附件", YzjSelfChat.mentionsFile("你看下这个build改造方案是否合理") && YzjSelfChat.mentionsFile("看下这个") && !YzjSelfChat.mentionsFile("我有几条进行中的对话？"))
        let ra = YzjSelfChat.attachments(["msgId": "x", "msgType": "file", "param": ["file_id": "abc", "name": "a.md", "ext": "md", "size": "10756"]])
        check("真实格式的文件消息认得出附件（大小是文字）", ra.count == 1 && ra[0].fileId == "abc" && ra[0].name == "a.md" && ra[0].size == 10756 && ra[0].msg == "x")
        print("[yzj] 没引用时按上下文判断是不是接着聊")
        shift += 3600
        await y.tick(); await idle(y)
        YzjLog.memory = []
        func th(_ id: String) -> String { y.thread(of: id) ?? "" }
        say("帮我查一下进行中的对话有几条")
        let q1 = lastId
        await y.tick(); await idle(y)
        check("30 分钟内没聊过：直接开新对话，不请总管判断", th(q1) == q1 && bossJudged.last == false, th(q1))
        say("那第二点呢")
        let q1b = lastId
        await y.tick(); await idle(y)
        check("不引用的追问（「那…」）：按规则接上前一个对话", th(q1b) == q1 && threads.last == q1 && bossJudged.last == false, th(q1b))
        say("追问一下细节")
        let q1c = lastId
        await y.tick(); await idle(y)
        check("规则判断不了：放进最近那个对话，请总管顺带判断（说明里带着最近几轮）", bossJudged.last == true && threads.last == q1 && (notes.last ?? "").contains("\"topic\":\"new\"") && (notes.last ?? "").contains("那第二点呢"), notes.last ?? "")
        check("总管判断是接着聊：留在这个对话", th(q1c) == q1, th(q1c))
        say("帮我记一条备忘：周五交周报")
        let q2 = lastId
        await y.tick(); await idle(y)
        check("总管判断是新问题：这一轮改挂到新对话", th(q2) == q2 && threads.last == q1, th(q2))
        let rq = (sent.last?["msgId"] as? String) ?? ""
        check("发回的结果也记在新对话下", th(rq) == q2)
        say("问我：把这条改个状态")
        let q3 = lastId
        await y.tick(); await idle(y)
        say("已完成")
        let q3b = lastId
        await y.tick(); await idle(y)
        check("桌宠上一条在提问，主人紧接着回的：按规则接上", th(q3b) == th(q3) && bossJudged.last == false, "\(th(q3b)) \(th(q3))")
        say("换个话题：查下明天的会")
        let q4 = lastId
        await y.tick(); await idle(y)
        check("明说换话题：按规则开新对话", th(q4) == q4 && bossJudged.last == false)
        say("前一个那件事再看看")
        let q5 = lastId
        await y.tick(); await idle(y)
        check("总管判断是接着前一个对话：挂到前一个对话下", th(q5) == th(q3), "\(th(q5)) \(th(q3))")
        let r1 = (sent.first { (($0["param"] as? [String: Any])?["replyMsgId"] as? String) == q1 }?["msgId"] as? String) ?? ""
        say("其中挂得最久的是哪条", replyTo: r1)
        let q6 = lastId
        await y.tick(); await idle(y)
        check("引用了桌宠的结果：照旧接着那个对话", th(q6) == q1 && bossJudged.last == false)
        shift += 3600
        say("那第二点呢")
        let q7 = lastId
        await y.tick(); await idle(y)
        check("隔了很久再发，像追问也开新对话", th(q7) == q7)
        let lc = (YzjLog.memory ?? []).joined()
        check("日志记了每次接话判断和依据，不记内容", lc.contains("接话判断 文字 接着对话") && lc.contains("依据=规则（追问 / 补充）") && lc.contains("依据=AI（总管顺带判断）") && lc.contains("新问题 依据=规则（30 分钟内没聊过）") && !lc.contains("第二点") && !lc.contains("周报"), lc)
        check("规则：认得出追问、换话题、桌宠在提问", YzjSelfChat.followsUp("那第二点呢") && YzjSelfChat.followsUp("改成已完成吧") && !YzjSelfChat.followsUp("帮我记一条备忘")
              && YzjSelfChat.newTopic("换个话题：查天气") && YzjSelfChat.asksForInput("要改成测试中还是已完成？") && !YzjSelfChat.asksForInput("做好了：已记下"))
        check("总管的判断从 JSON 里读出来", AssistantStore.topic(#"{"reply":"好","topic":"new"}"#) == "new" && AssistantStore.topic(#"{"tasks":[],"topic":"prev"}"#) == "prev" && AssistantStore.topic(#"{"reply":"好"}"#) == nil)
        await y.tick(); await idle(y)
        shift = 0

        print("[yzj] 长结果")
        say("给个长的")
        await y.tick(); await idle(y)
        let lr = sent.last ?? [:]
        check("长结果截断、提示去应用里看全文、用 Markdown 发", (lr["msgType"] as? String) == "md" && ((lr["content"] as? String) ?? "").contains("看全文") && ((lr["content"] as? String) ?? "").count < 1700)

        print("[yzj] 限流")
        say("限流时发的")
        set("rate", 1)
        let before = got.count
        await y.tick()
        check("遇到限流：提示请求太频繁、先等一会儿", y.status.contains("请求太频繁") && y.rateStep == 1, y.status)
        let nc = calls.count
        await y.tick()
        check("限流后等待期间不再发请求", calls.count == nc)
        y.clearWait()
        await y.tick(); await idle(y)
        check("等完后接着读，限流时发的没漏", got.count == before + 1 && got.last == "限流时发的", got.joined(separator: " | "))

        print("[yzj] 限流后逐步拉长等待，成功就恢复")
        YzjLog.memory = []
        var waits: [Int] = []
        for _ in 0..<4 {
            set("rate", 1)
            let t0 = Date()
            await y.tick()
            waits.append(Int(y.notBefore.timeIntervalSince(t0).rounded()))
            y.clearWait()
        }
        check("连续限流：等 15、30、60、60 秒", waits == [15, 30, 60, 60], "\(waits)")
        set("rate", 1)
        await y.tick()
        check("限流时状态写着还要等几秒", y.pulse().contains("云之家限流，") && y.pulse().contains("秒后再查"), y.pulse())
        y.clearWait()
        await y.tick(); await idle(y)
        check("一成功就清零，下次限流又从 15 秒起", y.rateStep == 0 && y.rateUntil == nil)
        check("成功后状态写着每 5 秒看一次", y.status.contains("每 5 秒看一次"), y.status)
        check("上次查询：刚查过", y.pulse().hasPrefix("上次查询：0 秒前") || y.pulse().hasPrefix("上次查询：1 秒前"), y.pulse())
        check("几分钟前的写成分钟", y.pulse(Date().addingTimeInterval(130)).hasPrefix("上次查询：2 分钟前"), y.pulse(Date().addingTimeInterval(130)))
        let logRate = (YzjLog.memory ?? []).joined()
        check("日志记了每次调用的用时和结果、限流等多久", logRate.contains("调用 读 ") && logRate.contains("ms 限流") && logRate.contains("等待 15s 原因=限流") && logRate.contains("等待 30s 原因=限流"), logRate.suffix(400).description)

        print("[yzj] 读超时、发消息占着锁")
        let orig = y.exec
        var timeouts: [String: TimeInterval] = [:]
        var hang = false
        var slowSend = false
        y.exec = { a, t in
            let k = a.starts(with: ["im", "message", "send"]) ? "发" : "读"
            timeouts[k] = t
            if hang && k == "读" { return ActionProc.Out(code: 15, out: Data(), err: Data(), timedOut: true, cancelled: false) }
            if slowSend && k == "发" { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            return await orig(a, t)
        }
        hang = true
        await y.tick()
        check("平时每 5 秒查一次", YzjSelfChat.interval == 5, "\(YzjSelfChat.interval)")
        check("读请求最多等 10 秒", timeouts["读"] == 10, "\(timeouts)")
        check("读超时：不额外等 30 秒，下一轮照常查", y.notBefore <= Date() && !y.problem && y.status.contains("没响应"), "\(y.status) \(y.notBefore)")
        hang = false
        say("超时后发的")
        let gt = got.count
        await y.tick(); await idle(y)
        check("超时后下一轮就读到，不漏", got.count == gt + 1 && got.last == "超时后发的", got.last ?? "")
        check("发消息最多等 20 秒", timeouts["发"] == 20, "\(timeouts)")
        await y.tick(); await idle(y)
        slowSend = true
        let ns = calls.count
        let sending = Task { await y.send("测试：慢慢发的一条") }
        try? await Task.sleep(nanoseconds: 200_000_000)
        await y.tick()
        _ = await sending.value
        slowSend = false
        let after = Array(calls[ns...])
        check("发消息占着锁时，这轮检查等它发完再查，不跳过", after == ["im message send", "im message list"], after.joined(separator: " | "))
        y.exec = orig
        await y.tick(); await idle(y)

        print("[yzj] 日志")
        YzjLog.memory = []
        say("日志里不该出现的一句话")
        await y.tick(); await idle(y)
        let lg = (YzjLog.memory ?? []).joined()
        check("读到新消息记下发送时间和晚了几秒", lg.contains("新消息 ") && lg.contains("发送于 2026-12-16") && lg.contains("晚了 ") && lg.contains("交给总管"), lg)
        check("记了发消息的调用", lg.contains("调用 发 ") && lg.contains("ms 成功"))
        check("日志不记消息内容", !lg.contains("日志里不该出现") && !lg.contains("收到，处理中"))
        YzjLog.memory = nil
        let lf = (home as NSString).appendingPathComponent("yzj-self.log")
        try? FileManager.default.removeItem(atPath: lf); try? FileManager.default.removeItem(atPath: lf + ".1")
        let keep = YzjLog.maxBytes
        YzjLog.maxBytes = 300
        for i in 0..<40 { YzjLog.write("测试行 \(i) 凑长度凑长度") }
        YzjLog.maxBytes = keep
        let sz = ((try? FileManager.default.attributesOfItem(atPath: lf))?[.size] as? NSNumber)?.intValue ?? -1
        check("日志超过上限换成 .1，只留一份旧的", FileManager.default.fileExists(atPath: lf + ".1") && sz >= 0 && sz < 600, "size=\(sz)")
        YzjLog.memory = []

        print("[yzj] 登录过期")
        set("auth", true)
        say("登录过期时发的")
        await y.tick()
        check("登录过期：停下，提示去终端登录", y.problem && y.status.contains("yzj-cli auth login"), y.status)
        let na = calls.count
        await y.tick(); await y.tick()
        check("不再每 5 秒试", calls.count == na)
        set("auth", false)
        y.clearWait()
        await y.tick(); await idle(y)
        check("登录好后接着读，期间发的也做了", got.last == "登录过期时发的" && !y.problem, got.last ?? "")

        print("[yzj] 重启")
        block = true
        say("重启前没做完的")
        await y.tick()
        _ = await Hub.wait(5) { got.last == "重启前没做完的" }
        check("正在做的那条还没推进游标", y.state.cursor != (read()["msgs"] as? [[String: Any]])?.last?["msgId"] as? String)
        // 模拟桌宠退出：这个实例不再动，新开一个从文件里读游标
        block = false
        let ySaved = y.state
        y.resetMemoryOnly()
        let doneBefore = got.count
        say("重启期间发的")
        let y2 = make()
        check("重启后读回同一个游标和自己发过的编号", y2.state.cursor == ySaved.cursor && y2.state.sent == ySaved.sent)
        await y2.tick(); await idle(y2)
        check("重启后：没做完的那条再做，重启期间发的也做", Array(got.suffix(2)) == ["重启前没做完的", "重启期间发的"] && got.count == doneBefore + 2, got.suffix(3).joined(separator: " | "))
        await y2.tick(); await idle(y2)
        check("做完的不再做第二遍", got.count == doneBefore + 2)

        print("[yzj] 开关")
        YzjSelfChat.memoryEnabled = false
        say("关掉后发的")
        let nk = calls.count
        await y2.tick()
        check("开关关着不查", calls.count == nk && !y2.active)
        YzjSelfChat.memoryEnabled = true
        ToolSwitch.memory = ["yzj-cli": false]
        await y2.tick()
        check("云之家命令行关着也不查", calls.count == nk && !y2.active)
        ToolSwitch.memory = [:]

        print("[yzj] 关掉再打开")
        await y2.tick(); await idle(y2)
        let gz = got.count
        block = true
        say("关前正在做的"); say("关前排队的")
        await y2.tick()
        _ = await Hub.wait(5) { y2.working }
        YzjSelfChat.memoryEnabled = false
        y2.refresh()
        check("关掉后排队里没开始的不做了", y2.queued == 0)
        block = false
        _ = await Hub.wait(10) { !y2.working }
        try? await Task.sleep(nanoseconds: 100_000_000)
        check("关掉时正在做的那条做完", Array(got.suffix(from: gz)) == ["关前正在做的"], got.suffix(from: gz).joined(separator: " | "))
        say("关着期间发的1"); say("关着期间发的2")
        let nk2 = calls.count
        await y2.tick()
        check("关着不查也不交给总管", calls.count == nk2 && got.count == gz + 1)
        YzjSelfChat.memoryEnabled = true
        y2.restartFromNow()
        await y2.tick(); await idle(y2)
        let lastId = (read()["msgs"] as? [[String: Any]])?.last?["msgId"] as? String
        check("重新打开：以那一刻最后一条为起点，关着期间的不补", y2.state.cursor == lastId && got.count == gz + 1, y2.state.cursor ?? "nil")
        say("打开后发的")
        await y2.tick(); await idle(y2)
        check("重新打开后新发的照常处理", got.last == "打开后发的" && got.count == gz + 2, got.suffix(2).joined(separator: " | "))
    }

    /// 真的总管：kiro / lingee
    static func real(_ mode: String) async {
        guard let b = AssistBackend(rawValue: mode) else { print("[yzj] 不认识的底层 \(mode)"); fails += 1; return }
        if let e = HubServer.shared.start() { print("[yzj] 后台入口起不来：\(e)"); fails += 1; return }
        let a = AssistantStore.shared
        a.backend = b
        a.clear()
        a.autoAnswer = false
        let y = YzjSelfChat()
        print("[yzj] ===== \(b.label)：第一次打开")
        await y.tick()
        check("认出自聊、定好起点", y.state.groupId == "me-me" && y.state.cursor == "m2")
        let ask = env("NOTCH_YZJ_PROMPT") ?? "我有几条进行中的对话？"
        say(ask)
        let t0 = Date()
        await y.tick()
        _ = await Hub.wait(900) { !y.working && y.queued == 0 }
        print("[yzj] 用时 \(Int(Date().timeIntervalSince(t0))) 秒")
        for l in (YzjLog.memory ?? []) where l.contains("先回处理中") { print("  " + l.trimmingCharacters(in: .newlines)) }
        for m in a.messages { AssistantTest.dump(m) }
        for m in sent { print("  发回云之家（\(m["msgType"] ?? "")）：\(((m["content"] as? String) ?? "").replacingOccurrences(of: "\n", with: " ⏎ ").prefix(400))") }
        check("助手页签里有这句话，标着来自云之家", a.messages.contains { $0.role == .user && $0.source == "yzj" && $0.text == ask })
        check("总管有汇报", a.messages.contains { $0.role == .boss && !$0.text.isEmpty })
        let s = sent.map { ($0["content"] as? String) ?? "" }
        let quick = a.messages.contains { $0.role == .boss } && !a.messages.contains { $0.role == .helper }
        print("[yzj] 发回 \(s.count) 条（\(quick ? "总管直接答" : "转交了 bot")）")
        check("发回结果：只有一条结果，或先回一句不贴原话的「收到，处理中」再发结果",
              !s.isEmpty && !s.last!.contains("没做成") && (s.count == 1 || (s.count == 2 && s[0] == YzjSelfChat.ackText)), s.joined(separator: " | "))
        let users = a.messages.filter { $0.role == .user }.count
        let n1 = sent.count
        await y.tick(); await idle(y)
        check("下一轮读到自己发回的，不当指令", a.messages.filter { $0.role == .user }.count == users && sent.count == n1)
        // 引用桌宠的结果接着问：同一个总管对话，能接上上一轮
        let res = (sent.last?["msgId"] as? String) ?? ""
        let follow = env("NOTCH_YZJ_FOLLOW") ?? "刚才说的那个数，再加 100 是多少？只回数字"
        say(follow, replyTo: res)
        await y.tick()
        _ = await Hub.wait(900) { !y.working && y.queued == 0 }
        let th = a.messages.first { $0.role == .user && $0.text == ask }?.thread
        let f = a.messages.first { $0.role == .user && $0.text == follow }
        print("[yzj] 接着问：")
        for m in sent.suffix(2) { print("  发回云之家：\(((m["content"] as? String) ?? "").replacingOccurrences(of: "\n", with: " ⏎ ").prefix(300))") }
        check("引用回复的一句接在同一个对话里", th != nil && f?.thread == th && f?.followUp == true)
        check("接着问也有结果发回", sent.count > n1 && !((sent.last?["content"] as? String) ?? "").contains("没做成"))
    }

    static func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k].flatMap { $0.isEmpty ? nil : $0 } }
}
