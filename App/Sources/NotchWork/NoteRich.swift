import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 备忘正文 = Markdown：文字照写，图片写成 ![](文件名)

enum NoteMD {
    enum Seg { case text(String), image(String) }
    static let re = try! NSRegularExpression(pattern: #"!\[\]\(([^)\s]+)\)"#)
    static func marker(_ name: String) -> String { "![](\(name))" }
    /// 现在保存用的正文格式（见 Note.fmt）
    static let format = 2

    /// 按顺序拆成文字段和图片段。老备忘（正文里没有图片标记、但有图）把图接在最后。
    static func segments(_ text: String, legacy images: [String]?) -> [Seg] {
        let ns = text as NSString
        let ms = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [Seg] = []
        var last = 0
        for m in ms {
            if m.range.location > last { out.append(.text(ns.substring(with: NSRange(location: last, length: m.range.location - last)))) }
            out.append(.image(ns.substring(with: m.range(at: 1))))
            last = m.range.location + m.range.length
        }
        if last < ns.length { out.append(.text(ns.substring(from: last))) }
        if ms.isEmpty { for i in images ?? [] { out.append(.image(i)) } }
        return out
    }
    /// 去掉图片标记后的纯文字
    static func plain(_ text: String) -> String {
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// 列表里的摘要：前两行文字
    static func summary(_ text: String) -> String {
        // 图片标记换成换行再拆行，图片前后的字不会被拼到同一行
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "\n").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.prefix(2).joined(separator: "\n")
    }
    static func imageNames(_ text: String) -> [String] {
        segments(text, legacy: nil).compactMap { if case .image(let n) = $0 { return n } else { return nil } }
    }
    /// 这条备忘用到的所有图片，按出现顺序（老备忘取 images 字段）
    static func allImages(_ n: Note) -> [String] {
        segments(n.text, legacy: n.images).compactMap { if case .image(let x) = $0 { return x } else { return nil } }
    }
}

extension Store {
    @discardableResult
    func addNote(markdown: String, images: [String]) -> String? {
        let t = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !NoteMD.plain(t).isEmpty || !images.isEmpty else { return nil }
        let id = String(UUID().uuidString.prefix(12)).lowercased()
        mutate { d in
            var l = d.notes ?? []
            l.insert(Note(id: id, text: t, createdAt: nowString(), images: images.isEmpty ? nil : images, fmt: NoteMD.format), at: 0)
            d.notes = l
        }
        return id
    }
    /// 编辑后保存：用到的图片以新正文为准，不再引用的图片文件一并删掉
    func updateNote(_ id: String, markdown: String, images: [String], deleteRemoved: Bool = true) {
        let t = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !NoteMD.plain(t).isEmpty || !images.isEmpty else { return }
        // 内容没变（比如只是切走页面、关掉弹窗时的收尾保存）就不写文件：写一次要把整份数据重写、再让所有界面重画
        if let n = notes.first(where: { $0.id == id }), n.text == t, (n.images ?? []) == images, n.fmt == NoteMD.format { return }
        var removed: [String] = []
        mutate { d in
            guard var l = d.notes, let i = l.firstIndex(where: { $0.id == id }) else { return }
            removed = (l[i].images ?? []).filter { !images.contains($0) }
            l[i].text = t
            l[i].images = images.isEmpty ? nil : images
            l[i].fmt = NoteMD.format
            d.notes = l
        }
        if deleteRemoved { NoteImages.delete(removed) }
    }
}

extension NoteImages {
    private static let dcache = NSCache<NSString, NSImage>()
    /// 按显示宽度解码（默认长边 600 像素），不读原图；用过的记在缓存里
    static func display(_ name: String, maxPixel: Int = 600) -> NSImage? {
        let key = "\(name)#\(maxPixel)" as NSString
        if let i = dcache.object(forKey: key) { return i }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path(name)) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        else { return nil }
        let i = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        dcache.setObject(i, forKey: key)
        return i
    }
    /// 内存里的位图缩到长边不超过 maxPixel
    static func downscale(_ cg: CGImage, maxPixel: Int) -> CGImage {
        let m = max(cg.width, cg.height)
        guard m > maxPixel else { return cg }
        let s = Double(maxPixel) / Double(m)
        let nw = max(1, Int(Double(cg.width) * s)), nh = max(1, Int(Double(cg.height) * s))
        guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? cg
    }
}

// MARK: - 编辑框里的图片附件

/// 图片文件在后台保存，保存完才有文件名
final class ImageToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _name: String?
    let group = DispatchGroup()
    var name: String? { lock.lock(); defer { lock.unlock() }; return _name }
    func set(_ n: String?) { lock.lock(); _name = n; lock.unlock() }
}

final class NoteAttachment: NSTextAttachment {
    var token: ImageToken?
    var fileName: String?
}

private enum Part { case text(String), file(String), token(ImageToken) }

@MainActor
final class RichEditorController: ObservableObject {
    weak var tv: NoteTextView?
    var dark = true
    init(dark: Bool = true) { self.dark = dark }
    var onSubmit: () -> Void = {}
    var wholeNoteQuote: (() -> ChatQuote)?
    /// 内容有变动（打字、插图、删图）时调用，用来触发自动保存
    var onChange: () -> Void = {}
    @Published var isBlank = true
    @Published var height: CGFloat = 30
    @Published var focused = false
    /// 编辑框里图片显示的最大高度（只影响显示，存的是原图）
    var imageMaxHeight: CGFloat = 240
    /// 这次编辑里新存下来的图片，没被正文用上的要删掉
    private var created: [ImageToken] = []

    /// 弹窗里的编辑框 14（FS.body），客户端里仍是 13
    var font: NSFont { .systemFont(ofSize: dark ? FS.body : cz(13)) }
    var textColor: NSColor { dark ? .white : .labelColor }
    var attrs: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: textColor] }

    func focus() { DispatchQueue.main.async { [weak self] in if let t = self?.tv { t.window?.makeFirstResponder(t) } } }

    private func maxImageSize() -> CGSize {
        let w = (tv?.bounds.width ?? 0) - 24
        return CGSize(width: w > 120 ? w : 340, height: imageMaxHeight)
    }

    private func attachment(_ cg: CGImage) -> NoteAttachment {
        let m = maxImageSize()
        let pw = CGFloat(cg.width), ph = CGFloat(cg.height)
        let s = min(1, m.width / pw, m.height / ph)
        let a = NoteAttachment()
        a.image = NSImage(cgImage: cg, size: NSSize(width: pw * s, height: ph * s))
        a.bounds = CGRect(x: 0, y: -2, width: pw * s, height: ph * s)
        return a
    }
    private func insertAtCursor(_ a: NoteAttachment) {
        guard let tv else { return }
        let s = NSMutableAttributedString(attachment: a)
        s.addAttributes(attrs, range: NSRange(location: 0, length: s.length))
        let r = tv.selectedRange()
        if tv.shouldChangeText(in: r, replacementString: nil) {
            tv.textStorage?.replaceCharacters(in: r, with: s)
            tv.setSelectedRange(NSRange(location: r.location + 1, length: 0))
            tv.didChangeText()
        }
        tv.typingAttributes = attrs
    }

    /// 粘贴 / 拖入的图片：马上按编辑框宽度缩小显示，原图在后台存文件
    func insert(_ imgs: [NSImage]) {
        let m = maxImageSize()
        for img in imgs {
            guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let tok = ImageToken()
            tok.group.enter()
            created.append(tok)
            DispatchQueue.global(qos: .utility).async { tok.set(NoteImages.save(cg: cg)); tok.group.leave() }
            let a = attachment(NoteImages.downscale(cg, maxPixel: Int(m.width * 2)))
            a.token = tok
            insertAtCursor(a)
        }
    }
    /// 选图 / 拖文件：只解码出小图来显示，原文件在后台读了再存
    func insert(urls: [URL]) {
        let m = maxImageSize()
        for u in urls {
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: Int(m.width * 2),
                                                                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
            else { continue }
            let tok = ImageToken()
            tok.group.enter()
            created.append(tok)
            DispatchQueue.global(qos: .utility).async {
                if let img = NSImage(contentsOf: u) { tok.set(NoteImages.save(img)) }
                tok.group.leave()
            }
            let a = attachment(cg)
            a.token = tok
            insertAtCursor(a)
        }
    }

    func clear() { tv?.textStorage?.setAttributedString(NSAttributedString()); tv?.typingAttributes = attrs; refresh() }

    /// 把已有的 Markdown 正文放进编辑框（编辑旧备忘）
    func load(_ md: String, legacy: [String]?, fmt: Int? = nil) {
        guard let tv else { return }
        let out = NSMutableAttributedString()
        let m = maxImageSize()
        let segs = NoteMD.segments(md, legacy: legacy)
        for (i, seg) in segs.enumerated() {
            switch seg {
            case .text(var t):
                // 保存时图片前后各补了一个换行，载入时对称地去掉，这样删图不会留空行
                // 新格式：保存时图片前后各固定补了一个换行，这里对称地各去掉一个。
                // 旧格式分不清哪个是补的、哪个是你按的，按你按的处理，宁可图片独占一行，也不吃掉换行。
                if fmt == NoteMD.format {
                    if i > 0, case .image = segs[i - 1], t.hasPrefix("\n") { t.removeFirst() }
                    if i + 1 < segs.count, case .image = segs[i + 1], t.hasSuffix("\n") { t.removeLast() }
                } else if i > 0, i + 1 < segs.count, case .image = segs[i - 1], case .image = segs[i + 1], t == "\n" {
                    t = ""   // 旧格式里两张图之间那一个换行是补的分隔
                }
                out.append(NSAttributedString(string: t, attributes: attrs))
            case .image(let n):
                // 老备忘的图是接在末尾的，另起一行放
                if NoteMD.imageNames(md).isEmpty, out.length > 0, !out.string.hasSuffix("\n") { out.append(NSAttributedString(string: "\n", attributes: attrs)) }
                if let img = NoteImages.display(n, maxPixel: Int(m.width * 2)), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let a = attachment(cg); a.fileName = n
                    let s = NSMutableAttributedString(attachment: a)
                    s.addAttributes(attrs, range: NSRange(location: 0, length: s.length))
                    out.append(s)
                } else { out.append(NSAttributedString(string: "（图片找不到了）", attributes: attrs)) }
            }
        }
        tv.textStorage?.setAttributedString(out)
        tv.typingAttributes = attrs
        tv.setSelectedRange(NSRange(location: out.length, length: 0))
        refresh()
    }

    /// 编辑框此刻是不是空的（isBlank 要等下一轮才更新，这个马上读）
    var blankNow: Bool {
        let s = tv?.textStorage?.string ?? ""
        return !s.contains("\u{FFFC}") && s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refresh() {
        guard let tv, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        lm.ensureLayout(for: tc)
        let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
        let s = tv.textStorage?.string ?? ""
        var blank = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))).isEmpty
        if blank, s.contains("\u{FFFC}") { blank = false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if abs(self.height - h) > 0.5 { self.height = h }
            if self.isBlank != blank { self.isBlank = blank }
        }
    }

    private func parts() -> [Part] {
        guard let s = tv?.textStorage else { return [] }
        let str = s.string as NSString
        var out: [Part] = []
        var buf = ""
        for i in 0..<str.length {
            if str.character(at: i) == 0xFFFC, let a = s.attribute(.attachment, at: i, effectiveRange: nil) as? NoteAttachment {
                if !buf.isEmpty { out.append(.text(buf)); buf = "" }
                if let f = a.fileName { out.append(.file(f)) } else if let t = a.token { out.append(.token(t)) }
            } else {
                buf += str.substring(with: NSRange(location: i, length: 1))
            }
        }
        if !buf.isEmpty { out.append(.text(buf)) }
        return out
    }

    /// 转成 Markdown：先在后台等图片存完，再回到主线程交结果。不挡打字。
    func export(_ done: @escaping (String, [String]) -> Void) {
        let ps = parts()
        DispatchQueue.global(qos: .userInitiated).async {
            // 图片标记前后各固定补一个换行当分隔，不管旁边原来有没有换行；载入时前后各去掉一个（见 load）。
            // 以前是「旁边没有换行才补」，载入却总去掉一个，于是你在图片前后按的回车被吃掉了。
            var out = "", used: [String] = [], needNL = false
            for p in ps {
                switch p {
                case .text(var t):
                    // 统一成 \n：Ctrl+回车 插的是行分隔符，粘贴来的可能带 \r
                    t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                        .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
                    guard !t.isEmpty else { continue }
                    if needNL { out += "\n" }
                    needNL = false
                    out += t
                case .file, .token:
                    var name: String?
                    if case .file(let f) = p { name = f }
                    if case .token(let t) = p { t.group.wait(); name = t.name }
                    guard let n = name else { continue }
                    if needNL { out += "\n" }
                    if !out.isEmpty { out += "\n" }
                    out += NoteMD.marker(n)
                    used.append(n)
                    needNL = true
                }
            }
            let text = out.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { done(text, used) }
        }
    }

    /// 保存或放弃之后：这次新存的图片里没被正文用上的，删掉
    func cleanup(keeping used: [String]) {
        let toks = created
        created = []
        DispatchQueue.global(qos: .utility).async {
            var names: [String] = []
            for t in toks { t.group.wait(); if let n = t.name, !used.contains(n) { names.append(n) } }
            NoteImages.delete(names)
        }
    }
}

// MARK: - 多行编辑框（NSTextView）

final class NoteTextView: NSTextView {
    weak var controller: RichEditorController?

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let r = super.becomeFirstResponder()
        if r { DispatchQueue.main.async { [weak self] in self?.controller?.focused = true } }
        return r
    }
    override func resignFirstResponder() -> Bool {
        let r = super.resignFirstResponder()
        if r { DispatchQueue.main.async { [weak self] in self?.controller?.focused = false } }
        return r
    }

    // 弹窗里没有系统菜单，⌘V 这些快捷键要自己接
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: e) }
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if f == .command, e.keyCode == 36 || e.keyCode == 76 {
            MainActor.assumeIsolated { controller?.onSubmit() }
            return true
        }
        if f == .command {
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "v": paste(nil); return true
            case "c": copy(nil); return true
            case "x": cut(nil); return true
            case "a": selectAll(nil); return true
            case "z": undoManager?.undo(); return true
            default: break
            }
        }
        if f == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "z" { undoManager?.redo(); return true }
        return super.performKeyEquivalent(with: e)
    }

    /// 有选区就只引用选区，客户端还允许直接引用整条备忘。
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = super.menu(for: event) ?? NSMenu()
        guard (window is FloatPanel && selectedRange().length > 0) || (window is ClientNSWindow && !string.isEmpty) else { return m }
        let it = NSMenuItem(title: "引用到对话", action: #selector(quoteSelection), keyEquivalent: "")
        it.target = self
        m.insertItem(it, at: 0)
        m.insertItem(.separator(), at: 1)
        return m
    }
    @objc private func quoteSelection() {
        if selectedRange().length == 0, let q = controller?.wholeNoteQuote?() {
            QuoteStore.client.add(q)
            return
        }
        let t = (string as NSString).substring(with: selectedRange()).replacingOccurrences(of: "\u{FFFC}", with: "")
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        MainActor.assumeIsolated { (window is ClientNSWindow ? QuoteStore.client : QuoteStore.shared).add(.selection(t, from: "备忘")) }
    }

    override func paste(_ sender: Any?) {
        let imgs = NoteImages.fromPasteboard()
        if imgs.isEmpty { pasteAsPlainText(sender) }
        else { MainActor.assumeIsolated { controller?.insert(imgs) } }
    }

    // 拖进来：图片插在落点位置
    private func dragImages(_ s: NSDraggingInfo) -> [NSImage] {
        let pb = s.draggingPasteboard
        // 文字拖动（本框里挪文字）不拦
        return NoteImages.fromPasteboard(pb)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragImages(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragImages(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let imgs = dragImages(sender)
        if imgs.isEmpty { return super.performDragOperation(sender) }
        let p = convert(sender.draggingLocation, from: nil)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: p), length: 0))
        MainActor.assumeIsolated { controller?.insert(imgs) }
        return true
    }
}

struct RichTextRepresentable: NSViewRepresentable {
    @ObservedObject var c: RichEditorController

    func makeCoordinator() -> Coord { Coord(c) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        let tv = NoteTextView(usingTextLayoutManager: false)
        tv.controller = c
        tv.delegate = context.coordinator
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 10, height: 7)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.font = c.font
        tv.textColor = c.textColor
        tv.insertionPointColor = c.textColor
        tv.typingAttributes = c.attrs
        tv.registerForDraggedTypes([.fileURL, .tiff, .png] + tv.registeredDraggedTypes)
        sv.documentView = tv
        c.tv = tv
        DispatchQueue.main.async { c.refresh() }
        return sv
    }
    func updateNSView(_ sv: NSScrollView, context: Context) {
        if c.tv !== sv.documentView { c.tv = sv.documentView as? NoteTextView }
        // 文字少时，编辑区也撑满可见高度，点空白处能把光标放进去
        if let tv = sv.documentView as? NSTextView, abs(tv.minSize.height - sv.contentSize.height) > 0.5 {
            tv.minSize = NSSize(width: 0, height: sv.contentSize.height)
        }
    }

    @MainActor
    final class Coord: NSObject, NSTextViewDelegate {
        let c: RichEditorController
        init(_ c: RichEditorController) { self.c = c }
        func textDidChange(_ n: Notification) { c.refresh(); c.onChange() }
    }
}

struct RichNoteEditor: View {
    @ObservedObject var c: RichEditorController
    var placeholder: String
    var maxHeight: CGFloat = 150
    var minHeight: CGFloat = 32

    var body: some View {
        ZStack(alignment: .topLeading) {
            RichTextRepresentable(c: c)
            if c.isBlank {
                Text(placeholder).font(.system(size: c.dark ? FS.body : 13)).foregroundStyle(Color(white: c.dark ? 0.5 : 0.55))
                    .padding(.horizontal, 10).padding(.vertical, 7).allowsHitTesting(false)
            }
        }
        .frame(height: min(max(c.height, minHeight), maxHeight))
    }
}

// MARK: - 自动保存：内容一变，停 0.5 秒写盘；关掉时立刻再存一次

@MainActor
final class NoteAutosaver: ObservableObject {
    let store: Store
    let c: RichEditorController
    /// 这条备忘的编号；新建时一开始为空，第一次有内容才建
    @Published private(set) var noteID: String?
    /// 是本次新建出来的（关闭时内容为空就不留）
    private var created = false
    private var dead = false
    private var timer: DispatchWorkItem?
    private var seq = 0, applied = 0
    /// 这次编辑中出现过的所有图片，关闭时没用上的统一清理（中途不删，免得撤销找不回）
    private var known: Set<String> = []
    private var lastUsed: [String] = []
    @Published var status = ""
    var onCreated: (String) -> Void = { _ in }
    /// 停手多久写盘：弹窗里 0.5 秒，备忘页签顶上的直接输入框 1 秒
    var delay: Double = 0.5

    init(store: Store, c: RichEditorController) { self.store = store; self.c = c }

    func attach(_ id: String?) {
        noteID = id
        if let id, let n = store.notes.first(where: { $0.id == id }) {
            known = Set(NoteMD.allImages(n)); lastUsed = Array(known)
        }
        c.onChange = { [weak self] in self?.schedule() }
    }
    func schedule() {
        guard !dead else { return }
        status = ""
        timer?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
    func flush(final: Bool = false) {
        timer?.cancel(); timer = nil
        guard !dead else { return }
        seq += 1
        let my = seq
        c.export { [self] text, images in
            guard my >= applied else { return }
            applied = my
            apply(text, images, final: final)
        }
    }
    private func apply(_ text: String, _ images: [String], final: Bool) {
        let blank = NoteMD.plain(text).isEmpty && images.isEmpty
        known.formUnion(images)
        if !blank { lastUsed = images }
        if let id = noteID {
            if !blank { store.updateNote(id, markdown: text, images: images, deleteRemoved: false); status = "已保存" }
            else if created && final { store.deleteNote(id); noteID = nil; lastUsed = [] }
        } else if !blank, let id = store.addNote(markdown: text, images: images) {
            noteID = id; created = true; status = "已保存"; onCreated(id)
        }
        if final { finish() }
    }
    /// 关闭后：这条备忘没用上的图片文件清掉
    private func finish() {
        NoteImages.delete(known.filter { !lastUsed.contains($0) })
        c.cleanup(keeping: lastUsed)
        dead = true
    }
    /// 关弹窗、按 Esc、切走：立刻存一次并收尾
    func close() { guard !dead else { return }; flush(final: true) }
    /// 删除这条备忘：不再保存
    func deleteNote() {
        timer?.cancel(); dead = true
        if let id = noteID { store.deleteNote(id) }
        NoteImages.delete(Array(known))
        c.cleanup(keeping: [])
    }
}
