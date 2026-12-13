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

struct Badge: View {
    var text: String
    var fg: Color
    var bg: Color
    var fs: CGFloat = 11   // 客户端用 11；弹窗传 FS.small
    var body: some View {
        // 标签不换行：宽度按文字来，不跟旁边的标题抢
        Text(text).font(.system(size: fs)).lineLimit(1).fixedSize().padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
    }
}

enum Pal {
    static let red = Color(red: 0.90, green: 0.28, blue: 0.30)
    static let orange = Color(red: 0.85, green: 0.51, blue: 0.17)
    static let green = Color(red: 0.12, green: 0.62, blue: 0.42)
    static let blue = Color(red: 0.31, green: 0.43, blue: 0.97)
}

func whoBadge(_ c: Conv, dark: Bool, fs: CGFloat = 11) -> Badge {
    c.waitingMe
        ? Badge(text: "等我", fg: dark ? Color(red: 1, green: 0.6, blue: 0.6) : Pal.red, bg: dark ? Color(red: 0.29, green: 0.12, blue: 0.13) : Pal.red.opacity(0.12), fs: fs)
        : Badge(text: "AI 在做", fg: dark ? Color(red: 0.56, green: 0.69, blue: 1) : .secondary, bg: dark ? Color(red: 0.11, green: 0.17, blue: 0.29) : Color.gray.opacity(0.15), fs: fs)
}

func sizeBadge(_ c: Conv, dark: Bool, fs: CGFloat = 11) -> Badge {
    c.isBig
        ? Badge(text: "复杂", fg: dark ? Color(white: 0.65) : Pal.orange, bg: dark ? Color(white: 0.15) : Pal.orange.opacity(0.12), fs: fs)
        : Badge(text: "小", fg: dark ? Color(white: 0.65) : Pal.green, bg: dark ? Color(white: 0.15) : Pal.green.opacity(0.12), fs: fs)
}

/// 需求阶段：由 AI 在每次回复后按规则判断，也可以在客户端里手动改
enum Stage: String, CaseIterable, Identifiable {
    case test, dev, todo, design, tested
    var id: String { rawValue }
    var label: String {
        switch self { case .design: "设计中"; case .todo: "待开发"; case .dev: "开发中"; case .test: "待测试"; case .tested: "已测完" }
    }
    var color: Color {
        switch self { case .design: Pal.blue; case .todo: .gray; case .dev: Pal.orange; case .test: Pal.red; case .tested: Pal.green }
    }
}

func stageBadge(_ c: Conv, dark: Bool, fs: CGFloat = 11) -> Badge? {
    guard let s = c.stageValue else { return nil }
    return Badge(text: s.label, fg: dark ? s.color.opacity(0.95) : s.color, bg: s.color.opacity(dark ? 0.22 : 0.12), fs: fs)
}
