import AppKit
import SwiftUI

/// 测试用：NOTCH_ASSIST_TEST=kiro|lingee|snap|unit 时不显示小龙，必须配合 NOTCH_HOME 指到测试目录。
///   unit：不跑 AI，检查 bot 名单读取、调用链（防绕圈、层数上限）、授权判断、bot ask 的令牌校验，打印每项结果，有失败退出码 1。
///   kiro / lingee：起后台入口，用这个底层依次发 NOTCH_ASSIST_PROMPTS（用 || 分隔）里的话，打印每一轮分派给了谁、调了哪些命令、总管怎么汇报。
///                  确认卡一律自动拒绝并打印出来（测试里不该出现）。设了 NOTCH_ASSIST_SNAP=目录 时最后把页签渲染成图。
///   snap：不跑 AI，用演示消息把页签各种样子渲染成图（NOTCH_ASSIST_SNAP=目录）。
///   botsnap：不跑 AI，把客户端「助手」页（选总管 / 内置 bot / 自定义 bot）渲染成图。
///   unit 里也检查客户端「助手」页背后的读写：新建、改名、删除、覆盖文件不被安装覆盖、恢复默认、出错原因；以及每个 bot 选 AI / 模型、用不了时退回总管。
///   kiro / lingee 时可以再给：NOTCH_ASSIST_MODEL=总管用的模型；NOTCH_ASSIST_BOTRT=键=AI:模型,键=AI（给 bot 单独选，模型可不写 = 默认）。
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
        let keepModel = s.model
        if let m = env["NOTCH_ASSIST_MODEL"] { s.model = m.isEmpty ? nil : m }
        for x in (env["NOTCH_ASSIST_BOTRT"] ?? "").split(separator: ",") {
            let kv = x.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let am = kv[1].split(separator: ":", maxSplits: 1).map(String.init)
            AssistRuntimes.set(kv[0], BotRuntime(ai: am[0], model: am.count > 1 ? am[1] : nil))
            print("[assist] \(kv[0]) 单独用 \(kv[1])")
        }
        print("[assist] 总管用 \(s.backend.label) · \(s.model ?? "默认")")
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
            if env["NOTCH_ASSIST_MODEL"] != nil { s.model = keepModel }
            if let d = snapDir {
                let m = NotchModel(); m.tab = 6
                shot(m, d, "assist-\(b.rawValue).png") { done(0) }
            } else { done(0) }
        }
    }

    static func dump(_ m: AsstMsg) {
        switch m.role {
        case .user: print("  主人：\(m.text)")
        case .boss: print("  总管：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ "))　〔\(m.backend ?? "") · \(m.model ?? "默认")\(m.agent.map { " · 智能体 " + $0 } ?? "")〕")
        case .error: print("  出错：\(m.text)")
        case .memory: print("  记忆：\(m.text)（\(m.status ?? "")）")
        case .perm: print("  确认卡（\(m.status ?? "")）：\(m.command ?? "") | \(m.reason?.prefix(80) ?? "")")
        case .helper:
            print("  bot[\(m.helper ?? "")]\(m.caller.map { "（被 \($0) 叫来）" } ?? "") \(m.status ?? "") 用 \(m.backend ?? "") · \(m.model ?? "默认")\(m.own == true ? "（它自己选的）" : "（跟随总管）") 任务：\(m.task ?? "")")
            if let n = m.note { print("    卡片提示：\(n)") }
            if let ag = m.agent { print("    Build 智能体：\(ag)" + (m.why.map { " · 理由：" + $0 } ?? "")) }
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
        ok("新放的文件就是一个新 bot（名字、能力）", w?.name == "周报 bot" && w?.caps == ["note", "conv"] && w?.builtin == false)
        ok("旧格式：一行职责 + 下面的内容合成负责的事项", w?.brief == "汇总待测和备忘写一句话进展\n\n要数据就叫别的 bot。", w?.brief ?? "")
        ok("内置 bot 是新格式、负责的事项不空", AssistFiles.builtinOrder.filter { k in (try? String(contentsOfFile: dir + "/\(k).md", encoding: .utf8))?.contains("format: 2") == true }.allSatisfy { k in !(all.first { $0.key == k }?.brief.isEmpty ?? true) })
        let o = all.first { $0.key == "oldie" }
        ok("旧格式也认（# 名字、> 职责、没有能力）", o?.name == "老格式 bot" && o?.brief == "没有文件头的旧说明" && o?.caps == [])
        ok("总管说明不算 bot、坏文件名不算", !keys.contains("coordinator") && !keys.contains("bad name"))
        ok("caps 里不认识的命令组会丢掉", AssistFiles.parse(key: "x", text: "---\ncaps: note, rm, worktrack\n---\n").caps == ["note"])
        ok("总管说明里列出了新 bot", AssistFiles.coordinator()?.contains("weekly（周报 bot）") ?? false)
        ok("名单里多行的负责事项缩进，还算一条", AssistFiles.roster().contains("汇总待测和备忘写一句话进展\n  \n  要数据就叫别的 bot。") || AssistFiles.roster().contains("汇总待测和备忘写一句话进展\n\n  要数据就叫别的 bot。"), AssistFiles.roster())
        let hs = w.map { AssistFiles.helperSystem($0, token: "tok123", chain: ["conv", "weekly"]) } ?? ""
        print("\n[拼出来的提示]")
        ok("有公共调用说明（带令牌）", hs.contains("# 别的 bot") && hs.contains("bot ask --from tok123 --to") && hs.contains("bot wait --from tok123"))
        ok("公共说明写了只在需要时叫", hs.contains("只有自己的能力做不了") && hs.contains("能做完的，不要叫别人"))
        ok("公共说明列了别的 bot（名字和负责的事）、不列自己", hs.contains("- note（备忘 bot）：主人随手记的备忘") && !hs.contains("- weekly（"))
        ok("有勾选能力的用法（note、conv）", hs.contains("# 能力：备忘（note）") && hs.contains("# 能力：对话跟进和待测（conv）") && hs.contains(HubPaths.cliCommand + " note add"))
        ok("没有没勾的能力（todo、run、action）", !hs.contains("（todo）") && !hs.contains("（run）") && !hs.contains("（action）") && !hs.contains(" action run"))
        ok("负责的事项原样写进提示（保留换行）", hs.contains("你负责的事：\n汇总待测和备忘写一句话进展\n\n要数据就叫别的 bot。"))
        ok("没有单独的补充段", !hs.contains("# 补充"))
        ok("被叫来的 bot 知道是谁叫的", hs.contains("对话 bot 交给你的"))
        let three = AssistFiles.parse(key: "mini", text: "---\nname: 迷你 bot\ncaps: note\nformat: 2\n---\n只管备忘。\n\n- 第二行：周五的加【周报】前缀\n> 第三行原样\n# 第四行也原样\n")
        let hm = AssistFiles.helperSystem(three, token: "t", chain: ["mini"])
        ok("新格式：多行负责事项原样读出（# 和 > 开头的行也不丢）", three.brief == "只管备忘。\n\n- 第二行：周五的加【周报】前缀\n> 第三行原样\n# 第四行也原样", three.brief)
        ok("定义只有三样也能跑（提示里有能力用法和调用说明）", hm.contains("# 能力：备忘（note）") && hm.contains("# 别的 bot") && hm.contains("> 第三行原样"))
        let hn = AssistFiles.helperSystem(AssistFiles.load("caller")!, token: "t", chain: ["caller"])
        ok("没勾能力的 bot：没有能力段，靠叫别人", !hn.contains("# 你的能力") && hn.contains("你没有直接读写数据的能力"))

        print("\n[旧说明迁移]")
        let oldNote = Self.legacyNote
        let K = BotLegacy.sections.union(AssistCaps.allSections())
        let mn = BotMigrate.migrated(key: "note", text: oldNote, known: K)
        let mnd = BotDoc.from(key: "note", text: mn)
        ok("内置原样的旧说明：迁完负责的事项只剩原来那一句", mn.contains("format: 2") && mnd.brief == "备忘：主人随手记的事——列出 / 搜索、新建文字备忘、修改、删除。" && mn.contains("caps: note"), mn)
        let mine = oldNote.replacingOccurrences(of: "## 常见请求怎么办", with: "## 主人自己加的\n\n- 周五的备忘都加上【周报】前缀。\n\n## 常见请求怎么办")
            .replacingOccurrences(of: "- 汇报时写出备忘的内容和编号，方便主人核对。", with: "- 汇报时写出备忘的内容和编号，方便主人核对。主人改过：再附上时间。")
        let mm = BotMigrate.migrated(key: "note", text: mine, known: K)
        let mb = BotDoc.from(key: "note", text: mm).brief
        ok("改过的旧说明：自己加的段接到负责的事项后面", mb.hasPrefix("备忘：主人随手记的事") && mb.contains("## 主人自己加的") && mb.contains("周五的备忘都加上【周报】前缀"), mb)
        ok("改过的旧说明：改过的段整段留着，不丢", mb.contains("主人改过：再附上时间") && mb.contains("## 常见请求怎么办"))
        ok("改过的旧说明：没改的命令用法去掉", !mb.contains("## 命令") && !mb.contains("## 数据怎么组织") && !mb.contains("什么时候叫别的 bot"))
        ok("迁移是幂等的", BotMigrate.migrated(key: "note", text: mm, known: K) == mm && BotMigrate.migrated(key: "note", text: mn, known: K) == mn)
        // 上一轮的格式（一行 brief + 补充）也合进来
        let old2 = "---\nname: 周报\nbrief: 写周报\ncaps: note\n---\n## 怎么写\n\n先列本周备忘。\n"
        let m2 = BotMigrate.migrated(key: "w2", text: old2, known: K)
        ok("上一轮的补充合进负责的事项、迁两次一样", BotDoc.from(key: "w2", text: m2).brief == "写周报\n\n## 怎么写\n\n先列本周备忘。" && BotMigrate.migrated(key: "w2", text: m2, known: K) == m2, m2)
        // 覆盖文件：和内置一样的迁完删掉；改过的迁完留着
        try? fm.createDirectory(atPath: BotAdmin.overrides, withIntermediateDirectories: true)
        try? oldNote.write(toFile: BotAdmin.overridePath("note"), atomically: true, encoding: .utf8)
        try? mine.replacingOccurrences(of: "name: 备忘 bot", with: "name: 动作 bot").write(toFile: BotAdmin.overridePath("action"), atomically: true, encoding: .utf8)
        let oldCustom = "---\nname: 旧周报\nbrief: 写周报\ncaps: note\n---\n# 旧周报\n\n## 这个 bot 管什么\n\n（写清楚它负责哪类事、主人通常会怎么说。总管按上面的「一句话职责」决定交不交给它。）\n\n## 怎么写\n\n先列本周备忘，再按项目分组。\n\n## 什么时候叫别的 bot\n\n- 需要别的 bot 的数据或操作时，用 bot ask 交给它，拿到结果接着干。\n"
        try? oldCustom.write(toFile: dir + "/oldweekly.md", atomically: true, encoding: .utf8)
        BotMigrate.run()
        ok("覆盖文件：没改过内容的迁完和内置一样，删掉", !fm.fileExists(atPath: BotAdmin.overridePath("note")))
        let ao = (try? String(contentsOfFile: BotAdmin.overridePath("action"), encoding: .utf8)) ?? ""
        ok("覆盖文件：改过的迁成新格式，主人写的接在负责的事项后面", ao.contains("format: 2") && ao.contains("周五的备忘都加上【周报】前缀") && !ao.contains("## 命令"), ao)
        let oc = (try? String(contentsOfFile: dir + "/oldweekly.md", encoding: .utf8)) ?? ""
        ok("自定义 bot：模板占位去掉，自己写的接进负责的事项", oc.contains("写周报\n\n## 怎么写") && oc.contains("先列本周备忘") && !oc.contains("这个 bot 管什么") && !oc.contains("什么时候叫别的 bot"), oc)
        let before = [ao, oc]
        BotMigrate.run()
        ok("再迁一次什么都不变", [(try? String(contentsOfFile: BotAdmin.overridePath("action"), encoding: .utf8)) ?? "", (try? String(contentsOfFile: dir + "/oldweekly.md", encoding: .utf8)) ?? ""] == before)
        try? fm.removeItem(atPath: BotAdmin.overridePath("action")); try? fm.removeItem(atPath: dir + "/oldweekly.md")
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

        print("\n[每个 bot 选 AI 和模型]")
        fails += runtimes()

        print("\n[灵基 Build 来源（假的 linky）]")
        fails += await BuildTest.unit()
        fails += await ExternalTest.unit()

        for f in ["weekly", "oldie", "bad name", "caller"] { try? fm.removeItem(atPath: dir + "/\(f).md") }
        print("\n[assist] unit：\(fails == 0 ? "全部通过" : "失败 \(fails) 项")")
        return fails == 0 ? 0 : 1
    }

    /// 事项158 返工前的内置备忘 bot 说明原文（迁移测试用）
    static let legacyNote = "---\nname: 备忘 bot\nbrief: 备忘：主人随手记的事——列出 / 搜索、新建文字备忘、修改、删除。\ncaps: note\nbuiltin: true\n---\n# 备忘 bot\n\n> 备忘：主人随手记的事——列出 / 搜索、新建文字备忘、修改、删除。\n\n## 这个功能是什么\n\n桌宠「备忘」页签里的一条条随手记录（想到的事、待办、链接、一段话），新的在最上面。可以带图片，但这里只能新建和修改文字。\n\n## 数据怎么组织\n\n- 一条**备忘**：`id`（12 位编号，修改、删除时用它）、`text` 正文（可以多行）、`createdAt` 记下的时间、`ago` 多久以前、`images` 带了几张图。\n- 列表按新到旧排。\n\n## 命令\n\n- 列出：`{{CLI}} note list [--limit 50]`\n- 搜索：`{{CLI}} note list --q <关键词>`（几个词用空格隔开，要全部包含；不分大小写）\n  - 返回 `total` 全部条数、`matched` 匹配条数、`notes` 列表。\n- 新建：`{{CLI}} note add --text <内容>`，返回新备忘（含 `id`）。\n- 修改：`{{CLI}} note edit --id <编号> --text <新的完整内容>`（整条替换，不是追加；要追加就先读原文再拼上）。\n- 删除：`{{CLI}} note delete --id <编号>`（图片也会一起删掉）。\n- 内容里有空格或特殊符号时，用单引号把内容整个括起来：`--text '周五 下午 3 点开会'`。\n\n## 常见请求怎么办\n\n- 「记一下……」「备忘：……」：直接 `note add`，内容用主人的原话（去掉「记一下」这类指令词）。\n- 「我记过 XX 吗」「找一下关于 XX 的备忘」：`note list --q XX`，汇报匹配几条、每条开头一句。\n- 「把那条 XX 改成 YY」「删掉 XX 那条」：先 `note list --q XX` 找到编号：只有一条就直接改 / 删；有好几条都可能是，写「需要主人确认：……」列出候选（编号 + 开头一句），不要猜。\n- 「删掉刚才那条」：任务里会写清楚是哪条；没写清楚就找最新的一条（列表第一条）并在结果里说明删的是哪条。\n- 汇报时写出备忘的内容和编号，方便主人核对。\n\n## 什么时候叫别的 bot\n\n你只负责这一块；任务里有别的 bot 负责的部分，就用 `bot ask` 交给它（怎么叫见上面的通用规则），拿到结果接着干。比如：\n\n- 要记的内容得先从别处查（比如「把现在的待测记成一条备忘」）：叫对话 bot（conv）拿到待测清单，再 `note add`。\n- 备忘里写的是要去做的事（比如「按这条备忘跑一下 XX 动作」）：叫动作 bot（action）去跑。\n- 叫之前先想清楚是不是真的要别人的数据或操作；自己的命令就能做完的，不要叫。\n"

    /// bot 选 AI / 模型：存取、跟随总管、用不了退回总管、模型列表两种写法都认。返回失败几项
    static func runtimes() -> Int {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        // 模型列表：Kiro 的 models、灵基的 configOptions
        let km = ACPModels.parse(["sessionId": "s", "models": ["currentModelId": "claude-opus-5.5", "availableModels": [
            ["modelId": "auto", "name": "auto"], ["modelId": "claude-haiku-4.5", "name": "claude-haiku-4.5"]]]])
        ok("Kiro 的写法：列表、默认、用 set_model 切", km?.options.map(\.id) == ["auto", "claude-haiku-4.5"] && km?.defaultId == "claude-opus-5.5" && km?.via == .setModel, "\(String(describing: km))")
        let lm = ACPModels.parse(["sessionId": "s", "configOptions": [
            ["id": "thought_level", "category": "thought_level", "currentValue": "default", "options": [["value": "default", "name": "Default"]]],
            ["id": "model", "category": "model", "type": "select", "currentValue": "expert", "options": [["value": "fast", "name": "快速"], ["value": "expert", "name": "专家"], ["value": "GLM-5.4", "name": "GLM-5.4"]]]]])
        ok("灵基的写法：只认 category 是 model 的那项、名字用工具给的", lm?.options == [ModelOpt(id: "fast", name: "快速"), ModelOpt(id: "expert", name: "专家"), ModelOpt(id: "GLM-5.4", name: "GLM-5.4")] && lm?.defaultId == "expert" && lm?.via == .config("model"), "\(String(describing: lm))")
        ok("工具没给模型信息：认不出来（只能用它自己的默认）", ACPModels.parse(["sessionId": "s", "modes": [:]]) == nil)
        let cat = ModelCatalog.shared
        if let lm { cat.put(.lingee, lm) }
        ok("模型名：列表里有的用工具给的名字，空着是「默认」，手填的原样", cat.name(.lingee, "fast") == "快速" && cat.name(.lingee, nil) == "默认" && cat.name(.lingee, "my-model") == "my-model" && cat.defaultLabel(.lingee) == "默认（专家）")

        // 存取
        let fm = FileManager.default
        try? fm.removeItem(atPath: AssistRuntimes.path)
        ok("没选过：跟随总管", AssistRuntimes.get("note") == BotRuntime() && AssistRuntimes.get("note").follows)
        AssistRuntimes.set("note", BotRuntime(ai: "lingee", model: " fast "))
        ok("选了灵基 + 快速：存下来（去掉前后空格）", AssistRuntimes.get("note") == BotRuntime(ai: "lingee", model: "fast"))
        AssistRuntimes.set("conv", BotRuntime(ai: nil, model: "fast"))
        ok("跟随总管时不存模型、不留记录", AssistRuntimes.get("conv") == BotRuntime() && !((try? String(contentsOfFile: AssistRuntimes.path, encoding: .utf8)) ?? "").contains("conv"))
        let saved = (try? String(contentsOfFile: AssistRuntimes.path, encoding: .utf8)) ?? ""
        ok("和 bot 定义分开存（不动 bot 的文件、不算改过）", saved.contains("\"note\"") && !BotAdmin.isModified("note"))

        // 解析这次用哪个：用假的命令行，Kiro、灵基都算装好
        let tmp = NSTemporaryDirectory() + "nw-rt-\(UUID().uuidString.prefix(6))"
        try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        for n in ["kiro-cli", "lingee-cli"] { fm.createFile(atPath: tmp + "/" + n, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755]) }
        ToolFinder.setTestDirs([tmp], only: true)
        let oldApps = AIRuntime.appsRoot; AIRuntime.appsRoot = tmp
        let oldMem = ToolSwitch.memory; ToolSwitch.memory = [:]
        HealthCache.memoryOnly = true; HealthCache.clear()
        let nm: (AssistBackend, String?) -> String = { cat.name($0, $1) }
        let f = AssistRuntimes.resolve("conv", boss: .kiro, bossModel: "claude-haiku-4.5", modelName: nm)
        ok("跟随总管：用总管的 AI 和模型", f == .init(backend: .kiro, model: "claude-haiku-4.5", own: false, note: nil), "\(f)")
        let o = AssistRuntimes.resolve("note", boss: .kiro, bossModel: "claude-haiku-4.5", modelName: nm)
        ok("自己选了灵基 + 快速：用它自己的", o == .init(backend: .lingee, model: "fast", own: true, note: nil), "\(o)")
        AssistRuntimes.set("action", BotRuntime(ai: "lingee"))
        ok("只选了 AI、模型默认：用那个 AI 自己的默认", AssistRuntimes.resolve("action", boss: .kiro, bossModel: "x", modelName: nm) == .init(backend: .lingee, model: nil, own: true, note: nil))
        ToolSwitch.set("lingee-cli", false)
        let off = AssistRuntimes.resolve("note", boss: .kiro, bossModel: "claude-haiku-4.5", modelName: nm)
        ok("选的灵基在设置里关掉了：退回总管，卡片上说一句", off.backend == .kiro && off.model == "claude-haiku-4.5" && !off.own && (off.note?.contains("选的 灵基 现在用不了（在设置里关掉了），这次用了\(bossName)的 Kiro · claude-haiku-4.5") ?? false), off.note ?? "")
        ToolSwitch.memory = [:]
        HealthCache.set(.lingee, AIHealth(state: .unusable, reason: "没登录：在终端运行 lingee-cli login", path: tmp + "/lingee-cli"))
        let bad = AssistRuntimes.resolve("note", boss: .kiro, bossModel: nil, modelName: nm)
        ok("选的灵基检测出用不了：退回总管、写出原因", bad.backend == .kiro && (bad.note?.contains("没登录") ?? false) && (bad.note?.contains("Kiro · 默认") ?? false), bad.note ?? "")
        HealthCache.clear()
        try? fm.removeItem(atPath: tmp + "/lingee-cli"); ToolFinder.clearCache()
        let gone = AssistRuntimes.resolve("note", boss: .kiro, bossModel: nil, modelName: nm)
        ok("选的灵基卸掉了：退回总管", gone.backend == .kiro && (gone.note?.contains("本机没装") ?? false), gone.note ?? "")
        let old = AssistRuntimes.resolve(BotRuntime(ai: "gemini", model: "x"), boss: .kiro, bossModel: nil, modelName: nm)
        ok("选的是桌宠已经不支持的：退回总管", old.backend == .kiro && (old.note?.contains("不支持") ?? false), old.note ?? "")
        ToolFinder.setTestDirs([], only: false); AIRuntime.appsRoot = oldApps; ToolSwitch.memory = oldMem; HealthCache.memoryOnly = false
        try? fm.removeItem(atPath: tmp)

        // 删掉 bot 时它的选择一起删
        let k = (try? BotAdmin.create(name: "选模型测试")) ?? ""
        AssistRuntimes.set(k, BotRuntime(ai: "kiro", model: "claude-haiku-4.5"))
        ok("自定义 bot 选了模型", AssistRuntimes.get(k).ai == "kiro")
        try? BotAdmin.delete(k)
        ok("删掉 bot：它的选择也删了", AssistRuntimes.get(k) == BotRuntime())
        try? fm.removeItem(atPath: AssistRuntimes.path)
        return fails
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
        ok("列表：总管在最上面", es.first?.kind == .coordinator && es.first?.name == bossName)
        ok("列表：内置标内置、自定义标自定义", es.first { $0.key == "note" }?.kind == .builtin && es.first { $0.key == "weekly" }?.kind == .custom)
        ok("列表：编号不合法的文件不列（不是桌宠建的，用不到）", !es.contains { $0.key == "bad name" })

        // 新建：只填名字，内部编号桌宠自己生成
        let k = (try? BotAdmin.create(name: "日报 助手")) ?? ""
        ok("新建：只填名字就建出来，内部编号桌宠自己生成", k.hasPrefix("b") && k.count == 9 && AssistFiles.validKey(k) && fm.fileExists(atPath: dir + "/\(k).md"), k)
        let nd = try? BotAdmin.doc(k)
        ok("新建：是自定义、名字对、负责的事项空着、能力都不勾", nd?.builtin == false && nd?.name == "日报 助手" && (nd?.brief.isEmpty ?? false) && (nd?.caps.isEmpty ?? false) && AssistFiles.keys.contains(k))
        let dup = err { _ = try BotAdmin.create(name: "备忘 BOT") }
        ok("新建：名字重复不让建、提示里不说文件", dup.contains("名字重复") && !dup.contains("文件"), dup)
        ok("新建：名字空着不让建", err { _ = try BotAdmin.create(name: "  ") }.contains("不能空着"))
        ok("新建：不能叫总管", err { _ = try BotAdmin.create(name: "总管") }.contains("第一层"))
        let k2 = (try? BotAdmin.create(name: "日报 助手 2")) ?? ""
        ok("新建：再建一个，编号不重复", !k2.isEmpty && k2 != k, k2)

        // 改字段、改名
        if var d = nd {
            let multi = "每天下班前汇总一句话进展。\n\n- 先看待测，再看备忘\n- 周五多写一段本周小结\n> 引用的行也原样"
            d.brief = multi; d.caps = ["conv", "note", "rm"]
            _ = try? BotAdmin.save(d)
            let s = AssistFiles.load(k)
            ok("改字段：多行负责事项和能力存进去，下一轮原样读到", s?.brief == multi && s?.caps == ["note", "conv"], "\(String(describing: s))")
            let hp = s.map { AssistFiles.helperSystem($0, token: "t", chain: [k]) } ?? ""
            ok("多行负责事项拼进提示时保留换行", hp.contains("你负责的事：\n" + multi))
            // 旧聊天卡片：按内部编号去查当前名字
            let card = AsstMsg(role: .helper, helper: k, task: "x", status: "done")
            ok("改名前：卡片显示原名", AssistFiles.name(card.helper!) == "日报 助手")
            d.name = "日报 bot"
            let why = try? BotAdmin.save(d)
            ok("改名：名字改了，内部编号不变", why == .some(nil) && AssistFiles.load(k)?.name == "日报 bot" && fm.fileExists(atPath: dir + "/\(k).md"))
            ok("改名后：旧卡片马上显示新名字", AssistFiles.name(card.helper!) == "日报 bot")
            d.name = "对话 bot"
            let why2 = (try? BotAdmin.save(d)) ?? nil
            ok("改名：名字重复写原因、不存名字，别的照存", (why2?.contains("名字重复") ?? false) && AssistFiles.load(k)?.name == "日报 bot", why2 ?? "")
            d.name = ""
            ok("改名：名字空着写原因", ((try? BotAdmin.save(d)) ?? nil)?.contains("不能空着") ?? false)
        }

        // 删除
        ok("删除：内置 bot 不能删", err { try BotAdmin.delete("note") }.contains("不能删") && fm.fileExists(atPath: dir + "/note.md"))
        ok("删除：总管不能删", err { try BotAdmin.delete("coordinator") }.contains("不能删"))
        ok("删除：自定义 bot 删掉，名单里没了", err { try BotAdmin.delete(k) }.isEmpty && !AssistFiles.keys.contains(k) && !fm.fileExists(atPath: dir + "/\(k).md"))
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
        try? base.replacingOccurrences(of: "format: 2\n---\n", with: "format: 2\n---\n新版内置 ").write(toFile: dir + "/note.md", atomically: true, encoding: .utf8)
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
        try? "---\nname: 周报 bot\ncaps: note, conv\nformat: 2\n---\n每周五汇总待测和备忘，写一段本周进展。\n\n- 先看还有几条待测、挂了多久\n- 再看这周记过的备忘，按项目分组\n- 最后写三五句话，交给主人过目\n".write(toFile: h + "/weekly.md", atomically: true, encoding: .utf8)
        AssistRuntimes.set("weekly", BotRuntime(ai: "lingee", model: "fast"))
        let xk = (try? ExternalBots.add(ExtCandidate(source: .orca, ref: "demo-orca", name: "研发助手", desc: "读写需求、缺陷这些工作项"))) ?? ""
        let shots: [(String, String)] = [("coordinator", "bots-coordinator.png"), ("note", "bots-builtin.png"), ("weekly", "bots-custom.png"),
                                         (xk, "bots-external.png"), (BotAdminModel.addExtKey, "bots-addext.png")]
        func next(_ i: Int) {
            guard i < shots.count else { try? FileManager.default.removeItem(atPath: h + "/weekly.md"); AssistRuntimes.remove("weekly"); try? ExternalBots.remove(xk); done(0); return }
            let host = NSHostingView(rootView: BotsView(initial: shots[i].0).frame(width: 900, height: 820))
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 900, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .aqua)
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + (shots[i].0 == BotAdminModel.addExtKey ? 4.0 : 1.0)) {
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

    static func shotView(_ v: AnyView, _ dir: String, _ name: String, w: CGFloat, h: CGFloat, then: @escaping () -> Void) {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: v.frame(width: w, height: h, alignment: .topLeading)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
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
                    shot(m, dir, "assist-chain.png") {
                        // bot 用自己选的 AI / 模型、选的用不了退回总管
                        s.setDemo([
                            AsstMsg(role: .user, text: "我有几条待测？顺便记一条备忘：周五前交周报"),
                            AsstMsg(role: .helper, text: "待测清单里现在有 3 条，最久的一条挂了 4 天。", helper: "conv", task: "数一下待测有几条", status: "done",
                                    calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许")], backend: "lingee", model: "fast", own: true),
                            AsstMsg(role: .helper, text: "新建了一条备忘「周五前交周报」。", helper: "note", task: "新建一条备忘：周五前交周报", status: "done",
                                    calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "completed", auth: "自动允许")], backend: "kiro", model: "claude-sonnet-4.6",
                                    note: "选的 灵基 现在用不了（在设置里关掉了），这次用了总管的 Kiro · claude-sonnet-4.6"),
                            AsstMsg(role: .boss, text: "待测有 **3 条**；备忘「周五前交周报」记好了。", backend: "kiro", model: "claude-sonnet-4.6"),
                        ])
                        shot(m, dir, "assist-runtime.png") {
                            ModelCatalog.shared.put(.kiro, ACPModels(via: .setModel, options: ["auto", "claude-opus-5.5", "claude-sonnet-4.6", "claude-haiku-4.5", "deepseek-3.2"].map { ModelOpt(id: $0, name: $0) }, current: "claude-opus-5.5", defaultId: "claude-opus-5.5"))
                            let keep = (s.backend, s.model)
                            s.backend = .kiro; s.model = "claude-sonnet-4.6"
                            shotView(AnyView(VStack(alignment: .leading, spacing: 8) {
                                RuntimePill(open: .constant(true))
                                RuntimeMenu(shown: [.kiro, .lingee]) {}
                            }.padding(14)), dir, "assist-picker.png", w: 340, h: 470) {
                                s.backend = keep.0; s.model = keep.1
                                // 备忘 bot 在灵基 Build 上跑：卡片上写总管挑的 Build 智能体和理由
                                s.setDemo([
                                    AsstMsg(role: .user, text: "用产品经理的眼光看看我的备忘里有没有能整理成需求的（只看）"),
                                    AsstMsg(role: .helper, text: "", helper: "note", task: "翻看最近的备忘，挑出能整理成需求的，一句话说明理由；只看不改", status: "running",
                                            calls: [], backend: "build", own: true, agent: "产品经理", why: "主人要用产品经理视角看需求"),
                                ], busy: true, phase: "备忘 bot在跑")
                                shot(m, dir, "assist-build-running.png") {
                                    s.setDemo([
                                        AsstMsg(role: .user, text: "用产品经理的眼光看看我的备忘里有没有能整理成需求的（只看）"),
                                        AsstMsg(role: .helper, text: "共 2 条备忘，1 条可以整理成需求：「给几个小组开放工作区」，目标和范围都清楚。", helper: "note", task: "翻看最近的备忘，挑出能整理成需求的，一句话说明理由；只看不改", status: "done",
                                                calls: [], backend: "build", own: true, agent: "产品经理", why: "主人要用产品经理视角看需求"),
                                        AsstMsg(role: .boss, text: "2 条备忘里有 **1 条**能整理成需求：「给几个小组开放工作区」。", backend: "kiro"),
                                        AsstMsg(role: .user, text: "用一句话介绍你自己"),
                                        AsstMsg(role: .boss, text: "我是助手页签的总管：你交代一句话，我分给负责的 bot 去做，再把结果告诉你。", backend: "build", agent: "开发工程师"),
                                    ])
                                    shot(m, dir, "assist-build.png") { done(0) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
