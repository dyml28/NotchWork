import SwiftUI
import AppKit

// MARK: - AI 回复的 Markdown 显示（助手、Kiro Crew、AI 待办、对话里的回答共用）
// 块级结构自己解析：标题、段落、列表（含勾选项）、引用（里面可以再套格式）、代码块、表格、分隔线；
// 行内的加粗、斜体、删除线、行内代码、链接交给系统 AttributedString(markdown:)。
// 解析对任何输入都不崩：流式写到一半的表格、没闭合的代码块照样能显示。

enum MD {
    enum Block: Equatable {
        case heading(Int, String)
        /// 缩进层级、序号（• / 1. / ☐ / ☑）、内容（可能多行）
        case item(Int, String, String)
        case code(String, String)
        /// 引用里的原文（去掉 >），显示时再按 Markdown 解析一遍
        case quote(String)
        case table(header: [String]?, rows: [[String]], align: [Character])
        case para(String)
        case rule
    }

    static func parse(_ src: String) -> [Block] {
        let lines = src.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var out: [Block] = []
        var para: [String] = []
        var i = 0
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] } }

        while i < lines.count {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)

            // 代码块：``` 或 ~~~ 开头，到同样的围栏结束；没闭合就到全文末尾
            if let fence = fenceMark(t) {
                flush()
                let lang = String(t.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count {
                    let x = lines[i].trimmingCharacters(in: .whitespaces)
                    if x.hasPrefix(fence) && x.allSatisfy({ $0 == fence.first }) { break }
                    body.append(lines[i]); i += 1
                }
                out.append(.code(lang, body.joined(separator: "\n")))
                i += 1
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }

            // 表格：| 开头的连续行，或「a | b」下一行就是 |---|---|
            if isTableLine(t), t.hasPrefix("|") || (i + 1 < lines.count && isSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces))) {
                flush()
                var rows: [String] = []
                while i < lines.count {
                    let x = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !x.isEmpty, isTableLine(x) else { break }
                    rows.append(x); i += 1
                }
                out.append(table(rows))
                continue
            }
            if isRule(t) { flush(); out.append(.rule); i += 1; continue }
            if let (lv, text) = heading(t) { flush(); out.append(.heading(lv, text)); i += 1; continue }

            // 引用：连续的 > 行合成一块
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count {
                    let x = lines[i].trimmingCharacters(in: .whitespaces)
                    guard x.hasPrefix(">") else { break }
                    var r = x.dropFirst()
                    if r.first == " " { r = r.dropFirst() }
                    q.append(String(r)); i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }

            if let (mark, text) = listItem(t) {
                flush()
                out.append(.item(indentLevel(raw), mark, text))
                i += 1
                // 缩进的下一行接在这一项后面（不是新的一项、不是别的块）
                while i < lines.count {
                    let nx = lines[i], nt = nx.trimmingCharacters(in: .whitespaces)
                    guard !nt.isEmpty, nx.first == " " || nx.first == "\t", listItem(nt) == nil, fenceMark(nt) == nil,
                          !nt.hasPrefix(">"), !isTableLine(nt), heading(nt) == nil else { break }
                    if case .item(let l, let m, let s) = out.removeLast() { out.append(.item(l, m, s + "\n" + nt)) }
                    i += 1
                }
                continue
            }
            para.append(t)
            i += 1
        }
        flush()
        return out
    }

    // MARK: 判断每一行

    static func fenceMark(_ t: String) -> String? {
        for f in ["```", "~~~"] where t.hasPrefix(f) {
            let c = f.first!
            return String(t.prefix { $0 == c })
        }
        return nil
    }

    static func isRule(_ t: String) -> Bool {
        let s = t.filter { $0 != " " }
        guard s.count >= 3, let c = s.first, "-*_".contains(c) else { return false }
        return s.allSatisfy { $0 == c }
    }

    static func heading(_ t: String) -> (Int, String)? {
        guard t.hasPrefix("#") else { return nil }
        let n = t.prefix { $0 == "#" }.count
        guard n <= 6 else { return nil }
        let rest = t.dropFirst(n)
        if rest.isEmpty { return (n, "") }
        guard rest.first == " " else { return nil }
        var s = rest.trimmingCharacters(in: .whitespaces)
        // 末尾的 ### 去掉
        while s.hasSuffix("#") { s.removeLast() }
        return (n, s.trimmingCharacters(in: .whitespaces))
    }

    static func listItem(_ t: String) -> (String, String)? {
        let cs = Array(t)
        guard cs.count >= 2 else { return nil }
        if "-*+•".contains(cs[0]), cs[1] == " " {
            let body = String(cs[2...])
            let low = body.lowercased()
            if low.hasPrefix("[ ] ") || low == "[ ]" { return ("☐", String(body.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
            if low.hasPrefix("[x] ") || low == "[x]" { return ("☑", String(body.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
            return ("•", body)
        }
        var k = 0
        while k < cs.count, cs[k].isASCII, cs[k].isNumber { k += 1 }
        if k > 0, k <= 9, k + 1 < cs.count, cs[k] == "." || cs[k] == ")", cs[k + 1] == " " {
            return (String(cs[0..<k]) + ".", String(cs[(k + 2)...]))
        }
        return nil
    }

    static func indentLevel(_ raw: String) -> Int {
        var n = 0
        for c in raw { if c == " " { n += 1 } else if c == "\t" { n += 4 } else { break } }
        return min(n / 2, 6)
    }

    static func isTableLine(_ t: String) -> Bool { t.contains("|") }

    static func isSeparator(_ t: String) -> Bool {
        let cells = splitRow(t)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { c in
            let s = c.trimmingCharacters(in: .whitespaces)
            return s.contains("-") && s.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    /// 按 | 切成格；\| 和 `…` 里的 | 不算分隔
    static func splitRow(_ t: String) -> [String] {
        var s = t.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = [], cur = "", inCode = false, esc = false
        for c in s {
            if esc { cur.append(c == "|" ? "|" : "\\"); if c != "|" { cur.append(c) }; esc = false; continue }
            if c == "\\" { esc = true; continue }
            if c == "`" { inCode.toggle() }
            if c == "|" && !inCode { cells.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(c)
        }
        if esc { cur.append("\\") }
        cells.append(cur.trimmingCharacters(in: .whitespaces))
        return cells
    }

    static func table(_ lines: [String]) -> Block {
        var header: [String]? = nil
        var rows: [[String]] = []
        var align: [Character] = []
        for (k, l) in lines.enumerated() {
            if isSeparator(l) {
                // 分隔线在第二行：上面那行是表头；记下每列对齐方式
                if k == 1, header == nil, !rows.isEmpty { header = rows.removeFirst() }
                align = splitRow(l).map { c in
                    let s = c.trimmingCharacters(in: .whitespaces)
                    return s.hasPrefix(":") && s.hasSuffix(":") ? "c" : s.hasSuffix(":") ? "r" : "l"
                }
                continue
            }
            rows.append(splitRow(l))
        }
        // 流式刚写出第一行、分隔线还没来：先当表头显示
        if header == nil, lines.count == 1, let f = rows.first { header = f; rows = [] }
        let n = max(header?.count ?? 0, rows.map(\.count).max() ?? 0, 1)
        func pad(_ r: [String]) -> [String] { r.count >= n ? r : r + Array(repeating: "", count: n - r.count) }
        return .table(header: header.map(pad), rows: rows.map(pad), align: align)
    }

    // MARK: 行内格式

    static func inline(_ s: String, dark: Bool = true) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                                  failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(s)
        // 行内代码：等宽 + 浅底
        for run in a.runs {
            if let p = run.inlinePresentationIntent, p.contains(.code) {
                a[run.range].backgroundColor = dark ? Color(white: 0.2) : Color(white: 0.5).opacity(0.15)
                a[run.range].foregroundColor = dark ? Color(red: 1, green: 0.78, blue: 0.55) : Color(red: 0.75, green: 0.35, blue: 0.1)
            }
        }
        // 没写成 [文字](链接) 的网址也能点
        let plain = String(a.characters)
        if plain.contains("://"), let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in det.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = m.url, let r = Range(m.range, in: plain) else { continue }
                let lo = plain.distance(from: plain.startIndex, to: r.lowerBound), len = plain.distance(from: r.lowerBound, to: r.upperBound)
                let cs = a.characters
                guard lo + len <= cs.count else { continue }
                let s0 = cs.index(cs.startIndex, offsetBy: lo), s1 = cs.index(s0, offsetBy: len)
                if a[s0..<s1].runs.allSatisfy({ $0.link == nil && !($0.inlinePresentationIntent?.contains(.code) ?? false) }) { a[s0..<s1].link = url }
            }
        }
        return a
    }
}

/// 显示一段 Markdown。dark = 深色面板（默认）
struct MarkdownView: View {
    var text: String
    var size: CGFloat = 14
    var color: Color? = nil
    var dark = true

    var fg: Color { color ?? (dark ? Color(white: 0.9) : Color.primary) }
    var dim: Color { dark ? Color(white: 0.6) : Color.secondary }
    var line: Color { dark ? Color(white: 0.25) : Color(white: 0.5).opacity(0.3) }
    var linkTint: Color { dark ? Color(red: 0.62, green: 0.54, blue: 1) : Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MD.parse(text).enumerated()), id: \.offset) { _, b in block(b) }
        }
        .foregroundStyle(fg)
        .tint(linkTint)
        .textSelection(.enabled)
    }

    func inl(_ s: String) -> AttributedString { MD.inline(s, dark: dark) }

    @ViewBuilder func block(_ b: MD.Block) -> some View {
        switch b {
        case .heading(let l, let t):
            Text(inl(t)).font(.system(size: size + (l <= 1 ? 3 : (l == 2 ? 2 : 1)), weight: .bold)).padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        case .item(let ind, let m, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(m).font(.system(size: m.count > 1 && m != "☐" && m != "☑" ? size - 1 : size, design: m.hasSuffix(".") ? .monospaced : .default))
                    .foregroundStyle(m == "☑" ? Color(red: 0.45, green: 0.85, blue: 0.62) : dim)
                Text(inl(t)).font(.system(size: size)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, CGFloat(ind) * 14)
        case .code(_, let c):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(c).font(.system(size: size - 1, design: .monospaced)).foregroundStyle(dark ? Color(white: 0.85) : Color.primary)
                    .fixedSize().padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(dark ? Color(white: 0.07) : Color(white: 0.5).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        case .quote(let t):
            MarkdownView(text: t, size: size, color: dark ? Color(white: 0.72) : Color.secondary, dark: dark)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(dark ? Color(white: 0.32) : Color(white: 0.5).opacity(0.4)).frame(width: 3) }
        case .table(let h, let rows, let align):
            MDTable(header: h, rows: rows, align: align, size: size, dark: dark, inline: inl)
        case .para(let t):
            Text(inl(t)).font(.system(size: size)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(line).frame(height: 1).padding(.vertical, 2)
        }
    }
}

/// 表格：列宽按每列内容长短分配，窄面板里长文字在格子里换行，不撑破面板
struct MDTable: View {
    var header: [String]?
    var rows: [[String]]
    var align: [Character]
    var size: CGFloat
    var dark: Bool
    var inline: (String) -> AttributedString

    var cols: Int { max(header?.count ?? 0, rows.first?.count ?? 0, 1) }

    /// 每列的分量：看这一列最长的格子，短列不至于被压没、长列也不会独占
    var weights: [CGFloat] {
        (0..<cols).map { c in
            let all = (header.map { [$0] } ?? []) + rows
            let longest = all.map { c < $0.count ? MDTable.width($0[c]) : 0 }.max() ?? 0
            return CGFloat(min(max(longest, 2), 24))
        }
    }

    /// 中文按两个字宽算
    static func width(_ s: String) -> Int { s.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } }

    var body: some View {
        let w = weights
        let border = dark ? Color(white: 0.22) : Color(white: 0.5).opacity(0.25)
        VStack(spacing: 0) {
            if let h = header {
                row(h, w, bold: true).background(dark ? Color(white: 0.15) : Color(white: 0.5).opacity(0.1))
                Rectangle().fill(border).frame(height: 1)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { k, r in
                if k > 0 { Rectangle().fill(border.opacity(0.6)).frame(height: 0.5) }
                row(r, w, bold: false)
            }
        }
        .background(dark ? Color(white: 0.09) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(border, lineWidth: 1))
    }

    func row(_ cells: [String], _ w: [CGFloat], bold: Bool) -> some View {
        MDColumns(weights: w) {
            ForEach(0..<cols, id: \.self) { c in
                let a = c < align.count ? align[c] : "l"
                Text(inline(c < cells.count ? cells[c] : ""))
                    .font(.system(size: size - 1, weight: bold ? .semibold : .regular))
                    .multilineTextAlignment(a == "r" ? .trailing : a == "c" ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: a == "r" ? .trailing : a == "c" ? .center : .leading)
                    .padding(.horizontal, 6).padding(.vertical, 4)
            }
        }
    }
}

/// 把一行按分量切成几列，每列宽度固定、高度取最高的那格；每行用同一组分量，列就对得齐
struct MDColumns: Layout {
    var weights: [CGFloat]

    func widths(_ total: CGFloat, _ n: Int) -> [CGFloat] {
        let ws = (0..<n).map { $0 < weights.count ? max(weights[$0], 1) : 1 }
        let sum = ws.reduce(0, +)
        // 每列至少 36 点宽（放不下就按比例分）
        let minW: CGFloat = min(36, total / CGFloat(max(n, 1)))
        var out = ws.map { max(total * $0 / sum, minW) }
        let over = out.reduce(0, +) - total
        if over > 0 {
            let flex = out.enumerated().filter { $0.element > minW }.map(\.offset)
            let room = flex.reduce(CGFloat(0)) { $0 + out[$1] - minW }
            if room > 0 { for k in flex { out[k] -= over * (out[k] - minW) / room } }
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 320
        let ws = widths(total, subviews.count)
        let h = subviews.indices.map { subviews[$0].sizeThatFits(.init(width: ws[$0], height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ws = widths(bounds.width, subviews.count)
        var x = bounds.minX
        for k in subviews.indices {
            subviews[k].place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: ws[k], height: bounds.height))
            x += ws[k]
        }
    }
}

extension MD {
    /// 折叠时只显示前面几行：按行截，不切进代码块中间
    static func preview(_ s: String, lines: Int = 8, chars: Int = 500) -> (String, Bool) {
        let all = s.components(separatedBy: "\n")
        var out: [String] = [], n = 0
        for l in all {
            if out.count >= lines || n + l.count > chars { break }
            out.append(l); n += l.count + 1
        }
        if out.isEmpty, let f = all.first { out = [String(f.prefix(chars)) + "…"] }
        let cut = out.count < all.count || (all.count == 1 && s.count > chars)
        var r = out.joined(separator: "\n")
        // 截在没闭合的代码块里：补上围栏，显示不乱
        let fences = out.filter { MD.fenceMark($0.trimmingCharacters(in: .whitespaces)) != nil }.count
        if fences % 2 == 1 { r += "\n```" }
        return (r, cut)
    }
}
