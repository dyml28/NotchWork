import SwiftUI

/// AI 待办只接收近三天明确需要用户授权或解锁的阻塞提醒。
enum AIBlocker {
    static func needsHelp(_ c: Conv, minutes: Double) -> Bool {
        guard c.isOpen, c.waitingMe, minutes < 3 * 1440,
              let next = c.next?.trimmingCharacters(in: .whitespacesAndNewlines),
              !next.isEmpty else { return false }
        func has(_ terms: [String]) -> Bool { terms.contains(where: next.contains) }
        if has(["无需操作", "不用处理", "无需回复", "无需确认", "不需要你"]) { return false }
        return has(["解锁屏幕", "请授权", "请你授权", "等待你授权", "确认授权", "需要授权", "批准后继续", "确认后继续执行", "需要你授权", "等待授权", "批准执行", "审批通过后", "授权后继续", "确认后才能", "确认后我再", "确认后我继续", "等你确认后", "等你批准"])
    }
}

extension Store {
    var aiBlockers: [Conv] {
        open.filter { parseDate($0.updatedAt) != nil && AIBlocker.needsHelp($0, minutes: minutesAgo($0)) }
            .sorted { minutesAgo($0) < minutesAgo($1) }
    }
}

struct AIBlockerRow: View {
    var c: Conv
    @ObservedObject var model: NotchModel
    @ObservedObject private var rs = ReplyStore.shared
    @State private var hover = false

    var body: some View {
        let replying = rs.composing.contains(c.id) || rs.state(c.id) != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Button { model.set(false); Actions.goBack(c) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Badge(text: "需要介入", fg: Color(red: 1, green: 0.62, blue: 0.55), bg: Color(red: 0.30, green: 0.13, blue: 0.12), fs: FS.small)
                            if !c.work.isEmpty { Text(c.work).font(.system(size: FS.small)).foregroundStyle(.secondary).lineLimit(1) }
                            Text(c.title).font(.system(size: FS.body, weight: .medium)).lineLimit(1)
                        }
                        if let n = c.next, !n.isEmpty {
                            Text(n).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.75)).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(c.tool.lowercased().hasPrefix("kiro") ? "在工作台查看完整对话" : "回到 \(c.tool) 里的这个对话")
                VStack(alignment: .trailing, spacing: 6) {
                    Text(c.tool).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)).lineLimit(1).fixedSize()
                    if hover || replying {
                        ReplyButton(c: c, dark: true)
                    }
                }
            }
            if replying { ReplyArea(c: c, dark: true) }
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .background(hover ? Color(white: 0.13) : Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hover = $0 }
        .quoteMenu { .conv(c) }
    }
}
