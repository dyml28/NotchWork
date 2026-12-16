import AppKit
import SwiftUI

/// 测试用：NOTCH_ASSIST_TEST=kiro|lingee|snap|unit 时不显示小龙，必须配合 NOTCH_HOME 指到测试目录。
///   unit：不跑 AI，检查 bot 名单读取、调用链（防绕圈、层数上限）、授权判断、bot ask 的令牌校验，打印每项结果，有失败退出码 1。
///   kiro / lingee：起后台入口，用这个底层依次发 NOTCH_ASSIST_PROMPTS（用 || 分隔）里的话，打印每一轮分派给了谁、调了哪些命令、总管怎么汇报。
///                  确认卡一律自动拒绝并打印出来（测试里不该出现）。设了 NOTCH_ASSIST_SNAP=目录 时最后把页签渲染成图。
///   snap：不跑 AI，用演示消息把页签各种样子渲染成图（NOTCH_ASSIST_SNAP=目录）。
///   botsnap：不跑 AI，把客户端「助手」页（选总管 / 内置 bot / 自定义 bot）渲染成图。
///   unit 里也检查客户端「助手」页背后的读写：新建、改名、删除、覆盖文件不被安装覆盖、恢复默认、出错原因。
@MainActor
enum AssistantTest {
    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["NOTCH_HOME"], home.hasPrefix("/tmp") || home.hasPrefix("/private") || home.contains("/T/") else {
            print("[assist] 要把 NOTCH_HOME 指到临时目录再跑"); done(2); return
        }
        ActionStore.shared.quiet = true
        TopicStore.shared.paused = true
        PendingStore.shared.reload()
        let snapDir = env["NOTCH_ASSIST_SNAP"]
        if mode == "snap" { demoSnaps(snapDir ?? home, done: done); return }
        if mode == "botsnap" { botSnaps(snapDir ?? home, done: done); return }
        if mode == "unit" { Task { done(await unit()) }; return }
        guard let b = AssistBackend(rawValue: mode) else { print("[assist] 不认识的底层 \(mode)"); done(2); return }
        if let e = HubServer.shared.start() { print("[assist] 后台入口起不来：\(e)"); done(1); return }
        let s = AssistantStore.shared
        s.backend = b
        s.clear()
        s.autoAnswer = false
        let prompts = (env["NOTCH_ASSIST_PROMPTS"] ?? "我有几条待测？").components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            for p in prompts {
                let start = s.messages.count
                let t0 = Date()
                print("\n[assist] ===== \(b.label)：\(p)")
                s.send(p)
                let ok = await Hub.wait(900) { !s.busy }
                print("[assist] 用时 \(Int(Date().timeIntervalSince(t0))) 秒" + (ok ? "" : "（超时）"))
                for m in s.messages[start...] { dump(m) }
                fflush(stdout)
            }
            s.saveNow()
            if let d = snapDir {
                let m = NotchModel(); m.tab = 6
                shot(m, d, "assist-\(b.rawValue).png") { done(0) }
            } else { done(0) }
        }
    }

    static func dump(_ m: AsstMsg) {
        switch m.role {
        case .user: print("  主人：\(m.text)")
        case .boss: print("  总管：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
        case .error: print("  出错：\(m.text)")
        case .perm: print("  确认卡（\(m.status ?? "")）：\(m.command ?? "") | \(m.reason?.prefix(80) ?? "")")
        case .helper:
            print("  bot[\(m.helper ?? "")]\(m.caller.map { "（被 \($0) 叫来）" } ?? "") \(m.status ?? "") 任务：\(m.task ?? "")")
            for c in m.calls ?? [] { print("    命令（\(c.status)\(c.auth.isEmpty ? "" : "，" + c.auth)）：\(AsstHelperCard.short(c.command))") }
            print("    交回：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(400))")
        }
    }

    /// 不跑 AI 的检查：名单读取、调用链、授权、令牌
    static func unit() async -> Int32 {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        let fm = FileManager.default
        let dir = AssistFiles.helpers
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 测试目录里：仓库自带的说明文件 + 一个自定义 bot + 一个旧格式 + 一个不合规的文件名
        let custom = "---\nname: 周报 bot\nbrief: 汇总待测和备忘写一句话进展\ncaps: note, conv\n---\n# 周报 bot\n\n要数据就叫别的 bot。\n"
        try? custom.write(toFile: dir + "/weekly.md", atomically: true, encoding: .utf8)
        try? "# 老格式 bot\n\n> 没有文件头的旧说明\n".write(toFile: dir + "/oldie.md", atomically: true, encoding: .utf8)
        try? "# 坏名字\n".write(toFile: dir + "/bad name.md", atomically: true, encoding: .utf8)
        try? "---\nname: 只会叫人\nbrief: 没有能力\n---\n正文\n".write(toFile: dir + "/caller.md", atomically: true, encoding: .utf8)

        print("\n[名单从说明文件读]")
        let all = AssistFiles.all
        let keys = all.map(\.key)
        ok("内置 bot 都在、排在前面", Array(keys.prefix(AssistFiles.builtinOrder.count)) == AssistFiles.builtinOrder, keys.joined(separator: ","))
        ok("内置 bot 标了内置、能力是同名命令组", AssistFiles.builtinOrder.allSatisfy { k in all.first { $0.key == k }.map { $0.builtin && $0.caps == [k] } ?? false })
        ok("内置 bot 名字改成「… bot」", all.first { $0.key == "note" }?.name == "备忘 bot", all.first { $0.key == "note" }?.name ?? "")
        let w = all.first { $0.key == "weekly" }
        ok("新放的文件就是一个新 bot（名字、职责、能力）", w?.name == "周报 bot" && w?.brief == "汇总待测和备忘写一句话进展" && w?.caps == ["note", "conv"] && w?.builtin == false)
        ok("文件头不进正文", !(w?.body.contains("caps:") ?? true))
        let o = all.first { $0.key == "oldie" }
        ok("旧格式也认（# 名字、> 职责、没有能力）", o?.name == "老格式 bot" && o?.brief == "没有文件头的旧说明" && o?.caps == [])
        ok("总管说明不算 bot、坏文件名不算", !keys.contains("coordinator") && !keys.contains("bad name"))
        ok("caps 里不认识的命令组会丢掉", AssistFiles.parse(key: "x", text: "---\ncaps: note, rm, worktrack\n---\n").caps == ["note"])
        ok("总管说明里列出了新 bot", AssistFiles.coordinator()?.contains("weekly（周报 bot）") ?? false)
        let hs = w.map { AssistFiles.helperSystem($0, token: "tok123", chain: ["conv", "weekly"]) } ?? ""
        ok("bot 说明里有怎么叫别的 bot（带令牌）", hs.contains("bot ask --from tok123 --to"))
        ok("bot 说明里列了别的 bot、不列自己", hs.contains("- note（备忘 bot，内置）") && !hs.contains("- weekly（"))
        ok("被叫来的 bot 知道是谁叫的", hs.contains("对话 bot 交给你的"))
        ok("总管的分派认新 bot、也认 helper 旧写法", AssistantStore.parsePlan(#"{"tasks":[{"bot":"weekly","task":"a"},{"helper":"note","task":"b"},{"bot":"nobody","task":"c"}]}"#)
            == .tasks([.init(helper: "weekly", task: "a"), .init(helper: "note", task: "b")]))

        print("\n[调用链]")
        let known = keys
        ok("A 叫 B 可以", AssistChain.check(chain: ["conv"], to: "note", known: known) == nil)
        ok("两层再叫第三层可以", AssistChain.check(chain: ["weekly", "conv"], to: "note", known: known) == nil)
        ok("叫自己拒绝", AssistChain.check(chain: ["note"], to: "note", known: known)?.contains("已经在这条调用链上") ?? false)
        ok("A→B→A 拒绝并说原因", AssistChain.check(chain: ["conv", "note"], to: "conv", known: known)?.contains("对话 bot → 备忘 bot → 对话 bot") ?? false,
           AssistChain.check(chain: ["conv", "note"], to: "conv", known: known) ?? "")
        ok("已经 3 层再往下叫拒绝", AssistChain.check(chain: ["weekly", "conv", "note"], to: "todo", known: known)?.contains("最多 3 层") ?? false)
        ok("叫不存在的 bot 拒绝", AssistChain.check(chain: ["conv"], to: "ghost", known: known)?.contains("没有叫「ghost」") ?? false)

        print("\n[授权]")
        let cli = HubPaths.cliCommand
        ok("bot 跑自己能力里的命令：自动允许", AssistPolicy.decide(cli + " note add --text 'x'", helper: "note") == .allow)
        ok("bot 跑别人的命令组：要主人点头", AssistPolicy.decide(cli + " conv list", helper: "note") == .ask)
        ok("任何 bot 叫别的 bot：自动允许", AssistPolicy.decide(cli + " bot ask --from t --to conv --task '数一下待测'", helper: "note") == .allow
           && AssistPolicy.decide(cli + " bot wait --from t --id 1", helper: "caller") == .allow)
        ok("自定义 bot 按 caps 放行（两组都行）", AssistPolicy.decide(cli + " conv tests", helper: "weekly") == .allow && AssistPolicy.decide(cli + " note list", helper: "weekly") == .allow)
        ok("自定义 bot 能力外的组：要主人点头", AssistPolicy.decide(cli + " action list", helper: "weekly") == .ask)
        ok("没有能力的 bot 跑数据命令：要主人点头", AssistPolicy.decide(cli + " note list", helper: "caller") == .ask)
        ok("bot ask 拼了管道：要主人点头", AssistPolicy.decide(cli + " bot ask --from t --to conv --task x | cat", helper: "note") == .ask)
        ok("worktrack 一律拒绝", AssistPolicy.decide("python3 ~/Documents/个人工作台/bin/worktrack.py works", helper: "note") != .allow)

        print("\n[bot ask 入口]")
        let r1 = await Hub.handle("bot", "ask", ["from": "not-a-token", "to": "note", "task": "x"])
        ok("令牌不对的拒绝", (r1["ok"] as? Bool) == false && "\(r1["error"] ?? "")".contains("只能由「助手」页签里正在干活的 bot"), "\(r1)")
        let r2 = await Hub.handle("bot", "list", [:])
        let bl = ((r2["result"] as? [String: Any])?["bots"] as? [[String: Any]]) ?? []
        ok("bot list 列出名单（含新 bot）", bl.contains { ($0["key"] as? String) == "weekly" }, "\(r2)")

        print("\n[客户端维护 bot]")
        fails += admin()

        for f in ["weekly", "oldie", "bad name", "caller"] { try? fm.removeItem(atPath: dir + "/\(f).md") }
        print("\n[assist] unit：\(fails == 0 ? "全部通过" : "失败 \(fails) 项")")
        return fails == 0 ? 0 : 1
    }

    /// 客户端「助手」页背后的读写：新建、改名、删除、覆盖文件不被安装覆盖、恢复默认、出错原因。返回失败几项
    static func admin() -> Int {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        func err(_ f: () throws -> Void) -> String { do { try f(); return "" } catch { return BotAdmin.reason(error) } }
        let fm = FileManager.default
        let dir = AssistFiles.helpers

        // 列表
        let es = BotAdmin.entries()
        ok("列表：总管在最上面", es.first?.kind == .coordinator && es.first?.name == "总管")
        ok("列表：内置标内置、自定义标自定义", es.first { $0.key == "note" }?.kind == .builtin && es.first { $0.key == "weekly" }?.kind == .custom)
        ok("列表：文件名不合法的列出来并写原因", es.first { $0.key == "bad name" }?.error?.contains("不合法") ?? false)

        // 新建
        let k = (try? BotAdmin.create(name: "日报 助手")) ?? ""
        ok("新建：填名字就建出来，文件名自动用拼音", k == "ri-bao-zhu-shou" && fm.fileExists(atPath: dir + "/\(k).md"), k)
        let nd = try? BotAdmin.doc(k)
        ok("新建：是自定义、带默认说明模板", nd?.builtin == false && (nd?.body.contains("## 这个 bot 管什么") ?? false) && AssistFiles.keys.contains(k))
        ok("新建：重名不让建、写原因", err { _ = try BotAdmin.create(name: "备忘 BOT") }.contains("重名"))
        ok("新建：名字空着不让建", err { _ = try BotAdmin.create(name: "  ") }.contains("不能空着"))
        ok("新建：不能叫总管", err { _ = try BotAdmin.create(name: "总管") }.contains("第一层"))
        let k2 = (try? BotAdmin.create(name: "Ri Bao 助手 2")) ?? ""
        ok("新建：文件名重了自动加后缀", !k2.isEmpty && k2 != k, k2)

        // 改字段、改名
        if var d = nd {
            d.brief = "每天下班前汇总一句话进展"; d.caps = ["conv", "note", "rm"]; d.body = "# 日报\n\n正文改过"
            _ = try? BotAdmin.save(d)
            let s = AssistFiles.load(k)
            ok("改字段：职责、能力、说明存进文件，下一轮读到新的", s?.brief == "每天下班前汇总一句话进展" && s?.caps == ["note", "conv"] && s?.body == "# 日报\n\n正文改过", "\(String(describing: s))")
            d.name = "日报 bot"
            let why = try? BotAdmin.save(d)
            ok("改名：名字改了", why == .some(nil) && AssistFiles.load(k)?.name == "日报 bot")
            d.name = "对话 bot"
            let why2 = (try? BotAdmin.save(d)) ?? nil
            ok("改名：重名写原因、不存名字，别的照存", (why2?.contains("重名") ?? false) && AssistFiles.load(k)?.name == "日报 bot", why2 ?? "")
            d.name = ""
            ok("改名：名字空着写原因", ((try? BotAdmin.save(d)) ?? nil)?.contains("不能空着") ?? false)
        }
        ok("改文件名：不合法写原因", err { try BotAdmin.rename(k, to: "日报") }.contains("不合法"))
        ok("改文件名：和已有的重了写原因", err { try BotAdmin.rename(k, to: "note") }.contains("已经有"))
        ok("改文件名：内置的不能改", err { try BotAdmin.rename("note", to: "memo") }.contains("不能改文件名"))
        ok("改文件名：改成功，旧文件没了", err { try BotAdmin.rename(k, to: "daily") }.isEmpty && fm.fileExists(atPath: dir + "/daily.md") && !fm.fileExists(atPath: dir + "/\(k).md")
           && AssistFiles.load("daily")?.name == "日报 bot")

        // 删除
        ok("删除：内置 bot 不能删", err { try BotAdmin.delete("note") }.contains("不能删") && fm.fileExists(atPath: dir + "/note.md"))
        ok("删除：总管不能删", err { try BotAdmin.delete("coordinator") }.contains("不能删"))
        ok("删除：自定义 bot 删掉，名单里没了", err { try BotAdmin.delete("daily") }.isEmpty && !AssistFiles.keys.contains("daily") && !fm.fileExists(atPath: dir + "/daily.md"))
        try? BotAdmin.delete(k2)

        // 内置 bot 改过：写覆盖文件，重装不盖掉，恢复默认回到内置
        let base = (try? String(contentsOfFile: dir + "/note.md", encoding: .utf8)) ?? ""
        if var d = try? BotAdmin.doc("note") {
            d.brief = "主人改过的备忘职责"
            _ = try? BotAdmin.save(d)
        }
        ok("内置改过：存成覆盖文件，内置那份不动", fm.fileExists(atPath: BotAdmin.overridePath("note")) && (try? String(contentsOfFile: dir + "/note.md", encoding: .utf8)) == base)
        ok("内置改过：下一轮用的是改过的", AssistFiles.load("note")?.brief == "主人改过的备忘职责" && BotAdmin.isModified("note"))
        ok("内置改过：内置标记还在", AssistFiles.load("note")?.builtin == true && BotAdmin.entries().first { $0.key == "note" }?.kind == .builtin)
        // 模拟重新跑 install.sh：内置那份被新版覆盖
        try? base.replacingOccurrences(of: "brief: ", with: "brief: 新版内置 ").write(toFile: dir + "/note.md", atomically: true, encoding: .utf8)
        ok("重装后：改过的还在、没被盖掉", AssistFiles.load("note")?.brief == "主人改过的备忘职责")
        BotAdmin.restore("note")
        ok("恢复默认：回到内置那份", AssistFiles.load("note")?.brief.hasPrefix("新版内置") ?? false && !BotAdmin.isModified("note"))
        if var d = try? BotAdmin.doc("note") { d.caps = ["note"]; _ = try? BotAdmin.save(d) }
        ok("和内置一模一样时不留覆盖文件", !fm.fileExists(atPath: BotAdmin.overridePath("note")))
        try? base.write(toFile: dir + "/note.md", atomically: true, encoding: .utf8)

        // 总管
        let craw = (try? BotAdmin.coordinatorText()) ?? ""
        try? BotAdmin.saveCoordinator(craw + "\n- 主人加的规则：周报的事交给 weekly。\n")
        ok("总管改过：存成覆盖文件，下一轮用上", BotAdmin.isModified("coordinator") && (AssistFiles.coordinator()?.contains("主人加的规则") ?? false)
           && (try? String(contentsOfFile: dir + "/coordinator.md", encoding: .utf8)) == craw)
        BotAdmin.restore("coordinator")
        ok("总管恢复默认", !BotAdmin.isModified("coordinator") && !(AssistFiles.coordinator()?.contains("主人加的规则") ?? true))

        // 读不出来
        fm.createFile(atPath: dir + "/broken.md", contents: Data([0xff, 0xfe, 0x00, 0xc3, 0x28]))
        ok("说明文件读不出来：列表里写原因", BotAdmin.entries().first { $0.key == "broken" }?.error?.contains("读不出来") ?? false)
        ok("说明文件读不出来：读详情写原因", err { _ = try BotAdmin.doc("broken") }.contains("读不出来"))
        try? fm.removeItem(atPath: dir + "/broken.md")
        try? fm.removeItem(atPath: BotAdmin.overrides)
        return fails
    }

    /// 客户端「助手」页截图（不跑 AI）：选总管、选内置 bot、选自定义 bot
    static func botSnaps(_ dir: String, done: @escaping (Int32) -> Void) {
        let h = AssistFiles.helpers
        try? "---\nname: 周报 bot\nbrief: 汇总待测和备忘写一句话进展\ncaps: note, conv\n---\n# 周报 bot\n\n要数据就叫别的 bot。\n".write(toFile: h + "/weekly.md", atomically: true, encoding: .utf8)
        let shots: [(String, String)] = [("coordinator", "bots-coordinator.png"), ("note", "bots-builtin.png"), ("weekly", "bots-custom.png")]
        func next(_ i: Int) {
            guard i < shots.count else { try? FileManager.default.removeItem(atPath: h + "/weekly.md"); done(0); return }
            let host = NSHostingView(rootView: BotsView(initial: shots[i].0).frame(width: 900, height: 640))
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 900, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .aqua)
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(shots[i].1)))
                    print("[assist] 截图 \(shots[i].1)")
                }
                win.orderOut(nil)
                next(i + 1)
            }
        }
        next(0)
    }

    static func shot(_ model: NotchModel, _ dir: String, _ name: String, w: CGFloat = 690, h: CGFloat = 720, then: @escaping () -> Void) {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host
        win.alphaValue = 0
        win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                print("[assist] 截图 \(name)")
            }
            win.orderOut(nil)
            then()
        }
    }

    /// 演示消息：空白页、分派中（含确认卡）、做完汇报（命令展开看不了，只看收起的样子）
    static func demoSnaps(_ dir: String, done: @escaping (Int32) -> Void) {
        let s = AssistantStore.shared
        let cli = HubPaths.cli
        s.setDemo([])
        let m = NotchModel(); m.tab = 6
        shot(m, dir, "assist-empty.png") {
            s.setDemo([
                AsstMsg(role: .user, text: "记一条备忘：周五前交周报；再看看我有几条待测"),
                AsstMsg(role: .helper, text: "", helper: "note", task: "新建一条备忘：周五前交周报", status: "running",
                        calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "in_progress", auth: "自动允许")]),
                AsstMsg(role: .helper, text: "待测清单里现在有 3 条：……", helper: "conv", task: "数一下待测有几条，列出标题", status: "done",
                        calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", output: "{\"ok\":true,\"result\":{\"count\":3,…}}", auth: "自动允许")]),
                AsstMsg(role: .perm, text: "备忘 bot 想做一件需要你确认的事", helper: "note", status: "pending", command: "cat ~/Documents/个人工作台/data.json", reason: "不是桌宠自己的命令行，要你点头"),
            ], busy: true, phase: "")
            shot(m, dir, "assist-running.png") {
                s.setDemo([
                    AsstMsg(role: .user, text: "记一条备忘：周五前交周报；再看看我有几条待测"),
                    AsstMsg(role: .helper, text: "新建了一条备忘「周五前交周报」（编号 3fa2c1d0e9b4）。", helper: "note", task: "新建一条备忘：周五前交周报", status: "done",
                            calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .helper, text: "待测清单里现在有 3 条，最久的一条挂了 4 天：桌宠备忘页签。", helper: "conv", task: "数一下待测有几条，列出标题", status: "done",
                            calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .boss, text: "都办好了：\n- 记了一条备忘「周五前交周报」\n- 你现在有 **3 条待测**，最久的是「桌宠备忘页签」，挂了 4 天", backend: "kiro"),
                ])
                shot(m, dir, "assist-done.png") {
                    // bot 叫 bot：对话 bot 数完待测，叫备忘 bot 记一条
                    let p = AsstMsg(role: .helper, text: "待测有 3 条，已经叫备忘 bot 记成一条备忘（编号 7c1e0a9b2d44）。", helper: "conv", task: "数一下待测，记成一条备忘提醒我", status: "done",
                                    calls: [AsstCall(id: "3", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许"),
                                            AsstCall(id: "4", title: "", command: cli + " bot ask --from 1a2b --to note --task '记一条备忘：还有 3 条待测'", status: "completed", auth: "自动允许")])
                    s.setDemo([
                        AsstMsg(role: .user, text: "数一下待测，记成一条备忘提醒我"),
                        p,
                        AsstMsg(role: .helper, text: "新建了一条备忘「还有 3 条待测」（编号 7c1e0a9b2d44）。", helper: "note", task: "记一条备忘：还有 3 条待测", status: "done",
                                calls: [AsstCall(id: "5", title: "", command: cli + " note add --text '还有 3 条待测'", status: "completed", auth: "自动允许")], parent: p.id, caller: "conv"),
                        AsstMsg(role: .boss, text: "待测现在有 **3 条**；对话 bot 已经叫备忘 bot 记了一条「还有 3 条待测」。", backend: "kiro"),
                    ])
                    shot(m, dir, "assist-chain.png") { done(0) }
                }
            }
        }
    }
}
