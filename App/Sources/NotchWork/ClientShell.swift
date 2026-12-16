import SwiftUI

// MARK: - 客户端的一套样式：间距、字号、圆角、颜色都从这里取，页面里不再各写各的

enum UI {
    static let pad: CGFloat = 20        // 页面四周
    static let gap: CGFloat = 12        // 区块之间
    static let row: CGFloat = 8         // 列表行之间
    static let radius: CGFloat = 10     // 卡片
    static let chipRadius: CGFloat = 7  // 小按钮、分段
    static let title = Font.system(size: 20, weight: .semibold)
    static let section = Font.system(size: 13, weight: .semibold)
    static let body = Font.system(size: 13)
    static let meta = Font.system(size: 11.5)
    static let accent = Color(red: 0.49, green: 0.36, blue: 0.96)
    static let cardBg = Color(nsColor: .controlBackgroundColor)
    static let line = Color.primary.opacity(0.08)
    static let hover = Color.primary.opacity(0.05)
    /// 页面切换：短的淡入加一点点上移，不弹、不循环
    static let switchAnim = Animation.easeOut(duration: 0.18)
    static let quick = Animation.easeOut(duration: 0.15)
}

extension View {
    /// 统一的卡片：浅底、细边、10 圆角
    func uiCard(padding: CGFloat = 12) -> some View {
        self.padding(padding)
            .background(UI.cardBg, in: RoundedRectangle(cornerRadius: UI.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UI.radius, style: .continuous).stroke(UI.line))
    }
}

// MARK: - 菜单：一级菜单 6 个，相近的页面收进同一个菜单，用页面顶上的分段切换

/// 每个具体页面（命令行 NOTCH_PAGE 也按这个名字打开）
enum Page: String, CaseIterable, Identifiable {
    case today = "今天", items = "需求事项", workItems = "工作项", work = "工作", all = "全部对话", done = "已结束", notes = "备忘", actions = "动作追问", memory = "记忆", bots = "助手", settings = "设置"
    var id: String { rawValue }
    var section: ClientSection {
        switch self {
        case .today, .work, .all, .done: .convs
        case .items, .workItems: .items
        case .notes: .notes
        case .memory: .memory
        case .bots, .actions: .bots
        case .settings: .settings
        }
    }
    /// 在分段里显示的名字
    var tabName: String {
        switch self {
        case .today: "今天"; case .work: "按工作"; case .all: "全部"; case .done: "已结束"
        case .bots: "助手"; case .actions: "动作追问"
        default: rawValue
        }
    }
}

/// 左侧的一级菜单
enum ClientSection: String, CaseIterable, Identifiable {
    case convs = "对话", items = "需求事项", notes = "备忘", memory = "记忆", bots = "助手", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .convs: "bubble.left.and.bubble.right"; case .items: "checklist"; case .notes: "note.text"
        case .memory: "brain"; case .bots: "sparkles"; case .settings: "gearshape"
        }
    }
    var pages: [Page] {
        switch self {
        case .convs: [.today, .work, .all, .done]
        case .items: [.items, .workItems]
        case .notes: [.notes]
        case .memory: [.memory]
        case .bots: [.bots, .actions]
        case .settings: [.settings]
        }
    }
}

@MainActor
final class ClientNav: ObservableObject {
    @Published var page: Page = .today { didSet { lastPage[page.section] = page } }
    @Published var work: String? = nil
    @Published var whoFilter = ""   // "", me, ai, stale
    /// 「动作追问」页里正在看的那次执行
    @Published var actionRun: String? = nil
    /// 每个一级菜单上次停在哪个分段，点回来时还在那里
    private(set) var lastPage: [ClientSection: Page] = [:]
    func open(_ s: ClientSection) { page = lastPage[s] ?? s.pages[0] }
}

struct ClientRoot: View {
    @ObservedObject var nav: ClientNav
    var store = Store.shared

    var body: some View {
        HStack(spacing: 0) {
            ClientSidebar(nav: nav, store: store)
                .frame(width: 188)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ClientHeader(nav: nav)
                ClientPageBody(nav: nav)
                    .id(nav.page)
                    .transition(.opacity.combined(with: .offset(y: 6)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .animation(UI.switchAnim, value: nav.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .environmentObject(store)
        .frame(minWidth: 860, minHeight: 560)
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// 左侧菜单：自己画，不用系统的分栏导航（系统那套每次切换都要把整页重新量一遍尺寸，切换明显慢）
struct ClientSidebar: View {
    @ObservedObject var nav: ClientNav
    @ObservedObject var store: Store
    @ObservedObject private var act = ActionStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(appName).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail).help(appName)
                .padding(.horizontal, 10).padding(.top, 40).padding(.bottom, 10)
            ForEach(ClientSection.allCases) { s in
                if s == .settings { Spacer(minLength: 8) }
                SidebarItem(section: s, on: nav.page.section == s, count: count(s), alert: alert(s)) {
                    nav.open(s)
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.035))
    }

    func count(_ s: ClientSection) -> Int? {
        switch s {
        case .convs: store.openCount
        case .items: store.items(.test).count
        case .notes: store.notes.count
        case .memory: store.memories.count
        case .bots: act.openChats.isEmpty ? nil : act.openChats.count
        case .settings: nil
        }
    }
    /// 有在等我的对话：数字标红
    func alert(_ s: ClientSection) -> Bool { s == .convs && store.open.contains { $0.waitingMe } }
}

struct SidebarItem: View {
    var section: ClientSection
    var on: Bool
    var count: Int?
    var alert = false
    var act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            HStack(spacing: 9) {
                Image(systemName: section.icon).font(.system(size: 13, weight: on ? .semibold : .regular)).frame(width: 18)
                Text(section.rawValue).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer(minLength: 4)
                if let n = count, n > 0 {
                    Text("\(n)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(alert ? Color.white : (on ? UI.accent : Color.secondary))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(alert ? Pal.red : Color.clear, in: Capsule())
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .foregroundStyle(on ? UI.accent : Color.primary)
            .background(on ? UI.accent.opacity(0.13) : (hover ? UI.hover : Color.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(UI.quick, value: on)
    }
}

/// 页面顶上：标题；同一个菜单里有几个页面时，右边是分段
struct ClientHeader: View {
    @ObservedObject var nav: ClientNav
    var body: some View {
        let s = nav.page.section
        HStack(alignment: .center, spacing: 12) {
            Text(s.rawValue).font(UI.title)
            if s.pages.count > 1 {
                SegTabs(items: s.pages.map { ($0, $0.tabName) }, selection: Binding(get: { nav.page }, set: { nav.page = $0 }))
            }
            Spacer()
        }
        .padding(.horizontal, UI.pad).padding(.top, 34).padding(.bottom, 10)
    }
}

/// 一组紧凑的分段按钮（客户端各页共用）
struct SegTabs<T: Hashable>: View {
    var items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { v, name in
                let on = v == selection
                Button { selection = v } label: {
                    Text(name).font(.system(size: 12, weight: on ? .semibold : .regular))
                        .padding(.horizontal, 11).frame(height: 24)
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .background(on ? UI.cardBg : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: on ? .black.opacity(0.08) : .clear, radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(UI.quick, value: selection)
    }
}

struct ClientPageBody: View {
    @ObservedObject var nav: ClientNav
    var body: some View {
        switch nav.page {
        case .today: TodayView(nav: nav)
        case .work: WorksView(nav: nav)
        case .all: AllView(nav: nav)
        case .done: DoneView()
        case .notes: NotesView()
        case .actions: ActionChatPage(nav: nav)
        case .items: ItemsView()
        case .workItems: WorkItemsClientView()
        case .memory: MemoryView()
        case .bots: BotsView()
        case .settings: SettingsView()
        }
    }
}
