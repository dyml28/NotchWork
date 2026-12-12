import SwiftUI

// MARK: - 「云之家」页签：顶上一段「现在要你知道的」，下面每个会话一张卡片（只有会话名和总结，不报条数）

struct YzjTab: View {
    @ObservedObject var yzj: YzjStore
    @State private var settings = false

    static let hm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    var body: some View {
        if settings { YzjMuteSettings(yzj: yzj) { settings = false } } else { main }
    }

    var main: some View {
        let list = yzj.sorted
        let newCount = yzj.groups.filter { yzj.isNew($0.id) }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("云之家 · " + (yzj.updated.map { Self.hm.string(from: $0) + " 更新" } ?? "还没更新"))
                    .font(.system(size: FS.small)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if yzj.refreshing { ProgressView().controlSize(.small).scaleEffect(0.8) }
                yzjBtn("免打扰的群" + (newCount > 0 ? "（\(newCount) 个新群）" : ""), icon: "bell.slash") { settings = true }
                yzjBtn("立即刷新", icon: "arrow.clockwise") { yzj.refresh() }.disabled(yzj.refreshing)
            }
            if let i = yzj.issue {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: FS.iconSmall))
                    Text(i.text).font(.system(size: FS.small)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .foregroundStyle(i == .rateLimit ? Color(white: 0.75) : Color(red: 1, green: 0.6, blue: 0.6))
                .padding(.vertical, 7).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                .background(i == .rateLimit ? Color(white: 0.13) : Color(red: 0.29, green: 0.12, blue: 0.13), in: RoundedRectangle(cornerRadius: 8))
            }
            if let n = yzj.aiNote { Text(n).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    digestBox(list)
                    ForEach(list) { c in YzjCard(c: c, yzj: yzj) }
                    if !list.isEmpty {
                        Text("只看同事私聊和没开免打扰的群；免打扰的群只看 @我。读消息、回消息去云之家里。")
                            .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.42)).padding(.top, 4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    func digestBox(_ list: [YzjConv]) -> some View {
        let d = yzj.digest
        VStack(alignment: .leading, spacing: 7) {
            Text("现在要你知道的").font(.system(size: FS.title, weight: .semibold))
            if yzj.updated == nil {
                Text(yzj.refreshing ? "正在看云之家的未读…" : "还没看过云之家").font(.system(size: FS.body)).foregroundStyle(.secondary)
            } else if list.isEmpty || d == nil || d!.isEmpty {
                Text("没有要你处理的消息").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85))
                if let r = d?.rest, !r.isEmpty, !list.isEmpty { Text(r).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)) }
            } else if let d {
                if !d.todo.isEmpty {
                    Text("要你回复或处理").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6))
                    ForEach(Array(d.todo.enumerated()), id: \.offset) { _, t in
                        bullet((t.who.isEmpty ? "" : t.who + "：") + t.what + (t.place.isEmpty ? "" : "（" + t.place + "）"), Color(white: 0.92))
                    }
                }
                if !d.info.isEmpty {
                    Text("值得知道").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6)).padding(.top, d.todo.isEmpty ? 0 : 3)
                    ForEach(Array(d.info.enumerated()), id: \.offset) { _, t in bullet(t, Color(white: 0.8)) }
                }
                if !d.rest.isEmpty { Text(d.rest).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).padding(.top, 2) }
            }
        }
        .padding(.vertical, 11).padding(.horizontal, 13).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.13, green: 0.11, blue: 0.20), in: RoundedRectangle(cornerRadius: 10))
    }

    func bullet(_ t: String, _ c: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(Color(white: 0.5))
            Text(t).foregroundStyle(c).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.font(.system(size: FS.body))
    }
}

func yzjBtn(_ t: String, icon: String? = nil, _ act: @escaping () -> Void) -> some View {
    Button(action: act) {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: FS.iconSmall)) }
            Text(t)
        }
        .font(.system(size: FS.button)).padding(.vertical, 4).padding(.horizontal, 10)
        .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).fixedSize()
}

struct YzjCard: View {
    var c: YzjConv
    @ObservedObject var yzj: YzjStore
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if c.atMe { Badge(text: "@我", fg: Color(red: 1, green: 0.6, blue: 0.6), bg: Color(red: 0.29, green: 0.12, blue: 0.13), fs: FS.small) }
                else if c.needReply { Badge(text: "要回复", fg: Color(red: 1, green: 0.78, blue: 0.5), bg: Color(red: 0.27, green: 0.18, blue: 0.08), fs: FS.small) }
                Image(systemName: c.type == 1 ? "person" : "person.3").font(.system(size: FS.iconSmall)).foregroundStyle(Color(white: 0.5))
                Text(c.name).font(.system(size: FS.body, weight: .semibold)).lineLimit(1)
                if c.isMuted { Image(systemName: "bell.slash").font(.system(size: FS.iconSmall)).foregroundStyle(Color(white: 0.45)).help("免打扰的群，只看 @我") }
                Spacer(minLength: 4)
                Text(timeText).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45))
                Button { YzjStore.open(c) } label: {
                    Text("在云之家打开").font(.system(size: FS.small)).padding(.vertical, 3).padding(.horizontal, 8)
                        .foregroundStyle(Color(white: hover ? 0.95 : 0.75)).background(Color(white: hover ? 0.2 : 0.15), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).onHover { hover = $0 }.fixedSize()
            }
            Text(c.summary ?? ("最后一句：" + c.lastText)).font(.system(size: FS.body))
                .foregroundStyle(Color(white: c.summary == nil ? 0.7 : 0.85)).lineLimit(c.summary == nil ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if c.type == 2 {
                HStack {
                    Spacer()
                    Button(c.isMuted ? "取消免打扰" : "设为免打扰") { yzj.setMuted(c.groupId, !c.isMuted) }
                        .buttonStyle(.plain).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
                        .help(c.isMuted ? "以后这个群照常总结" : "以后这个群只看有没有人 @我")
                }
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            if c.atMe { RoundedRectangle(cornerRadius: 2).fill(Color(red: 1, green: 0.42, blue: 0.42)).frame(width: 3).padding(.vertical, 4) }
        }
    }

    /// 今天的只显示时分，更早的显示月-日 时分
    var timeText: String {
        let t = c.lastTime
        guard t.count >= 16 else { return "" }
        let day = String(t.prefix(10)), hm = String(t.dropFirst(11).prefix(5))
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return day == f.string(from: Date()) ? hm : String(day.dropFirst(5)) + " " + hm
    }
}

// MARK: - 免打扰的群：云之家不告诉桌宠哪些群开了免打扰，由主人在这里标一次

struct YzjMuteSettings: View {
    @ObservedObject var yzj: YzjStore
    var back: () -> Void

    var body: some View {
        let list = yzj.groupsForSettings
        let newCount = list.filter { yzj.isNew($0.id) }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: back) {
                    HStack(spacing: 4) { Image(systemName: "chevron.left").font(.system(size: FS.iconSmall, weight: .semibold)); Text("返回") }
                        .font(.system(size: FS.button)).foregroundStyle(Color(white: 0.75))
                }.buttonStyle(.plain)
                Text("免打扰的群").font(.system(size: FS.title, weight: .semibold))
                Spacer()
                if newCount > 0 { yzjBtn("新群都不是免打扰") { yzj.markAllReviewed() } }
            }
            Text("打开开关的群，桌宠只看有没有人 @我，其他消息不总结、不出卡片。云之家不告诉桌宠哪些群开了免打扰，所以在这里标一次，照你云之家里的设置勾。新出现的群排在前面、标「新」，没标之前照常总结。")
                .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if list.isEmpty { Text("还没拉到群，先点「立即刷新」").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(list) { g in
                        HStack(spacing: 8) {
                            if yzj.isNew(g.id) { Badge(text: "新", fg: Color(red: 1, green: 0.78, blue: 0.5), bg: Color(red: 0.27, green: 0.18, blue: 0.08), fs: FS.small) }
                            Text(g.name).font(.system(size: FS.body)).lineLimit(1)
                            Spacer()
                            Toggle("", isOn: Binding(get: { yzj.isMuted(g.id) }, set: { yzj.setMuted(g.id, $0) }))
                                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        }
                        .padding(.vertical, 7).padding(.horizontal, 12)
                        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }
}
