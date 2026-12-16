import SwiftUI

// MARK: - 顶部页签：占满宽度、平分的分段式页签（图标 + 文字），整块都能点

struct TabButton: View {
    var title: String
    var icon: String
    var badge: Int = 0
    var on: Bool
    var act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: FS.icon, weight: on ? .semibold : .regular))
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 { CountBadge(n: badge).fixedSize().offset(x: 10, y: -9) }
                    }
                    .padding(.trailing, badge > 0 ? 6 : 0)
                Text(title).font(.system(size: 15, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .foregroundStyle(on ? Color.white : Color(white: hover ? 0.95 : 0.68))
            .background(on ? Color(red: 0.49, green: 0.36, blue: 0.96) : Color.white.opacity(hover ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - 点小龙弹出的工作台
//
// 性能：外壳只看弹窗自己的状态（在哪个页签、开没开详情）。页签栏和每个页签各自盯自己要用的数据，
// 后台刷新 AI 待办、工作项、动作时只重画用到它的那一小块，不会把整个弹窗（尤其是要排序分组的对话列表）重算一遍。

struct NotchExpanded: View {
    @ObservedObject var model: NotchModel
    var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 操作行：打开客户端、收起在右（新建备忘改成备忘页签顶上的直接输入框）
            HStack(spacing: 14) {
                Spacer()
                Button("打开客户端") { model.set(false); if model.tab == 1 { model.onOpenNotes() } else { model.onOpenClient(model.focus) } }.buttonStyle(.plain).foregroundStyle(.secondary)
                Button("收起") { model.set(false) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }.font(.system(size: FS.button)).lineLimit(1).fixedSize(horizontal: false, vertical: true)
            PopupTabBar(model: model, store: store)
            PopupTabContent(model: model, store: store)
        }
        .padding(.top, 20)
        .padding(.horizontal, 24).padding(.bottom, 20)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay { PopupDetailLayer(model: model, store: store) }
        // 右键「引用到对话」后的悬浮对话框：盖在当前页签（和详情页）底部，不切页签
        .overlay { QuoteComposerLayer(model: model) }
        .overlay { if let p = model.preview { ImagePreview(name: p) { model.preview = nil } } }
    }
}

/// 页签栏：浅色圆角底槽，页签平分宽度；「助手」放最前面。
/// 「进行中」页签已隐藏（代码和数据都留着，把 NotchModel.runningTabVisible 改回 true 就恢复）；进行中的会话数只看小龙尾尖的绿珠
struct PopupTabBar: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @ObservedObject private var todo = AITodoStore.shared
    @ObservedObject private var act = ActionStore.shared
    @ObservedObject private var workItems = WorkItemStore.shared
    var body: some View {
        HStack(spacing: 2) {
            TabButton(title: "助手", icon: "sparkles", badge: 0, on: model.tab == 6) { model.tab = 6 }
            TabButton(title: "AI 待办", icon: "bell", badge: todo.badge, on: model.tab == 2) { model.tab = 2 }
            TabButton(title: "备忘 \(store.notes.count)", icon: "note.text", on: model.tab == 1) { model.tab = 1 }
            TabButton(title: "对话 \(store.openCount)", icon: "bubble.left.and.bubble.right", on: model.tab == 0) { model.tab = 0 }
            TabButton(title: "工作项" + (workItems.items.isEmpty ? "" : " \(workItems.items.count)"), icon: "checklist", on: model.tab == 7) { model.tab = 7 }
            if NotchModel.runningTabVisible { RunningTabButton(model: model) }
            TabButton(title: "动作", icon: "play.rectangle", badge: act.runningCount, on: model.tab == 4) { model.tab = 4 }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
    }
}

/// 隐藏的「进行中」页签按钮：单独盯在跑的会话数，平时不在界面上，就不会因为后台扫描而重画
struct RunningTabButton: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var run = RunningStore.shared
    var body: some View { TabButton(title: "进行中", icon: "bolt", badge: run.count, on: model.tab == 3) { model.tab = 3 } }
}

/// 当前页签的内容：只有选中的那个页签在界面上
struct PopupTabContent: View {
    @ObservedObject var model: NotchModel
    var store: Store
    var body: some View {
        switch model.tab {
        case 6: AssistantTab(model: model)
        case 7: WorkItemsTab(store: WorkItemStore.shared)
        case 4: ActionsTab(model: model, store: ActionStore.shared)
        case 3: RunningTab(model: model, run: RunningStore.shared)
        case 2: AITodoTab(model: model, todo: AITodoStore.shared)
        case 1: NoteList(model: model, store: store)
        default: ConvTab(model: model, store: store)
        }
    }
}

/// 盖在弹窗上的详情页（备忘、动作、AI 待办详情等）
struct PopupDetailLayer: View {
    @ObservedObject var model: NotchModel
    var store: Store
    var body: some View {
        if let d = model.detail {
            let act = ActionStore.shared
            if d.hasPrefix("run:") { RunningDetailView(itemId: String(d.dropFirst(4)), model: model, run: RunningStore.shared) }
            else if d.hasPrefix("actform:") { ActionFormView(cardId: String(d.dropFirst(8)), model: model, store: act).id(d) }
            else if d.hasPrefix("actrun:") { ActionRunDetail(runId: String(d.dropFirst(7)), model: model, store: act).id(d) }
            else if d == "actnew" { ActionEditView(cardId: nil, model: model, store: act).id(d) }
            else if d.hasPrefix("actedit:") { ActionEditView(cardId: String(d.dropFirst(8)), model: model, store: act).id(d) }
            else if d.hasPrefix("actcand:") { CandidateEditView(candId: String(d.dropFirst(8)), model: model, store: act).id(d) }
            else if d == "digest" { DigestDetailView(model: model) }
            else if d == "crew" { CrewPage(model: model) }
            else if d.hasPrefix("todo:") { TodoDetailView(itemId: String(d.dropFirst(5)), model: model, todo: AITodoStore.shared) }
            else { NoteDetail(id: d, model: model, store: store).id(d) }
        }
    }
}

/// 「对话」页签：对话 / 待测两个小分段，按工作分组的对话卡片
struct ConvTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @ObservedObject private var pendingStore = PendingStore.shared
    /// 对话 / 待测默认按主题卡片看；关掉就是原来的逐条列表
    @AppStorage("topicMode") private var topicMode = true
    var waitCount: Int { store.open.filter { $0.waitingMe }.count }

    var body: some View {
        let groups = store.openGroups()
        let open = store.open
        let stale = open.filter { store.isStale($0) }.count
        let shown = groups.filter { model.focus == nil || $0.work == model.focus }
        return convs(groups: groups, open: open, stale: stale, shown: shown)
    }

    @ViewBuilder
    func convs(groups: [(work: String, list: [Conv])], open: [Conv], stale: Int, shown: [(work: String, list: [Conv])]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // 小分段：对话 / 待测；右边是「今晚小结」入口
            HStack(spacing: 6) {
                chip("对话 \(open.count)", on: model.convSub == 0) { model.convSub = 0 }
                chip("待测 \(pendingStore.items.count)", on: model.convSub == 1, badge: pendingStore.overdue) { model.convSub = 1 }
                Spacer(minLength: 8)
                CrewEntry { withAnimation(.easeOut(duration: 0.15)) { model.detail = "crew" } }
                // 主题卡片 / 逐条 切换
                HStack(spacing: 0) {
                    viewSwitch("主题卡片", "square.stack", on: topicMode) { topicMode = true }
                    viewSwitch("逐条", "list.bullet", on: !topicMode) { topicMode = false }
                }.padding(2).background(Color(white: 0.12), in: Capsule())
            }
            DigestEntry { model.detail = "digest" }
            if model.convSub == 1 {
                if topicMode { TopicBoard(kind: .test, model: model, convRow: { AnyView(row($0)) }) } else { PendingList() }
            } else {
            HStack(spacing: 4) {
                Text("进行中 \(open.count) 个 · 等我 \(waitCount) 个")
                if stale > 0 { Text("· \(stale) 个很久没动").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.54)) }
                let over = open.filter { store.hangMinutes($0) > 4320 }.count
                if over > 0 { Text("· \(over) 个挂了超过 3 天").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.54)) }
            }.font(.system(size: FS.small)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("全部", on: model.focus == nil) { model.focus = nil }
                    ForEach(groups, id: \.work) { g in
                        let me = g.list.filter { $0.waitingMe }.count
                        chip(g.work + (me > 0 ? " \(me)" : ""), on: model.focus == g.work) { model.focus = g.work }
                    }
                }
            }
            if topicMode {
                TopicBoard(kind: .conv, model: model, focus: model.focus, convRow: { AnyView(row($0)) })
            } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if shown.isEmpty { Text("没有进行中的对话").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(shown, id: \.work) { g in group(g.work, g.list) }
                }
            }
            }
            }
        }
    }

    func viewSwitch(_ t: String, _ icon: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 4) { Image(systemName: icon).font(.system(size: FS.iconSmall)); Text(t) }
                .font(.system(size: FS.small)).padding(.horizontal, 10).padding(.vertical, 3)
                .foregroundStyle(on ? Color.black : Color(white: 0.6))
                .background(on ? Color.white : Color.clear, in: Capsule())
        }.buttonStyle(.plain).fixedSize()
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

    func group(_ w: String, _ list: [Conv]) -> some View {
        let me = list.filter { $0.waitingMe }.count
        let st = list.filter { store.isStale($0) }.count
        let isFolded = model.folded.contains(w) && model.focus == nil
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if model.folded.contains(w) { model.folded.remove(w) } else { model.folded.insert(w) }
            } label: {
                HStack {
                    Text((isFolded ? "▸ " : "▾ ") + w).font(.system(size: FS.title, weight: .semibold))
                    Spacer()
                    HStack(spacing: 3) {
                        Text("\(list.count) 个对话" + (me > 0 ? " · 等我 \(me)" : ""))
                        if st > 0 { Text("· \(st) 个很久没动").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.54)) }
                    }.font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider().overlay(Color(white: 0.15))
            if !isFolded { ForEach(list) { c in row(c) } }
        }.padding(.bottom, 6)
    }

    /// 默认只占一两行：该谁动 + 标题，下面一行是下一步。
    /// 点这一条在原地展开：工具、阶段、复杂度、完整标题和下一步、要测什么、多久没动、结束按钮。
    func row(_ c: Conv) -> some View {
        let stale = store.isStale(c)
        let open = model.expanded.contains(c.id)
        return VStack(alignment: .leading, spacing: 8) {
            // 第一行：状态标签在左（不换行），按钮在右；标题和下一步放在下面占满整行，不再被标签和按钮挤成窄窄一列
            HStack(alignment: .center, spacing: 8) {
                // 做成按钮：浮动弹窗第一次被点时，普通点按手势会漏掉这一下，按钮不会
                Button { toggle(c.id) } label: { HStack(spacing: 6) {
                    whoBadge(c, dark: true, fs: FS.small)
                    AgeTag(minutes: store.hangMinutes(c))
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.45))
                }.contentShape(Rectangle()) }.buttonStyle(.plain)
                ReplyButton(c: c, dark: true) { withAnimation(.easeOut(duration: 0.15)) { _ = model.expanded.insert(c.id) } }
                smallBtn("回到对话") { model.set(false); Actions.goBack(c) }
            }
            Button { toggle(c.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(c.title).font(.system(size: FS.body, weight: .medium)).lineLimit(open ? nil : 1)
                        .fixedSize(horizontal: false, vertical: open)
                    if !open, let n = c.next, !n.isEmpty {
                        Text("下一步：" + n).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.8)).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open { detail(c, stale: stale) }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture { toggle(c.id) }
        .quoteMenu { .conv(c) }
        .help(open ? "点一下收起" : "点一下看详情")
        .overlay(alignment: .leading) {
            if stale { RoundedRectangle(cornerRadius: 2).fill(Color(red: 1, green: 0.42, blue: 0.42)).frame(width: 3).padding(.vertical, 4) }
        }
    }

    func toggle(_ id: String) { withAnimation(.easeOut(duration: 0.15)) { model.toggleExpand(id) } }

    func detail(_ c: Conv, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Badge(text: c.tool, fg: Color(white: 0.7), bg: Color(white: 0.16), fs: FS.small)
                if let b = stageBadge(c, dark: true, fs: FS.small) { b }
                sizeBadge(c, dark: true, fs: FS.small)
            }
            if let n = c.next, !n.isEmpty { line("下一步：" + n, Color(white: 0.8)) }
            if let i = c.item, !i.isEmpty { line("需求：" + i, Color(white: 0.65)) }
            if let t = c.testWhat, !t.isEmpty { line("要测：" + t, Color(white: 0.65)) }
            HStack {
                Text("\(Age.label(store.hangMinutes(c))) · " + store.agoText(c) + "动过" + (stale ? " · 很久没动了" : "")).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.47))
                Spacer()
                smallBtn("结束") { store.end(c.id) }
            }
            ReplyArea(c: c, dark: true)
        }
        .padding(.top, 2)
    }

    func line(_ t: String, _ color: Color) -> some View {
        Text(t).font(.system(size: FS.body)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    func smallBtn(_ t: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: FS.button)).frame(minWidth: 64).padding(.vertical, 4).padding(.horizontal, 6)
                .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain)
    }
}


// MARK: - 弹窗里看大图：盖在弹窗上面，点关闭、点图片外面或按 Esc 收起

struct ImagePreview: View {
    var name: String
    var close: () -> Void

    var body: some View {
        ZStack {
            // 图片外面的深色底，点一下就收起
            Color.black.opacity(0.94).contentShape(Rectangle()).onTapGesture(perform: close)
            if let img = NoteImages.full(name) ?? NoteImages.thumb(name) {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 20)
                    .onTapGesture {}   // 点图片本身不收起
            } else {
                Text("这张图找不到了").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6))
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                HStack(spacing: 4) {
                    Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold))
                    Text("收起").font(.system(size: FS.button))
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(.white).background(Color(white: 0.2), in: Capsule())
            }.buttonStyle(.plain).help("收起大图（Esc）").padding(12)
        }
        .overlay(alignment: .topLeading) {
            Text("点图片外面或按 Esc 收起").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).padding(.leading, 16).padding(.top, 17)
        }
        .transition(.opacity)
    }
}
