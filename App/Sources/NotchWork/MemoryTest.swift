import AppKit
import SwiftUI

/// 调试用：NOTCH_MEMORY_TEST=unit 时不开界面，在临时数据目录里把「记忆」走一遍：
/// 查重、归组、改场景、撤销、给总管和 bot 的常驻记忆、每晚整合合并记忆和撤销。
/// 必须同时把 NOTCH_HOME 和 NOTCH_CHECKLIST 指到路径里带 nw166-test 的临时目录，绝不碰真实数据。
@MainActor
enum MemoryTest {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) {
        print((ok ? "[PASS] " : "[FAIL] ") + what); fflush(stdout)
        if !ok { fails += 1 }
    }

    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        guard Paths.home.contains("nw166-test"), Checklist.path.contains("nw166-test") else {
            print("[memory-test] 拒绝运行：数据目录和清单路径必须在 nw166-test 临时目录里"); done(2); return
        }
        Task { @MainActor in
            if let d = ProcessInfo.processInfo.environment["NOTCH_SNAP_OUT"] { await snap(d); done(0); return }
            await unit()
            print("[memory-test] 失败 \(fails) 项"); fflush(stdout)
            done(fails == 0 ? 0 : 1)
        }
    }

    /// 屏幕外渲染「记忆」页和聊天里的「已记住」，看排版（窗口放在屏幕外、透明，不打扰主人）
    static func snap(_ dir: String) async {
        func shot<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, dark: Bool, _ name: String) async {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.contentView = NSHostingView(rootView: v.frame(width: w, height: h).background(dark ? Color(red: 0.07, green: 0.06, blue: 0.10) : Color.white))
            win.alphaValue = 0
            win.orderFront(nil)
            try? await Task.sleep(nanoseconds: 800_000_000)
            if let host = win.contentView, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.layoutSubtreeIfNeeded(); host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            }
            win.orderOut(nil)
        }
        Store.shared.reload(force: true)
        await shot(MemoryView().environmentObject(Store.shared), 900, 560, dark: false, "memory-page.png")
        let m = AsstMsg(role: .memory, text: "已记住：示例工程平常合 sit；特殊需求合 patch", command: "x")
        var u = m; u.status = "undone"; u.reason = "已撤销"
        await shot(VStack(alignment: .leading) { AsstMemoryRow(m: m); AsstMemoryRow(m: u) }.padding(12), 520, 120, dark: true, "memory-chat.png")
        print("[memory-test] 截图放在 \(dir)")
    }

    static func unit() async {
        let st = Store.shared
        st.reload(force: true)
        // 1. 归组
        do { _ = try st.addMemory(group: "完全没有的组", text: "随便记一条"); check(false, "没有的分组应被拒") }
        catch let e as MemError { check(e.message.contains("偏好和规则"), "没有的分组被拒，提示里列出已有分组") } catch {}
        do { _ = try st.addMemory(group: "待归类", text: "随便记一条", newGroup: true, desc: "x"); check(false, "杂物分组应被拒") }
        catch let e as MemError { check(e.message.contains("杂物"), "不建「待归类」这种分组") } catch {}
        do { _ = try st.addMemory(group: "代码合并", text: "随便记一条", newGroup: true, desc: "x"); check(false, "太像的分组应被拒") }
        catch let e as MemError { check(e.message.contains("代码合并与分支"), "和已有分组太像被拒：\(e.message)") } catch {}
        // 2. 查重：和旧的说同一件事，不新增
        let before = st.memories.count
        do { _ = try st.addMemory(group: "偏好和规则", text: "示例工程合代码用 sit 分支"); check(false, "重复的应被拒") }
        catch let e as MemError { check(!e.near.isEmpty && st.memories.count == before, "相近的旧记忆存在时不新增，报出那一条") } catch {}
        // 3. 一次例外：在旧条目上补场景，不覆盖常规做法
        guard let sit = st.memories.first(where: { $0.text.contains("sit 分支") }) else { check(false, "测试数据里应有 sit 那条"); return }
        let up = try? st.updateMemory(sit.id, text: "示例工程平常合代码用 sit 分支；特殊情况会合 patch", scene: "特殊需求要直接上补丁时合 patch")
        check(up?.log != nil && st.memories.first { $0.id == sit.id }?.text.hasPrefix("示例工程平常合代码用 sit") == true, "改写旧条目、补上场景，有撤销记录")
        if let lg = up?.log {
            check(st.undoMemory(lg) == "已撤销" && st.memories.first { $0.id == sit.id }?.text == sit.text && st.memories.first { $0.id == sit.id }?.scene == nil, "撤销后恢复成原来的样子")
            let again = st.undoMemory(lg)
            check(again == "已经撤销过了", "同一次改动不能撤销两次：\(again)")
        }
        // 4. 新的、不相关的：加进去，撤销后去掉
        let add = try? st.addMemory(group: "Mac 使用问题", text: "访达里按 Command+Shift+. 显示隐藏文件")
        check(add != nil && st.memories.count == before + 1, "不相关的内容正常新增")
        if let a = add { st.undoMemory(a.log); check(st.memories.count == before, "撤销新增") }
        // 5. 新分组要说明，建好后能用
        do {
            let r = try st.addMemory(group: "家里网络", text: "路由器管理页在 192.168.1.1", newGroup: true, desc: "家里的网络设备")
            check(r.memory.group == "家里网络" && st.memGroups.contains { $0.name == "家里网络" && $0.desc == "家里的网络设备" }, "新建分组带说明")
            st.undoMemory(r.log)
        } catch { check(false, "新建分组失败：\(error)") }
        // 6. 给 AI 的常驻记忆
        let boss = AssistFiles.coordinator() ?? ""
        check(boss.contains("示例工程合代码用 sit 分支") && boss.contains("什么时候记") && !boss.contains("访达"), "总管的说明带上了常驻记忆和什么时候记，其余分组不带")
        if let spec = AssistFiles.load("note") {
            let sys = AssistFiles.helperSystem(spec, token: "t", chain: ["note"])
            check(sys.contains("示例工程合代码用 sit 分支") && sys.contains("记忆 bot（memory）"), "bot 的说明带上了常驻记忆，没有记忆能力的叫记忆 bot")
        } else { check(false, "缺 note bot 的定义") }
        if let spec = AssistFiles.load("memory") {
            let sys = AssistFiles.helperSystem(spec, token: "t", chain: ["memory"])
            check(spec.caps == ["memory"] && sys.contains("memory search") && sys.contains("一次性的例外"), "记忆 bot 有 memory 能力，说明里有判断规则")
        } else { check(false, "缺 memory bot 的定义") }
        check(AssistPolicy.decide(HubPaths.cli + " memory search --q sit", caps: ["memory"]) == .allow, "记忆 bot 跑 memory 命令自动允许")
        check(AssistPolicy.decide(HubPaths.cli + " memory add --group x --text y", caps: ["note"]) == .ask, "没有记忆能力的 bot 跑 memory 命令要主人点头")

        // 7. 每晚整合：同一主题的零散条目合成一条，可撤销
        let eng = DigestEngine.shared
        eng.verbose = true
        let frag = st.memories.filter { $0.group == "Mac 使用问题" }
        check(frag.count == 2, "测试数据里 Mac 使用问题有 2 条零散的")
        // 7a. 升级后第一次：从现在起算 7 天，今晚不整合记忆
        eng.setMemClock(nil, clearSig: true)
        var first = ""
        _ = await eng.run(manual: true, ai: { p in first = p; return .success("{\"summary\":\"x\"}") })
        check(!first.contains("【记忆】"), "升级后第一次不把记忆交给 AI")
        if let n = eng.memNext { check(abs(n.timeIntervalSinceNow - 7 * 86400) < 600, "下一次记忆整合在 7 天后") } else { check(false, "应记下记忆整合的起点") }
        // 7b. 不满 7 天（6 天前整合过），记忆有变化也不整合
        eng.setMemClock(Date().addingTimeInterval(-6 * 86400), clearSig: true)
        _ = try? st.addMemory(group: "代码合并与分支", text: "示例仓库的 MR 标题要带需求编号")
        var six = "", called = false
        let r6 = await eng.run(manual: true, ai: { p in called = true; six = p; return .success("{\"summary\":\"x\"}") })
        check(!six.contains("【记忆】") && st.memories.filter { $0.group == "Mac 使用问题" }.count == 2, "不满 7 天不整合记忆（手动整理也一样）：\(r6) 调了 AI：\(called)")
        if case .done(let rx) = r6 { check((rx.memMerged ?? []).isEmpty && !rx.summary.contains("记忆整合"), "没整合记忆的那次，小结里不写记忆整合") }
        // 7c. 满 7 天：整合
        eng.setMemClock(Date().addingTimeInterval(-8 * 86400), clearSig: true)
        var seen = ""
        let r = await eng.run(manual: true, ai: { prompt in
            seen = prompt
            let codes = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("M") && $0.contains("分组:Mac 使用问题") }.map { String($0.prefix { $0 != " " }) }
            let j = "{\"lines\":[],\"collapse\":[],\"tests\":[],\"remove\":[],\"summary\":\"记忆里 Mac 的两条合成了一条。\",\"memory\":[{\"replaces\":[\"" + codes.joined(separator: "\",\"") + "\"],\"group\":\"Mac 使用问题\",\"text\":\"Mac 截图：Command+Shift+4 选区，按空格切窗口\",\"scene\":\"\",\"reason\":\"都是截图快捷键\"}]}"
            return .success(j)
        })
        check(seen.contains("【记忆】") && seen.contains("分组:偏好和规则（每次都带上）"), "整合的提示词里带了记忆")
        guard case .done(let rec) = r, let mm = rec.memMerged?.first else { check(false, "整合应合并记忆，实际：\(r)"); return }
        check(st.memories.filter { $0.group == "Mac 使用问题" }.count == 1 && mm.olds.count == 2, "两条合成了一条")
        check(rec.summary.contains("记忆整合了 1 处"), "小结里写了记忆整合：\(rec.summary)")
        if let n = eng.memNext { check(abs(n.timeIntervalSinceNow - 7 * 86400) < 600, "整合后下一次又是 7 天后") }
        let r2 = await eng.run(manual: true, ai: { _ in .success("{\"summary\":\"不该被调用\"}") })
        if case .skipped = r2 { check(true, "没有新变化时跳过，不调 AI") } else { check(false, "应跳过：\(r2)") }
        eng.undoMemMerge(mm.log)
        check(st.memories.filter { $0.group == "Mac 使用问题" }.count == 2 && eng.latest?.memMerged?.first?.undone == true, "撤销合并，恢复成原来的两条")
    }
}
