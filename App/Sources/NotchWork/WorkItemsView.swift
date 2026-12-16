import AppKit
import SwiftUI

private let accent = Color(red: 0.49, green: 0.36, blue: 0.96)
private let warnRed = Color(red: 1, green: 0.54, blue: 0.54)

/// 结论的颜色
func verdictColors(_ v: String) -> (fg: Color, bg: Color) {
    switch v {
    case "已完成": return (Color(red: 0.45, green: 0.85, blue: 0.62), Color(red: 0.08, green: 0.22, blue: 0.15))
    case "开发中": return (Color(red: 0.56, green: 0.69, blue: 1), Color(red: 0.11, green: 0.17, blue: 0.29))
    case "未开始": return (Color(red: 1, green: 0.75, blue: 0.4), Color(red: 0.27, green: 0.18, blue: 0.07))
    default: return (Color(white: 0.75), Color(white: 0.17))
    }
}

// MARK: - 「工作项」页签：上面一个「同步」，下面按结论分组列出（要关注的在前）

struct WorkItemsTab: View {
    @ObservedObject var store: WorkItemStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if store.result == nil {
                        if !store.syncing {
                            Text("还没同步过。点「同步」查一次 Linky 里你处理的和你提的工作项，工作项 bot 会判断每条做到哪了。")
                                .font(.system(size: FS.body)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else if store.items.isEmpty {
                        Text("没有要跟的工作项（已结束的不列）").font(.system(size: FS.body)).foregroundStyle(.secondary)
                    }
                    ForEach(WorkItemJudge.order, id: \.self) { v in
                        let l = store.items.filter { $0.verdict == v }
                        if !l.isEmpty {
                            Text("\(v) \(l.count)").font(.system(size: FS.title, weight: .semibold)).padding(.top, 4)
                            ForEach(l) { WorkItemRow(item: $0) }
                        }
                    }
                    if let n = store.result?.notes.first(where: { !$0.isEmpty }) {
                        Text(n).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder var header: some View {
        HStack(spacing: 10) {
            Button { store.sync() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: FS.iconSmall, weight: .semibold))
                    Text(store.syncing ? "同步中" : "同步")
                }
                .font(.system(size: FS.button, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 5)
                .foregroundStyle(.white).background(store.syncing ? Color(white: 0.25) : accent, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).disabled(store.syncing)
            if store.syncing {
                ProgressView().controlSize(.small).scaleEffect(0.8)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(store.phase + (store.startedAt.map { " · 已用 \(Int(Date().timeIntervalSince($0))) 秒" } ?? ""))
                        .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).lineLimit(2)
                }
            } else if let r = store.result {
                Text(summary(r)).font(.system(size: FS.small)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        if let e = store.error, !store.syncing {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: FS.iconSmall))
                Text(e).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.font(.system(size: FS.small)).foregroundStyle(warnRed)
        }
    }

    func summary(_ r: WorkItemsResult) -> String {
        let f = DateFormatter(); f.dateFormat = Calendar.current.isDateInToday(r.syncedAt) ? "今天 HH:mm" : "MM-dd HH:mm"
        let ex = r.excluded.values.reduce(0, +)
        return "上次同步 \(f.string(from: r.syncedAt)) · \(r.items.count) 条" + (ex > 0 ? "（已结束的 \(ex) 条没列）" : "")
    }
}

struct WorkItemRow: View {
    var item: WorkItem
    var body: some View {
        let vc = verdictColors(item.verdict)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    if let u = URL(string: item.url), !item.url.isEmpty { NSWorkspace.shared.open(u) }
                } label: {
                    HStack(spacing: 3) {
                        Text(item.code)
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }.font(.system(size: FS.small, weight: .medium)).foregroundStyle(Color(red: 0.62, green: 0.55, blue: 1))
                }.buttonStyle(.plain).help("在浏览器打开 Linky 里这条工作项")
                Badge(text: item.typeName, fg: Color(white: 0.7), bg: Color(white: 0.16), fs: FS.small)
                Badge(text: item.status, fg: Color(white: 0.85), bg: Color(white: 0.2), fs: FS.small)
                if item.mine { Badge(text: "我处理", fg: Color(white: 0.7), bg: Color(white: 0.13), fs: FS.small) }
                if item.created { Badge(text: "我提的", fg: Color(white: 0.7), bg: Color(white: 0.13), fs: FS.small) }
                Spacer(minLength: 4)
                Badge(text: item.verdict, fg: vc.fg, bg: vc.bg, fs: FS.small)
            }
            Text(item.title).font(.system(size: FS.body, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if !item.reason.isEmpty {
                Text(item.reason).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
    }
}
