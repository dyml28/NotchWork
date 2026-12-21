import SwiftUI

enum SlashActions {
    static func query(_ text: String) -> String? {
        guard text.first == "/" || text.first == "／" else { return nil }
        let rest = text.dropFirst()
        guard !rest.contains("/"), !rest.contains(where: \.isNewline) else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    static func matches(_ cards: [ActionCard], query: String?) -> [ActionCard] {
        guard let query else { return [] }
        return cards.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }
}

struct SlashMenu: View {
    var cards: [ActionCard]
    var selection: Int
    var choose: (ActionCard) -> Void
    var open: () -> Void
    @State private var hover: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("动作 · \(cards.count)").fontWeight(.semibold)
                if !cards.isEmpty { Text("↑ ↓ 选择  ·  回车打开  ·  Esc 取消").foregroundStyle(.secondary) }
                Spacer()
                Button("在客户端管理 ↗", action: open).buttonStyle(.plain).foregroundStyle(actPurple)
            }.font(.system(size: FS.small)).padding(.horizontal, 8)
            if cards.isEmpty {
                Text("没有匹配的动作").font(.system(size: FS.body)).foregroundStyle(.secondary).padding(8)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(cards.enumerated()), id: \.element.id) { i, card in
                                Button { choose(card) } label: {
                                    HStack(spacing: 10) {
                                        actionIcon(card.icon)
                                        Text(card.name).lineLimit(1)
                                        Spacer()
                                        if !card.params.isEmpty { Text("\(card.params.count) 项参数").foregroundStyle(.secondary) }
                                        if card.writes { Text("需确认").foregroundStyle(.orange) }
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }.font(.system(size: FS.body)).padding(.horizontal, 10).frame(height: 38)
                                    .background(i == selection ? actPurple.opacity(0.28) : Color.white.opacity(hover == card.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(i)
                                .onHover { hover = $0 ? card.id : nil }
                            }
                        }
                    }.frame(maxHeight: CGFloat(min(cards.count, 6) * 40))
                    .onChange(of: selection) { _, i in proxy.scrollTo(i) }
                }
            }
        }.padding(10).background(actBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.16)))
        .shadow(color: .black.opacity(0.4), radius: 10)
    }
}
