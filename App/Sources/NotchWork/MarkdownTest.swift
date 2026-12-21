import SwiftUI
import AppKit

// MARK: - Markdown 显示的无界面测试：NOTCH_MD_TEST=1 只检查解析；NOTCH_MD_TEST=目录 另外在屏幕外画一张示例图存进去

enum MarkdownTest {
    static let sample = """
    ## 本周进行中的对话

    共 **3 条**，其中 *1 条* 已过期，详情见 [示例链接](https://example.com)，也可以看 https://example.com/docs 。

    | 编号 | 标题 | 状态 |
    |---|---|:---:|
    | A-101 | 登录页在窄屏下按钮被挤到第二行，需要调整布局并补一条截图对比 | 进行中的对话 |
    | A-102 | 导出 `csv` 少一列 | 已修 |

    1. 先跑 `make test`
    2. 再看日志
       - 子项：确认没有报错
    - [ ] 未完成的事
    - [x] 已完成的事

    > 转述 bot 的话：**已经改好**
    > - 一共改了 2 处

    ```swift
    let x = 1 // 很长很长的一行代码，用来看窄面板里会不会横向撑破，应该能左右滑动查看全部内容
    ```

    ---
    结尾一段。
    """

    static func run(_ arg: String, done: @escaping (Int32) -> Void) {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { print((ok ? "  ✓ " : "  ✗ ") + what); if !ok { fails += 1 } }

        let b = MD.parse(sample)
        check(b.first == .heading(2, "本周进行中的对话"), "标题")
        if let t = b.first(where: { if case .table = $0 { return true }; return false }), case .table(let h, let rows, let al) = t {
            check(h == ["编号", "标题", "状态"], "表头三列")
            check(rows.count == 2 && rows[1][1] == "导出 `csv` 少一列", "表格两行、行内代码里不拆格")
            check(al == ["l", "l", "c"], "对齐方式")
        } else { check(false, "表格") }
        check(b.contains(.item(0, "1.", "先跑 `make test`")), "有序列表")
        check(b.contains(.item(1, "•", "子项：确认没有报错")), "嵌套列表")
        check(b.contains(.item(0, "☐", "未完成的事")) && b.contains(.item(0, "☑", "已完成的事")), "勾选项")
        check(b.contains(.quote("转述 bot 的话：**已经改好**\n- 一共改了 2 处")), "多行引用合并")
        check(MD.parse(MD.parse(sample).compactMap { if case .quote(let q) = $0 { return q }; return nil }.first ?? "").count == 2, "引用里再解析出段落和列表")
        check(b.contains { if case .code("swift", _) = $0 { return true }; return false }, "代码块带语言")
        check(b.contains(.rule), "分隔线")

        // 写到一半：不完整的表格、没闭合的代码块、只有 # 的标题
        let partials = ["| 编号 | 标", "| 编号 | 标题 |\n|---|-", "| a | b |\n|---|---|\n| 1", "```\nlet a", "#", "- ", "1.", "> ", "|", "||", "| \\| |", "`", "**粗", "[链接](http", "- [ ]", "a | b\n---|---\n1 | 2 | 3"]
        for p in partials { _ = MD.parse(p); _ = MD.inline(p); _ = MD.preview(p, lines: 1, chars: 3) }
        check(true, "写到一半的 \(partials.count) 种输入都不崩")
        if case .table(let h, let r, _)? = MD.parse("| 编号 | 标").first { check(h == ["编号", "标"] && r.isEmpty, "只有第一行时先当表头") } else { check(false, "只有第一行时先当表头") }
        if case .table(let h, let r, _)? = MD.parse("a | b\n---|---\n1 | 2 | 3").first { check(h == ["a", "b", ""] && r == [["1", "2", "3"]], "列数不齐时补齐") } else { check(false, "列数不齐时补齐") }
        check(MD.parse("```\nlet a") == [.code("", "let a")], "没闭合的代码块到末尾")
        // 逐字流式：每个前缀都解析一遍
        let cs = Array(sample)
        for k in stride(from: 0, through: cs.count, by: 3) { _ = MD.parse(String(cs[0..<k])) }
        check(true, "逐字写出的每个中间状态都能解析")

        let (pv, cut) = MD.preview(sample, lines: 8)
        check(cut && pv.components(separatedBy: "\n").count <= 9, "折叠预览只取前几行")
        let (pv2, _) = MD.preview("说明\n```\na\nb\nc", lines: 3)
        check(pv2.hasSuffix("```"), "预览截在代码块里时补上围栏")

        let link = MD.inline("看 https://example.com/x 和 [这里](https://a.b)")
        check(link.runs.filter { $0.link != nil }.count == 2, "网址和链接都能点")

        print(fails == 0 ? "Markdown 测试全部通过" : "Markdown 测试有 \(fails) 项没过")
        guard arg != "1" else { done(fails == 0 ? 0 : 1); return }

        // 画一张：模拟助手页签里总管的一条回复，宽 380（面板里实际大小）
        let w: CGFloat = 380
        let v = MarkdownView(text: sample, size: FS.body, color: Color(white: 0.92))
            .padding(.vertical, 8).padding(.horizontal, 12)
            .frame(width: w, alignment: .leading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
            .padding(10).background(Color(white: 0.05))
        let host = NSHostingView(rootView: v)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let p = (arg as NSString).appendingPathComponent("markdown.png")
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p))
                print("截图 \(p)")
            }
            done(fails == 0 ? 0 : 1)
        }
    }
}
