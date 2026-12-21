import AppKit
import SwiftUI

let actGreen = Color(red: 0.45, green: 0.85, blue: 0.62)
let actPurple = Color(red: 0.62, green: 0.54, blue: 1)
let actBg = Color(red: 0.10, green: 0.10, blue: 0.11)
private let actTimeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()

/// 图标：表情直接显示；纯英文数字点号当作 SF Symbol 名
@ViewBuilder
func actionIcon(_ s: String, size: CGFloat = 16) -> some View {
    if !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }) { Image(systemName: s).font(.system(size: size)) }
    else { Text(s.isEmpty ? "⚡️" : s).font(.system(size: size)) }
}

func actionStatusBadge(_ r: ActionRun, fs: CGFloat = FS.small) -> Badge {
    switch r.status {
    case "ok": return Badge(text: "成功", fg: actGreen, bg: actGreen.opacity(0.18), fs: fs)
    case "failed": return Badge(text: "失败", fg: Color(red: 1, green: 0.6, blue: 0.6), bg: Color(red: 0.29, green: 0.12, blue: 0.13), fs: fs)
    case "needsReply": return Badge(text: "要你回复", fg: Color(red: 1, green: 0.78, blue: 0.45), bg: Color(red: 0.30, green: 0.2, blue: 0.08), fs: fs)
    default: return Badge(text: "执行中", fg: Color(red: 0.56, green: 0.69, blue: 1), bg: Color(red: 0.11, green: 0.17, blue: 0.29), fs: fs)
    }
}

private func actTime(_ d: Date) -> String {
    Calendar.current.isDateInToday(d) ? { let f = DateFormatter(); f.dateFormat = "HH:mm"; return "今天 " + f.string(from: d) }() : actTimeFmt.string(from: d)
}

func actionPill(_ t: String, _ strong: Bool = false, _ act: @escaping () -> Void) -> some View {
    Button(action: act) {
        Text(t).font(.system(size: FS.button)).padding(.horizontal, 12).padding(.vertical, 5)
            .foregroundStyle(strong ? Color.black : Color(white: 0.8))
            .background(strong ? actPurple : Color(white: 0.17), in: RoundedRectangle(cornerRadius: 7))
    }.buttonStyle(.plain)
}

// MARK: - 「动作」页签

struct ActionsTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore

    func tap(_ c: ActionCard) {
        if c.params.isEmpty && !c.writes { store.run(c, values: [:]) }
        else { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actform:" + c.id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.cards.isEmpty ? "" : "\(store.cards.count) 个动作").font(.system(size: FS.small)).foregroundStyle(.secondary)
                Spacer()
                if store.discovering {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("AI 正在翻历史对话 \(Int(ctx.date.timeIntervalSince(store.discoverStart ?? ctx.date))) 秒").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7))
                        }
                        Button("停止") { store.stopDiscover() }.buttonStyle(.plain).font(.system(size: FS.small)).foregroundStyle(.secondary)
                    }
                } else {
                    Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actnew" } } label: {
                        Text("＋ 新建动作").font(.system(size: FS.button)).padding(.horizontal, 10).padding(.vertical, 3)
                            .foregroundStyle(Color(white: 0.85)).background(Color(white: 0.2), in: Capsule())
                    }.buttonStyle(.plain).help("自己写一个动作：名称、提示词、参数、允许的工具")
                    Button { store.discover() } label: {
                        Text("🔎 找可固化的流程").font(.system(size: FS.button)).padding(.horizontal, 10).padding(.vertical, 3)
                            .foregroundStyle(Color.black).background(actPurple, in: Capsule())
                    }.buttonStyle(.plain).help("让 AI 翻历史对话，找出你反复让它做的事。只在点的时候跑，不会定时")
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let e = store.discoverError {
                        Text("上次没找成：" + e).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)).fixedSize(horizontal: false, vertical: true)
                    }
                    if !store.improvements.isEmpty { improvements }
                    if !store.paramSuggestions.isEmpty { paramSuggestionsView }
                    if !store.candidates.isEmpty { candidates }
                    cardsSection
                }.padding(.trailing, 2)
            }
        }
    }

    // 动作：每个动作一行，下面只显示它最新的一次执行
    var cardsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.cards.isEmpty {
                Text(store.candidates.isEmpty ? "还没有动作。点右上角「＋ 新建动作」自己写一个，或点「找可固化的流程」，让 AI 从历史对话里找出你反复让它做的事，挑中的才会变成按钮。" : "还没有动作，先从上面的候选里挑一个固化。")
                    .font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6)).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                if let t = store.lastDiscover { Text("上次找：" + actTime(t)).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)) }
            } else {
                ForEach(store.cards) { c in ActionRow(model: model, store: store, c: c) }
            }
        }
    }

    // 候选
    var candidates: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI 找到 \(store.candidates.count) 个可固化的流程").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.55))
            ForEach(store.candidates) { c in CandidateRow(model: model, store: store, c: c) }
        }
    }

    var paramSuggestionsView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI 建议：让动作更顺手").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.55))
            ForEach(store.paramSuggestions) { sg in
                let c = store.cards.first(where: { $0.id == sg.cardId })
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(c?.name ?? sg.cardId).font(.system(size: FS.body, weight: .medium))
                        Badge(text: sg.kind == "default" ? "设默认值" : sg.kind == "combo" ? "常用组合" : "补充常用值", fg: actPurple, bg: actPurple.opacity(0.18), fs: FS.small)
                    }
                    Text(suggestionText(sg, c)).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88)).fixedSize(horizontal: false, vertical: true)
                    Text(sg.reason).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(); actionPill("忽略") { store.dismiss(sg) }; actionPill("采用", true) { store.adopt(sg) } }
                }
                .padding(10).background(actBg, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    func suggestionText(_ sg: ParamSuggestion, _ c: ActionCard?) -> String {
        let label: (String) -> String = { k in c?.params.first(where: { $0.key == k })?.label ?? k }
        switch sg.kind {
        case "default": return "把「\(label(sg.param ?? ""))」默认填 \(ActionStore.shortValue(sg.value ?? "", 30))"
        case "combo": return "固定成一个常用组合：" + (c.map { store.comboText($0, sg.values ?? [:]) } ?? "")
        default: return "补充常用值：" + (sg.seeds ?? [:]).sorted { $0.key < $1.key }.map { "\(label($0.key))：\($0.value.map { ActionStore.shortValue($0, 14) }.joined(separator: "、"))" }.joined(separator: "；")
        }
    }

    var improvements: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI 建议改提示词").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.55))
            ForEach(store.improvements) { i in
                let name = store.cards.first(where: { $0.id == i.cardId })?.name ?? i.cardId
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.system(size: FS.body, weight: .medium))
                    Text(i.reason).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).fixedSize(horizontal: false, vertical: true)
                    Text(i.newPrompt).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).lineLimit(4)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 6))
                    HStack { Spacer(); actionPill("忽略") { store.dismissImprovement(i) }; actionPill("采用新提示词", true) { store.applyImprovement(i) } }
                }
                .padding(10).background(actBg, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

}

// MARK: - 一个动作：按钮 + 它最新一次执行（完成 / 继续追问）

struct ActionRow: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    var c: ActionCard

    func tap() {
        if c.params.isEmpty && !c.writes { store.run(c, values: [:]) }
        else { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actform:" + c.id } }
    }

    var body: some View {
        let r = store.latest(c)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
            Button(action: tap) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        actionIcon(c.icon)
                        Text(c.name).font(.system(size: FS.body, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(r == nil ? "执行" : "再执行").font(.system(size: FS.small)).foregroundStyle(actPurple)
                    }
                    HStack(spacing: 5) {
                        if c.writes { Badge(text: "先确认", fg: Color(red: 1, green: 0.78, blue: 0.45), bg: Color(red: 0.30, green: 0.2, blue: 0.08), fs: FS.small) }
                        else { Badge(text: "只读", fg: actGreen, bg: actGreen.opacity(0.16), fs: FS.small) }
                        if !c.params.isEmpty { Badge(text: "要填 \(c.params.count) 项", fg: Color(white: 0.7), bg: Color(white: 0.16), fs: FS.small) }
                        if c.isScript { Badge(text: "脚本", fg: Color(white: 0.7), bg: Color(white: 0.16), fs: FS.small) }
                    }
                    if let t = store.trouble(c) {
                        Text("⚠ " + t).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.45)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actedit:" + c.id } } label: {
                Image(systemName: "pencil").font(.system(size: FS.iconSmall)).frame(width: 28, height: 26)
                    .foregroundStyle(Color(white: 0.6)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
            }.buttonStyle(.plain).help("编辑这个动作（也能在里面删除）")
            }
            if let r { runBlock(r) }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(actBg, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .quoteMenu { [c, store] in .action(c, last: store.latest(c)) }
    }

    @ViewBuilder
    func runBlock(_ r: ActionRun) -> some View {
        Divider().overlay(Color(white: 0.17))
        Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actrun:" + r.id } } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    actionStatusBadge(r)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let end = r.endedAt ?? ctx.date
                        Text(actTime(r.startedAt) + " · 用时 \(max(0, Int(end.timeIntervalSince(r.startedAt)))) 秒" + ((r.followUps ?? 0) > 0 ? " · 追问 \(r.followUps!) 次" : ""))
                            .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
                    }
                    Spacer(minLength: 0)
                }
                if r.isRunning { Text("正在后台执行…").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.65)) }
                else { Text(r.summary).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
        HStack(spacing: 8) {
            Spacer()
            if r.isRunning { actionPill("停止") { store.stop(r.id) } }
            else {
                if r.hasChat { actionPill("继续追问", r.failed || r.status == "needsReply") { model.set(false); store.openChat(r.id) } }
                else { actionPill("重新跑") { tap() } }
                actionPill("完成", !(r.failed || r.status == "needsReply") ) { store.markDone(r.id) }
            }
        }
    }
}


struct CandidateRow: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    var c: ActionCandidate
    var open: Bool { model.expanded.contains("cand:" + c.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { model.toggleExpand("cand:" + c.id) } } label: {
                HStack(alignment: .top, spacing: 8) {
                    actionIcon(c.icon)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.title).font(.system(size: FS.body, weight: .medium))
                        Text(c.what).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        HStack(spacing: 5) {
                            Badge(text: "出现 \(c.count) 次", fg: Color(white: 0.7), bg: Color(white: 0.16), fs: FS.small)
                            Badge(text: c.mode == "script" ? "建议写成脚本" : "建议交给 AI", fg: actPurple, bg: actPurple.opacity(0.18), fs: FS.small)
                            if c.writes { Badge(text: "会对外写", fg: Color(red: 1, green: 0.78, blue: 0.45), bg: Color(red: 0.30, green: 0.2, blue: 0.08), fs: FS.small) }
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.45)).padding(.top, 4)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .quoteMenu { [c] in .candidate(c) }
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    if !c.why.isEmpty { Text("为什么：" + c.why).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.65)).fixedSize(horizontal: false, vertical: true) }
                    if !c.examples.isEmpty {
                        Text("最近几次的原话").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5))
                        ForEach(Array(c.examples.enumerated()), id: \.offset) { _, e in
                            Text("「\(e)」").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !c.params.isEmpty { Text("每次会变：" + c.params.map { $0.label }.joined(separator: "、")).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.65)) }
                    if !c.values.isEmpty {
                        Text("从原话里提取的常用值（固化后直接有选项可点）").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5))
                        ForEach(c.values.sorted { $0.key < $1.key }, id: \.key) { k, vs in
                            Text("\(c.params.first(where: { $0.key == k })?.label ?? k)：" + vs.map { ActionStore.shortValue($0, 24) }.joined(separator: "、")).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text("提示词草稿").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5))
                    Text(c.prompt).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            HStack {
                Spacer()
                actionPill("忽略") { store.ignore(c) }
                actionPill("固化", true) { withAnimation(.easeOut(duration: 0.15)) { model.detail = "actcand:" + c.id } }
            }
        }
        .padding(10).background(actBg, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 弹层外壳

struct ActionSheet<Content: View>: View {
    @ObservedObject var model: NotchModel
    var title: String
    var icon: String
    @ViewBuilder var content: Content
    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }
    var body: some View {
        ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    actionIcon(icon, size: FS.title)
                    Text(title).font(.system(size: FS.title, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold)).frame(width: 30, height: 26)
                            .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).help("关闭（Esc）")
                }
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(actBg, in: RoundedRectangle(cornerRadius: 12))
            .padding(14).padding(.top, 4)
            .foregroundStyle(.white)
        }.transition(.opacity)
    }
}

func kvRow(_ k: String, _ v: String) -> some View {
    HStack(alignment: .top, spacing: 6) {
        Text(k).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).frame(width: 64, alignment: .leading)
        Text(v).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

func inputBox(_ t: some View) -> some View {
    t.padding(.horizontal, 9).padding(.vertical, 6).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
}

// MARK: - 点按钮后：先填参数；会对外写的再确认「将要做什么」

struct ActionFormView: View {
    var cardId: String
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    @State private var values: [String: String] = [:]
    @State private var loaded = false
    @State private var confirming = false
    @State private var warn = ""
    @State private var expandedKeys: Set<String> = []

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    var body: some View {
        if let c = store.cards.first(where: { $0.id == cardId }) {
            ActionSheet(model: model, title: c.name, icon: c.icon) {
                if !loaded { Color.clear.frame(height: 1) }
                if confirming { confirm(c) } else if c.params.isEmpty { confirm(c) } else { form(c) }
            }
            .onAppear {
                if !loaded { values = store.initialValues(c); loaded = true }
            }
        } else {
            ActionSheet(model: model, title: "动作不在了", icon: "⚠️") { Text("这个动作卡已经被删掉了").font(.system(size: FS.body)).foregroundStyle(.secondary) }
        }
    }

    func form(_ c: ActionCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    combosRow(c)
                    ForEach(c.params) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(p.label).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                                if p.kind == "clipboard" { Text("已自动取剪贴板，可改").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.4)) }
                            }
                            field(c, p)
                            chips(c, p)
                        }
                    }
                }
            }
            if !warn.isEmpty { Text(warn).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
            HStack {
                Spacer()
                actionPill("取消") { close() }
                actionPill(c.writes ? "下一步：看将要做什么" : "开始执行", true) {
                    if let miss = c.params.first(where: { ($0.required ?? true) && (values[$0.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                        warn = "「\(miss.label)」还没填"; return
                    }
                    warn = ""
                    if c.writes { confirming = true } else { model.detail = "actrun:" + store.run(c, values: values) }
                }
            }
        }
    }

    @ViewBuilder
    func field(_ c: ActionCard, _ p: ActionParam) -> some View {
        let b = Binding(get: { values[p.key] ?? "" }, set: { values[p.key] = $0 })
        switch p.kind {
        case "folder":
            HStack(spacing: 6) {
                inputBox(TextField("目录路径", text: b).textFieldStyle(.plain).font(.system(size: FS.body)))
                actionPill("选择…") {
                    let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.allowsMultipleSelection = false
                    if o.runModal() == .OK, let u = o.url { toggle(c, p, u.path, forceOn: true) }
                }
            }
        case "choice":
            HStack(spacing: 6) {
                ForEach(p.options ?? [], id: \.self) { o in
                    Button { values[p.key] = o } label: {
                        Text(o).font(.system(size: FS.button)).padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(values[p.key] == o ? Color.black : Color(white: 0.7))
                            .background(values[p.key] == o ? Color.white : Color(white: 0.15), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
        case "clipboard":
            inputBox(TextField("剪贴板内容", text: b, axis: .vertical).textFieldStyle(.plain).font(.system(size: FS.body)).lineLimit(1...5))
        default:
            // 手动输入的内容长短不限：长的可以多行
            inputBox(TextField(p.label, text: b, axis: .vertical).textFieldStyle(.plain).font(.system(size: FS.body)).lineLimit(1...5))
        }
    }

    // MARK: 常用值：点一下填入；多值参数可多选；每个选项能删

    /// 现在输入框里已经选中了哪些值
    func picked(_ c: ActionCard, _ p: ActionParam) -> Set<String> {
        let cur = (values[p.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if store.isMulti(p) { return Set(ActionStore.splitValues(cur)) }
        return cur.isEmpty ? [] : [cur]
    }

    func toggle(_ c: ActionCard, _ p: ActionParam, _ v: String, forceOn: Bool = false) {
        if store.isMulti(p) {
            var list = ActionStore.splitValues(values[p.key] ?? "")
            if let i = list.firstIndex(of: v) { if !forceOn { list.remove(at: i) } } else { list.append(v) }
            values[p.key] = list.joined(separator: ", ")
        } else {
            values[p.key] = (!forceOn && picked(c, p).contains(v)) ? "" : v
        }
    }

    @ViewBuilder
    func chips(_ c: ActionCard, _ p: ActionParam) -> some View {
        let all = store.remembers(p) ? store.ranked(c, p.key) : []
        if !all.isEmpty {
            let more = expandedKeys.contains(p.key)
            let shown = more ? all : Array(all.prefix(8))
            let on = picked(c, p)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.isMulti(p) ? "常用值（可多选，再点取消）" : "常用值（点一下填入）").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45))
                FlowLayout(spacing: 6) {
                    ForEach(shown, id: \.value) { x in
                        HStack(spacing: 0) {
                            Button { toggle(c, p, x.value) } label: {
                                Text(ActionStore.shortValue(x.value)).font(.system(size: FS.button)).lineLimit(1)
                                    .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 4)
                            }.buttonStyle(.plain).help(x.value + (x.count > 1 ? "\n用过 \(x.count) 次" : ""))
                            Button { store.removeValue(c, key: p.key, value: x.value) } label: {
                                Image(systemName: "xmark").font(.system(size: FS.iconSmall - 3, weight: .semibold))
                                    .padding(.leading, 2).padding(.trailing, 8).padding(.vertical, 6)
                            }.buttonStyle(.plain).help("删掉这个选项")
                        }
                        .foregroundStyle(on.contains(x.value) ? Color.black : Color(white: 0.78))
                        .background(on.contains(x.value) ? actPurple : Color(white: 0.17), in: Capsule())
                    }
                    if all.count > 8 {
                        Button { if more { expandedKeys.remove(p.key) } else { expandedKeys.insert(p.key) } } label: {
                            Text(more ? "收起" : "更多 \(all.count - 8)").font(.system(size: FS.button)).foregroundStyle(Color(white: 0.55)).padding(.horizontal, 6).padding(.vertical, 4)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    func combosRow(_ c: ActionCard) -> some View {
        let cs = Array(store.combos(c).prefix(4))
        if !cs.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("常用组合（点一下全部填好）").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(cs) { cb in
                        let same = cb.values.allSatisfy { k, v in
                            guard let p = c.params.first(where: { $0.key == k }) else { return false }
                            let cur = (values[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            return store.isMulti(p) ? Set(ActionStore.splitValues(cur)) == Set(ActionStore.splitValues(v)) : cur == v
                        }
                        Button { for (k, v) in cb.values { values[k] = v } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.stack.3d.up").font(.system(size: FS.iconSmall))
                                Text(cb.text).font(.system(size: FS.button)).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Text(cb.pinned && cb.count == 0 ? "已固定" : "用过 \(cb.count) 次").font(.system(size: FS.small)).foregroundStyle(same ? Color.black.opacity(0.6) : Color(white: 0.45))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(same ? Color.black : Color(white: 0.85))
                            .background(same ? actPurple : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).help(cb.values.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    func confirm(_ c: ActionCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if c.writes {
                HStack(spacing: 6) {
                    Badge(text: "会对外写东西", fg: Color(red: 1, green: 0.78, blue: 0.45), bg: Color(red: 0.30, green: 0.2, blue: 0.08), fs: FS.small)
                    Text("确认后才会执行").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
                }
                if !c.writesNote.isEmpty { Text(c.writesNote).font(.system(size: FS.body)).foregroundStyle(Color(red: 1, green: 0.85, blue: 0.6)).fixedSize(horizontal: false, vertical: true) }
            }
            Text("将要做什么").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5))
            ScrollView {
                Text(store.preview(c, values)).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }.background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
            kvRow("在哪执行", store.resolvedCwd(c, values))
            kvRow(c.isScript ? "方式" : "允许工具", c.isScript ? "直接跑脚本，不经过 AI" : (c.tools.isEmpty ? "无" : c.tools.joined(separator: "、")))
            HStack {
                Spacer()
                if !c.params.isEmpty { actionPill("返回修改") { confirming = false } }
                actionPill("取消") { close() }
                actionPill(c.writes ? "确认执行" : "开始执行", true) { model.detail = "actrun:" + store.run(c, values: values) }
            }
        }
    }
}

// MARK: - 一次执行的详情

struct ActionRunDetail: View {
    var runId: String
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    var body: some View {
        if let r = store.runs.first(where: { $0.id == runId }) {
            ActionSheet(model: model, title: r.cardName, icon: r.icon) {
                HStack(spacing: 8) {
                    actionStatusBadge(r)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let end = r.endedAt ?? ctx.date
                        Text(actTime(r.startedAt) + " · 用时 \(max(0, Int(end.timeIntervalSince(r.startedAt)))) 秒").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
                    }
                }
                if !r.values.isEmpty { kvRow("参数", r.values.sorted { $0.key < $1.key }.map { "\($0.key)=\(String($0.value.prefix(60)))" }.joined(separator: "；")) }
                kvRow("目录", r.cwd)
                Text(r.isRunning ? "还在执行，跑完会弹通知" : "结果").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5))
                ScrollView {
                    Text(r.fullText.isEmpty ? r.summary : r.fullText).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                if r.failed && !r.fullText.isEmpty { Text(r.summary).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer()
                    if r.isRunning { actionPill("停止") { store.stop(r.id) } }
                    else {
                        if r.hasChat {
                            actionPill("继续追问", r.failed || r.status == "needsReply") { model.set(false); store.openChat(r.id) }
                        } else if let c = store.cards.first(where: { $0.id == r.cardId }) {
                            actionPill("重新跑") { model.detail = nil; DispatchQueue.main.async { model.detail = "actform:" + c.id } }
                        }
                        if !r.isDone { actionPill("完成") { store.markDone(r.id); withAnimation { model.detail = nil } } }
                    }
                }
            }
        } else {
            ActionSheet(model: model, title: "记录不在了", icon: "⚠️") { EmptyView() }
        }
    }
}

// MARK: - 固化：改名称和提示词再生成

struct CandidateEditView: View {
    var candId: String
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    @State private var name = ""
    @State private var text = ""
    @State private var writes = true
    @State private var loaded = false
    /// ai / script：主人可以改 AI 的建议
    @State private var mode = "ai"
    /// 另一种方式下的内容，切回去还在
    @State private var alt = ""
    /// 和新建动作同一套判断：查历史 → 让 Kiro 写脚本 → 写不了才交给 AI
    @State private var judging = false
    @State private var judgeStart = Date()
    @State private var judgePhase = GenPhase.history
    @State private var verdict = ""
    @State private var failed = false
    /// 那几段对话里 AI 实际跑过的命令（判断时取一次，手动切到脚本时再用）
    @State private var evidence: String? = nil
    /// 自动写出的脚本带的参数和执行目录
    @State private var scriptParams: [ParamDraft] = []
    @State private var cwd = ""
    /// 调试截图用：不在打开时自动判断
    var noAuto = false

    var body: some View {
        if let c = store.candidates.first(where: { $0.id == candId }) {
            ActionSheet(model: model, title: "固化成动作", icon: c.icon) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("名称").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                        inputBox(TextField("动作名称", text: $name).textFieldStyle(.plain).font(.system(size: FS.body)))
                        HStack(spacing: 8) {
                            Text("执行方式").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                            modeSwitch(mode) { m in
                                guard m != mode else { return }
                                swap(&text, &alt); mode = m
                                if text.isEmpty { text = m == "script" ? c.script : c.prompt }
                                if m == "script" && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { makeScript(c) }
                            }
                        }
                        Text("找流程时 AI 的建议：" + (c.mode == "script" && !c.script.isEmpty ? "直接跑脚本，不经过 AI" : "交给 AI") + (c.why.isEmpty ? "" : "（\(c.why)）"))
                            .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).fixedSize(horizontal: false, vertical: true)
                        judgeLine(c)
                        Text(mode == "script" ? "命令（zsh 直接执行，不经过 AI；参数用 \"$P_参数名\" 引用）" : "提示词（{{参数名}} 是点按钮时才填的地方）")
                            .font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                        TextEditor(text: $text).font(.system(size: FS.body)).scrollContentBackground(.hidden)
                            .padding(6).frame(minHeight: 150).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
                        let ps = shownParams(c)
                        if !ps.isEmpty { kvRow("点击时填", ps.joined(separator: "、")) }
                        if mode == "script" && !cwd.isEmpty { kvRow("执行目录", cwd) }
                        kvRow("允许工具", mode == "script" ? "不用工具，直接跑命令" : (c.tools.isEmpty ? "fs_read、grep、glob" : c.tools.joined(separator: "、")))
                        Toggle(isOn: $writes) {
                            Text("会对外写东西（推送、提缺陷、发消息、改状态）→ 每次先确认").font(.system(size: FS.body))
                        }.toggleStyle(.checkbox)
                        if !c.writesNote.isEmpty { Text("AI 的说明：" + c.writesNote).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)) }
                    }
                }
                HStack {
                    Spacer()
                    actionPill("取消") { withAnimation { model.detail = nil } }
                    actionPill("生成动作", true) {
                        let n = name.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        if mode == "script" {
                            store.solidify(c, name: n, text: text, writes: writes, mode: mode, alt: alt, params: ActionDraft.toParams(scriptDrafts()), cwd: cwd)
                        } else {
                            store.solidify(c, name: n, text: text, writes: writes, mode: mode, alt: alt)
                        }
                        withAnimation { model.detail = nil }
                    }
                }
            }
            .onAppear {
                if !loaded {
                    name = c.title
                    mode = c.mode == "script" && !c.script.isEmpty ? "script" : "ai"
                    text = mode == "script" ? c.script : c.prompt
                    alt = mode == "script" ? c.prompt : c.script
                    writes = c.writes; loaded = true
                    if !noAuto && c.script.isEmpty { judge(c) }
                }
            }
        } else {
            ActionSheet(model: model, title: "候选不在了", icon: "⚠") { EmptyView() }
        }
    }

    /// 脚本里的 $P_xxx 对应的参数（自动写脚本时给了说明和默认值的，用它的）
    func scriptDrafts() -> [ParamDraft] {
        ActionDraft.scriptVars(text).map { k in scriptParams.first { $0.key == k } ?? ParamDraft(key: k, label: k) }
    }

    func shownParams(_ c: ActionCandidate) -> [String] {
        if mode == "script" { return scriptDrafts().map { "\($0.label.isEmpty ? $0.key : $0.label)（\($0.key)\($0.defaultValue.isEmpty ? "" : "，默认 " + $0.defaultValue)）" } }
        return c.params.map { "\($0.label)（\($0.key)）" }
    }

    @ViewBuilder
    func judgeLine(_ c: ActionCandidate) -> some View {
        if judging {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let sec = Int(ctx.date.timeIntervalSince(judgeStart))
                Text((mode == "script" ? "正在生成脚本…" : "正在判断能不能写成脚本…") + (judgePhase == .history
                        ? "先查历史对话和那几段对话里 AI 跑过的命令（只读），已等 \(sec) 秒"
                        : "AI 正在照那几段对话里跑过的命令写脚本（只读，不跑命令、不改东西），已等 \(sec) 秒，最多 3 分钟"))
                    .font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.45)).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            if !verdict.isEmpty {
                Text(verdict).font(.system(size: FS.small))
                    .foregroundStyle(failed ? Color(red: 1, green: 0.6, blue: 0.6) : (mode == "script" ? Color(red: 0.55, green: 0.85, blue: 0.65) : Color(red: 0.78, green: 0.72, blue: 1)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode == "script" {
                HStack(spacing: 8) {
                    actionPill(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "生成脚本" : "重新生成脚本") { makeScript(c) }
                    Text("按这件事和那几段对话自动写，会覆盖下面的命令").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
                }
            }
        }
    }

    func fill(_ g: ActionGenResult) {
        text = g.text; scriptParams = g.params; cwd = g.cwd
        if g.writes { writes = true }
    }

    /// 打开时判断一次：和新建动作同一套
    func judge(_ c: ActionCandidate) {
        judging = true; judgeStart = Date(); judgePhase = .history; failed = false
        Task { @MainActor in
            let (g, ev) = await ActionGen.judgeCandidate(c, phase: { p in await MainActor.run { judgePhase = p } })
            evidence = ev
            judging = false
            guard let g else { verdict = "这次没判断成（AI 没给出结果），先按找流程时的建议；切到「直接跑脚本」会自动写脚本"; return }
            verdict = g.verdict
            if g.mode == "script" {
                if mode != "script" { swap(&text, &alt); mode = "script" }
                fill(g)
            }
        }
    }

    /// 选了「直接跑脚本」：自动写脚本，不让主人自己输命令
    func makeScript(_ c: ActionCandidate) {
        guard !judging else { return }
        judging = true; judgeStart = Date(); judgePhase = .history; failed = false
        Task { @MainActor in
            let ev: String
            if let e = evidence { ev = e } else { ev = await ActionHistory.sessionCommands(sessions: c.sessions, examples: c.examples); evidence = ev }
            let r = await ActionGen.writeScript(ActionGen.candidateAsk(c), evidence: ev, phase: { p in await MainActor.run { judgePhase = p } })
            judging = false
            switch r {
            case .success(let g):
                guard mode == "script" else { return }
                fill(g); verdict = g.verdict
            case .failure(let e):
                failed = true
                verdict = "没生成出脚本：\(e.message)。可以点「重新生成脚本」再试，或切回「交给 AI」。"
            }
        }
    }
}

/// 客户端「助手 → 动作」复用原有动作管理页、参数和执行详情。
struct ActionLibrary: View {
    @StateObject private var model = NotchModel()
    var body: some View {
        ActionsTab(model: model, store: ActionStore.shared)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.08, green: 0.075, blue: 0.11))
            .overlay { PopupDetailLayer(model: model, store: Store.shared) }
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .onAppear { ActionStore.shared.reload() }
    }
}
