import AppKit
import SwiftUI

/// 调试用：NOTCH_TOPIC_TEST=模式 时不弹窗口、不发任何消息（要配合 NOTCH_HOME、NOTCH_CHECKLIST 指到临时目录）。
///   real：用（复制来的）真实对话和待测清单，真调本机 AI 归类、增量归类、拆分回复，打印结果；勾掉只改临时清单；最后截图
///   snap：演示数据 + 假 AI，截图看界面
/// 截图放 NOTCH_TOPIC_OUT（默认 /tmp/topic-snap）
@MainActor
enum TopicTest {
    static func line(_ s: String) { print("[topic] " + s); fflush(stdout) }
    static var out: String { ProcessInfo.processInfo.environment["NOTCH_TOPIC_OUT"] ?? "/tmp/topic-snap" }

    static func shot(_ model: NotchModel, _ name: String, w: CGFloat = 690, h: CGFloat = 720, delay: Double = 1.5, after: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (out as NSString).appendingPathComponent(name)))
            }
            win.orderOut(nil); after()
        }
    }

    static func dump(_ k: TopicKind) {
        let ts = TopicStore.shared
        let its = Dictionary(ts.items(k).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        line("—— \(k == .conv ? "对话" : "待测")：\(ts.cards(k).count) 张卡片，条目 \(its.count) 条；错误：\(ts.error(k) ?? "无")")
        for c in ts.cards(k) {
            line("■ \(c.title)（\(c.items.count) 条）\(c.summary)")
            for (i, key) in c.items.enumerated() { line("    \(i + 1). \(TopicStore.clip(its[key]?.title, 60))") }
        }
        let placed = Set(ts.cards(k).flatMap { $0.items })
        let loose = its.keys.filter { !placed.contains($0) }
        line("没归进卡片的：\(loose.count) 条")
    }
    static func showParts(_ card: TopicCard) {
        let d = TopicStore.shared.draft(card.id)
        line("拆分（\(d.note.isEmpty ? "AI" : d.note)）你写的：\(d.text)")
        for p in d.parts {
            let to = p.conv.flatMap { TopicStore.shared.convById($0)?.title } ?? "（未选）"
            let it = p.item.flatMap { k in TopicStore.shared.items(.test).first { $0.key == k }?.title } ?? ""
            line("  · \(p.action.rawValue)\(p.unclear ? "【拆不清】" : "") 条目:\(TopicStore.clip(it, 30)) → \(TopicStore.clip(to, 30))：\(p.text)  能发=\(TopicStore.shared.blockReason(p) ?? "能")")
        }
    }

    static func run(_ mode: String, done: @escaping () -> Void) {
        let home = ProcessInfo.processInfo.environment["NOTCH_HOME"] ?? ""
        guard home.hasPrefix("/tmp") || home.hasPrefix("/private") || home.contains("/T/") else { line("要把 NOTCH_HOME 指到临时目录再跑"); done(); return }
        guard Checklist.path != (NSHomeDirectory() as NSString).appendingPathComponent("Documents/待测试清单.md") else { line("要把 NOTCH_CHECKLIST 指到临时文件再跑"); done(); return }
        let ts = TopicStore.shared
        ts.paused = true
        PendingStore.shared.reload()
        if mode == "snap" { snap(done); return }
        Task {
            // 1. 全量归类
            for k in TopicKind.allCases {
                let t0 = Date()
                await ts.sync(k, force: true)
                line("\(k.rawValue) 全量归类用了 \(Int(Date().timeIntervalSince(t0))) 秒")
                dump(k)
            }
            // 2. 增量：加一个新对话，只把它交给 AI
            let nc = Conv(id: "Kiro::sess_topic_new", tool: "Kiro", session: "sess_topic_new", work: "个人工作台桌宠App", title: "桌宠备忘页加搜索框",
                          next: "在桌宠里试一下搜索备忘", who: "me", size: "small", status: "open", createdAt: nowString(), updatedAt: nowString(), stage: "test")
            Store.shared.mutate { $0.conversations.append(nc) }
            var captured = ""
            let real = ts.ai
            ts.ai = { p in captured = p; return await real(p) }
            let t1 = Date()
            await ts.sync(.conv)
            line("增量归类用了 \(Int(Date().timeIntervalSince(t1))) 秒；提示词里『新进来』段：" + (captured.components(separatedBy: "【新进来或有变化的条目】").last?.components(separatedBy: "【输出】").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "（不是增量）"))
            let where_ = ts.cards(.conv).first { $0.items.contains(nc.id) }
            line("新对话进了：\(where_?.title ?? "没进卡片")")
            ts.ai = real
            // 3. 拆分：对话卡片（挑条目最多的那张）
            if let c = ts.cards(.conv).filter({ $0.items.count >= 2 }).max(by: { $0.items.count < $1.items.count }) {
                let its = c.items.compactMap { k in ts.items(.conv).first { $0.key == k } }
                let msg = "1 我看过了，按你说的方案做，做完告诉我。2 先别动，等我周一再定。都不用再问我测试环境的事。另外那个日志的事你再查查"
                line("对话卡片「\(c.title)」：1=\(its[0].title)；2=\(its[1].title)")
                await ts.split(c.id, text: msg)
                showParts(c)
            }
            // 4. 拆分：待测卡片
            if let c = ts.cards(.test).filter({ $0.items.count >= 3 }).first ?? ts.cards(.test).first {
                let its = c.items.compactMap { k in ts.items(.test).first { $0.key == k } }
                let msg = its.count >= 3 ? "1、3 测完了；2 有问题：点了没反应，还是旧的样子" : "1 测完了"
                line("待测卡片「\(c.title)」：" + its.prefix(3).enumerated().map { "\($0 + 1)=\(TopicStore.clip($1.title, 30))" }.joined(separator: "；"))
                await ts.split(c.id, text: msg)
                showParts(c)
                // 只做勾掉（改的是临时清单），不发任何消息
                let d = ts.draft(c.id)
                let raws = d.parts.filter { $0.action == .done }.compactMap { k in ts.items(.test).first { $0.key == k.item }?.pending?.raw }
                let before = Checklist.read() ?? ""
                let r = Checklist.markTested(raws)
                let after = Checklist.read() ?? ""
                line("勾掉 \(r.moved.count) 条（\(r.msg)）；待测试段：\(Checklist.pendingLines(before).count) → \(Checklist.pendingLines(after).count)")
                if let h = after.components(separatedBy: "\n").firstIndex(where: { $0.hasPrefix("## 已测完") }) {
                    for l in after.components(separatedBy: "\n")[(h + 1)...].prefix(r.moved.count + 1) { line("  已测完段：" + TopicStore.clip(l, 90)) }
                }
                PendingStore.shared.reload()
                await ts.sync(.test)
                line("勾掉后这张卡片剩 \(ts.card(c.id)?.items.count ?? 0) 条")
            }
            // 5. 截图（真实结果）
            let m = NotchModel(); m.tab = 0; m.convSub = 0
            shot(m, "real-conv.png", h: 1400) {
                let m2 = NotchModel(); m2.tab = 0; m2.convSub = 1
                shot(m2, "real-test.png", h: 1400) { line("done"); done() }
            }
        }
    }

    // MARK: 演示数据截图
    static func snap(_ done: @escaping () -> Void) {
        let ts = TopicStore.shared
        func conv(_ id: String, _ work: String, _ title: String, _ next: String, who: String = "me", stage: String? = nil, days: Double = 1) -> Conv {
            let t = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86400))
            return Conv(id: id, tool: "Kiro", session: "sess_demo_" + id, work: work, title: title, next: next, who: who, size: "big", status: "open",
                        createdAt: t, updatedAt: t, stage: stage)
        }
        let cs = [
            conv("a", "个人工作台桌宠App", "修桌宠拖动回归（闪烁、松手弹回）", "测一下拖动：不闪、松手停住", stage: "test", days: 1),
            conv("b", "个人工作台桌宠App", "新建动作自动判断跑脚本还是交给 AI", "在面板里试新建动作", stage: "test", days: 2),
            conv("c", "个人工作台桌宠App", "桌宠新增「进行中」页签", "自己点一下「进行中」页签和小龙绿点", stage: "test", days: 3.5),
            conv("d", "Build自动化流程", "设计仓库分支与环境映射表", "定：改造表结构，还是先用现有四格", stage: "design", days: 2),
            conv("e", "个人工作台桌宠App", "评估 lingee-cli 能否接入桌宠", "定要不要接、先接哪块", stage: "design", days: 1),
            conv("f", "示例项目 A", "恢复 Build 智能体嵌入单页", "找人审核合并两个 MR", stage: "test", days: 2),
            conv("g", "示例项目 A", "抽取调 Build 的对话/任务能力", "合并 MR 到 patch 并部署", stage: "test", days: 1),
            conv("h", "个人工作台桌宠App", "备忘页签恢复直接输入框", "等 worker 改完装好后实测", who: "ai", stage: "dev", days: 0.2),
        ]
        Store.shared.mutate { d in d.conversations = cs; d.works = ["个人工作台桌宠App", "Build自动化流程", "示例项目 A"].map { Work(name: $0, createdAt: nowString()) } }
        let today = dayFmt.string(from: Date()), y = dayFmt.string(from: Date().addingTimeInterval(-2 * 86400)), old = dayFmt.string(from: Date().addingTimeInterval(-4 * 86400))
        _ = Checklist.atomicWrite("""
        # 待测试清单

        ## 待测试
        - [ ] \(today) 事项142 桌宠拖动回归：拖动时不再闪、松手后停在松手处（NotchWork / 本机目录）
        - [ ] \(y) 事项139 新建动作查历史对话：应判为直接跑 ./build-client-sit.sh（NotchWork / 本机目录）
        - [ ] \(old) 桌宠「进行中」页签：看各 AI 工具正在跑的会话（NotchWork）
        - [ ] \(y) 任务模式选代码仓库：没选的仓库显示成虚线加号（示例项目 A / MR）
        - [ ] \(old) 同步成员到共享空间时只同步直接成员（示例项目 A / MR）

        ## 已测完
        - [x] 2026-12-10 老的一条（2026-12-10 测完）
        """)
        PendingStore.shared.reload()
        let rs = ReplyStore.shared
        for c in cs { rs.routeOverride[c.id] = .kiro(session: c.session, cwd: "/tmp") }
        rs.routeOverride["f"] = .orca(chat: "demo")
        rs.runningOverride = ["h"]
        let tk = ts.items(.test).map { $0.key }
        ts.setDemo(TopicCache(cards: [
            TopicCard(id: "k1", kind: .conv, title: "等你在桌宠里实测", summary: "三个桌宠改动都装好了，等你在桌面上实际点一遍。先测拖动（挂得最久的是「进行中」页签，已经 3 天了）。", items: ["c", "b", "a"],
                      sent: []),
            TopicCard(id: "k2", kind: .conv, title: "等你拍板方案", summary: "两个设计等你定：映射表是改表结构还是先用四格；lingee-cli 要不要接、先接哪块。", items: ["d", "e"]),
            TopicCard(id: "k3", kind: .conv, title: "示例项目 A 等你找人合并", summary: "两个 MR 已提，需要你找人审核合并后部署，再回来验证。", items: ["f", "g"],
                      sent: [TopicSentBatch(at: Date().addingTimeInterval(-1800), list: [TopicSent(to: "恢复 Build 智能体嵌入单页", text: "已找人审了"), TopicSent(to: "抽取调 Build 的对话/任务能力", text: "今天下午合")])]),
            TopicCard(id: "k4", kind: .conv, title: "AI 在做，先不用管", summary: "备忘页签的输入框还在改，改完会提醒你实测。", items: ["h"]),
            TopicCard(id: "t1", kind: .test, title: "桌宠这几项在桌面上点一遍", summary: "都是桌宠的改动，打开小龙面板各点一遍就能勾掉；「进行中」已挂 4 天，先测它。", items: Array(tk.filter { k in ts.items(.test).first { $0.key == k }?.title.contains("示例项目 A") == false })),
            TopicCard(id: "t2", kind: .test, title: "示例项目 A 部署后到 SIT 验证", summary: "两个 MR 合到 patch 部署后，在 SIT 上各走一遍。", items: Array(tk.filter { k in ts.items(.test).first { $0.key == k }?.title.contains("示例项目 A") == true })),
        ]))
        // 一张卡片在写、一张在看拆分预览
        ts.drafts["k1"] = TopicDraft(phase: .composing, text: "1 拖动测过了没问题；2 新建动作那个，判断成脚本的时候命令框还是空的；3 晚上再测")
        ts.drafts["k2"] = TopicDraft(phase: .preview, text: "映射表先用现有四格，入口放工作区设置的环境页签。lingee-cli 先不接。这两个都写进设计文档", parts: [
            TopicPart(action: .reply, item: nil, conv: "d", text: "映射表先用现有四格，入口放工作区设置的环境页签。写进设计文档。"),
            TopicPart(action: .reply, item: nil, conv: "e", text: "lingee-cli 先不接。写进设计文档。"),
            TopicPart(action: .reply, item: nil, conv: nil, text: "顺便把上周那个结论也发我一份", unclear: true),
        ])
        let t1 = ts.items(.test).filter { ts.card("t1")?.items.contains($0.key) == true }
        if t1.count >= 3 {
            ts.drafts["t1"] = TopicDraft(phase: .preview, text: "1、3 测完了；2 有问题：命令框还是空的", parts: [
                TopicPart(action: .done, item: t1[0].key, conv: nil, text: ""),
                TopicPart(action: .done, item: t1[2].key, conv: nil, text: ""),
                TopicPart(action: .issue, item: t1[1].key, conv: "b", text: "测了「新建动作查历史对话」，有问题：切到直接跑脚本后命令框还是空的，没有从历史里找命令。"),
            ])
        }
        Task {
            for c in cs { await rs.refresh(c) }
            let m = NotchModel(); m.tab = 0; m.convSub = 0
            shot(m, "conv-cards.png") {
                let m1 = NotchModel(); m1.tab = 0; m1.convSub = 0
                shot(m1, "conv-cards-full.png", h: 1500) {
                    let m2 = NotchModel(); m2.tab = 0; m2.convSub = 0; m2.expanded.insert("tp:k1:a")
                    shot(m2, "conv-expanded.png", h: 1500) {
                        let m3 = NotchModel(); m3.tab = 0; m3.convSub = 1
                        shot(m3, "test-cards.png", h: 1100) {
                            UserDefaults.standard.set(false, forKey: "topicMode")
                            let m4 = NotchModel(); m4.tab = 0; m4.convSub = 0
                            shot(m4, "list-mode.png") {
                                UserDefaults.standard.set(true, forKey: "topicMode")
                                line("done"); done()
                            }
                        }
                    }
                }
            }
        }
    }
}
