import Foundation

/// 灵基 Build 来源的无 AI 检查（NOTCH_ASSIST_TEST=unit 里跑）：用一个假的 linky，不连 Linky、不开 Build。
/// 查：可选项解析（已装的才给总管挑、默认取第一个已装的、模型去重）、对话三步（下发 → 等会话 → 等回复）带对参数、
/// 补充上下文的临时文件用完删掉、多台电脑在线时认出本机重试、认不出时写原因、没登录 / Build 没登录的说法、
/// 检测出不能用时助手里选不到、总管 JSON 里的 agent / why、给总管的智能体名单，以及总管和 bot 都用 Build 时整轮跑通。
@MainActor
enum BuildTest {
    /// 假 linky：按子命令回 JSON；FAKE_MODE=login 时一律报没登录，有 ambig 文件时没带 --device 报多台电脑在线
    static let fake = #"""
    #!/usr/bin/env python3
    import json, os, sys
    d = os.environ["NW_FAKE_LINKY_DIR"]
    a = sys.argv[1:]
    open(os.path.join(d, "calls.log"), "a").write(json.dumps(a, ensure_ascii=False) + "\n")
    def err(code, msg, rc=1, details=None):
        sys.stderr.write("Error: " + msg + "\n" + json.dumps({"error": {"code": code, "message": msg, "details": details or {}, "hint": ""}}) + "\n")
        sys.exit(rc)
    def opt(n):
        return a[a.index(n) + 1] if n in a else None
    if os.path.exists(os.path.join(d, "login")):
        err("unauthorized", "not logged in", 4)
    if os.path.exists(os.path.join(d, "ambig")) and "--device" not in a:
        err("build_device_ambiguous", "多台电脑在线，请加 --device", 1,
            {"devices": [{"device_id": "dev-mine", "device_name": open(os.path.join(d, "ambig")).read().strip()}, {"device_id": "dev-other", "device_name": "Other-PC"}]})
    if a[:2] == ["build", "options"]:
        print(json.dumps({"conversation": {"experts": {"status": "ok", "items": [
            {"ai_partner_id": "agent-x", "name": "没装的智能体", "description": "还没装", "installed": False},
            {"ai_partner_id": "agent-a", "name": "开发工程师", "installed": True, "skills": [{"name": "s1", "display_name": "写代码"}]},
            {"ai_partner_id": "agent-b", "name": "产品经理", "description": "需求拆解、用户故事", "installed": True}]},
            "models": {"status": "ok", "items": [
            {"provider_id": "p", "model_id": "m1", "name": "快速"}, {"provider_id": "p", "model_id": "m1", "name": "快速 1"},
            {"provider_id": "p", "model_id": "m2", "name": "专家"}]}},
            "task": {"expert_teams": {"status": "ok", "items": []}}}, ensure_ascii=False))
    elif a[:3] == ["build", "chat", "start"]:
        if not opt("--agent"):
            err("http_400", "请先选择智能体", 2)
        ctx = opt("--context-file")
        st = {"agent": opt("--agent"), "message": opt("--message"), "ctx": open(ctx).read() if ctx else "", "ctxPath": ctx or "",
              "sandbox": opt("--sandbox") or "", "model": opt("--model") or "", "polls": 0}
        json.dump(st, open(os.path.join(d, "state.json"), "w"), ensure_ascii=False)
        print(json.dumps({"request_id": "r1", "status": "accepted"}))
    elif a[:3] == ["build", "chat", "status"]:
        st = json.load(open(os.path.join(d, "state.json")))
        st["polls"] += 1
        json.dump(st, open(os.path.join(d, "state.json"), "w"), ensure_ascii=False)
        print(json.dumps({"request_id": "r1", "status": "pending"} if st["polls"] < 2 else {"request_id": "r1", "status": "started", "session_id": "ses_fake"}))
    elif a[:3] == ["build", "chat", "result"]:
        st = json.load(open(os.path.join(d, "state.json")))
        m = st["message"]
        if "【bot 结果】" in m:
            reply = "汇报：备忘 bot 说有 3 条备忘。"
        elif "主人说：" in m:
            pf = os.path.join(d, "plan.txt")
            if os.path.exists(pf):
                reply = open(pf).read()
            elif "介绍" in m:
                reply = json.dumps({"reply": "我是总管（假的 Build）"}, ensure_ascii=False)
            else:
                reply = json.dumps({"tasks": [{"bot": "note", "task": "数一下备忘", "agent": "agent-b", "why": "数备忘，产品经理就够"}]}, ensure_ascii=False)
        else:
            reply = "agent=%s ctx=%d sandbox=%s" % (st["agent"], len(st["ctx"]), st["sandbox"])
        print(json.dumps({"session_id": "ses_fake", "status": "completed", "reply": reply, "model": "p/m2"}, ensure_ascii=False))
    else:
        err("unknown", "fake linky 不认识 " + " ".join(a))
    """#

    static func unit() async -> Int {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "nw-fake-linky-\(UUID().uuidString.prefix(6))"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let exe = dir + "/linky"
        fm.createFile(atPath: exe, contents: Data(fake.utf8), attributes: [.posixPermissions: 0o755])
        setenv("NW_FAKE_LINKY_DIR", dir, 1)
        let keepExe = BuildRuntime.exeOverride, keepDev = UserDefaults.standard.string(forKey: "buildDevice")
        let keepMem = ToolSwitch.memory
        let keepModels = ModelCatalog.shared.entry(.build)
        BuildRuntime.exeOverride = exe
        BuildRuntime.memoryOnly = true
        BuildRuntime.device = nil
        BuildRuntime.forgetOptions()
        ToolSwitch.memory = [:]
        defer {
            BuildRuntime.exeOverride = keepExe; BuildRuntime.device = keepDev; BuildRuntime.setHealth(nil); BuildRuntime.memoryOnly = false
            BuildRuntime.forgetOptions(); ToolSwitch.memory = keepMem
            ModelCatalog.shared.restore(.build, keepModels)
            try? fm.removeItem(atPath: dir)
        }
        func calls() -> [[String]] {
            ((try? String(contentsOfFile: dir + "/calls.log", encoding: .utf8)) ?? "").split(separator: "\n")
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }
        }
        func resetLog() { try? fm.removeItem(atPath: dir + "/calls.log") }

        // 可选项
        guard case .success(let o) = await BuildRuntime.options(force: true) else { ok("查到可选项", false); return fails }
        ok("智能体都读到（含没装的）", o.agents.map(\.id) == ["agent-x", "agent-a", "agent-b"], "\(o.agents.map(\.id))")
        ok("给总管挑的只有已装的", o.choices.map(\.id) == ["agent-a", "agent-b"])
        ok("不指定 = 第一个已装的（options 里没标默认）", o.fallback?.id == "agent-a")
        ok("没写描述的用它会的技能当描述", o.agents[1].desc.contains("写代码"))
        ok("模型写成 provider/model、重复的去掉", o.models.map(\.id) == ["p/m1", "p/m2"] && o.models.first?.name == "快速")
        resetLog()
        _ = await BuildRuntime.options()
        ok("10 分钟内再问用缓存，不再跑 linky", calls().isEmpty)

        // 一次对话
        resetLog()
        let r = await BuildRuntime.chat(message: "任务：数一下", context: "你是备忘 bot", agent: "agent-b", model: "p/m2", timeout: 60)
        let cs = calls()
        if case .success(let rep) = r {
            ok("拿到回复", rep.text.hasPrefix("agent=agent-b") && rep.session == "ses_fake", rep.text)
            ok("说明作为补充上下文带上", rep.text.contains("ctx=") && !rep.text.contains("ctx=0"), rep.text)
        } else { ok("拿到回复", false, "\(r)") }
        let start = cs.first { $0.starts(with: ["build", "chat", "start"]) } ?? []
        ok("下发时不等回复（--no-reply），带上智能体、模型、完全权限、JSON、用途说明", ["--no-reply", "--json", "--user-prompt"].allSatisfy(start.contains)
           && start.contains("agent-b") && start.contains("p/m2") && start.contains("full-access") && !start.contains("read-only"), "\(start)")
        ok("先查状态直到有会话号，再等回复", cs.filter { $0.starts(with: ["build", "chat", "status"]) }.count == 2
           && cs.last?.starts(with: ["build", "chat", "result", "ses_fake", "--wait"]) == true, "\(cs.map { $0.prefix(4).joined(separator: " ") })")
        let st = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/state.json")))) as? [String: Any]
        ok("补充上下文的临时文件用完删掉", !((st?["ctxPath"] as? String).map { fm.fileExists(atPath: $0) } ?? true))

        // 多台电脑在线
        try? (BuildRuntime.localNames.first { !$0.isEmpty } ?? "MyMac").write(toFile: dir + "/ambig", atomically: true, encoding: .utf8)
        resetLog()
        let r2 = await BuildRuntime.chat(message: "任务：x", context: nil, agent: "agent-a", model: nil, timeout: 60)
        if case .success = r2 {} else { ok("多台电脑在线：认出本机后跑通", false, "\(r2)") }
        ok("多台电脑在线：认出本机那台，带 --device 重试，记下来", BuildRuntime.device == "dev-mine" && calls().contains { $0.contains("dev-mine") })
        try? "某台别人的电脑".write(toFile: dir + "/ambig", atomically: true, encoding: .utf8)
        BuildRuntime.device = nil
        let r3 = await BuildRuntime.chat(message: "任务：x", context: nil, agent: "agent-a", model: nil, timeout: 60)
        if case .failure(let f) = r3 { ok("认不出本机：写清原因、列出在线的电脑", f.message.contains("认不出") && f.message.contains("Other-PC"), f.message) }
        else { ok("认不出本机：报错", false) }
        try? fm.removeItem(atPath: dir + "/ambig")
        ok("不带 --agent 会被拒（和真 Build 一样）", BuildRuntime.failure("{\"error\":{\"code\":\"http_400\",\"message\":\"请先选择智能体\"}}", code: 2).message == "请先选择智能体")
        ok("Build 没登录：说去灵基客户端打开研发协同", BuildRuntime.failure("{\"error\":{\"code\":\"lingee_token_missing\",\"message\":\"x\"}}", code: 1).message.contains("研发协同"))
        ok("回复超时：说可能还在做、去客户端看", BuildRuntime.failure("{\"error\":{\"code\":\"build_wait_timeout\",\"message\":\"x\"}}", code: 1).message.contains("灵基客户端"))
        ok("按名字认本机", BuildRuntime.localDevice([("a", "MacBook Pro (2)"), ("b", "Win-PC")], names: ["MacBook Pro (2)"]) == "a"
           && BuildRuntime.localDevice([("a", "Mac"), ("b", "Mac")], names: ["Mac"]) == nil)

        // 没登录：检测出用不了，助手里选不到
        BuildRuntime.forgetOptions()
        try? "".write(toFile: dir + "/login", atomically: true, encoding: .utf8)
        let h = await BuildRuntime.checkHealth()
        ok("Linky 没登录：检测为用不了，原因说去 linky login", h.state == .unusable && h.reason.contains("linky login"), h.reason)
        ok("用不了时助手里选不到它，bot 选了它会退回总管", !AssistBackend.available.contains(.build) && (AssistRuntimes.unusableWhy("build")?.contains("linky login") ?? false))
        try? fm.removeItem(atPath: dir + "/login")
        _ = await BuildRuntime.checkHealth()
        ok("登录后检测为能用、写出几个智能体", BuildRuntime.health?.state == .ok && (BuildRuntime.health?.reason.contains("2 个") ?? false), BuildRuntime.health?.reason ?? "")
        ToolSwitch.set(BuildRuntime.toolId, false)
        ok("设置里关掉：选不到、说关掉了", !AssistBackend.available.contains(.build) && AssistRuntimes.unusableWhy("build") == "在设置里关掉了")
        ToolSwitch.memory = [:]
        ok("打开后选得到", AssistBackend.available.contains(.build) && AssistRuntimes.unusableWhy("build") == nil)
        ok("工作项判断这类要接着会话跑的不用 Build", !AssistBackend.acpAvailable.contains(.build))

        // 总管
        let plan = AssistantStore.parsePlan("{\"tasks\":[{\"bot\":\"note\",\"task\":\"t\",\"agent\":\"agent-b\",\"why\":\"适合\"},{\"bot\":\"conv\",\"task\":\"u\",\"agent\":\"\"}]}", known: ["note", "conv"])
        ok("总管 JSON 里的 agent / why 读出来，空的算不指定", plan == .tasks([.init(helper: "note", task: "t", agent: "agent-b", why: "适合"), .init(helper: "conv", task: "u")]), "\(plan)")
        let note = BuildRuntime.bossNote(bots: [(key: "note", name: "备忘 bot")], options: o)
        ok("给总管的说明：名单（只有已装的）、怎么写、不能选团队", note.contains("agent-a") && note.contains("agent-b") && !note.contains("agent-x")
           && note.contains("\"why\"") && note.contains("团队") && note.contains("开发工程师"), note)
        ok("没有 bot 在 Build 上跑时不加说明", BuildRuntime.bossNote(bots: [], options: o).isEmpty)

        // 整轮：总管和备忘 bot 都用 Build（假的）
        let s = AssistantStore.shared
        let keep = (s.backend, s.model)
        s.clear()
        s.backend = .build; s.model = nil
        resetLog()
        s.send("数一下我的备忘")
        _ = await Hub.wait(120) { !s.busy }
        let ms = s.messages
        let card = ms.first { $0.role == .helper }
        ok("总管（Build）分派给备忘 bot，bot 用总管挑的智能体和理由", card?.helper == "note" && card?.agent == "产品经理" && card?.why == "数备忘，产品经理就够" && card?.status == "done", "\(String(describing: card))")
        ok("bot 在 Build 上跑时显式给完全权限", (card?.text.contains("agent=agent-b") ?? false) && (card?.text.hasSuffix("sandbox=full-access") ?? false), card?.text ?? "")
        let boss = ms.last { $0.role == .boss }
        ok("总管汇报写回对话，标着灵基 Build 和它用的智能体", boss?.text.contains("汇报") == true && boss?.backend == "build" && boss?.agent == "开发工程师", "\(String(describing: boss))")
        let starts = calls().filter { $0.starts(with: ["build", "chat", "start"]) }
        ok("三次对话（总管两次、bot 一次）都显式给完全权限", starts.count == 3 && starts.allSatisfy { $0.contains("--sandbox") && $0.contains("full-access") && !$0.contains("read-only") }, "\(starts)")
        s.clear()
        s.send("介绍一下你自己")
        _ = await Hub.wait(60) { !s.busy }
        ok("总管直接回答（不指定智能体 = 用第一个已装的）", s.messages.last?.role == .boss && s.messages.last?.text == "我是总管（假的 Build）" && s.messages.last?.agent == "开发工程师", "\(String(describing: s.messages.last))")
        s.clear()
        s.backend = keep.0; s.model = keep.1
        return fails
    }
}
