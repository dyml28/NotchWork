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
            // 右上角只留一个「打开客户端」图标，悬停时左边浮出说明；收起靠点弹窗外面
            HStack(spacing: 0) {
                Spacer()
                OpenClientButton(notes: model.tab == 1) { model.set(false); if model.tab == 1 { model.onOpenNotes() } else { model.onOpenClient(model.focus) } }
            }
            PopupTabBar(model: model, store: store)
            PopupTabContent(model: model, store: store)
        }
        .padding(.top, 10)
        .padding(.horizontal, 24).padding(.bottom, 20)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay { PopupDetailLayer(model: model, store: store) }
        // 右键「引用到对话」后的悬浮对话框：盖在当前页签（和详情页）底部，不切页签
        .overlay { QuoteComposerLayer(model: model) }
        .overlay { if let p = model.preview { ImagePreview(name: p) { model.preview = nil } } }
    }
}

/// 弹窗右上角的「打开客户端」：圆形图标按钮，悬停时变亮、左边浮出一行说明（弹窗不抢焦点时系统提示可能不出，所以自己画）
struct OpenClientButton: View {
    var notes: Bool
    var act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                if hover {
                    Text(notes ? "在客户端里看备忘" : "打开客户端").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.78))
                        .transition(.opacity.combined(with: .offset(x: 6)))
                }
                Image(systemName: "macwindow").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(hover ? Color.white : Color(white: 0.62))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(hover ? 0.14 : 0.06), in: Circle())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .help(notes ? "在客户端里看备忘" : "打开客户端")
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
            TabButton(title: "工作项" + (workItems.visible.isEmpty ? "" : " \(workItems.visible.count)"), icon: "checklist", on: model.tab == 7) { model.tab = 7 }
            TabButton(title: "备忘 \(store.notes.count)", icon: "note.text", on: model.tab == 1) { model.tab = 1 }
            TabButton(title: "对话 \(store.remindCount)", icon: "bubble.left.and.bubble.right", on: model.tab == 0) { model.tab = 0 }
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
