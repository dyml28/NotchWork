import SwiftUI

/// 助手和记忆的二级导航共用尺寸、滚动、方向键和底部操作。
struct ClientRail<Rows: View, Footer: View>: View {
    @ObservedObject private var zoom = ClientZoom.shared
    let keys: [String]
    let selection: String?
    let select: (String) -> Void
    @ViewBuilder var rows: () -> Rows
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: cz(8)) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: cz(3)) { rows() }
                            .padding(.horizontal, cz(5)).padding(.bottom, cz(6))
                    }
                    .onChange(of: selection) { _, key in
                        if let key { withAnimation(UI.quick) { proxy.scrollTo(key) } }
                    }
                    .onMoveCommand { direction in
                        guard direction == .up || direction == .down, !keys.isEmpty else { return }
                        let step = direction == .up ? -1 : 1
                        let next = selection.flatMap { keys.firstIndex(of: $0) }.map { $0 + step } ?? 0
                        select(keys[min(max(0, next), keys.count - 1)])
                    }
                }
                Divider().padding(.horizontal, cz(8))
                footer().padding(.horizontal, cz(12)).padding(.vertical, cz(5))
            }
            .padding(.leading, cz(10)).padding(.trailing, cz(6)).frame(width: cz(220))
            Rectangle().fill(UI.line).frame(width: 1).padding(.vertical, cz(8))
        }.fixedSize(horizontal: true, vertical: false)
    }
}

struct ClientRailRow<Trailing: View>: View {
    let title: String
    let icon: String
    let selected: Bool
    let select: () -> Void
    @ViewBuilder var trailing: () -> Trailing
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: cz(8)) {
                Image(systemName: icon).frame(width: cz(17))
                    .foregroundStyle(selected ? UI.accent : Color.secondary)
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                trailing()
            }
            .font(selected ? UI.headline : UI.body)
            .foregroundStyle(selected ? UI.accent : Color.primary)
            .padding(.horizontal, cz(9)).padding(.vertical, cz(6)).frame(minHeight: cz(31))
            .background(selected ? UI.accent.opacity(0.15) : (hovering ? UI.hover : .clear),
                        in: RoundedRectangle(cornerRadius: UI.chipRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
        .animation(UI.quick, value: selected)
    }
}
