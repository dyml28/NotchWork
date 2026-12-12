import AppKit
import SwiftUI

/// 调试：NOTCH_LINGEE_TEST=测试会话号 时，不弹窗，对着「桌宠联调测试」会话把灵基接入从头到尾走一遍（只对这一个会话发消息），再退出。
/// NOTCH_LINGEE_SNAP=目录 时只在屏幕外渲染几张界面图。
@MainActor
enum LingeeTest {
    static func line(_ s: String) { print("[lingee] " + s); fflush(stdout) }

    static func run(session sid: String, matchId: String, done: @escaping () -> Void) {
        Task {
            let rs = ReplyStore.shared
            let conv = Conv(id: "灵基::" + matchId, tool: "灵基", session: matchId, work: "测试", title: "桌宠联调测试", next: nil, who: "me", size: "small", status: "open")
            // 1. 对会话
            line("找灵基实例：\(LingeeFind.instance(.stable) != nil ? "已找到并核对通过" : "没找到")；Beta：\(LingeeFind.instance(.beta) != nil ? "有" : "没开")")
            line("当前库 = \(LingeeFind.dbPath(.stable) ?? "无")")
            var info = await rs.lookup(conv)
            line("登记编号 \(matchId) 的路由 = \(info.route)；在跑=\(info.running)")
            guard case .lingee(_, let rsid, let dir) = info.route, rsid == sid else { line("没对上测试会话，停止（不会发任何消息）"); done(); return }
            for bad in ["ffffffffffff", "不是编号", "abc"] {
                let c = Conv(id: "x", tool: "灵基", session: bad, work: "", title: "", next: nil, who: "me", size: "small", status: "open")
                line("编号 \(bad) 的路由 = \(ConvReplyRouter.route(for: c))")
            }
            let beta = Conv(id: "y", tool: "灵基 Beta", session: matchId, work: "", title: "", next: nil, who: "me", size: "small", status: "open")
            line("同一个编号换成 Beta 通道 = \(ConvReplyRouter.route(for: beta))")
            let dv = Conv(id: "z", tool: "灵基 DevOps", session: matchId, work: "", title: "", next: nil, who: "me", size: "small", status: "open")
            line("DevOps 通道 = \(ConvReplyRouter.route(for: dv))")
            rs.routeOverride = [:]
            await rs.refresh(conv)

            @MainActor func waitPerm(_ n: Int = 40) async -> LingeePerm? {
                for _ in 0..<n {
                    await rs.refresh(conv)
                    if let p = rs.info[conv.id]?.perms.first { return p }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                return nil
            }
            @MainActor func waitIdle(_ n: Int = 40) async {
                for _ in 0..<n { await rs.refresh(conv); if rs.info[conv.id]?.running == false { return }; try? await Task.sleep(nanoseconds: 1_500_000_000) }
            }
            let fm = FileManager.default
            let f2 = NSHomeDirectory() + "/nw-lingee-perm-test2.txt", f3 = NSHomeDirectory() + "/nw-lingee-perm-test3.txt"
            try? fm.removeItem(atPath: f2); try? fm.removeItem(atPath: f3)

            // 2. 发消息 → 出现待允许 → 拒绝
            rs.send(conv, route: rs.info[conv.id]!.route, text: "联调测试第二步：请用命令行执行 `touch \(f2)`，被拒绝就不要再试，回复一句话说明结果。")
            try? await Task.sleep(nanoseconds: 800_000_000)
            line("发送后状态 = \(rs.state(conv.id)?.phase.rawValue ?? "无")（期望 sentLingee）；提示=\(rs.state(conv.id)?.answer ?? "")")
            if let p = await waitPerm() {
                line("读到待允许：命令=\(p.command)；原因=\(p.reason)；种类=\(p.kind)")
                rs.lingeeAnswer(conv, p, .reject)
                await waitIdle()
                line("拒绝后 文件是否被创建=\(fm.fileExists(atPath: f2))（期望 false）；还在跑=\(rs.info[conv.id]?.running ?? true)")
            } else { line("没等到待允许") }
            rs.dismiss(conv.id)

            // 3. 允许这一次
            rs.send(conv, route: rs.info[conv.id]!.route, text: "联调测试第三步：请用命令行执行 `touch \(f3)`，完成后回复“好了”。")
            if let p = await waitPerm() {
                rs.lingeeAnswer(conv, p, .once)
                await waitIdle()
                line("允许这一次后 文件是否被创建=\(fm.fileExists(atPath: f3))（期望 true）")
            } else { line("没等到待允许") }
            rs.dismiss(conv.id)

            // 4. 在跑时再发：排队；然后停止
            rs.send(conv, route: rs.info[conv.id]!.route, text: "联调测试第四步：请一行一个数字，从 1 数到 400，数完再回复“数完了”。")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await rs.refresh(conv)
            line("发完后 在跑=\(rs.info[conv.id]?.running ?? false)")
            rs.dismiss(conv.id)
            rs.send(conv, route: rs.info[conv.id]!.route, text: "（排队测试）这一轮结束后请回复“收到排队消息”。")
            try? await Task.sleep(nanoseconds: 800_000_000)
            line("在跑时发送 状态=\(rs.state(conv.id)?.phase.rawValue ?? "无")；提示=\(rs.state(conv.id)?.answer ?? "")")
            rs.lingeeStop(conv)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            await rs.refresh(conv)
            line("停止后 在跑=\(rs.info[conv.id]?.running ?? true)（期望 false；排队的那条可能随停止被丢弃，也可能接着跑）")
            await waitIdle(20)
            rs.dismiss(conv.id)
            try? fm.removeItem(atPath: f2); try? fm.removeItem(atPath: f3)
            _ = dir
            line("done")
            done()
        }
    }
}

@MainActor
enum LingeeSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        let rs = ReplyStore.shared
        func conv(_ id: String, _ title: String) -> Conv { Conv(id: id, tool: "灵基", session: "c0ffee123456", work: "个人工作台桌宠App", title: title, next: nil, who: "me", size: "small", status: "open") }
        let a = conv("灵基::a", "待允许 + 停止")
        let b = conv("灵基::b", "已发送，排队")
        let c = conv("灵基::c", "灵基没开")
        let d = conv("灵基::d", "对不上")
        let route = ReplyRoute.lingee(channel: "stable", session: "ses_demo", dir: "/tmp/demo")
        rs.routeOverride = [a.id: route, b.id: route, c.id: .none(reason: "灵基没开，回不了"), d.id: .none(reason: "在灵基的会话记录里没找到这条对话的编号，对不上会话，所以不能回复")]
        rs.runningOverride = [a.id, b.id]
        rs.permsOverride = [a.id: [LingeePerm(id: "per_1", sessionId: "ses_demo", kind: "bash", command: "touch /Users/dyml/nw-lingee-perm-test.txt", reason: "要写工作目录之外的文件")]]
        rs.demoComposing = [b.id]
        rs.setDemo([b.id: ReplyState(phase: .sentLingee, sent: "先按第二种方案做", answer: "AI 正在跑，这条会排队，等这一轮结束后再接着跑")])
        let view = VStack(alignment: .leading, spacing: 14) {
            ForEach([a, b, c, d]) { x in
                VStack(alignment: .leading, spacing: 6) {
                    Text(x.title).font(.system(size: FS.body, weight: .semibold))
                    ReplyArea(c: x, dark: true)
                }.padding(10).background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
            }
        }.padding(14).frame(width: 440).foregroundStyle(.white).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark)
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 440, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view)
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent("lingee-reply.png")))
            }
            win.orderOut(nil)
            print("[lingee-snap] done"); done()
        }
    }
}
