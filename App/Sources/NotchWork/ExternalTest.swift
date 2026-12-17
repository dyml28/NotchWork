import Foundation

/// 外部 bot 的无 AI 检查（NOTCH_ASSIST_TEST=unit 里跑）：用假的 orca 和假的 linky，不连真的 Orca / Build。
/// 查：登记（添加、重名自动加来源、不能重复加、改名改职责、移除）、名单拼装（总管和 bot 看到的都带上外部 bot 并标来源、
/// 没登记的分派不认）、continue 字段、每个对话各记各的最近对话和给总管的「可以接着」说明、orca 命令行输出解析、
/// 新开 / 接着 / 接不上改新开 / bot 不在了 / Orca 没开 / 超时 / 停止，以及总管（假 Build）派给外部 Orca bot 和 Build 智能体的整轮。
@MainActor
enum ExternalTest {
    /// 假 orca：会话存在 sessions.json；hang 文件在时对话一直 working；down 文件在时一律报没开
    static let fake = #"""
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ["NW_FAKE_ORCA_DIR"]
    a = sys.argv[1:]
    open(os.path.join(d, "calls.log"), "a").write(json.dumps({"args": a, "orcaEnv": any(k.startswith("ORCA_") for k in os.environ)}, ensure_ascii=False) + "\n")
    def out(r):
        print(json.dumps({"id": "x", "ok": True, "result": r}, ensure_ascii=False)); sys.exit(0)
    def fail(msg, rc=1):
        print(json.dumps({"id": "x", "ok": False, "error": {"message": msg}}, ensure_ascii=False)); sys.exit(rc)
    if os.path.exists(os.path.join(d, "down")):
        sys.stderr.write("Error: Orca is not running\n"); sys.exit(1)
    sp = os.path.join(d, "sessions.json")
    ss = json.load(open(sp)) if os.path.exists(sp) else {}
    def save(): json.dump(ss, open(sp, "w"), ensure_ascii=False)
    def sid(x): return x.replace("orca_session_id:", "")
    if a[:2] == ["bot", "list"]:
        bp = os.path.join(d, "bots.json")
        out({"bots": json.load(open(bp)) if os.path.exists(bp) else [{"id": "o1", "name": "研发助手", "specialty": "读写缺陷", "agent": "kiro", "paused": False}]})
    elif a[:2] == ["worktree", "ps"]:
        out({"worktrees": [{"worktreeId": "folder:w1", "bot": "研发助手", "botHome": True}, {"worktreeId": "r::/x", "bot": "研发助手", "botHome": None}]})
    elif a[:2] == ["agent", "list"]:
        out({"agents": []})
    elif a[:2] == ["agent", "launch"]:
        p = a[a.index("--prompt") + 1]
        n = "s%d" % (len(ss) + 1)
        ss[n] = {"entries": [{"kind": "message", "role": "user", "text": p}, {"kind": "tool", "name": "查"}, {"kind": "message", "role": "assistant", "text": "中间的话"},
                             {"kind": "message", "role": "assistant", "text": "回复1：" + p[-20:]}], "shows": 0, "wt": a[a.index("--worktree") + 1]}
        save()
        out({"outcome": {"kind": "chat", "sessionId": n}, "receipt": {"detail": "chat"}})
    elif a[:2] == ["agent", "show"]:
        s = ss.get(sid(a[2]))
        if s is None: fail("no such agent")
        s["shows"] += 1; save()
        st = "working" if os.path.exists(os.path.join(d, "hang")) or s["shows"] < 2 else "done"
        out({"places": [{"state": st}]})
    elif a[:2] == ["agent", "read"]:
        s = ss.get(sid(a[2]))
        if s is None: fail("no such agent")
        out({"entries": s["entries"], "state": "done"})
    elif a[:2] == ["agent", "send"]:
        s = ss.get(sid(a[2]))
        if s is None: fail("No chat with that session")
        t = a[3]
        n = sum(1 for e in s["entries"] if e.get("role") == "user") + 1
        s["entries"] += [{"kind": "message", "role": "user", "text": t}, {"kind": "message", "role": "assistant", "text": "回复%d：%s" % (n, t[-20:])}]
        save()
        out({"receipt": {"requestId": "rq-%s-%d" % (sid(a[2]), n)}})
    elif a[:2] == ["agent", "wait"]:
        out({"status": "done", "requestId": a[2]})
    else:
        fail("fake orca 不认识 " + " ".join(a))
    """#

    static func unit() async -> Int {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        let fm = FileManager.default
        print("\n[外部 bot：orca 输出解析]")
        let bots = OrcaBots.parseBots(["bots": [["id": "o1", "name": "研发助手", "specialty": " 读写缺陷 ", "agent": "kiro"], ["id": "o2", "name": "停了的", "paused": true], ["name": "没编号"]]])
        ok("bot list：名字、职责（specialty）、编号、agent；暂停的标出来；没编号的不要", bots.count == 2 && bots[0] == ExtCandidate(source: .orca, ref: "o1", name: "研发助手", desc: "读写缺陷", agent: "kiro") && bots[1].note != nil, "\(bots)")
        ok("工作区：worktree ps 里 bot 名字对、botHome 的那个", OrcaBots.parseHome(ps: ["worktrees": [["worktreeId": "r::/a", "bot": "A"], ["worktreeId": "folder:h", "bot": "A", "botHome": true]]], bot: "A") == "folder:h")
        ok("工作区退路：agent list 里 workspace 对上的文件夹工作区", OrcaBots.parseHome(agents: ["agents": [["workspace": "A", "worktreeId": "r::/x"], ["workspace": "A", "worktreeId": "folder:k"]]], bot: "A") == "folder:k")
        ok("launch：取 outcome.sessionId（去掉前缀）", OrcaBots.parseLaunch(["outcome": ["sessionId": "orca_session_id:abc"]]) == "abc" && OrcaBots.parseLaunch(["outcome": ["kind": "terminal"]]) == nil)
        ok("send：取 receipt.requestId", OrcaBots.parseSend(["receipt": ["requestId": "r9"]]) == "r9")
        ok("show：取 places[0].state", OrcaBots.parseState(["places": [["state": "blocked"]]]) == "blocked")
        let rd: [String: Any] = ["entries": [["kind": "message", "role": "user", "text": "旧问题"], ["kind": "message", "role": "assistant", "text": "旧回答"],
                                             ["kind": "message", "role": "user", "text": "（桌宠转交）查缺陷"], ["kind": "message", "role": "assistant", "text": "先看看"],
                                             ["kind": "tool", "name": "x"], ["kind": "message", "role": "assistant", "text": " 有 3 条 "],
                                             ["kind": "message", "role": "user", "text": "别的邮件"], ["kind": "message", "role": "assistant", "text": "  "]]]
        ok("read：我们那条后面最后一条 assistant 回复（中间的话、后来别人的消息不算）", OrcaBots.lastReply(rd, sent: "（桌宠转交）查缺陷") == "有 3 条", OrcaBots.lastReply(rd, sent: "（桌宠转交）查缺陷") ?? "nil")
        ok("read：认不出我们那条时从最后一条主人消息往后找，没有回复就是 nil", OrcaBots.lastReply(rd, sent: "对不上") == nil && OrcaBots.lastReply(["entries": []], sent: "x") == nil)

        // 准备：假 orca、假 linky、测试数据目录里的登记
        let dir = NSTemporaryDirectory() + "nw-fake-orca-\(UUID().uuidString.prefix(6))"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        fm.createFile(atPath: dir + "/orca", contents: Data(fake.utf8), attributes: [.posixPermissions: 0o755])
        setenv("NW_FAKE_ORCA_DIR", dir, 1)
        let ldir = dir + "/linky"
        try? fm.createDirectory(atPath: ldir, withIntermediateDirectories: true)
        fm.createFile(atPath: ldir + "/linky", contents: Data(BuildTest.fake.utf8), attributes: [.posixPermissions: 0o755])
        setenv("NW_FAKE_LINKY_DIR", ldir, 1)
        setenv("ORCA_SESSION_ID", "should-not-leak", 1)
        let keep = (OrcaRun.exeOverride, OrcaRun.pollEvery, OrcaRun.settle, BuildRuntime.exeOverride, ToolSwitch.memory)
        OrcaRun.exeOverride = dir + "/orca"; OrcaRun.pollEvery = 0.05; OrcaRun.settle = 0
        BuildRuntime.exeOverride = ldir + "/linky"; BuildRuntime.memoryOnly = true; BuildRuntime.forgetOptions(); ToolSwitch.memory = [:]
        try? fm.removeItem(atPath: ExternalBots.path); try? fm.removeItem(atPath: ExtMemory.path); ExtMemory.reset()
        defer {
            OrcaRun.exeOverride = keep.0; OrcaRun.pollEvery = keep.1; OrcaRun.settle = keep.2
            BuildRuntime.exeOverride = keep.3; BuildRuntime.memoryOnly = false; BuildRuntime.forgetOptions(); ToolSwitch.memory = keep.4
            unsetenv("ORCA_SESSION_ID")
            for x in ExternalBots.all() { try? ExternalBots.remove(x.key) }
            try? fm.removeItem(atPath: ExternalBots.path); try? fm.removeItem(atPath: ExtMemory.path); ExtMemory.reset()
            try? fm.removeItem(atPath: dir)
        }
        func calls() -> [[String: Any]] {
            ((try? String(contentsOfFile: dir + "/calls.log", encoding: .utf8)) ?? "").split(separator: "\n")
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        func args() -> [[String]] { calls().compactMap { $0["args"] as? [String] } }
        func resetLog() { try? fm.removeItem(atPath: dir + "/calls.log") }

        print("\n[外部 bot：登记]")
        ok("没登记时名单里没有外部 bot，总管说明里也没有外部规则", ExternalBots.all().isEmpty && !(AssistFiles.coordinator() ?? "").contains("## 外部 bot"))
        guard case .success(let oc) = await OrcaBots.candidates(), let rd1 = oc.first else { ok("从假 orca 列出 bot", false); return fails }
        ok("从 orca bot list 列出可添加的", oc.map(\.name) == ["研发助手"])
        let ok1 = (try? ExternalBots.add(rd1)) ?? ""
        let x = ExternalBots.get(ok1)
        ok("添加：职责默认用 specialty，名字用它的名字，键是桌宠生成的", x?.name == "研发助手" && x?.brief == "读写缺陷" && x?.source == .orca && x?.ref == "o1" && ok1.hasPrefix("x") && AssistFiles.validKey(ok1))
        ok("同一个不能加两次", (try? ExternalBots.add(rd1)) == nil)
        let clash = ExtCandidate(source: .build, ref: "agent-zz", name: "备忘 bot", desc: "")
        let ck = (try? ExternalBots.add(clash)) ?? ""
        ok("和已有 bot 重名时自动加上来源", ExternalBots.get(ck)?.name == "备忘 bot（Build）", ExternalBots.get(ck)?.name ?? "")
        ok("改名撞名：写原因、名字不改，职责照存", ((try? ExternalBots.update(ck, name: "研发助手", brief: "新职责")) ?? nil)?.contains("名字重复") == true && ExternalBots.get(ck)?.name == "备忘 bot（Build）" && ExternalBots.get(ck)?.brief == "新职责")
        _ = try? ExternalBots.update(ck, name: "日报智能体", brief: "新职责")
        ok("改名：马上用上新名字", ExternalBots.get(ck)?.name == "日报智能体" && AssistFiles.name(ck) == "日报智能体", AssistFiles.name(ck))
        ok("客户端列表里列出来、标外部", BotAdmin.entries().contains { $0.key == ok1 && $0.kind == .external && $0.name == "研发助手" })
        ok("移除：名单里没了", (try? ExternalBots.remove(ck)) != nil && !AssistFiles.keys.contains(ck) && !BotAdmin.entries().contains { $0.key == ck })

        print("\n[外部 bot：名单拼装]")
        let roster = AssistFiles.roster()
        ok("总管的名单 = 本地 bot + 外部 bot，外部的标来源", roster.contains("- note（备忘 bot，内置）") && roster.contains("- \(ok1)（研发助手，外部 · Orca bot）：读写缺陷"), roster)
        ok("有外部 bot 时总管说明里有外部 bot 的规则（continue、只有主人添加的）", (AssistFiles.coordinator() ?? "").contains("## 外部 bot") && (AssistFiles.coordinator() ?? "").contains("\"continue\":true"))
        ok("分派认外部 bot 的键，continue 读出来（true / \"true\"），没写就是新开",
           AssistantStore.parsePlan("{\"tasks\":[{\"bot\":\"\(ok1)\",\"task\":\"t\",\"continue\":true},{\"bot\":\"note\",\"task\":\"u\",\"continue\":\"true\"},{\"bot\":\"conv\",\"task\":\"v\"}]}")
            == .tasks([.init(helper: ok1, task: "t", cont: true), .init(helper: "note", task: "u", cont: true), .init(helper: "conv", task: "v")]))
        ok("没登记的外部 bot 分派不认", AssistantStore.parsePlan("{\"tasks\":[{\"bot\":\"xdeadbeef\",\"task\":\"t\"}]}") == .reply("{\"tasks\":[{\"bot\":\"xdeadbeef\",\"task\":\"t\"}]}"))
        let hs = AssistFiles.helperSystem(AssistFiles.load("note")!, token: "t", chain: ["note"])
        ok("本地 bot 看到的别的 bot 里也有外部 bot（标来源、写了只读要写明）", hs.contains("\(ok1)（研发助手，外部 · Orca bot）") && hs.contains("标「外部」"))
        ok("bot ask 能叫已登记的外部 bot，链路限制照旧", AssistChain.check(chain: ["note"], to: ok1, known: AssistFiles.keys) == nil
           && AssistChain.check(chain: ["note", ok1], to: ok1, known: AssistFiles.keys) != nil
           && AssistChain.check(chain: ["a", "b", "c"], to: ok1, known: AssistFiles.keys + ["a", "b", "c"]) != nil
           && AssistChain.check(chain: ["note"], to: "xdeadbeef", known: AssistFiles.keys) != nil)
        ok("bot list 里外部 bot 带来源", AssistantStore.rosterJSON().contains { ($0["key"] as? String) == ok1 && ($0["source"] as? String) == "Orca bot" })

        print("\n[外部 bot：续还是新开]")
        let now = Date()
        ok("没记过：没有可接着的，总管说明里不提", ExtMemory.resolve("", x!, cont: true) == nil && ExtMemory.bossNote("").isEmpty)
        ExtMemory.record("", ok1, session: "sA", task: "查我名下的缺陷", reply: "有 3 条", fresh: true, now: now)
        ExtMemory.record("yzj-1", ok1, session: "sB", task: "查需求", reply: "2 条", fresh: true, now: now)
        ok("总管说 continue 才接着，接的是这个对话里记的那个", ExtMemory.resolve("", x!, cont: true)?.session == "sA" && ExtMemory.resolve("", x!, cont: nil) == nil && ExtMemory.resolve("yzj-1", x!, cont: true)?.session == "sB")
        let bn = ExtMemory.bossNote("", now: now.addingTimeInterval(600))
        ok("告诉总管：可以接着的外部 bot、上次在做什么、多久前", bn.contains("\(ok1)（研发助手）") && bn.contains("查我名下的缺陷") && bn.contains("10 分钟前") && bn.contains("\"continue\":true"), bn)
        ok("各对话各记各的（云之家线程里不串到主对话）", !ExtMemory.bossNote("yzj-2").contains(ok1) && ExtMemory.bossNote("yzj-1").contains("查需求"))
        ok("太久以前的不再提议接着", ExtMemory.resolve("", x!, cont: true, now: now.addingTimeInterval(ExtMemory.ttl + 1)) == nil)
        ExtMemory.record("", ok1, session: "sA", task: "那最早的呢", reply: "BG-1", fresh: false, now: now)
        ExtMemory.record("", ok1, session: "sC", task: "新事", reply: "好", fresh: true, now: now)
        ok("新开的换成新对话、旧几轮清掉；接着的累积（最多 3 轮）", ExtMemory.get("", ok1)?.session == "sC" && ExtMemory.get("", ok1)?.turns.count == 1)
        let bx = ExtBot(key: "xbuild01", source: .build, ref: "agent-b", refName: "产品经理", name: "产品经理", brief: "")
        ExtMemory.record("", bx.key, session: nil, task: "拆需求", reply: "拆成 3 条", fresh: true)
        ok("Build 没有会话号，有前几轮就能接着（带摘要新开）", ExtMemory.resolve("", bx, cont: true) != nil && BuildExt.context(bx, prev: ExtMemory.get("", bx.key)).contains("拆成 3 条"))
        try? fm.removeItem(atPath: ExtMemory.path); ExtMemory.reset()

        print("\n[外部 bot：调用 Orca bot（假 orca）]")
        resetLog()
        let r1 = await OrcaBots.ask(x!, message: "（桌宠转交）查缺陷，只读", session: nil, timeout: 30, cancel: nil)
        let a1 = args()
        if case .success(let rep) = r1 {
            ok("新开：在它的主工作区开对话、读回最后一条回复", rep.session == "s1" && rep.text == "回复1：（桌宠转交）查缺陷，只读" && rep.note == nil, "\(rep)")
        } else { ok("新开", false, "\(r1)") }
        let launch = a1.first { $0.starts(with: ["agent", "launch"]) } ?? []
        ok("launch 带 agent、主工作区、chat、任务、JSON", launch.contains("kiro") && launch.contains("folder:w1") && launch.contains("chat") && launch.contains("--json") && launch.contains("（桌宠转交）查缺陷，只读"), "\(launch)")
        ok("先确认 bot 还在，再看工作区，开完看状态再读回复", a1.map { $0.prefix(2).joined(separator: " ") } == ["bot list", "worktree ps", "agent launch", "agent show", "agent show", "agent read"], "\(a1.map { $0.prefix(2).joined(separator: " ") })")
        ok("orca 命令不带 ORCA_* 环境变量", calls().allSatisfy { ($0["orcaEnv"] as? Bool) == false })
        resetLog()
        let r2 = await OrcaBots.ask(x!, message: "那最早的呢", session: "s1", timeout: 30, cancel: nil)
        if case .success(let rep) = r2 { ok("接着：发到同一个对话，等这轮结束，读回新回复", rep.session == "s1" && rep.text == "回复2：那最早的呢", "\(rep)") } else { ok("接着", false, "\(r2)") }
        ok("接着：send → wait → read，不新开", args().map { $0.prefix(2).joined(separator: " ") } == ["bot list", "agent send", "agent wait", "agent read"], "\(args())")
        let r3 = await OrcaBots.ask(x!, message: "再问", session: "gone", timeout: 30, cancel: nil)
        if case .success(let rep) = r3 { ok("上次的对话接不上：新开一个，卡片上说一句", rep.session == "s2" && (rep.note ?? "").contains("接不上"), "\(rep)") } else { ok("接不上改新开", false, "\(r3)") }
        try? "[{\"id\":\"o9\",\"name\":\"别的\"}]".write(toFile: dir + "/bots.json", atomically: true, encoding: .utf8)
        if case .failure(let f) = await OrcaBots.ask(x!, message: "m", session: nil, timeout: 30, cancel: nil) { ok("bot 在 Orca 里没了：说清楚、让去移除", f.message.contains("已经没有「研发助手」") && f.message.contains("移除"), f.message) } else { ok("bot 没了", false) }
        try? fm.removeItem(atPath: dir + "/bots.json")
        try? "".write(toFile: dir + "/down", atomically: true, encoding: .utf8)
        if case .failure(let f) = await OrcaBots.ask(x!, message: "m", session: nil, timeout: 30, cancel: nil) { ok("Orca 没开：说先打开 Orca", f.message.contains("Orca 没开"), f.message) } else { ok("Orca 没开", false) }
        try? fm.removeItem(atPath: dir + "/down")
        try? "".write(toFile: dir + "/hang", atomically: true, encoding: .utf8)
        if case .failure(let f) = await OrcaBots.ask(x!, message: "慢的", session: nil, timeout: 1.5, cancel: nil) {
            ok("超时：说没回完、去 Orca 看，记下对话号", f.message.contains("没回完") && f.session != nil, f.message)
        } else { ok("超时", false) }
        let cc = BuildCancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { cc.stop() }
        if case .failure(let f) = await OrcaBots.ask(x!, message: "停的", session: nil, timeout: 30, cancel: cc) {
            ok("停止：不再等，说它那边可能还在做", f.message.contains("已停止等待"), f.message)
        } else { ok("停止", false) }
        try? fm.removeItem(atPath: dir + "/hang")

        print("\n[外部 bot：总管派活整轮（假 Build 当总管）]")
        let s = AssistantStore.shared
        let keepB = (s.backend, s.model)
        s.clear(); s.backend = .build; s.model = nil
        try? fm.removeItem(atPath: dir + "/sessions.json"); resetLog()
        try? "{\"tasks\":[{\"bot\":\"\(ok1)\",\"task\":\"查我名下还没结束的缺陷有几条，只读\"}]}".write(toFile: ldir + "/plan.txt", atomically: true, encoding: .utf8)
        s.send("研发助手帮我查下缺陷")
        _ = await Hub.wait(60) { !s.busy }
        let c1 = s.messages.first { $0.role == .helper }
        ok("总管派给外部 Orca bot：新开对话、交回它的回复", c1?.helper == ok1 && c1?.status == "done" && (c1?.ext ?? "").contains("新开对话") && (c1?.text ?? "").hasPrefix("回复1："), "\(String(describing: c1))")
        ok("汇报写回对话", s.messages.last?.role == .boss && (s.messages.last?.text ?? "").contains("汇报"))
        ok("记下这个对话里它用的 Orca 对话", ExtMemory.get("", ok1)?.session == "s1")
        try? "{\"tasks\":[{\"bot\":\"\(ok1)\",\"task\":\"其中最早的一条是哪个，只读\",\"continue\":true}]}".write(toFile: ldir + "/plan.txt", atomically: true, encoding: .utf8)
        try? fm.removeItem(atPath: ldir + "/calls.log"); resetLog()
        s.send("那最早的一条呢")
        _ = await Hub.wait(60) { !s.busy }
        let c2 = s.messages.last { $0.role == .helper }
        let bossMsg = (((try? String(contentsOfFile: ldir + "/calls.log", encoding: .utf8)) ?? "").split(separator: "\n").first { $0.contains("主人说：") }).map(String.init) ?? ""
        ok("第二轮告诉总管：研发助手有可以接着的对话", bossMsg.contains("可以接着的外部 bot 对话") && bossMsg.contains(ok1), bossMsg)
        ok("总管说 continue：续到上次那个 Orca 对话", (c2?.ext ?? "").contains("接着上次的对话") && args().contains { $0.starts(with: ["agent", "send", "orca_session_id:s1"]) } && (c2?.text ?? "").hasPrefix("回复2："), "\(String(describing: c2))")
        // 云之家的另一个对话线程：同一个 bot 没有可接着的，总管写了 continue 也新开
        _ = await s.runExternal("另一个线程里问", source: "yzj", thread: "th-x")
        let c3 = s.messages.last { $0.role == .helper }
        ok("别的对话线程里没有可接着的：写了 continue 也新开", (c3?.ext ?? "").contains("新开") && c3?.thread == "th-x", "\(String(describing: c3?.ext))")

        // Build 智能体
        guard case .success(let bc) = await BuildExt.candidates() else { ok("列出 Build 智能体", false); return fails }
        ok("Build 名单来自 build options 的智能体，没装的标出来", bc.map(\.ref) == ["agent-x", "agent-a", "agent-b"] && bc[0].note != nil && bc[2].desc == "需求拆解、用户故事")
        let bk = (try? ExternalBots.add(bc[2])) ?? ""
        try? "{\"tasks\":[{\"bot\":\"\(bk)\",\"task\":\"拆一下需求\"}]}".write(toFile: ldir + "/plan.txt", atomically: true, encoding: .utf8)
        try? fm.removeItem(atPath: ldir + "/calls.log")
        s.send("让产品经理拆一下需求")
        _ = await Hub.wait(60) { !s.busy }
        let c4 = s.messages.last { $0.role == .helper }
        let lstarts = (((try? String(contentsOfFile: ldir + "/calls.log", encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }).filter { $0.starts(with: ["build", "chat", "start"]) }
        ok("派给 Build 智能体：用它自己（agent-b）、完全权限，交回结果", c4?.helper == bk && c4?.status == "done" && (c4?.text ?? "").contains("agent=agent-b") && (c4?.text ?? "").contains("sandbox=full-access") && (c4?.ext ?? "").contains("灵基 Build 智能体"), "\(String(describing: c4))")
        ok("Build 智能体那一次带的是这个智能体", lstarts.contains { $0.contains("agent-b") && !$0.contains("--model") })
        var lst = ExternalBots.all(); if let i = lst.firstIndex(where: { $0.key == bk }) { lst[i].ref = "agent-gone" }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(lst).write(to: URL(fileURLWithPath: ExternalBots.path))
        try? await Task.sleep(nanoseconds: 2_100_000_000)   // 等登记的短缓存过期
        s.send("让产品经理再拆一下")
        _ = await Hub.wait(60) { !s.busy }
        let c5 = s.messages.last { $0.role == .helper }
        ok("Build 里没这个智能体了：说清楚、让去移除", c5?.status == "failed" && (c5?.text ?? "").contains("已经没有") && (c5?.text ?? "").contains("移除"), c5?.text ?? "")
        try? fm.removeItem(atPath: ldir + "/plan.txt")
        s.clear(); s.backend = keepB.0; s.model = keepB.1
        return fails
    }
}
