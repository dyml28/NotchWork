import SwiftUI

/// 桌宠弹窗统一字号：正文 15，标题 17，次要小字（时间、来源、提示）13，按钮 14；图标跟着放大。
/// 以后要整体调弹窗字号，只改这里。客户端窗口不用这套。
enum FS {
    static let body: CGFloat = 15
    static let title: CGFloat = 17
    static let small: CGFloat = 13
    static let button: CGFloat = 14
    static let icon: CGFloat = 15       // 按钮、列表里的图标
    static let iconSmall: CGFloat = 13  // 展开箭头等小图标
}

/// 客户端窗口的字体大小（设置页「字体大小」滑杆，80%～200%，每格 5%，默认 115%）：
/// 客户端里的字号、间距、内边距、图标、固定宽高都乘这个比例；小龙弹窗不受影响（弹窗用 FS）。
/// 拖滑杆时先「预览」（只让客户端各处按新比例重画，节流），松手才「定下」（存进系统偏好、整页重建一次、窗口最小尺寸跟着变）。
enum ClientScale {
    static let key = "clientFontScalePct"
    /// 上一版存的三档（standard / large / xlarge），第一次读时换算成百分比
    static let legacyKey = "clientFontScale"
    static let defaultPct: Double = 115
    static let minPct: Double = 80, maxPct: Double = 200, stepPct: Double = 5
    /// 现在画界面用的比例（拖动中是预览值）
    static var k: CGFloat = CGFloat(savedPct()) / 100

    static func clamp(_ p: Double) -> Double { min(maxPct, max(minPct, (p / stepPct).rounded() * stepPct)) }
    static func legacyPct(_ s: String?) -> Double? {
        switch s { case "standard": 100; case "large": 115; case "xlarge": 130; default: nil }
    }
    /// 存着的百分比：新版存的 → 旧版三档换算 → 默认 115
    static func savedPct(_ d: UserDefaults = .standard) -> Double {
        if d.object(forKey: key) != nil { return clamp(d.double(forKey: key)) }
        if let p = legacyPct(d.string(forKey: legacyKey)) { return p }
        return defaultPct
    }
}

/// 客户端各个界面都盯着它：预览或定下时发通知，界面按 ClientScale.k 重画
@MainActor
final class ClientZoom: ObservableObject {
    static let shared = ClientZoom()
    /// 现在显示的百分比（拖动中跟着走）
    @Published private(set) var pct: Double = ClientScale.savedPct()
    /// 定下来的百分比：根视图按它整页重建一次（输入框、编辑器这类只在建的时候设字号的也跟上）
    @Published private(set) var committed: Double = ClientScale.savedPct()
    private var pending: Double?
    private var timer: Timer?
    private var last = Date.distantPast
    /// 拖动中：最多每 0.08 秒重画一次，最后一个值一定会画
    func preview(_ p: Double) {
        let v = ClientScale.clamp(p)
        pending = v
        let wait = 0.08 - Date().timeIntervalSince(last)
        if wait <= 0 { flush() }
        else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.flush() } }
            RunLoop.main.add(timer!, forMode: .common)
        }
    }
    private func flush() {
        timer?.invalidate(); timer = nil
        guard let v = pending else { return }
        pending = nil; last = Date()
        ClientScale.k = CGFloat(v) / 100
        if pct != v { pct = v }
    }
    /// 松手 / 恢复默认：存起来，整页重建
    func commit(_ p: Double) {
        let v = ClientScale.clamp(p)
        timer?.invalidate(); timer = nil; pending = nil
        ClientScale.k = CGFloat(v) / 100
        UserDefaults.standard.set(v, forKey: ClientScale.key)
        if pct != v { pct = v }
        if committed != v { committed = v }
    }
}

/// 客户端里所有尺寸都过一下这个：按「字体大小」放大，取到半点，免得文字边缘发虚
func cz(_ v: CGFloat) -> CGFloat { (v * ClientScale.k * 2).rounded() / 2 }

struct Badge: View {
    var text: String
    var fg: Color
    var bg: Color
    var fs: CGFloat = cz(11)   // 客户端用 11（跟着字体大小放大）；弹窗传 FS.small
    var body: some View {
        // 标签不换行：宽度按文字来，不跟旁边的标题抢
        Text(text).font(.system(size: fs)).lineLimit(1).fixedSize().padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
    }
}

enum Pal {
    static let purpleBase = NSColor(srgbRed: 0.49, green: 0.36, blue: 0.96, alpha: 1)
    static let purple = Color(nsColor: purpleBase)
    // 深色窗口里，文字和图标在半透明选中背景上也要清晰。
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.76, green: 0.69, blue: 1, alpha: 1)
            : purpleBase
    })
    static let red = Color(red: 0.90, green: 0.28, blue: 0.30)
    static let orange = Color(red: 0.85, green: 0.51, blue: 0.17)
    static let green = Color(red: 0.12, green: 0.62, blue: 0.42)
    static let blue = Color(red: 0.31, green: 0.43, blue: 0.97)
}

func whoBadge(_ c: Conv, dark: Bool, fs: CGFloat = cz(11)) -> Badge {
    c.waitingMe
        ? Badge(text: "等我", fg: dark ? Color(red: 1, green: 0.6, blue: 0.6) : Pal.red, bg: dark ? Color(red: 0.29, green: 0.12, blue: 0.13) : Pal.red.opacity(0.12), fs: fs)
        : Badge(text: "AI 在做", fg: dark ? Color(red: 0.56, green: 0.69, blue: 1) : .secondary, bg: dark ? Color(red: 0.11, green: 0.17, blue: 0.29) : Color.gray.opacity(0.15), fs: fs)
}

func sizeBadge(_ c: Conv, dark: Bool, fs: CGFloat = cz(11)) -> Badge {
    c.isBig
        ? Badge(text: "复杂", fg: dark ? Color(white: 0.65) : Pal.orange, bg: dark ? Color(white: 0.15) : Pal.orange.opacity(0.12), fs: fs)
        : Badge(text: "小", fg: dark ? Color(white: 0.65) : Pal.green, bg: dark ? Color(white: 0.15) : Pal.green.opacity(0.12), fs: fs)
}

/// 需求阶段：由 AI 在每次回复后按规则判断，也可以在客户端里手动改
enum Stage: String, CaseIterable, Identifiable {
    case dev, todo, design
    var id: String { rawValue }
    var label: String {
        switch self { case .design: "设计中"; case .todo: "待开发"; case .dev: "开发中" }
    }
    var color: Color {
        switch self { case .design: Pal.blue; case .todo: .gray; case .dev: Pal.orange }
    }
}

func stageBadge(_ c: Conv, dark: Bool, fs: CGFloat = cz(11)) -> Badge? {
    guard let s = c.stageValue else { return nil }
    return Badge(text: s.label, fg: dark ? s.color.opacity(0.95) : s.color, bg: s.color.opacity(dark ? 0.22 : 0.12), fs: fs)
}
