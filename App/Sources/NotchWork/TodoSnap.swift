import AppKit
import SwiftUI

/// 调试用：NOTCH_TODO_SNAP=输出目录 时不弹任何窗口，在屏幕外把「AI 待办」的列表和详情渲染成图，然后退出。
/// 配合 NOTCH_FAKE_TODO=1 用假事项；不会发出任何消息。
@MainActor
enum TodoSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        let todo = AITodoStore.shared
        todo.start()
        func shot(_ model: NotchModel, _ w: CGFloat, _ h: CGFloat, _ name: String) {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
                .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            win.contentView = host
            win.alphaValue = 0
            win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                }
                win.orderOut(nil)
            }
        }
        if ProcessInfo.processInfo.environment["NOTCH_TODO_FLOW"] == "1" { flow(dir, done: done); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let id = (todo.sortedItems.first { $0.uid == "demo" } ?? todo.sortedItems.first)?.id else { print("[todosnap] 没有待办"); done(); return }
            let m1 = NotchModel(); m1.tab = 2
            shot(m1, 440, 460, "list.png")
            let m2 = NotchModel(); m2.tab = 2; m2.expanded.insert(id)
            shot(m2, 440, 460, "list-expanded.png")
            let m3 = NotchModel(); m3.tab = 2; m3.detail = "todo:" + id
            shot(m3, 720, 620, "detail.png")
            // 详情的数据是打开时才拉的：等一会儿再拍一张加载完的
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let m4 = NotchModel(); m4.tab = 2; m4.detail = "todo:" + id
                shot(m4, 720, 620, "detail-loaded.png")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { print("[todosnap] done"); done() }
            }
        }
    }

    /// 调试用：NOTCH_TODO_FLOW=1 配合 NOTCH_FAKE_TODO=1、NOTCH_TODO_DRYRUN=文件、NOTCH_TODO_FAIL=文件。
    /// 在屏幕外用假事项（两个问题，第二个可多选）走一遍：选一个不发、改选、重开后还在、发送失败保留、重试后合成一条。不会发任何真实消息。
    static func flow(_ dir: String, done: @escaping () -> Void) {
        let todo = AITodoStore.shared
        let env = ProcessInfo.processInfo.environment
        let dry = env["NOTCH_TODO_DRYRUN"] ?? "", fail = env["NOTCH_TODO_FAIL"] ?? ""
        var log: [String] = []
        func check(_ name: String, _ ok: Bool) { log.append((ok ? "PASS " : "FAIL ") + name) }
        func sent() -> String { (try? String(contentsOfFile: dry, encoding: .utf8)) ?? "" }
        func shot(_ m: NotchModel, _ name: String) {
            let w: CGFloat = 440, h: CGFloat = 700
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: NotchExpanded(model: m, store: Store.shared).frame(width: w, height: h)
                .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                }
                win.orderOut(nil)
            }
        }
        func later(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        later(3) {
            guard let it = todo.sortedItems.first(where: { $0.uid == "demo" }) else { print("[todoflow] 没有假事项"); done(); return }
            let m = NotchModel(); m.tab = 2; m.expanded.insert(it.id)
            FileManager.default.createFile(atPath: fail, contents: Data())
            todo.choose(it, 0, label: "先补")
            check("选第一个问题不发送", sent().isEmpty && todo.progress(it) == (1, 2) && todo.pendingIdx(it).count == 2)
            todo.choose(it, 0, label: "先合并")
            check("改选", todo.selection(it, 0) == ["先合并"] && sent().isEmpty)
            shot(m, "flow-1-selected-1of2.png")
            // 模拟关面板重开：新建一个 store，从本地读回已选
            let again = AITodoStore()
            check("重开后已选还在", again.selection(it, 0) == ["先合并"])
            todo.choose(it, 1, label: "已有空间覆盖"); todo.choose(it, 1, label: "异常回滚"); todo.choose(it, 1, label: "并发保存"); todo.choose(it, 1, label: "异常回滚")
            check("多选可勾多个、可取消，未确定不算选完", todo.selection(it, 1) == ["已有空间覆盖", "并发保存"] && todo.progress(it) == (1, 2) && sent().isEmpty)
            shot(m, "flow-2-multi-picked.png")
            todo.confirmMulti(it, 1)   // 最后一题选完 → 自动发，但此时模拟失败
            later(1) {
                check("发送失败时保留已选", todo.drafts.keys.contains(AITodoStore.key(it, 0)) && todo.selection(it, 1).count == 2 && todo.sendErrors[AITodoStore.sendKey(it)] != nil && sent().isEmpty)
                shot(m, "flow-3-failed.png")
                try? FileManager.default.removeItem(atPath: fail)
                todo.trySend(it)
                later(1) {
                    let s = sent()
                    check("重试后合成一条发出", s.components(separatedBy: "=====").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count == 1
                        && s.contains("回复事项「合并前要不要补回归测试」（item:1）") && s.contains("1. 要补回归测试吗？：先合并") && s.contains("2. 要覆盖哪些场景？（可多选）：已有空间覆盖、并发保存"))
                    check("发完清掉已选并标记已回复", todo.drafts.isEmpty && todo.unreplied(it) == 0)
                    check("回复过仍显示、仍计数（按事项条数）", todo.item(it.id) != nil && todo.repliedAll(it) && todo.badge == todo.items.count && todo.repliedCount >= 1)
                    shot(m, "flow-4-sent.png")
                    // 再回复：所有问题重新出选项，发出后覆盖本地记录
                    todo.startAgain(it)
                    check("再回复：问题重新可答", todo.isAgain(it) && todo.pendingIdx(it) == [0, 1] && todo.canAnswer(it, 0))
                    todo.choose(it, 0, label: "先补")
                    check("再回复也要全部选完才发", todo.progress(it) == (1, 2))
                    shot(m, "flow-5-again.png")
                    todo.chooseOther(it, 1, text: "全都要")
                    later(1) {
                        let s2 = sent()
                        check("再回复发出一条并覆盖记录", s2.components(separatedBy: "=====").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count == 2
                            && todo.replied[AITodoStore.key(it, 0)] == "先补" && todo.replied[AITodoStore.key(it, 1)] == "全都要" && !todo.isAgain(it))
                        shot(m, "flow-6-again-sent.png")
                        UserDefaults.standard.removeObject(forKey: "aiTodoReplied")
                        log.append("---- 合成的消息 ----"); log.append(s2)
                        try? log.joined(separator: "\n").write(toFile: (dir as NSString).appendingPathComponent("flow.log"), atomically: true, encoding: .utf8)
                        later(1.5) { print("[todoflow] done"); done() }
                    }
                }
            }
        }
    }
}
