import SwiftUI

private let asstPurple = Color(red: 0.49, green: 0.36, blue: 0.96)
private let asstGreen = Color(red: 0.45, green: 0.85, blue: 0.62)
private let asstOrange = Color(red: 1, green: 0.75, blue: 0.4)
private let asstRed = Color(red: 1, green: 0.5, blue: 0.45)

// MARK: - 「助手」页签：顶上一个小胶囊选总管用哪个 AI、哪个模型，中间是对话，底下是输入框

struct AssistantTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var a = AssistantStore.shared
    @ObservedObject var tools = ToolsStore.shared
    @State private var text = ""
    @ObservedObject private var actions = ActionStore.shared
    @State private var selection = 0
    var query: String? { SlashActions.query(text) }
    var matches: [ActionCard] { SlashActions.matches(actions.cards, query: query) }
    var choosing: Bool { query != nil }
    /// 页签上只显示本机装好、开关开着、能用的（完整列表、开关和安装在客户端「设置 → 外部工具」里）
    var shown: [AssistBackend] {
        _ = tools.tick
        return AssistBackend.available
    }
    @State private var confirmClear = false
    @State private var picking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if !shown.isEmpty {
                    RuntimePill(open: $picking).disabled(a.busy).opacity(a.busy ? 0.5 : 1)
                        .help(a.busy ? "这一轮跑完才能换" : "\(bossName)用哪个 AI、哪个模型；会记住。bot 默认跟着\(bossName)，也能在客户端「助手」里给每个 bot 单独选")
                }
                if a.busy || !a.statusText.isEmpty {
                    HStack(spacing: 6) {
                        if a.busy { ProgressView().controlSize(.small) }
                        Text(a.statusText).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if a.busy {
                    Button("停止") { a.stop() }.buttonStyle(.plain).font(.system(size: FS.button)).foregroundStyle(asstOrange)
                } else if !a.messages.isEmpty {
                    Button(confirmClear ? "确定清空？" : "清空") {
                        if confirmClear { a.clear(); confirmClear = false } else { confirmClear = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmClear = false } }
                    }.buttonStyle(.plain).font(.system(size: FS.button)).foregroundStyle(confirmClear ? asstRed : Color.secondary)
                }
            }
            if shown.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AssistBackend.allCases.contains { $0.switchedOff }
                         ? "能用在这里的 AI（Kiro、灵基、灵基 Build）在设置里关掉了。到设置 → 外部工具打开开关，这里马上就能用。"
                         : "本机还没有能用在这里的 AI（没装，或装了但没登录、模型不可用）。到设置里一键安装或看原因，弄好后这里马上就能用。")
                        .font(.system(size: FS.body)).foregroundStyle(asstOrange).fixedSize(horizontal: false, vertical: true)
                    Button { model.set(false); OpenSettings.post() } label: {
                        Text("打开设置 → 外部工具").font(.system(size: FS.small, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .foregroundStyle(.white).background(asstPurple, in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if a.messages.isEmpty { AsstEmpty { text = $0 } }
                        // 被别的 bot 叫来的卡片嵌在叫它的那张卡里，这里只列第一层
                        ForEach(AssistantStore.grouped(a.messages.filter { $0.parent == nil })) { m in AsstRow(m: m).id(m.id) }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.trailing, 4)
                }
                .onChange(of: a.messages.count) { _, _ in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: a.messages.last?.text.count ?? 0) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if query != nil {
                    SlashMenu(cards: matches, selection: selection, choose: selectAction, open: model.onOpenActions)
                }
            }
            composer
                .onChange(of: text) { old, new in
                    selection = 0
                    if SlashActions.query(old) == nil && SlashActions.query(new) != nil { actions.reload() }
                }
        }
        .overlay(alignment: .topLeading) {
            if picking && !shown.isEmpty {
                ZStack(alignment: .topLeading) {
                    // 点空白处收起
                    Color.black.opacity(0.001).onTapGesture { picking = false }
                    RuntimeMenu(shown: shown) { picking = false }.padding(.top, 34)
                }
            }
        }
        .onChange(of: a.busy) { _, b in if b { picking = false } }
        .onAppear { pickInstalled() }
        .onChange(of: tools.tick) { _, _ in pickInstalled() }
    }

    /// 选着的没装、被卸掉或检测出不可用：换成本机第一个能用的
    func pickInstalled() {
        if !AssistBackend.available.contains(a.backend), !a.busy, let f = AssistBackend.available.first { a.backend = f }
    }

    var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ReplyTextField(text: $text, dark: true, onSubmit: submit, onAttach: { _ in },
                               onCancel: choosing ? { text = "" } : nil,
                               onNavigate: choosing ? move : nil)
                    .frame(height: 58)
                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
                if text.isEmpty {
                    Text("输入 / 选择动作，或直接交代事情。回车发送，Shift+回车换行")
                        .font(.system(size: FS.body)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).padding(.leading, 6).allowsHitTesting(false)
                }
            }
            Button(action: submit) {
                Text(choosing ? "选择" : "发送").font(.system(size: FS.button, weight: .semibold)).frame(width: 58, height: 34)
                    .foregroundStyle(.white).background(asstPurple.opacity(canSend ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).disabled(!canSend)
        }
    }
    var canSend: Bool {
        if choosing { return matches.indices.contains(selection) }
        return !shown.isEmpty && !a.busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func move(_ delta: Int) {
        guard !matches.isEmpty else { return }
        selection = (selection + delta + matches.count) % matches.count
    }
    func selectAction(_ c: ActionCard) {
        text = ""
        model.detail = "actform:" + c.id
    }
    func submit() {
        guard canSend else { return }
        if choosing { selectAction(matches[selection]); return }
        a.send(text); text = ""
    }
}

/// 还没说过话时：说明 + 几个例子（点一下填进输入框）
struct AsstEmpty: View {
    var pick: (String) -> Void
    let samples = ["记一条备忘：周五前交周报", "哪些对话在等我？", "现在有哪些 AI 在跑？", "有哪些动作可以用？"]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("在这里一句话交代事情：\(bossName)判断归谁，交给负责的 bot 去做；bot 之间也能互相叫，做完在这里汇报。改东西不用你确认，判断不了才会问你。")
                .font(.system(size: FS.body)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
            FlowChips(items: samples, pick: pick)
        }.padding(12).background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct FlowChips: View {
    var items: [String]
    var pick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                HStack(spacing: 6) {
                    ForEach(items[i..<min(i + 2, items.count)], id: \.self) { s in
                        Button { pick(s) } label: {
                            Text(s).font(.system(size: FS.small)).padding(.horizontal, 10).padding(.vertical, 4)
                                .foregroundStyle(Color(white: 0.85)).background(Color(white: 0.17), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - 一条消息

struct AsstRow: View {
    var m: AsstMsg
    /// 总管 · Kiro · 模型（选了模型才写模型）
    static func bossTitle(_ m: AsstMsg) -> String {
        guard let b = m.backend.flatMap({ AssistBackend(rawValue: $0) }) else { return bossName }
        return bossName + " · " + b.label + (m.model.map { " · " + ModelCatalog.shared.name(b, $0) } ?? "") + (m.agent.map { " · " + $0 } ?? "")
    }
    var body: some View {
        switch m.role {
        case .user:
            HStack { Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 3) {
                    if m.source == "yzj" {
                        Label(m.followUp == true ? "来自云之家 · 接着上一轮" : "来自云之家", systemImage: "iphone").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        // 在弹窗里右键「引用到对话」带来的引用，显示在问题上方
                        ForEach(Array((m.quotes ?? []).enumerated()), id: \.offset) { _, q in AsstQuoteBlock(text: q) }
                        Text(m.text).font(.system(size: FS.body)).foregroundStyle(.white).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(asstPurple.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        case .boss:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: FS.iconSmall)).foregroundStyle(asstPurple)
                    Text(Self.bossTitle(m))
                        .font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                        .lineLimit(1).truncationMode(.tail).help(Self.bossTitle(m))
                }
                if m.text.isEmpty {
                    Text("…").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.92))
                } else {
                    MarkdownView(text: m.text, size: FS.body, color: Color(white: 0.92))
                }
            }
            .padding(.vertical, 8).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
        case .helper: AsstHelperCard(m: m)
        case .perm: AsstPermCard(m: m)
        case .memory: AsstMemoryRow(m: m)
        case .error:
            Text(m.text).font(.system(size: FS.small)).foregroundStyle(asstRed).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .padding(.horizontal, 12)
        }
    }
}

/// bot：名字 + 状态 + 任务；调了哪些命令可以展开看；它叫过的 bot 嵌在下面；最后是交回的结果
struct AsstHelperCard: View {
    var m: AsstMsg
    @ObservedObject var a = AssistantStore.shared
    @State private var open = false
    @State private var full = false
    var body: some View {
        let calls = m.calls ?? []
        let kids = a.messages.filter { $0.role == .helper && $0.parent == m.id }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: m.parent == nil ? "person.crop.circle.badge.checkmark" : "arrow.turn.down.right").font(.system(size: FS.iconSmall)).foregroundStyle(asstGreen)
                Text(AssistFiles.name(m.helper ?? "bot")).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.85))
                if let c = m.caller {
                    Text("被 \(AssistFiles.name(c)) 叫来").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(1)
                }
                // 用的是它自己选的 AI / 模型时写出来（跟随总管的不写）
                if m.own == true, let b = m.backend.flatMap({ AssistBackend(rawValue: $0) }) {
                    Text(b.shortLabel + " · " + ModelCatalog.shared.name(b, m.model)).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(1)
                }
                statusBadge
                Spacer(minLength: 4)
                if !calls.isEmpty {
                    Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text("调了 \(calls.count) 条命令")
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                        }.font(.system(size: FS.small)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1))
                    }.buttonStyle(.plain)
                }
            }
            if let n = m.note, !n.isEmpty {
                Label(n, systemImage: "arrow.uturn.backward.circle").font(.system(size: FS.small)).foregroundStyle(asstOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 在灵基 Build 上跑的：总管挑了哪个 Build 智能体、为什么
            if let ag = m.agent, !ag.isEmpty {
                Label("Build 智能体：" + ag + (m.why.map { $0.isEmpty ? "" : " · " + $0 } ?? ""), systemImage: "person.2.wave.2")
                    .font(.system(size: FS.small)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 外部 bot：来源，这次是接着上次的对话还是新开
            if let x = m.ext, !x.isEmpty {
                Label(x, systemImage: "arrow.up.forward.app")
                    .font(.system(size: FS.small)).foregroundStyle(Color(red: 0.45, green: 0.75, blue: 0.95))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let t = m.task, !t.isEmpty {
                Text("任务：" + t).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).fixedSize(horizontal: false, vertical: true)
            }
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(calls) { c in callRow(c) }
                }.padding(8).background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
            } else if m.status == "running", let last = calls.last {
                Text("正在跑：" + Self.short(last.command)).font(.system(size: FS.small, design: .monospaced)).foregroundStyle(Color(white: 0.5)).lineLimit(1)
            } else if m.status == "running", let x = m.ext, !x.isEmpty {
                Text(x.contains("Orca") ? "在 Orca 里它自己的对话中做，按它那边的规矩和权限，做完把回复交回这里" : "在本机 Build 里做，中间过程在灵基客户端里看得到，做完把结果交回这里")
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).fixedSize(horizontal: false, vertical: true)
            } else if m.status == "running", m.backend == AssistBackend.build.rawValue {
                Text("在本机 Build 里做，中间过程在灵基客户端里看得到，做完把结果交回这里").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).fixedSize(horizontal: false, vertical: true)
            }
            if !kids.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(kids) { k in AsstHelperCard(m: k) }
                }.padding(.leading, 10)
            }
            if !m.text.isEmpty && m.status != "running" {
                // 交回的结果按 Markdown 显示；长的先显示前几行，点「展开全文」看全部
                let (pv, cut) = MD.preview(m.text)
                MarkdownView(text: open || full || !cut ? m.text : pv, size: FS.body, color: Color(white: m.status == "failed" ? 0.7 : 0.85))
                if cut && !open {
                    Button { withAnimation(.easeOut(duration: 0.12)) { full.toggle() } } label: {
                        Text(full ? "收起" : "展开全文").font(.system(size: FS.small)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1))
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(m.status == "failed" ? asstRed : asstGreen).frame(width: 3).padding(.vertical, 4) }
    }

    @ViewBuilder var statusBadge: some View {
        switch m.status {
        case "running": Badge(text: "在跑", fg: Color(red: 0.56, green: 0.69, blue: 1), bg: Color(red: 0.11, green: 0.17, blue: 0.29), fs: FS.small)
        case "done": Badge(text: "做完了", fg: asstGreen, bg: Color.green.opacity(0.15), fs: FS.small)
        case "failed": Badge(text: "没成功", fg: asstRed, bg: Color.red.opacity(0.15), fs: FS.small)
        default: Badge(text: "已停止", fg: Color(white: 0.7), bg: Color(white: 0.18), fs: FS.small)
        }
    }

    /// 命令里那串很长的路径缩成 notchctl
    static func short(_ c: String) -> String {
        var s = c.replacingOccurrences(of: HubPaths.cliCommand, with: "notchctl").replacingOccurrences(of: HubPaths.cli, with: "notchctl")
        s = s.replacingOccurrences(of: "python3 notchctl", with: "notchctl")
        return s
    }

    func callRow(_ c: AsstCall) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: c.status == "completed" ? "checkmark.circle" : c.status == "failed" ? "xmark.circle" : "circle.dotted")
                    .font(.system(size: 12)).foregroundStyle(c.status == "completed" ? asstGreen : c.status == "failed" ? asstRed : Color(white: 0.5))
                Text(Self.short(c.command)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(white: 0.85))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 2)
                if !c.auth.isEmpty { Text(c.auth).font(.system(size: 11)).foregroundStyle(Color(white: 0.5)) }
            }
            if !c.output.isEmpty {
                Text(String(c.output.prefix(400))).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(white: 0.5))
                    .lineLimit(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.leading, 18)
            }
        }
    }
}

/// 确认卡：底层想做我们没自动允许的事
struct AsstPermCard: View {
    var m: AsstMsg
    @ObservedObject var a = AssistantStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised").font(.system(size: FS.iconSmall)).foregroundStyle(asstOrange)
                // 按内部编号查现在的名字：bot 改过名，旧卡片也显示新名字
                Text(m.helper.map { AssistFiles.name($0) + "想做一件需要你确认的事" } ?? m.text).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.85))
                Spacer()
                switch m.status {
                case "allowed": Badge(text: "已允许这一次", fg: asstGreen, bg: Color.green.opacity(0.15), fs: FS.small)
                case "rejected": Badge(text: "已拒绝", fg: asstRed, bg: Color.red.opacity(0.15), fs: FS.small)
                case "expired": Badge(text: "已失效", fg: Color(white: 0.6), bg: Color(white: 0.18), fs: FS.small)
                default: EmptyView()
                }
            }
            Text(AsstHelperCard.short(m.command ?? "")).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(white: 0.9))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 6))
            if let r = m.reason, !r.isEmpty {
                Text(r).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            if m.status == "pending" {
                HStack(spacing: 8) {
                    Button { a.answer(m.id, allow: true) } label: {
                        Text("允许这一次").font(.system(size: FS.button, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 5)
                            .foregroundStyle(.white).background(asstPurple, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                    Button { a.answer(m.id, allow: false) } label: {
                        Text("拒绝").font(.system(size: FS.button)).padding(.horizontal, 12).padding(.vertical, 5)
                            .foregroundStyle(Color(white: 0.8)).background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(asstOrange.opacity(0.35), lineWidth: 1))
    }
}

// MARK: - 总管用哪个 AI、哪个模型：顶上的小胶囊，点开是下拉

struct RuntimePill: View {
    @Binding var open: Bool
    @ObservedObject var a = AssistantStore.shared
    @ObservedObject var cat = ModelCatalog.shared
    var body: some View {
        Button { open.toggle(); if open { cat.ensure(a.backend) } } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold)).foregroundStyle(asstPurple)
                Text(a.backend.shortLabel).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.92))
                Text("·").foregroundStyle(Color(white: 0.4))
                Text(cat.name(a.backend, a.model)).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(white: 0.55))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Color(white: open ? 0.18 : 0.13), in: Capsule())
            .overlay(Capsule().stroke(Color(white: 0.25), lineWidth: 0.5))
            .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct RuntimeMenu: View {
    var shown: [AssistBackend]
    var close: () -> Void
    @ObservedObject var a = AssistantStore.shared
    @ObservedObject var cat = ModelCatalog.shared
    @State private var typed = ""

    var body: some View {
        let b = a.backend
        let opts = cat.options(b)
        VStack(alignment: .leading, spacing: 10) {
            if shown.count > 1 {
                HStack(spacing: 6) {
                    ForEach(shown, id: \.self) { x in
                        Button { a.backend = x; cat.ensure(x); typed = "" } label: {
                            Text(x.shortLabel).font(.system(size: FS.small, weight: x == b ? .semibold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 4)
                                .foregroundStyle(x == b ? Color.white : Color(white: 0.7))
                                .background(x == b ? asstPurple : Color(white: 0.17), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row(cat.defaultLabel(b), on: a.model == nil) { a.model = nil; close() }
                    ForEach(opts, id: \.id) { o in
                        row(o.name, sub: o.name == o.id ? nil : o.id, on: a.model == o.id) { a.model = o.id; close() }
                    }
                    // 手填的、列表里没有的也列出来，看得到现在用的是它
                    if let m = a.model, !opts.contains(where: { $0.id == m }) {
                        row(m, sub: "手填的", on: true) { close() }
                    }
                }
            }.frame(maxHeight: 250).fixedSize(horizontal: false, vertical: opts.count < 8)
            if cat.isLoading(b) {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在向 \(b.label) 要模型列表…") }
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
            } else if opts.isEmpty {
                Text("没取到 \(b.label) 的模型列表" + (cat.error(b).map { "（\($0)）" } ?? "") + "，可以在下面手填")
                    .font(.system(size: FS.small)).foregroundStyle(asstOrange).fixedSize(horizontal: false, vertical: true)
            }
            if b == .build {
                Text("灵基 Build 每句话是一次新对话（带上最近几轮），\(bossName)用 Build 第一个智能体；给 bot 挑智能体也是\(bossName)定。")
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).fixedSize(horizontal: false, vertical: true)
            }
            TextField("手填模型名，回车用上", text: $typed)
                .textFieldStyle(.plain).font(.system(size: FS.small))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 6))
                .onSubmit {
                    let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { return }
                    a.model = t; typed = ""; close()
                }
        }
        .padding(10)
        .frame(width: 300, alignment: .leading)
        .background(Color(red: 0.12, green: 0.12, blue: 0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.24), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
    }

    func row(_ title: String, sub: String? = nil, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(asstPurple).opacity(on ? 1 : 0)
                Text(title).font(.system(size: FS.small, weight: on ? .semibold : .regular)).foregroundStyle(Color(white: 0.9)).lineLimit(1)
                if let sub { Text(sub).font(.system(size: 11)).foregroundStyle(Color(white: 0.45)).lineLimit(1) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(on ? Color(white: 0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
