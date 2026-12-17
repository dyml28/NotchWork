import AppKit
import SwiftUI

// MARK: - 客户端里的下拉框和菜单按钮
// 系统的 Picker（下拉框）和 Menu（菜单按钮）在 macOS 上是 AppKit 控件，字号固定在 11 / 13，不认 SwiftUI 的字号，
// 「字体大小」调到多大它们都不变。这里自己画按钮（字号跟比例走），点了弹出系统菜单，菜单里的字也按比例设。

struct ZMenuItem {
    var title: String
    var checked = false
    var enabled = true
    var divider = false
    var action: () -> Void = {}
    static var divider: ZMenuItem { ZMenuItem(title: "", divider: true) }
}

/// 弹系统菜单：菜单字号按比例；弹在按钮正下方（拿不到按钮位置就弹在鼠标处）
@MainActor
enum ZMenuPopper {
    private final class Target: NSObject {
        var actions: [() -> Void] = []
        @objc func fire(_ s: NSMenuItem) { actions[s.tag]() }
    }
    static func pop(_ items: [ZMenuItem], below rect: CGRect?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.font = NSFont.systemFont(ofSize: cz(13))
        let t = Target()
        for it in items {
            if it.divider { menu.addItem(.separator()); continue }
            let mi = NSMenuItem(title: it.title, action: #selector(Target.fire(_:)), keyEquivalent: "")
            mi.target = t; mi.tag = t.actions.count; mi.isEnabled = it.enabled
            mi.state = it.checked ? .on : .off
            t.actions.append(it.action)
            menu.addItem(mi)
        }
        // 菜单弹出期间是同步等着的，target 活到菜单关掉
        if let r = rect, let win = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) }),
           let cv = win.contentView {
            // SwiftUI 的全局坐标：左上角为原点，以窗口内容为准
            let p = NSPoint(x: r.minX, y: cv.isFlipped ? r.maxY : cv.bounds.height - r.maxY - 2)
            menu.popUp(positioning: nil, at: p, in: cv)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        withExtendedLifetime(t) {}
    }
}

/// 菜单按钮：一段字 + 小箭头，点了弹菜单。plain = 像链接一样不带边框
struct ZMenu: View {
    var title: String
    var plain = false
    var font: Font? = nil
    var items: () -> [ZMenuItem]
    @ObservedObject private var zoom = ClientZoom.shared
    @State private var frame: CGRect = .zero
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, plain: Bool = false, font: Font? = nil, items: @escaping () -> [ZMenuItem]) {
        self.title = title; self.plain = plain; self.font = font; self.items = items
    }

    var body: some View {
        Button { ZMenuPopper.pop(items(), below: frame) } label: {
            HStack(spacing: cz(4)) {
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: plain ? "chevron.down" : "chevron.up.chevron.down").font(.system(size: cz(9), weight: .semibold)).foregroundStyle(.secondary)
            }
            .modifier(OptFont(font: font))
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .modifier(ZMenuStyle(plain: plain))
        .background(GeometryReader { g in Color.clear.onAppear { frame = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { _, f in frame = f } })
    }
}

/// 系统带边框的按钮（.bordered）字号跟着系统控件大小档走、不认设置的字号，所以边框也自己画
private struct ZMenuStyle: ViewModifier {
    var plain: Bool
    func body(content: Content) -> some View {
        if plain { content.buttonStyle(.plain).foregroundStyle(Color.accentColor) } else { content.buttonStyle(ZBorderedStyle()) }
    }
}

/// 跟比例走的带边框按钮样子（客户端里代替系统 .bordered）
struct ZBorderedStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, cz(8)).padding(.vertical, cz(3))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: cz(6), style: .continuous)
                .fill(prominent ? Color.accentColor : Color(nsColor: .controlColor))
                .brightness(configuration.isPressed ? -0.08 : 0))
            .overlay(RoundedRectangle(cornerRadius: cz(6), style: .continuous).stroke(prominent ? Color.clear : Color.primary.opacity(0.15)))
            .shadow(color: .black.opacity(prominent ? 0 : 0.06), radius: 0.5, y: 0.5)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
    }
}

/// 下拉框：显示选中那项的名字，点开选；替代系统 Picker
struct ZPicker<T: Hashable>: View {
    @Binding var selection: T
    var options: [(T, String)]
    var plain = false
    var body: some View {
        ZMenu(options.first { $0.0 == selection }?.1 ?? "", plain: plain) {
            options.map { v, name in ZMenuItem(title: name, checked: v == selection) { selection = v } }
        }
    }
}

/// 设置页（Form）里带名字的一行下拉框：左边名字，右边下拉框，和系统 Picker 在 Form 里的样子一致
struct ZPickerRow<T: Hashable>: View {
    var label: String
    @Binding var selection: T
    var options: [(T, String)]
    var body: some View {
        LabeledContent(label) { ZPicker(selection: $selection, options: options).fixedSize() }
    }
}

/// 有指定字号才设；不指定时沿用外面的（直接写 .font(nil) 会把字号打回系统默认）
private struct OptFont: ViewModifier {
    var font: Font?
    func body(content: Content) -> some View { if let font { content.font(font) } else { content } }
}

/// 带边框的输入框：系统圆角输入框的高度跟着系统控件档走，字放大后会被截掉一截，所以边框自己画
struct ZFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, cz(7)).padding(.vertical, cz(4))
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: cz(6), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cz(6), style: .continuous).stroke(Color.primary.opacity(0.18)))
    }
}
