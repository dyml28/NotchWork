import AppKit
import PDFKit
import SwiftUI

/// 客户端「字体大小」核对：NOTCH_CLIENTSCALE_TEST=<截图目录>（写 1 就只核对不截图）。建议同时设 NOTCH_HOME=数据副本。
/// 不动键盘鼠标：窗口都在屏幕外、透明、不接鼠标、不切前台。
/// 一、存的值：旧版三档换算、超范围收回、每格 5%。
/// 二、真窗口：比例定下后最小尺寸跟着变，200% 时封顶在屏幕可见区域内。
/// 三、字号普查：每个页面、每个子界面在 100% 和 200% 各画一次（200% 的窗口也放大一倍，排版应当整体放大一倍），
///    用应用自己的无障碍树找出画面里每一段文字，按文字内容配对比高度；系统控件（下拉框、表格表头、输入框、按钮）直接读字体。
///    放大不到 1.6 倍的列出来，清单为空才算过。
@MainActor
enum ClientScaleTest {
    struct Hit { var kind: String; var text: String; var size: CGFloat }
    static var clipped: [String] = []

    static func run(_ out: String, _ finish: @escaping (Int32) -> Void) {
        var fails = 0
        func check(_ ok: Bool, _ name: String) { print((ok ? "通过 " : "失败 ") + name); if !ok { fails += 1 } }
        let d = UserDefaults.standard
        let keepPct = d.object(forKey: ClientScale.key), keepLegacy = d.string(forKey: ClientScale.legacyKey)
        let keepFrame = d.string(forKey: ClientWindowController.frameKey)
        func done() {
            if let k = keepPct { d.set(k, forKey: ClientScale.key) } else { d.removeObject(forKey: ClientScale.key) }
            if let k = keepLegacy { d.set(k, forKey: ClientScale.legacyKey) } else { d.removeObject(forKey: ClientScale.legacyKey) }
            if let k = keepFrame { d.set(k, forKey: ClientWindowController.frameKey) } else { d.removeObject(forKey: ClientWindowController.frameKey) }
            print(fails == 0 ? "字体大小核对全部通过" : "字体大小核对有 \(fails) 项没过")
            finish(fails == 0 ? 0 : 1)
        }

        // 一、存的值
        let name = "notch-scale-test-\(getpid())"
        if let t = UserDefaults(suiteName: name) {
            check(ClientScale.savedPct(t) == 115, "没选过：默认 115%")
            for (old, p) in [("standard", 100.0), ("large", 115.0), ("xlarge", 130.0)] {
                t.set(old, forKey: ClientScale.legacyKey)
                check(ClientScale.savedPct(t) == p, "上一版存的「\(old)」换算成 \(Int(p))%")
            }
            t.set(150.0, forKey: ClientScale.key)
            check(ClientScale.savedPct(t) == 150, "新存的百分比优先于旧版三档")
            t.set(250.0, forKey: ClientScale.key)
            check(ClientScale.savedPct(t) == 200, "超过 200% 的收回到 200%")
            t.set(73.0, forKey: ClientScale.key)
            check(ClientScale.savedPct(t) == 80, "低于 80% 的收回到 80%")
            t.removePersistentDomain(forName: name)
        }
        check(ClientScale.clamp(117) == 115 && ClientScale.clamp(118) == 120, "每格 5%：117→115，118→120")
        let src = sourceAudit()
        check(src.isEmpty, src.isEmpty ? "源码普查：客户端界面代码里没有不跟比例走的字号写法" : "源码普查：还有 \(src.count) 处字号不跟比例走：")
        for b in src { print("    · " + b) }
        if ProcessInfo.processInfo.environment["NOTCH_CLIENTSCALE_SRC_ONLY"] != nil { done(); return }

        let zoom = ClientZoom.shared
        // 二、真窗口
        guard let vf = NSScreen.main?.visibleFrame else { print("没有屏幕，跳过真窗口核对"); done(); return }
        zoom.commit(100)
        let start = NSRect(x: vf.minX + 40, y: vf.maxY - 40 - 588, width: 860, height: 588)
        d.set(NSStringFromRect(start), forKey: ClientWindowController.frameKey)
        let nav = ClientNav()
        let c = ClientWindowController { AnyView(ClientRoot(nav: nav)) }
        c.activates = false
        c.prepare = { w in w.alphaValue = 0; w.ignoresMouseEvents = true }
        c.show()
        guard let w = c.window else { check(false, "窗口建出来"); done(); return }

        let shoot = out != "1"
        if shoot { try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }

        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func windowCheck(_ pcts: [Double], _ next: @escaping () -> Void) {
            guard let p = pcts.first else { next(); return }
            zoom.commit(p)
            after(0.4) {
                let sv = (w.screen ?? NSScreen.main)?.visibleFrame ?? vf
                let ideal = ClientWindowController.idealMinSize
                let want = ClientWindowController.minSize(screen: sv)
                let content = w.contentRect(forFrameRect: w.frame).size
                check(w.contentMinSize == want, "\(Int(p))%：最小尺寸 \(Int(want.width))×\(Int(want.height))（按比例应为 \(Int(ideal.width))×\(Int(ideal.height))）")
                check(want.width <= sv.width && want.height <= sv.height, "\(Int(p))%：最小尺寸不超过屏幕可见区域 \(Int(sv.width))×\(Int(sv.height))")
                check(content.width >= want.width - 0.5 && content.height >= want.height - 0.5, "\(Int(p))%：窗口不比最小尺寸小（现在 \(Int(content.width))×\(Int(content.height))）")
                check(w.frame.width <= sv.width + 0.5 && w.frame.height <= sv.height + 0.5, "\(Int(p))%：窗口没超出屏幕")
                if shoot && p == 200 {
                    nav.page = .today
                    after(0.5) { snapView(w.contentView!, (out as NSString).appendingPathComponent("200-真窗口-今天.png")); windowCheck(Array(pcts.dropFirst()), next) }
                } else { windowCheck(Array(pcts.dropFirst()), next) }
            }
        }

        // 三、字号普查
        let base = NSSize(width: 1000, height: 660)
        var scenes: [(String, () -> AnyView)] = []
        for p in Page.allCases {
            scenes.append(("页面「\(p.rawValue)」", { let n = ClientNav(); n.page = p; return AnyView(ClientRoot(nav: n)) }))
        }
        // 「按工作」里点开第二个工作、「助手」里每类 bot 的详情、需求事项「已测完」等不是默认停着的样子
        scenes.append(("助手 · 总管详情", { AnyView(ClientAudit.page(BotsView(initial: BotAdmin.coordinatorKey))) }))
        if let b = BotAdmin.entries().first(where: { $0.kind == .builtin }) { scenes.append(("助手 · 内置 bot 详情", { AnyView(ClientAudit.page(BotsView(initial: b.key))) })) }
        if let r = ActionStore.shared.runs.first {
            scenes.append(("动作追问 · 一次执行的对话", { AnyView(ClientAudit.page(ActionChatView(runId: r.id, store: ActionStore.shared, back: {}))) }))
        }
        for (n, v) in ClientAudit.subviews() { scenes.append((n, v)) }

        var problems: [String] = []
        var checked = 0
        func audit(_ i: Int) {
            guard i < scenes.count else {
                check(checked > 200, "普查到 \(checked) 段文字 / 控件")
                if problems.isEmpty { check(true, "200% 时所有文字都放大到 1.6 倍以上") }
                else {
                    check(false, "200% 时还有 \(problems.count) 处文字没放大：")
                    for p in problems { print("    · " + p) }
                }
                zoom.commit(115)
                c.window?.close()   // 顺带让窗口控制器活到最后
                after(0.2) { done() }
                return
            }
            let (name, make) = scenes[i]
            render(make, 100, base) { a, _ in
                render(make, 200, NSSize(width: base.width * 2, height: base.height * 2)) { b, host in
                    if shoot { snapView(host, (out as NSString).appendingPathComponent("200-\(i)-\(name.replacingOccurrences(of: "/", with: "-")).png")) }
                    let r = compare(a, b)
                    checked += r.checked
                    problems += r.bad.map { name + "：" + $0 }
                    problems += clipped.map { name + "：" + $0 }; clipped = []
                    host.window?.close()
                    audit(i + 1)
                }
            }
        }

        // 拖滑杆的样子：只预览、不定下，设置页（滑杆所在的页）不重建也要按新比例重画
        func previewCheck(_ next: @escaping () -> Void) {
            nav.page = .settings
            after(0.5) {
                let before = zoom.committed
                for p in stride(from: 105.0, through: 150, by: 5) { zoom.preview(p) }   // 连着拖过去，节流后最后一个值一定画上
                after(0.4) {
                    let all = pdfTexts(w.contentView!)
                    if ProcessInfo.processInfo.environment["NOTCH_CLIENTSCALE_DUMP"] != nil { print("[pv] " + all.map { "\($0.text.prefix(12).replacingOccurrences(of: "\n", with: "⏎"))=\($0.size)" }.joined(separator: " | ")) }
                    let sizes = all.filter { $0.text.contains("恢复默认") || $0.text == "对话" }.map(\.size)
                    check(zoom.committed == before && zoom.pct == 150, "拖动中只预览：没存、没整页重建（定下的还是 \(Int(before))%，显示 \(Int(zoom.pct))%）")
                    check(sizes.count >= 2 && sizes.allSatisfy { abs($0 - 19.5) < 0.6 }, "拖动中设置页已按 150% 重画：左侧菜单和设置页的字号 \(sizes.map { String(format: "%.1f", $0) }.joined(separator: "/"))（应为 19.5）")
                    zoom.commit(100)
                    after(0.3, next)
                }
            }
        }
        after(0.5) { windowCheck([115, 200, 80, 100]) { previewCheck { audit(0) } } }
    }

    /// 在屏幕外按某个比例画一遍，等排好版后收集文字
    static func render(_ make: @escaping () -> AnyView, _ pct: Double, _ size: NSSize, _ done: @escaping ([Hit], NSView) -> Void) {
        ClientZoom.shared.commit(pct)
        let host = NSHostingView(rootView: make().frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host; win.alphaValue = 0; win.ignoresMouseEvents = true; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            host.layoutSubtreeIfNeeded()
            _ = collect(host)   // 第一次问无障碍树时 SwiftUI 才去建，下一轮再收
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                var h = collect(host)
                h += pdfTexts(host)
                if ProcessInfo.processInfo.environment["NOTCH_CLIENTSCALE_DUMP"] != nil {
                    print("[dump] \(pct)% 共 \(h.count)：" + Dictionary(grouping: h, by: \.kind).map { "\($0.key) \($0.value.count)" }.joined(separator: "，"))
                }
                done(h, host)
            }
        }
    }

    /// SwiftUI 画的文字：让视图画进一份 PDF，PDF 里每段文字带着真实字号
    static func pdfTexts(_ v: NSView) -> [Hit] {
        let data = v.dataWithPDF(inside: v.bounds)
        guard let doc = PDFDocument(data: data), let page = doc.page(at: 0), let a = page.attributedString else { return [] }
        var out: [Hit] = []
        a.enumerateAttribute(.font, in: NSRange(location: 0, length: a.length)) { f, r, _ in
            guard let f = f as? NSFont else { return }
            let t = (a.string as NSString).substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(Hit(kind: "文字", text: t, size: f.pointSize)) }
        }
        if let k = ProcessInfo.processInfo.environment["NOTCH_CLIENTSCALE_DUMP"] { print("[pdf] " + out.filter { k == "1" || $0.text.contains(k) }.prefix(12).map { "\($0.text.prefix(10))=\($0.size)" }.joined(separator: " ")) }
        return out
    }

    static func snapView(_ v: NSView, _ path: String) {
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// 无障碍树里的文字（高度当字号看）+ 系统控件的真字体
    static func collect(_ root: NSView) -> [Hit] {
        var hits: [Hit] = []
        var seen = Set<ObjectIdentifier>()
        func str(_ o: Any?) -> String? {
            if let s = o as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let a = o as? NSAttributedString { return a.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            return nil
        }
        func control(_ v: NSView) {
            if let pop = v as? NSPopUpButton {
                hits.append(Hit(kind: "下拉框", text: pop.titleOfSelectedItem ?? pop.title, size: pop.font?.pointSize ?? 0))
            } else if let seg = v as? NSSegmentedControl {
                for i in 0..<seg.segmentCount { hits.append(Hit(kind: "分段", text: seg.label(forSegment: i) ?? "", size: seg.font?.pointSize ?? 0)) }
            } else if let tf = v as? NSTextField, tf.isEditable {
                hits.append(Hit(kind: "输入框", text: tf.placeholderString ?? tf.stringValue, size: tf.font?.pointSize ?? 0))
                // 框比一行字还矮：字被截掉
                if let f = tf.font, tf.bounds.height > 0, tf.bounds.height + 2 < (f.ascender - f.descender) {
                    clipped.append("输入框「\(tf.placeholderString ?? tf.stringValue)」框高 \(Int(tf.bounds.height))，一行字要 \(Int(f.ascender - f.descender))")
                }
            } else if let b = v as? NSButton, !b.title.isEmpty {
                hits.append(Hit(kind: "按钮", text: b.title, size: b.font?.pointSize ?? 0))
            } else if let t = v as? NSTableView, let hv = t.headerView, !hv.isHidden, hv.frame.height > 0 {
                for col in t.tableColumns where !col.headerCell.stringValue.isEmpty {
                    hits.append(Hit(kind: "表头", text: col.headerCell.stringValue, size: col.headerCell.font?.pointSize ?? 0))
                }
            } else if let tv = v as? NSTextView, tv.isEditable {
                let f = tv.textStorage.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil } ?? tv.font
                hits.append(Hit(kind: "编辑框", text: String(tv.string.prefix(20)), size: f?.pointSize ?? 0))
            }
        }
        func views(_ v: NSView) {
            if v.isHidden { return }
            control(v)
            v.subviews.forEach(views)
        }
        views(root)
        func walk(_ o: Any, _ depth: Int) {
            guard depth < 60 else { return }
            let obj = o as AnyObject
            let id = ObjectIdentifier(obj)
            if seen.contains(id) { return }
            seen.insert(id)
            if obj is NSView, !(obj === root) {
                // AppKit 控件上面已经读过真字体；它们自己的子元素不再看
                if obj is NSControl || obj is NSTextView || obj is NSTableView { return }
            }
            let role = (obj.accessibilityRole?()).map { $0.rawValue } ?? ""
            if role == NSAccessibility.Role.staticText.rawValue {
                let t = str(obj.accessibilityValue?()) ?? str(obj.accessibilityLabel?()) ?? ""
                let f = obj.accessibilityFrame?() ?? .zero
                if !t.isEmpty, f.height > 0 { hits.append(Hit(kind: "文字", text: t, size: f.height)) }
            }
            for ch in (obj.accessibilityChildren?() ?? nil) ?? [] { walk(ch, depth + 1) }
        }
        walk(root, 0)
        return hits
    }

    /// 源码普查：客户端用到的界面代码里，凡是字号不跟比例走的写法都列出来
    /// （系统字号样式、写死的数字、弹窗那套 FS、系统小号控件、系统下拉框 / 表格这类字号改不了的控件）
    static func sourceAudit() -> [String] {
        let dir = (#filePath as NSString).deletingLastPathComponent
        // 文件 → 只看哪些结构（空 = 整个文件；前面带 - 的是排除）
        let scope: [(String, [String])] = [
            ("ClientShell.swift", []), ("Client.swift", []), ("BotAdminView.swift", []), ("ToolsView.swift", []),
            ("WorkItemsClient.swift", []), ("ActionChatPage.swift", []), ("MemoryView.swift", ["-AsstMemoryRow"]),
            ("NoteViews.swift", ["ClientNoteCard"]), ("ConvReply.swift", ["ReplyArea", "ReplyButton"]),
        ]
        let styles = "largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2"
        let rules: [(String, String)] = [
            ("\\.font\\(\\s*\\.(\(styles))\\b", "系统字号样式，不跟比例"),
            ("Font\\.(\(styles))\\b", "系统字号样式，不跟比例"),
            ("\\.system\\(\\s*\\.(\(styles))\\b", "系统字号样式，不跟比例"),
            ("\\.fontWeight\\(.*\\)\\.font\\(\\.", "系统字号样式，不跟比例"),
            ("\\bsize:\\s*[0-9]", "字号写死成数字"),
            ("ofSize:\\s*[0-9]", "字号写死成数字"),
            ("\\.controlSize\\(\\.(mini|small)\\)", "系统小号控件，字不放大"),
            ("\\bPicker\\(", "系统下拉框 / 分段，字号固定"),
            ("\\bMenu\\(", "系统菜单按钮，字号固定"),
            ("\\bTable\\(", "系统表格，表头字号固定"),
            ("\\.roundedBorder", "系统圆角输入框，高度不跟字号，字大了会被截"),
        ]
        var bad: [String] = []
        for (f, only) in scope {
            guard let text = try? String(contentsOfFile: (dir as NSString).appendingPathComponent(f), encoding: .utf8) else { bad.append("\(f)：读不到源码"); continue }
            var cur = ""
            for (i, raw) in text.components(separatedBy: "\n").enumerated() {
                if let r = raw.range(of: "^(private |fileprivate )?struct (\\w+)", options: .regularExpression) {
                    cur = String(raw[r]).components(separatedBy: " ").last ?? ""
                } else if raw.hasPrefix("func ") || raw.hasPrefix("enum ") || raw.hasPrefix("extension ") || raw.hasPrefix("final class ") { cur = "" }
                if !only.isEmpty {
                    let inc = only.filter { !$0.hasPrefix("-") }, exc = only.filter { $0.hasPrefix("-") }.map { String($0.dropFirst()) }
                    if !inc.isEmpty && !inc.contains(cur) { continue }
                    if exc.contains(cur) { continue }
                }
                if raw.contains("// 弹窗分支") { continue }
                let line = raw.components(separatedBy: "//").first ?? raw
                if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                for (pat, why) in rules where line.range(of: pat, options: .regularExpression) != nil {
                    bad.append("\(f):\(i + 1) \(why)：\(line.trimmingCharacters(in: .whitespaces).prefix(90))")
                }
                // 弹窗那套字号（FS）只许出现在「深色 = 弹窗」的分支里
                if line.contains("FS.") && !line.contains("dark ?") { bad.append("\(f):\(i + 1) 用的是弹窗字号 FS：\(line.trimmingCharacters(in: .whitespaces).prefix(90))") }
            }
        }
        return bad
    }

    /// 两遍配对：同一种、同一段文字的各处字号从小到大排好一一对上，比 200% / 100%
    static func compare(_ a: [Hit], _ b: [Hit]) -> (checked: Int, bad: [String]) {
        let ga = Dictionary(grouping: a.filter { $0.size > 0 }, by: { $0.kind + "|" + $0.text })
        let gb = Dictionary(grouping: b.filter { $0.size > 0 }, by: { $0.kind + "|" + $0.text })
        var bad: [String] = []
        var n = 0
        for (key, la) in ga.sorted(by: { $0.key < $1.key }) {
            guard let lb = gb[key] else { continue }
            // 大的先配：每个 100% 的字号要在 200% 里找到一个至少 1.6 倍的（取最接近的那个），找不到就是没放大
            var rest = lb.map(\.size).sorted()
            var worst: (CGFloat, CGFloat)? = nil
            for x in la.map(\.size).sorted(by: >) {
                if rest.isEmpty { break }   // 200% 时这段字被 PDF 并进了别的段，对不上的不算
                n += 1
                if let i = rest.firstIndex(where: { $0 >= x * 1.6 }) { rest.remove(at: i) }
                else if worst == nil { worst = (x, rest.last ?? 0) }
            }
            if let w = worst, let h = la.first {
                let (x, y) = w
                let t = h.text.count > 24 ? String(h.text.prefix(24)) + "…" : h.text
                bad.append("\(h.kind)「\(t.replacingOccurrences(of: "\n", with: " "))」\(String(format: "%.1f → %.1f（%.2f 倍）", x, y, y / x))")
            }
        }
        return (n, bad)
    }
}

/// 普查要用到的：把单个页面包进客户端的样式；会弹出来的子界面（小窗口）单独画
@MainActor
enum ClientAudit {
    static func page<V: View>(_ v: V) -> some View {
        v.font(.system(size: cz(13))).controlSize(UI.control).environmentObject(Store.shared)
    }
    /// 客户端里会弹出的小窗口（popover）的内容：和真弹出来时是同一个视图
    static func subviews() -> [(String, () -> AnyView)] {
        var l: [(String, () -> AnyView)] = []
        let s = Store.shared
        if let c = s.open.first ?? s.data.conversations.first {
            l.append(("弹出 · 全部对话「回复」小窗口", { AnyView(page(ReplyPopover(c: c))) }))
            l.append(("弹出 · 归到「新的工作…」小窗口", { AnyView(page(NamePopover(placeholder: "新工作的名字", button: "确定", width: 200, text: .constant(""), action: {}))) }))
        }
        l.append(("弹出 · 记忆「新分组」小窗口", { AnyView(page(NamePopover(placeholder: "这组记什么主题", button: "新建", width: 200, text: .constant("工作习惯"), action: {}))) }))
        return l
    }
}
