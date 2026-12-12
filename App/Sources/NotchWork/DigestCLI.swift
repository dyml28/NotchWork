import AppKit
import SwiftUI

/// 正式入口：不开界面，立即整理一次（等同设置里的「现在整理一次」，同样先判断有没有变化）。
/// 用法：个人工作台.app/Contents/MacOS/NotchWork --digest-now（或环境变量 NOTCH_DIGEST_NOW=1）
/// 桌宠正在运行时拒绝执行，免得两份程序同时改整合状态；先退出桌宠再跑，跑完再打开。
@MainActor
enum DigestCLI {
    static var requested: Bool {
        CommandLine.arguments.contains("--digest-now") || ProcessInfo.processInfo.environment["NOTCH_DIGEST_NOW"] == "1"
    }
    static func runNow(done: @escaping (Int32) -> Void) {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "com.dyml.notchwork").filter { $0.processIdentifier != me }
        if !others.isEmpty && ProcessInfo.processInfo.environment["NOTCH_HOME"] == nil {
            print("桌宠正在运行，先退出桌宠再立即整理（免得两份程序同时改整合状态）"); fflush(stdout); done(2); return
        }
        let eng = DigestEngine.shared
        eng.verbose = true
        Task { @MainActor in
            let r = await eng.run(manual: true)
            switch r {
            case .skipped(let s): print("跳过：" + s); done(0)
            case .failed(let s): print("没整理成：" + s + "（什么都没改）"); done(1)
            case .done(let rec):
                print("整理好了：小结 \(rec.file)")
                print(rec.summary)
                for c in rec.collapsed { print("收起：\(DigestEngine.collapseText(c))；原因：\(c.reason)") }
                for m in rec.merged { print("合并：\(m.newLine)"); for o in m.oldLines { print("    原：\(o)") } }
                for x in rec.removed { print("移除：\(x.line)；原因：\(x.reason)") }
                for u in rec.unmatched { print("没对上：\(u)") }
                done(0)
            }
            fflush(stdout)
        }
    }
}

/// 调试用：NOTCH_DIGEST_TEST=check 时在临时数据目录里核对最近一次小结的显示和撤销（截图放 NOTCH_SNAP_OUT）。
@MainActor
enum DigestCheck {
    static func run() async {
        let eng = DigestEngine.shared
        eng.loadState()
        Store.shared.reload(force: true)
        PendingStore.shared.reload()
        guard let rec = eng.latest else { print("[check] 没有小结"); return }
        print("[check] 小结 \(rec.file)：收起 \(rec.collapsed.count)，合并 \(rec.merged.count)，移除 \(rec.removed.count)")
        print("[check] 开头：" + (rec.summary.components(separatedBy: "\n").first ?? ""))
        if let out = ProcessInfo.processInfo.environment["NOTCH_SNAP_OUT"] {
            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            let m = NotchModel(); m.tab = 0; m.detail = "digest"
            await shot(NotchExpanded(model: m, store: Store.shared), 1120, 970, out + "/1-今晚小结弹窗-实际大小.png")
            await shot(DigestDetailView(model: m), 1120, 3400, out + "/2-今晚小结弹窗-全文.png")
        }
        // 撤销一个收起
        DigestTest.fails = 0
        if let c = rec.collapsed.first(where: { !$0.undone }) {
            eng.undoCollapse(c.conv)
            let cv = DigestTest.conv(c.conv)
            DigestTest.check(cv?.status == "open" && cv?.foldedBy == nil && cv?.doneAt == nil, "撤销收起「\(c.title)」：恢复成进行中")
            DigestTest.check(eng.state.keepOpen.contains(c.conv), "撤销过的记进「以后不再自动收」")
            DigestTest.check(eng.latest?.collapsed.first { $0.conv == c.conv }?.undone == true, "小结里这条标成已撤销")
        }
        // 撤销清单改写
        let before = Checklist.read() ?? ""
        let msg = eng.undoChecklist()
        let after = Checklist.read() ?? ""
        print("[check] 撤销清单：" + msg)
        let pend = Checklist.pendingLines(after)
        for m in rec.merged {
            DigestTest.check(m.oldLines.allSatisfy { pend.contains($0) } && !pend.contains(m.newLine), "合并的那条拆回原来的 \(m.oldLines.count) 行")
        }
        for x in rec.removed { DigestTest.check(pend.contains(x.line), "移除的行回来了：" + Checklist.parse(x.line).body.prefix(30)) }
        let kept = Checklist.pendingLines(before).filter { l in !rec.merged.contains { $0.newLine == l } }
        DigestTest.check(kept.allSatisfy { pend.contains($0) }, "整合后别人新加的行都还在（\(kept.count) 行）")
        print("[check] 结果：\(DigestTest.fails == 0 ? "全部通过" : "有 \(DigestTest.fails) 项失败")")
    }

    static func shot(_ v: some View, _ w: CGFloat, _ h: CGFloat, _ path: String) async {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: v.frame(width: w, height: h).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        win.orderOut(nil)
    }
}
