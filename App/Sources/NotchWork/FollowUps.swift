import SwiftUI

/// 只看接下来需要人做的事。标题中的技术词、历史阶段和普通追问不单独触发提醒。
enum FollowUp: String {
    case blocked = "需要介入", review = "MR 审核", test = "测试验证", development = "开发跟进"

    static func route(_ c: Conv, minutes: Double) -> Self? {
        guard c.isOpen, c.waitingMe, minutes < ConvRemind.shelveMinutes,
              let next = c.next?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !next.isEmpty else { return nil }
        func has(_ terms: [String]) -> Bool { terms.contains(where: next.contains) }
        if has(["无需操作", "不用处理", "无需回复", "无需确认", "不需要你"]) { return nil }
        if has(["解锁屏幕", "请授权", "请你授权", "等待你授权", "确认授权", "需要授权", "批准后继续", "确认后继续执行", "需要你授权", "等待授权", "批准执行", "审批通过后", "授权后继续", "确认后才能", "确认后我再", "确认后我继续", "等你确认后", "等你批准"]) { return .blocked }
        if has(["合并请求", "merge request", "mr", "拉取请求", "pull request"]),
           has(["看", "审", "合并", "review", "检查", "批准"]) { return .review }
        if next.hasPrefix("测") || next.hasPrefix("验证") || has(["请测", "手测", "回归测试", "联调验证", "验收", "本地验证", "帮忙验证", "你验证", "你测", "重测"]) { return .test }
        if has(["开始实现", "开始开发", "继续开发", "继续实现", "提交代码", "推送代码", "修复代码", "审查代码", "代码评审"]) { return .development }
        return nil
    }
}

extension Store {
    func followUps(blocked: Bool) -> [(conv: Conv, kind: FollowUp)] {
        open.compactMap { c -> (conv: Conv, kind: FollowUp)? in
            guard parseDate(c.updatedAt) != nil, let kind = FollowUp.route(c, minutes: minutesAgo(c)), (kind == .blocked) == blocked else { return nil }
            return (c, kind)
        }.sorted { minutesAgo($0.conv) < minutesAgo($1.conv) }
    }
}

struct WorkSources: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @ObservedObject var items = WorkItemStore.shared
    @State private var following = false

    var body: some View {
        let list = store.followUps(blocked: false)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                WIChip(text: "ai-devops \(items.visible.count)", on: !following) { following = false }
                WIChip(text: "对话跟进 \(list.count)", on: following) { following = true }
                Spacer()
                if following { DigestEntry { model.detail = "digest" }.fixedSize() }
            }
            if following {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        Text("近 3 天的开发、测试和 MR 跟进 · 仅来自对话").font(.system(size: FS.small)).foregroundStyle(.secondary)
                        if list.isEmpty { Text("暂无需要跟进的对话").foregroundStyle(.secondary) }
                        ForEach(list, id: \.conv.id) { x in
                            ConvRemindRow(c: x.conv, why: .reply, model: model, followUp: x.kind)
                        }
                    }
                }
            } else {
                WorkItemsTab(store: items)
            }
        }
    }
}
