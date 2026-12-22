import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 回复框：能复制粘贴、能贴图、能拖文件
// 桌宠是没有菜单栏的后台应用，浮动面板里 ⌘V ⌘C ⌘X ⌘A ⌘Z 没有菜单替它们接，
// 所以回复框用自己的 NSTextView，在 performKeyEquivalent 里把这些快捷键接上（和备忘编辑框一个做法）。

/// 回复里带的一个文件（图片或别的文件）
struct ReplyAttachment: Identifiable, Equatable {
    var id = UUID()
    var url: URL
    /// 是桌宠自己存的临时图片（粘贴来的）；删掉附件时一并删文件。拖进来的文件是原文件，不删
    var temp: Bool
    var thumb: NSImage?
    var isImage: Bool
    var name: String { url.lastPathComponent }
    static func == (a: ReplyAttachment, b: ReplyAttachment) -> Bool { a.id == b.id }
}

enum ReplyFiles {
    /// 粘贴来的图片存这里；7 天前的下次启动时清掉
    static var dir: String { (Paths.home as NSString).appendingPathComponent("reply-images") }

    static func cleanOld() {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let p = (dir as NSString).appendingPathComponent(f)
                if let m = (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date) ?? nil, Date().timeIntervalSince(m) > 7 * 86400 {
                    try? fm.removeItem(atPath: p)
                }
            }
        }
    }

    static func thumb(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 160,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension) else { return false }
        return t.conforms(to: .image)
    }

    static func attachment(file url: URL) -> ReplyAttachment {
        let img = isImageFile(url)
        return ReplyAttachment(url: url, temp: false, thumb: img ? thumb(url) : nil, isImage: img)
    }

    /// 把位图存成临时 PNG
    static func attachment(image: NSImage) -> ReplyAttachment? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let path = (dir as NSString).appendingPathComponent("粘贴-\(f.string(from: Date()))-\(UUID().uuidString.prefix(4).lowercased()).png")
        guard FileManager.default.createFile(atPath: path, contents: data) else { return nil }
        let url = URL(fileURLWithPath: path)
        return ReplyAttachment(url: url, temp: true, thumb: thumb(url), isImage: true)
    }

    /// 从剪贴板 / 拖放板里取附件：先看文件，再看图片。只有文字时返回空，让输入框照常粘贴文字
    static func read(_ pb: NSPasteboard) -> [ReplyAttachment] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map { attachment(file: $0) }
        }
        // 同时有文字和图片时：文字只是一条网址（网页里复制图片常见）就当图片；否则是复制文字，照常粘贴文字
        if let str = pb.string(forType: .string) {
            let t = str.trimmingCharacters(in: .whitespacesAndNewlines)
            let isURL = !t.contains("\n") && (t.hasPrefix("http://") || t.hasPrefix("https://"))
            if !isURL { return [] }
        }
        let imgs = (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage]) ?? []
        return imgs.compactMap { attachment(image: $0) }
    }

    static func remove(_ a: ReplyAttachment) { if a.temp { try? FileManager.default.removeItem(at: a.url) } }

    /// 把附件路径写进要发出去的话里
    static func compose(_ text: String, files: [URL], forOrca: Bool) -> String {
        guard !files.isEmpty else { return text }
        let list = files.map { "- " + $0.path }.joined(separator: "\n")
        let head = forOrca
            ? "（桌宠附件：Orca 的发送命令不能直接带附件，文件已存在本机，请按下面的路径用读文件的工具查看）"
            : "（附件：我附上了 \(files.count) 个文件，请用读文件的工具按下面的路径查看，图片也能读）"
        return text + "\n\n" + head + "\n" + list
    }
}

final class ReplyNSTextView: NSTextView {
    var onSubmit: () -> Void = {}
    var onAttach: ([ReplyAttachment]) -> Void = { _ in }
    /// 按 Esc：有就交给它（悬浮引用框用来收起）
    var onCancel: (() -> Void)? = nil
    var onNavigate: ((Int) -> Void)? = nil

    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let f = onCancel { f() } else { super.cancelOperation(sender) }
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: e) }
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if f == .command, e.keyCode == 36 || e.keyCode == 76 { onSubmit(); return true }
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

    /// 回车发送，Shift+回车换行（输入法正在选字时不拦）
    override func keyDown(with e: NSEvent) {
        if !hasMarkedText(), let move = onNavigate, [125, 126].contains(e.keyCode),
           e.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty {
            move(e.keyCode == 125 ? 1 : -1); return
        }
        if !hasMarkedText(), e.keyCode == 36 || e.keyCode == 76 {
            let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if f.isEmpty { onSubmit(); return }
            if f == .shift { insertNewlineIgnoringFieldEditor(nil); return }
        }
        super.keyDown(with: e)
    }

    override func paste(_ sender: Any?) {
        let a = ReplyFiles.read(.general)
        if a.isEmpty { pasteAsPlainText(sender) } else { onAttach(a) }
    }

    // 拖文件 / 图片进来；框里自己挪文字不拦
    private func hasFiles(_ s: NSDraggingInfo) -> Bool {
        let pb = s.draggingPasteboard
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        return pb.availableType(from: [.string]) == nil && pb.canReadObject(forClasses: [NSImage.self])
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { hasFiles(s) ? .copy : super.draggingEntered(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { hasFiles(s) ? .copy : super.draggingUpdated(s) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard hasFiles(s) else { return super.performDragOperation(s) }
        let a = ReplyFiles.read(s.draggingPasteboard)
        if a.isEmpty { return super.performDragOperation(s) }
        onAttach(a); return true
    }
}

struct ReplyTextField: NSViewRepresentable {
    @Binding var text: String
    var dark: Bool
    var onSubmit: () -> Void
    var onAttach: ([ReplyAttachment]) -> Void
    var onCancel: (() -> Void)? = nil
    var onNavigate: ((Int) -> Void)? = nil
    /// 变了就重新拿光标（悬浮引用框里每加一条引用）
    var focusTick: Int = 0
    var autofocus = true
    var editorID: String? = nil
    var verticalInset: CGFloat = 6

    func makeCoordinator() -> Coord { Coord(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        let tv = ReplyNSTextView(usingTextLayoutManager: false)
        if let editorID { tv.identifier = NSUserInterfaceItemIdentifier(editorID) }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 6, height: verticalInset)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        let color: NSColor = dark ? NSColor(white: 0.92, alpha: 1) : .labelColor
        tv.font = .systemFont(ofSize: dark ? FS.body : cz(13))
        tv.textColor = color
        tv.insertionPointColor = color
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: dark ? FS.body : cz(13)), .foregroundColor: color]
        tv.string = text
        tv.onSubmit = onSubmit
        tv.onAttach = onAttach
        tv.onCancel = onCancel
        tv.onNavigate = onNavigate
        context.coordinator.focusTick = focusTick
        tv.registerForDraggedTypes([.fileURL, .tiff, .png] + tv.registeredDraggedTypes)
        sv.documentView = tv
        if autofocus { DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) } }
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard let tv = sv.documentView as? ReplyNSTextView else { return }
        context.coordinator.parent = self
        tv.onSubmit = onSubmit
        tv.onAttach = onAttach
        tv.onCancel = onCancel
        tv.onNavigate = onNavigate
        if context.coordinator.focusTick != focusTick {
            context.coordinator.focusTick = focusTick
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        if tv.string != text {   // 外面改了文字（比如清空）
            tv.string = text
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        if abs(tv.minSize.height - sv.contentSize.height) > 0.5 { tv.minSize = NSSize(width: 0, height: sv.contentSize.height) }
    }

    @MainActor
    final class Coord: NSObject, NSTextViewDelegate {
        var parent: ReplyTextField
        var focusTick = 0
        init(_ p: ReplyTextField) { parent = p }
        func textDidChange(_ n: Notification) {
            if let tv = n.object as? NSTextView, tv.string != parent.text { parent.text = tv.string }
        }
    }
}
