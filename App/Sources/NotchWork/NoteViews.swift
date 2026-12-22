import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 拿到 SwiftUI 视图所在的窗口
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { let v = NSView(); DispatchQueue.main.async { onWindow(v.window) }; return v }
    func updateNSView(_ v: NSView, context: Context) { DispatchQueue.main.async { onWindow(v.window) } }
}

private let accent = Color(red: 0.49, green: 0.36, blue: 0.96)

// MARK: - 备忘里的图片缩略图，点一下看大图
// 弹窗里传 onOpen，大图就在弹窗里显示；客户端不传，仍用「预览」打开

struct NoteThumbs: View {
    var names: [String]
    var size: CGFloat = 56
    var onOpen: ((String) -> Void)? = nil
    var body: some View {
        if !names.isEmpty {
            HStack(spacing: 6) {
                ForEach(names, id: \.self) { n in
                    Button { if let f = onOpen { f(n) } else { NoteImages.open(n) } } label: {
                        Group {
                            if let t = NoteImages.thumb(n) { Image(nsImage: t).resizable().scaledToFill() }
                            else { Color.gray.opacity(0.2).overlay(Image(systemName: "photo").foregroundStyle(.secondary)) }
                        }
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.08)))
                    }.buttonStyle(.plain).help("看大图")
                }
            }
        }
    }
}

// MARK: - 弹窗里的备忘列表

struct NoteList: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    /// 顶上输入框正在写的那条：写完（开始新的一条、切走、关弹窗）之前不在列表里重复显示
    @State private var editingID: String?
    @State private var gen = 0

    var body: some View {
        let all = store.notes
        let l = all.filter { $0.id != editingID }
        VStack(alignment: .leading, spacing: 10) {
            QuickNoteBox(model: model, store: store, gen: gen,
                         onCreated: { g, id in if g == gen { editingID = id } },
                         onFinish: { editingID = nil; gen += 1 })
                .id(gen)
            Text("共 \(all.count) 条，新的在上面").font(.system(size: FS.small)).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if all.isEmpty { Text("还没有备忘").font(.system(size: FS.body)).foregroundStyle(.secondary).padding(.top, 4) }
                    ForEach(l) { n in NoteRow(n: n, model: model, store: store) }
                }
            }
        }
    }
}

/// 备忘页签顶上的直接输入框：切到备忘页签就有光标，直接打字、⌘V 粘图（图文穿插，存法和弹窗编辑一样）。
/// 开始输入就新建一条，停手 1 秒自动保存；⌘↩ 或点「新的一条」收下这条、清空输入框；
/// 切走页签、关弹窗时也会存好并清空。空的不留。
struct QuickNoteBox: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    var gen: Int
    var onCreated: (Int, String) -> Void
    var onFinish: () -> Void
    @StateObject private var c: RichEditorController
    @StateObject private var saver: NoteAutosaver
    /// 调试用：屏幕外核对时拿到编辑框
    static var probe: ((RichEditorController) -> Void)?

    init(model: NotchModel, store: Store, gen: Int, onCreated: @escaping (Int, String) -> Void, onFinish: @escaping () -> Void) {
        self.model = model; self.store = store; self.gen = gen; self.onCreated = onCreated; self.onFinish = onFinish
        let ctl = RichEditorController(dark: true)
        ctl.imageMaxHeight = 120   // 输入框小，图显示小一点，点开备忘看大的
        _c = StateObject(wrappedValue: ctl)
        let sv = NoteAutosaver(store: store, c: ctl)
        sv.delay = 1.0
        _saver = StateObject(wrappedValue: sv)
    }

    /// 收下这条，换一个空输入框
    func finish() {
        guard !c.blankNow || saver.noteID != nil else { c.focus(); return }
        saver.close()
        onFinish()
    }
    func grabFocus() {
        guard model.panelOpen, model.tab == 1, model.detail == nil else { return }
        model.onWantKey()
        c.focus()
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            RichNoteEditor(c: c, placeholder: "直接输入，⌘V 可粘贴图片，停手自动保存；⌘↩ 开始新的一条", maxHeight: 220, minHeight: 40)
                .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(c.focused ? accent.opacity(0.7) : Color.white.opacity(0.08)))
            VStack(alignment: .trailing, spacing: 4) {
                if !saver.status.isEmpty { Text(saver.status).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)) }
                Button { finish() } label: {
                    Text("新的一条").font(.system(size: FS.button))
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .foregroundStyle(c.isBlank ? Color(white: 0.45) : .white)
                        .background(c.isBlank ? Color(white: 0.18) : accent, in: Capsule())
                }.buttonStyle(.plain).disabled(c.isBlank).help("收下这条，清空输入框（⌘↩）")
            }.fixedSize()
        }
        .onAppear {
            let g = gen
            saver.attach(nil)
            saver.onCreated = { id in onCreated(g, id) }
            c.onSubmit = { finish() }
            QuickNoteBox.probe?(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { grabFocus() }
        }
        .onDisappear { saver.close() }
        .onChange(of: model.panelOpen) { _, on in
            if on { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { grabFocus() } }
            else if !c.blankNow || saver.noteID != nil { finish() }
        }
        .onChange(of: model.detail) { _, d in if d == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { grabFocus() } } }
    }
}

/// 列表只显示摘要：前两行文字（去掉图片标记）和最多一张小缩略图。点一下弹出详情。
/// 整行做成按钮：浮动弹窗第一次被点时，普通点按手势会漏掉这一下，按钮不会。
struct NoteRow: View {
    var n: Note
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @State private var hover = false

    var body: some View {
        let summary = NoteMD.summary(n.text)
        let imgs = NoteMD.allImages(n)
        return HStack(alignment: .top, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = n.id } } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        if summary.isEmpty {
                            Text("（只有图片）").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.5))
                        } else {
                            Text(summary).font(.system(size: FS.body)).lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    if let f = imgs.first {
                        ZStack(alignment: .bottomTrailing) {
                            Group {
                                if let t = NoteImages.thumb(f) { Image(nsImage: t).resizable().scaledToFill() }
                                else { Color.gray.opacity(0.2).overlay(Image(systemName: "photo").foregroundStyle(.secondary)) }
                            }
                            .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
                            if imgs.count > 1 {
                                Text("\(imgs.count)").font(.system(size: 11, weight: .semibold)).padding(.horizontal, 4)
                                    .background(.black.opacity(0.7), in: Capsule()).offset(x: 2, y: 2)
                            }
                        }
                    }
                }
                .padding(.vertical, 10).padding(.leading, 12)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help("点一下看全文")
            HStack(spacing: 10) {
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(NoteMD.plain(n.text), forType: .string)
                } label: { Image(systemName: "doc.on.doc").font(.system(size: FS.icon)).foregroundStyle(Color(white: 0.55)) }
                    .buttonStyle(.plain).help("复制文字")
                Button { store.deleteNote(n.id) } label: {
                    Image(systemName: "trash").font(.system(size: FS.icon)).foregroundStyle(Color(white: 0.55))
                }.buttonStyle(.plain).help("删掉")
            }.opacity(hover ? 1 : 0).padding(.top, 12).padding(.trailing, 12)
        }
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .quoteMenu { [n] in .note(n) }
        .onHover { hover = $0 }
    }
}

// MARK: - 图文混排显示全文（弹窗、客户端共用）

struct NoteContent: View {
    var n: Note
    var onOpen: (String) -> Void

    var body: some View {
        let segs = NoteMD.segments(n.text, legacy: n.images)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segs.enumerated()), id: \.offset) { _, s in
                switch s {
                case .text(let t):
                    let tt = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tt.isEmpty { Text(tt).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading) }
                case .image(let name):
                    Button { onOpen(name) } label: { NoteImageView(name: name) }
                        .buttonStyle(.plain).help("看大图")
                }
            }
        }
    }
}

/// 按显示宽度解码（长边 600 像素），不读原图；在后台解码
struct NoteImageView: View {
    var name: String
    @State private var img: NSImage?
    @State private var missing = false
    var body: some View {
        Group {
            if let img {
                Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth: img.size.width, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if missing {
                Text("（这张图找不到了）").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Color.gray.opacity(0.15).frame(height: 80).clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: name) {
            let n = name
            let r = await Task.detached(priority: .userInitiated) { NoteImages.display(n, maxPixel: 600) }.value
            if let r { img = r } else { missing = true }
        }
    }
}

// MARK: - 详情弹窗：盖在面板上，打开就是编辑状态，改了自动保存
// id 为 NoteDetail.newID 表示新建：打字后才真正记下一条，关的时候还是空的就不留

struct NoteDetail: View {
    static let newID = "note:new"
    var id: String
    @ObservedObject var model: NotchModel
    @ObservedObject var store: Store
    @StateObject private var c = RichEditorController(dark: true)
    @StateObject private var saver: NoteAutosaver
    @State private var confirmDel = false
    var probe: ((RichEditorController, NoteAutosaver) -> Void)? = nil

    init(id: String, model: NotchModel, store: Store, probe: ((RichEditorController, NoteAutosaver) -> Void)? = nil) {
        self.id = id; self.model = model; self.store = store; self.probe = probe
        let ctl = RichEditorController(dark: true)
        _c = StateObject(wrappedValue: ctl)
        _saver = StateObject(wrappedValue: NoteAutosaver(store: store, c: ctl))
    }

    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()
    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    func tool(_ icon: String, _ text: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 4) { Image(systemName: icon).font(.system(size: FS.button)); Text(text).font(.system(size: FS.button)) }
                .padding(.horizontal, 11).padding(.vertical, 5)
                .foregroundStyle(Color(white: 0.85)).background(Color(white: 0.2), in: Capsule())
        }.buttonStyle(.plain)
    }

    var body: some View {
        let isNew = id == NoteDetail.newID
        let n = store.notes.first(where: { $0.id == (saver.noteID ?? (isNew ? "" : id)) })
        let created = saver.status
        return ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }
                .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(n.map { "记于 " + store.noteAgo($0) + (parseDate($0.createdAt).map { " · " + NoteDetail.fmt.string(from: $0) } ?? "") } ?? "新备忘")
                        .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(1)
                    if !created.isEmpty { Text(created).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.4)) }
                    Spacer()
                    tool("doc.on.doc", "复制") {
                        c.export { t, _ in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(NoteMD.plain(t), forType: .string) }
                    }
                    tool("trash", confirmDel ? "再点一下删除" : "删除") {
                        if confirmDel { saver.deleteNote(); close() } else { confirmDel = true }
                    }
                    tool("xmark", "关闭") { close() }.help("关闭（Esc）")
                }
                RichNoteEditor(c: c, placeholder: "写点什么…（⌘V 粘贴、拖入图片都插在光标处，自动保存）", maxHeight: 650, minHeight: 540)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
            .padding(14).padding(.top, 4)
            .foregroundStyle(.white)
        }
        .onAppear {
            saver.attach(isNew ? nil : id)
            probe?(c, saver)
            // 等编辑框排好版，再把已有内容放进去
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if let n { c.load(n.text, legacy: n.images, fmt: n.fmt) }
                c.focus()
            }
        }
        .onDisappear { saver.close() }
        .transition(.opacity)
    }
}

// MARK: - 客户端里的备忘卡片：一直是编辑状态，改了自动保存
// noteID 为空表示新建的空白卡，打字后才真正记下一条

private extension NoteAutosaver {
    func currentQuote() -> ChatQuote {
        let text = (c.tv?.string ?? "").replacingOccurrences(of: "\u{FFFC}", with: "")
        if let id = noteID, var n = store.notes.first(where: { $0.id == id }) {
            if !text.isEmpty { n.text = text }
            return .note(n)
        }
        return ChatQuote(key: "draft:" + text, kind: "备忘", title: "新备忘", body: ChatQuote.clip(text, 1500))
    }
}

struct ClientNoteCard: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var noteID: String?
    @ObservedObject var store: Store
    var onCreated: (String) -> Void = { _ in }
    var onClose: (() -> Void)? = nil
    @StateObject private var c: RichEditorController
    @StateObject private var saver: NoteAutosaver

    init(noteID: String?, store: Store, onCreated: @escaping (String) -> Void = { _ in }, onClose: (() -> Void)? = nil) {
        self.noteID = noteID; self.store = store; self.onCreated = onCreated; self.onClose = onClose
        let ctl = RichEditorController(dark: false)
        _c = StateObject(wrappedValue: ctl)
        _saver = StateObject(wrappedValue: NoteAutosaver(store: store, c: ctl))
    }

    var body: some View {
        let n = noteID.flatMap { id in store.notes.first { $0.id == id } }
        HStack(alignment: .top, spacing: cz(10)) {
            VStack(alignment: .leading, spacing: cz(6)) {
                RichNoteEditor(c: c, placeholder: "写点什么…（⌘V 粘贴、拖入图片都插在光标处，自动保存）", maxHeight: cz(360), minHeight: cz(60))
                    .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: cz(8)))
                HStack(spacing: cz(8)) {
                    Text(n.map { store.noteAgo($0) } ?? "新备忘").font(UI.caption).foregroundStyle(.secondary)
                    if !saver.status.isEmpty { Text(saver.status).font(UI.caption).foregroundStyle(.tertiary) }
                }
            }
            VStack(spacing: cz(6)) {
                Button("复制") { c.export { t, _ in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(NoteMD.plain(t), forType: .string) } }
                if let onClose { Button("完成") { saver.close(); onClose() } }
                else { Button("删") { saver.deleteNote(); if let id = noteID { store.deleteNote(id) } } }
            }
        }
        .uiCard()
        .quoteMenu { saver.currentQuote() }
        .onAppear {
            saver.attach(noteID)
            c.wholeNoteQuote = { [weak saver] in saver?.currentQuote() ?? ChatQuote(key: "empty", kind: "备忘", title: "新备忘") }
            saver.onCreated = onCreated
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if let n { c.load(n.text, legacy: n.images, fmt: n.fmt) }
                if noteID == nil { c.focus() }
            }
        }
        .onDisappear { saver.close() }
    }
}
