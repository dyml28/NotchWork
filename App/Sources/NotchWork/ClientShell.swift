import SwiftUI

// MARK: - 客户端的一套样式：间距、字号、圆角、颜色都从这里取，页面里不再各写各的

enum UI {
    // 尺寸都跟着设置里的「字体大小」走（cz），下面的数字是「标准」档
    static var pad: CGFloat { cz(20) }        // 页面四周
    static var gap: CGFloat { cz(12) }        // 区块之间
    static var row: CGFloat { cz(8) }         // 列表行之间
    static var radius: CGFloat { cz(14) }     // 卡片
    static var chipRadius: CGFloat { cz(7) }  // 小按钮、分段
    static var title: Font { .system(size: cz(23), weight: .bold, design: .rounded) }
    static var section: Font { .system(size: cz(13), weight: .semibold) }
    static var body: Font { .system(size: cz(13)) }
    static var meta: Font { .system(size: cz(11.5)) }
    // 系统字号样式（.caption 等）在客户端里的替身：同样大小，但跟着「字体大小」放大
    static var caption: Font { .system(size: cz(10)) }
    static var callout: Font { .system(size: cz(12)) }
    static var headline: Font { .system(size: cz(13), weight: .semibold) }
    static var title3: Font { .system(size: cz(15)) }
    /// 系统按钮、下拉框、输入框的大小档：「标准」用原来的小号，放大后用常规号，免得字变大、框没变被截
    static var smallControl: ControlSize { ClientScale.k > 1.01 ? .regular : .small }
    /// 客户端整体的系统控件大小档（系统控件只有这几档，字号另由 ZPicker 等自绘控件跟比例走）
    static var control: ControlSize { ClientScale.k >= 1.6 ? .extraLarge : (ClientScale.k > 1.01 ? .large : .regular) }
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.32, green: 0.85, blue: 0.77, alpha: 1)
            : NSColor(srgbRed: 0.02, green: 0.43, blue: 0.40, alpha: 1)
    })
    static let cardBg = Color(nsColor: .controlBackgroundColor)
    static let line = Color.primary.opacity(0.08)
    static let hover = Color.primary.opacity(0.05)
    /// 页面切换：短的淡入加一点点上移，不弹、不循环
    static let switchAnim = Animation.easeOut(duration: 0.18)
    static let quick = Animation.easeOut(duration: 0.15)
}

extension View {
    /// 统一的卡片：细边、柔和阴影
    func uiCard(padding: CGFloat = cz(14)) -> some View {
        self.padding(padding)
            .background(UI.cardBg, in: RoundedRectangle(cornerRadius: UI.radius, style: .continuous))
            .shadow(color: .black.opacity(0.045), radius: 4, y: 2)
            .overlay(RoundedRectangle(cornerRadius: UI.radius, style: .continuous).stroke(UI.line))
    }
}

// MARK: - 菜单：一级菜单 6 个，相近的页面收进同一个菜单，用页面顶上的分段切换

/// 每个具体页面（命令行 NOTCH_PAGE 也按这个名字打开）
enum Page: String, CaseIterable, Identifiable {
    case workItems = "工作项", code = "代码日报", notes = "备忘", library = "动作", actions = "动作追问", memory = "记忆", bots = "助手", settings = "设置"
    var id: String { rawValue }
    var section: ClientSection {
        switch self {
        case .code: .code
        case .workItems: .workItems
        case .notes: .notes
        case .memory: .memory
        case .bots, .library, .actions: .bots
        case .settings: .settings
        }
    }
    /// 在分段里显示的名字
    var tabName: String {
        switch self {
        case .bots: "助手"; case .actions: "动作追问"
        default: rawValue
        }
    }
}

/// 左侧的一级菜单
enum ClientSection: String, CaseIterable, Identifiable {
    case workItems = "工作项", code = "代码日报", notes = "备忘", memory = "记忆", bots = "助手", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .code: "chevron.left.forwardslash.chevron.right"
        case .workItems: "checklist"; case .notes: "note.text"
        case .memory: "brain"; case .bots: "sparkles"; case .settings: "gearshape"
        }
    }
    var pages: [Page] {
        switch self {
        case .code: [.code]
        case .workItems: [.workItems]
        case .notes: [.notes]
        case .memory: [.memory]
        case .bots: [.bots, .library, .actions]
        case .settings: [.settings]
        }
    }
}

@MainActor
final class ClientNav: ObservableObject {
    @Published var page: Page = .workItems { didSet { lastPage[page.section] = page } }
    /// 「动作追问」页里正在看的那次执行
    @Published var actionRun: String? = nil
    /// 每个一级菜单上次停在哪个分段，点回来时还在那里
    private(set) var lastPage: [ClientSection: Page] = [:]
    func open(_ s: ClientSection) { page = lastPage[s] ?? s.pages[0] }
}

struct ClientRoot: View {
    @ObservedObject var nav: ClientNav
    var store = Store.shared
    /// 设置里的「字体大小」：拖动中各界面盯着 ClientZoom 按新比例重画；松手定下后整页重建一次
    /// （输入框、备忘编辑器这类只在建的时候设字号的也跟上）
    @ObservedObject private var zoom = ClientZoom.shared

    var body: some View {
        GeometryReader { g in
            let need = ClientWindowController.idealMinSize
            // 窗口比按比例算的最小尺寸还窄（比例很大、屏幕放不下时）：横向能滚，竖向各页本来就能滚
            if g.size.width + 0.5 < need.width {
                ScrollView(.horizontal) { content(height: g.size.height).frame(width: need.width, height: g.size.height) }
            } else {
                content(height: g.size.height).frame(width: g.size.width, height: g.size.height)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .id(zoom.committed)
    }

    func content(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ClientSidebar(nav: nav, store: store)
                .frame(width: cz(188))
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if nav.page != .code { ClientHeader(nav: nav) }
                ZStack(alignment: .topLeading) {
                    ClientPageBody(nav: nav)
                        .id(nav.page)
                        .transition(.opacity.combined(with: .offset(y: 6)))
                }
                    .animation(UI.switchAnim, value: nav.page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
                if nav.page != .settings {
                    ClientChat(historyHeight: min(cz(320), height * 0.38))
                        .zIndex(1)
                }
            }
            .onChange(of: nav.page) { _, _ in QuoteStore.client.expanded = false }
            .environment(\.clientQuotes, nav.page != .settings)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LinearGradient(colors: [UI.accent.opacity(0.045), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .background(Color(nsColor: .windowBackgroundColor))
        }
        // 没单独写字号的文字也跟着放大
        .font(.system(size: cz(13)))
        .controlSize(UI.control)
        .tint(UI.accent)
        .environmentObject(store)
    }
}

/// 左侧菜单：自己画，不用系统的分栏导航（系统那套每次切换都要把整页重新量一遍尺寸，切换明显慢）
struct ClientSidebar: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var nav: ClientNav
    @ObservedObject var store: Store
    @ObservedObject private var act = ActionStore.shared
    @ObservedObject private var issues = WorkItemStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: cz(2)) {
            HStack(spacing: cz(8)) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: cz(36), height: cz(36))
                VStack(alignment: .leading, spacing: cz(2)) {
                    Text("个人工作台").font(UI.headline)
                    Text(Date.now, format: .dateTime.month().day().weekday()).font(UI.meta).foregroundStyle(.secondary)
                }
            }.help(appName).padding(.horizontal, cz(6)).padding(.vertical, cz(16))
            ForEach(ClientSection.allCases) { s in
                if s == .settings { Spacer(minLength: cz(8)); Divider().padding(.vertical, cz(6)) }
                if s == .workItems || s == .notes {
                    Text(s == .workItems ? "工作" : "个人").font(UI.meta.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.leading, cz(12)).padding(.top, s == .notes ? cz(15) : 0).padding(.bottom, cz(5))
                }
                SidebarItem(section: s, on: nav.page.section == s, count: count(s)) {
                    nav.open(s)
                }
            }
        }
        .padding(.horizontal, cz(10)).padding(.bottom, cz(12))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.thinMaterial)
    }

    func count(_ s: ClientSection) -> Int? {
        switch s {
        case .workItems: issues.visible.isEmpty ? nil : issues.visible.count
        case .notes: store.notes.count
        case .memory: store.memories.count
        case .bots: act.openChats.isEmpty ? nil : act.openChats.count
        case .settings, .code: nil
        }
    }
}

struct SidebarItem: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var section: ClientSection
    var on: Bool
    var count: Int?
    var act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            HStack(spacing: cz(9)) {
                Image(systemName: section.icon).font(.system(size: cz(13), weight: on ? .semibold : .regular)).frame(width: cz(18))
                Text(section.rawValue).font(.system(size: cz(13), weight: on ? .semibold : .regular))
                Spacer(minLength: cz(4))
                if let n = count, n > 0 {
                    Text("\(n)").font(.system(size: cz(11), weight: .medium)).monospacedDigit()
                        .foregroundStyle(on ? UI.accent : Color.secondary)
                        .padding(.horizontal, cz(6)).padding(.vertical, cz(1))
                        .background(Color.primary.opacity(0.055), in: Capsule())
                }
            }
            .padding(.horizontal, cz(10)).frame(height: cz(38))
            .foregroundStyle(on ? UI.accent : Color.primary)
            .background(on ? UI.accent.opacity(0.15) : (hover ? UI.hover : Color.clear), in: RoundedRectangle(cornerRadius: cz(8), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(UI.quick, value: on)
    }
}

/// 页面顶上：标题；同一个菜单里有几个页面时，右边是分段
struct ClientHeader: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var nav: ClientNav
    var body: some View {
        let s = nav.page.section
        HStack(alignment: .center, spacing: cz(12)) {
            Text(s.rawValue).font(UI.title)
            Spacer()
            if s.pages.count > 1 {
                SegTabs(items: s.pages.map { ($0, $0.tabName) }, selection: Binding(get: { nav.page }, set: { nav.page = $0 }))
            }
        }
        .padding(.horizontal, UI.pad).frame(height: cz(52))
    }
}

/// 一组紧凑的分段按钮（客户端各页共用）
struct SegTabs<T: Hashable>: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var items: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: cz(2)) {
            ForEach(items, id: \.0) { v, name in
                let on = v == selection
                Button { selection = v } label: {
                    Text(name).font(.system(size: cz(12), weight: on ? .semibold : .regular))
                        .padding(.horizontal, cz(11)).frame(height: cz(28))
                        .foregroundStyle(on ? UI.accent : Color.secondary)
                        .background(on ? UI.cardBg : Color.clear, in: RoundedRectangle(cornerRadius: cz(6), style: .continuous))
                        .shadow(color: on ? .black.opacity(0.08) : .clear, radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(cz(2))
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: cz(8), style: .continuous))
        .animation(UI.quick, value: selection)
    }
}

struct ClientPageBody: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var nav: ClientNav
    var body: some View {
        switch nav.page {
        case .notes: NotesView()
        case .library: ActionLibrary()
        case .actions: ActionChatPage(nav: nav)
        case .code: CodeReportView()
        case .workItems: WorkItemsClientView()
        case .memory: MemoryView()
        case .bots: BotsView()
        case .settings: SettingsView()
        }
    }
}
