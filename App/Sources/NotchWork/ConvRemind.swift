import SwiftUI

// MARK: - 「对话」页签：只提醒哪些对话该回去看，点一下跳回原工具；「待测」小分段放待测清单
//
// 判定只用登记里已有的信息：谁在等（who）、阶段（stage）、下一步（next）、是否完成（status）。
// 规则模板要求 AI 写「下一步」时用固定开头（决定 / 确认、看方案说开始实现、测…），这里按开头和关键词认。

/// 为什么在等主人：按这个顺序排
enum WaitReason: Int, Comparable {
    case decide = 0, start = 1, reply = 2
    static func < (a: WaitReason, b: WaitReason) -> Bool { a.rawValue < b.rawValue }
    var label: String {
        switch self { case .decide: "要你决定"; case .start: "等你说开始"; case .reply: "等你回复" }
    }
    var fg: Color {
        switch self {
        case .decide: Color(red: 1, green: 0.62, blue: 0.55)
        case .start: Color(red: 0.62, green: 0.72, blue: 1)
        case .reply: Color(white: 0.72)
        }
    }
    var bg: Color {
        switch self {
        case .decide: Color(red: 0.30, green: 0.13, blue: 0.12)
        case .start: Color(red: 0.13, green: 0.17, blue: 0.32)
        case .reply: Color(white: 0.16)
        }
    }
}

enum ConvRemind {
    /// 超过这么久（分钟）没动的收进底部「放着的」
    static let shelveMinutes: Double = 3 * 1440

    private static let startWords = ["说开始", "开始实现", "开始做", "开始开发", "可以开始", "动手"]
    private static let decideWords = ["决定", "确认", "拍板", "澄清", "回答", "选哪", "选择", "选一", "定一下", "要不要", "是否", "哪个", "哪种", "哪一", "？", "?"]

    /// 这条对话在不在等主人、为什么。nil = 不提醒（已完成、AI 还在跑、要主人测的）
    static func reason(_ c: Conv) -> WaitReason? {
        guard c.isOpen, c.waitingMe else { return nil }
        // 要测的在本页签的「待测」小分段里，测完的就当完成
        if c.stageValue == .test || c.stageValue == .tested { return nil }
        let n = (c.next ?? "").trimmingCharacters(in: .whitespaces)
        if n.hasPrefix("测") { return nil }
        if startWords.contains(where: { n.contains($0) }) { return .start }
        if decideWords.contains(where: { n.contains($0) }) { return .decide }
        // 方案出完、没有要澄清的：只等主人说开始
        if c.stageValue == .design || c.stageValue == .todo { return .start }
        return .reply
    }
}

extension Store {
    /// 在等主人、3 天内有动静的
    func remindList() -> [(conv: Conv, why: WaitReason)] {
        open.compactMap { c in ConvRemind.reason(c).map { (c, $0) } }.filter { minutesAgo($0.conv) < ConvRemind.shelveMinutes }
    }
    /// 在等主人、但超过 3 天没动的
    func shelvedList() -> [(conv: Conv, why: WaitReason)] {
        open.compactMap { c in ConvRemind.reason(c).map { (c, $0) } }.filter { minutesAgo($0.conv) >= ConvRemind.shelveMinutes }
            .sorted { $0.why != $1.why ? $0.why < $1.why : minutesAgo($0.conv) < minutesAgo($1.conv) }
    }
    /// 页签上的数字 = 列表里显示的条数
    var remindCount: Int { remindList().count }
    /// 按工作分组：每组按原因排、同原因最近动过的在前；有「要你决定」的组排前面
    func remindGroups() -> [(work: String, list: [(conv: Conv, why: WaitReason)], aiRunning: Int)] {
        let l = remindList()
        var names: [String] = []
        for x in l where !names.contains(x.conv.work) { names.append(x.conv.work) }
        return names.map { w in
            let g = l.filter { $0.conv.work == w }.sorted { $0.why != $1.why ? $0.why < $1.why : minutesAgo($0.conv) < minutesAgo($1.conv) }
            let ai = open.filter { $0.work == w && !$0.waitingMe }.count
            return (w, g, ai)
        }.sorted { a, b in
            let ra = a.list.first?.why ?? .reply, rb = b.list.first?.why ?? .reply
            if ra != rb { return ra < rb }
            if a.list.count != b.list.count { return a.list.count > b.list.count }
            return (a.list.map { minutesAgo($0.conv) }.min() ?? 0) < (b.list.map { minutesAgo($0.conv) }.min() ?? 0)
        }
    }
}

/// 「对话」页签：顶上「对话 / 待测」小分段。对话：按工作分组、可折叠的列表，底部「放着的 N 个」默认折叠；待测：待测清单
struct ConvTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @ObservedObject private var pending = PendingStore.shared
    @State private var showShelved = false

    var body: some View {
        let groups = store.remindGroups()
        let shelved = store.shelvedList()
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                chip("对话 \(store.remindCount)", on: model.convSub == 0) { model.convSub = 0 }
                chip("待测 \(pending.items.count)", on: model.convSub == 1, badge: pending.overdue) { model.convSub = 1 }
                Spacer(minLength: 0)
            }
            DigestEntry { model.detail = "digest" }
            if model.convSub == 1 { PendingList() } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if groups.isEmpty { Text("没有等你的对话").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(groups, id: \.work) { g in group(g.work, g.list, ai: g.aiRunning) }
                    if !shelved.isEmpty { shelf(shelved) }
                }
            }
            }
        }
    }

    func chip(_ t: String, on: Bool, badge: Int = 0, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 5) {
                Text(t)
                if badge > 0 { CountBadge(n: badge) }
            }.fixedSize()
            .font(.system(size: FS.button)).padding(.horizontal, 12).padding(.vertical, 4)
            .foregroundStyle(on ? Color.black : Color(white: 0.67))
            .background(on ? Color.white : Color(white: 0.12), in: Capsule())
        }.buttonStyle(.plain)
    }

    func group(_ w: String, _ list: [(conv: Conv, why: WaitReason)], ai: Int) -> some View {
        let isFolded = model.folded.contains(w)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { if isFolded { model.folded.remove(w) } else { model.folded.insert(w) } }
            } label: {
                HStack(spacing: 8) {
                    Text((isFolded ? "▸ " : "▾ ") + w).font(.system(size: FS.title, weight: .semibold)).lineLimit(1)
                    Text("\(list.count)").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                    Spacer()
                    if ai > 0 { Text("AI 在跑 \(ai)").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !isFolded { ForEach(list, id: \.conv.id) { x in ConvRemindRow(c: x.conv, why: x.why, model: model) } }
        }.padding(.bottom, 4)
    }

    func shelf(_ list: [(conv: Conv, why: WaitReason)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { showShelved.toggle() } } label: {
                HStack {
                    Text((showShelved ? "▾ " : "▸ ") + "放着的 \(list.count) 个").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.55))
                    Text("超过 3 天没动").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.4))
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if showShelved { ForEach(list, id: \.conv.id) { x in ConvRemindRow(c: x.conv, why: x.why, model: model, dim: true) } }
        }.padding(.top, 6)
    }
}

/// 一行：原因标签 + 标题，下面一句「下一步」，右边来源工具。点整行跳回原工具；鼠标移上来才出现「回复」
struct ConvRemindRow: View {
    var c: Conv
    var why: WaitReason
    @ObservedObject var model: NotchModel
    var dim = false
    @ObservedObject private var rs = ReplyStore.shared
    @State private var hover = false

    var body: some View {
        let replying = rs.composing.contains(c.id) || rs.state(c.id) != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Button { model.set(false); Actions.goBack(c) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Badge(text: why.label, fg: why.fg, bg: why.bg, fs: FS.small)
                            Text(c.title).font(.system(size: FS.body, weight: .medium)).lineLimit(1)
                        }
                        if let n = c.next, !n.isEmpty {
                            Text(n).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.75)).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("回到 \(c.tool) 里的这个对话")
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
        .opacity(dim ? 0.75 : 1)
        .background(hover ? Color(white: 0.13) : Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hover = $0 }
        .quoteMenu { .conv(c) }
    }
}
