import AppKit
import SwiftUI

/// 调试：NOTCH_YZJ_SNAP=输出目录 时不弹窗：用真实数据（只读）跑一轮云之家总结，只打印条数不打印内容，
/// 再在屏幕外把「云之家」页签渲染成图；另外渲染登录过期、AI 没总结成两种样子，然后退出。
@MainActor
enum YzjSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        Task {
            let y = YzjStore.shared
            let t0 = Date()
            y.refresh()
            while y.refreshing { try? await Task.sleep(nanoseconds: 500_000_000) }
            print("[yzj] 第一轮用时 \(Int(Date().timeIntervalSince(t0))) 秒；问题=\(y.issue?.text ?? "无")；AI 提示=\(y.aiNote ?? "无")")
            let shown = y.sorted
            print("[yzj] 有未读的会话 \(y.convs.count) 个，出卡片 \(shown.count) 个（私聊 \(shown.filter { $0.type == 1 }.count)、群 \(shown.filter { $0.type == 2 }.count)），免打扰被忽略 \(y.convs.filter(\.isHidden).count) 个；@我 \(y.atMeCount) 个，要回复 \(shown.filter(\.needReply).count) 个，有总结 \(shown.filter { $0.summary != nil }.count) 个，小龙红珠子加 \(y.newAtMe)")
            print("[yzj] 顶部总结：要处理 \(y.digest?.todo.count ?? -1) 条，值得知道 \(y.digest?.info.count ?? -1) 条，有「其余」一句=\(!(y.digest?.rest ?? "").isEmpty)；设置列表里的群 \(y.groups.count) 个，标过免打扰 \(y.mute.muted.count) 个")
            // 第二轮：没变化的会话应该不再调 AI
            let r2 = await YzjEngine.round(prev: YzjCache(updated: y.updated, convs: y.convs, seenAt: [], names: [:], myOpenId: nil, myName: nil, digest: y.digest, groups: y.groups),
                                           muted: Set(y.mute.muted), ai: { _ in print("[yzj] 第二轮调了 AI"); return .failure(AIError(msg: "测试")) })
            if case .success(let r) = r2 { print("[yzj] 第二轮：重新拉消息 \(r.fetched) 个会话，调 AI \(r.aiCalls) 次") }
            await shot(dir, "yzj-real.png")
            // 免打扰核对：假设所有有未读的群都开了免打扰（不写名单），看还剩哪些卡片、是否调 AI
            let allMuted = Set(y.convs.filter { $0.type == 2 }.map(\.groupId))
            let r3 = await YzjEngine.round(prev: YzjCache(updated: nil, convs: [], seenAt: [], names: [:], myOpenId: nil, myName: nil),
                                           muted: allMuted, ai: { p in print("[yzj] 免打扰核对：调了 AI（提示词 \(p.count) 字）"); return await DigestEngine.liveAI(p) })
            if case .success(let r) = r3 { print("[yzj] 全部群当免打扰：出卡片 \(r.convs.filter { !$0.isHidden }.count) 个（其中免打扰群 \(r.convs.filter { $0.isMuted && !$0.isHidden }.count) 个），忽略 \(r.convs.filter(\.isHidden).count) 个；顶部要处理 \(r.digest?.todo.count ?? -1) 条") } else if case .failure(let f) = r3 { print("[yzj] 免打扰核对失败：\(f)") }
            // 演示：登录过期 + 一张 AI 失败的卡片
            let now = Date(), f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
            let ts = f.string(from: now)
            y.setDemo([
                YzjConv(groupId: "g1", name: "张三", type: 1, unread: 2, lastMsgId: "m1", lastTime: ts, lastText: "下午三点的评审你能来吗",
                        summary: "张三问你下午三点能不能参加接口评审，等你答复。", atMe: false, needReply: true, aiFailed: false),
                YzjConv(groupId: "g2", name: "示例项目补丁群", type: 2, unread: 5, lastMsgId: "m2", lastTime: ts, lastText: "@我 这个补丁麻烦确认一下",
                        summary: "李四 @你确认 补丁 P-1234是否影响示例项目。", atMe: true, needReply: true, aiFailed: false, muted: true),
                YzjConv(groupId: "g3", name: "示例运营群", type: 2, unread: 3, lastMsgId: "m3", lastTime: "2026-12-11 18:02:00.000", lastText: "本周版本已发布",
                        summary: nil, atMe: false, needReply: false, aiFailed: true),
            ], digest: YzjDigest(todo: [.init(who: "李四", what: "确认 补丁 P-1234是否影响示例项目", place: "示例项目补丁群"),
                                        .init(who: "张三", what: "问你下午三点能否参加接口评审", place: "私聊")],
                                 info: ["示例项目本周版本已发布"], rest: "其余 3 个群是闲聊和机器人通知，没有要你做的。"),
               groups: [YzjGroup(id: "g2", name: "示例项目补丁群"), YzjGroup(id: "g3", name: "示例运营群"), YzjGroup(id: "g4", name: "示例闲聊群")],
               mute: YzjMute(muted: ["g2"], reviewed: ["g2", "g3"]), issue: .auth, updated: now)
            await shot(dir, "yzj-demo.png")
            await shotView(dir, "yzj-mute.png", AnyView(YzjMuteSettings(yzj: y) {}.padding(.horizontal, 24).padding(.vertical, 20)))
            y.setDemo([], digest: YzjDigest(todo: [], info: [], rest: ""), groups: [], mute: YzjMute(), issue: nil, updated: now)
            await shot(dir, "yzj-empty.png")
            print("[yzj-snap] done"); done()
        }
    }

    static func shot(_ dir: String, _ name: String) async {
        let m = NotchModel(); m.tab = 5
        await shotView(dir, name, AnyView(NotchExpanded(model: m, store: Store.shared)))
    }
    static func shotView(_ dir: String, _ name: String, _ v: AnyView) async {
        let w: CGFloat = 690, h: CGFloat = 720
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: v.frame(width: w, height: h, alignment: .top).foregroundStyle(.white)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }
        win.orderOut(nil)
    }
}
