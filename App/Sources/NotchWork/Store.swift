import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct Work: Codable, Hashable {
    var name: String
    var createdAt: String?
    /// 这组管什么（老数据没有）
    var desc: String? = nil
    /// 别的说法：AI 登记时用这些名字，会自动归到这一组
    var aliases: [String]? = nil
}

/// 忽略大小写、空格、标点，和命令行里的规则一致
func normWorkName(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }

struct Conv: Codable, Identifiable, Hashable {
    var id: String
    var tool: String
    var session: String
    var work: String
    var title: String
    var next: String?
    var who: String
    var size: String
    var status: String
    var createdAt: String?
    var updatedAt: String?
    var doneAt: String?
    var workLocked: Bool?
    /// 需求阶段：design / todo / dev，没有就是纯提问、查问题
    var stage: String?
    /// 这个需求是什么（带编号的一句话）
    var item: String?
    var stageAt: String?
    /// 每晚整合时被收起：被哪个对话取代、为什么、什么时候（撤销后清空）
    var foldedBy: String?
    var foldedWhy: String?
    var foldedAt: String?

    var stageValue: Stage? { stage.flatMap(Stage.init(rawValue:)) }
    var isOpen: Bool { status != "done" }
    var waitingMe: Bool { who == "me" }
    var isBig: Bool { size == "big" }
}

/// 旧的问题库条目：已并进记忆，只为读旧数据文件留着
struct Question: Codable, Identifiable, Hashable {
    var id: String
    var q: String
    var a: String
    var from: String?
    var createdAt: String?
}

/// 备忘：自己随手记的事
struct Note: Codable, Identifiable, Hashable {
    var id: String
    var text: String
    var done: Bool = false
    var createdAt: String?
    var doneAt: String?
    /// 图片文件名，文件放在 images 文件夹里
    var images: [String]? = nil
    /// 正文格式：2 = 图片标记前后各固定补一个换行当分隔（2026-12 起）；空 = 更早存的，图片旁的换行是「没有才补」
    var fmt: Int? = nil
}

// MARK: - 备忘图片

enum NoteImages {
    static let maxSide = 2400

    /// 存成 PNG，太大的先缩到长边 2400 像素。返回文件名。
    static func save(_ img: NSImage) -> String? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return save(cg: cg)
    }
    /// 同上，直接给位图（可以放在后台线程里做）
    static func save(cg cg0: CGImage) -> String? {
        try? FileManager.default.createDirectory(atPath: Paths.images, withIntermediateDirectories: true)
        var cg = cg0
        let w = cg.width, h = cg.height, m = max(w, h)
        if m > maxSide {
            let s = Double(maxSide) / Double(m)
            let nw = Int(Double(w) * s), nh = Int(Double(h) * s)
            if let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                if let r = ctx.makeImage() { cg = r }
            }
        }
        guard let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return nil }
        let name = UUID().uuidString.prefix(12).lowercased() + ".png"
        return FileManager.default.createFile(atPath: path(name), contents: data) ? name : nil
    }
    static func path(_ name: String) -> String { (Paths.images as NSString).appendingPathComponent(name) }
    static func delete(_ names: [String]) { names.forEach { try? FileManager.default.removeItem(atPath: path($0)) } }
    static func open(_ name: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path(name))) }
    /// 原图，弹窗里看大图用
    static func full(_ name: String) -> NSImage? { NSImage(contentsOfFile: path(name)) }

    /// 小缩略图，只解码到 240 像素，用过的记在缓存里
    private static let cache = NSCache<NSString, NSImage>()
    static func thumb(_ name: String) -> NSImage? {
        if let i = cache.object(forKey: name as NSString) { return i }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path(name)) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                   kCGImageSourceThumbnailMaxPixelSize: 240,
                                                                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        else { return nil }
        let i = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(i, forKey: name as NSString)
        return i
    }

    /// 从剪贴板里取图片。复制的是文字时不拦，交给输入框正常粘贴。
    static func fromPasteboard(_ pb: NSPasteboard = .general) -> [NSImage] {
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true,
                                                         .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL], !urls.isEmpty {
            return urls.compactMap { NSImage(contentsOf: $0) }
        }
        if pb.availableType(from: [.string]) != nil { return [] }
        return (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage]) ?? []
    }
}

/// ⌘V 粘贴图片：输入框本身只认文字，所以在键盘事件里先截一下。
/// 只在登记过的那个窗口里生效。
@MainActor
final class PasteRouter {
    static let shared = PasteRouter()
    private var target: ((NSImage) -> Void)?
    private weak var window: NSWindow?
    private var monitor: Any?

    func set(_ w: NSWindow?, _ t: @escaping (NSImage) -> Void) { window = w; target = t; install() }
    func clear(_ w: NSWindow?) { if window === w { target = nil; window = nil } }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated {
                let r = PasteRouter.shared
                guard e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      e.charactersIgnoringModifiers?.lowercased() == "v",
                      let t = r.target, let w = r.window, e.window === w else { return e }
                let imgs = NoteImages.fromPasteboard()
                if imgs.isEmpty { return e }
                imgs.forEach(t)
                return nil
            }
        }
    }
}

struct DataFile: Codable {
    var version: Int = 1
    var works: [Work] = []
    var conversations: [Conv] = []
    var questions: [Question] = []
    /// 老数据文件里没有这一项，所以是可选的
    var notes: [Note]? = nil
    /// 记忆（取代问题库；questions 只留着读旧文件，迁移后是空的）
    var memories: [Memory]? = nil
    var memGroups: [MemGroup]? = nil
    var memLog: [MemLog]? = nil
}

enum Paths {
    /// 调试用：NOTCH_HOME=某个目录 时数据放到那里，不碰真实数据
    static let home = ProcessInfo.processInfo.environment["NOTCH_HOME"]
        ?? (NSHomeDirectory() as NSString).appendingPathComponent("Documents/个人工作台")
    static let data = (home as NSString).appendingPathComponent("data.json")
    static let lock = (home as NSString).appendingPathComponent("data.json.lock")
    static let images = (home as NSString).appendingPathComponent("images")
    static let cli = (home as NSString).appendingPathComponent("bin/worktrack.py")
}

private let isoIn: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

/// 解析时间很慢（每次都要走一遍系统的日期格式库），列表排序时同一个时间会被反复解析成百上千次，
/// 所以解析过的记下来，下次直接拿。时间字符串就那么几百个，占不了多少内存。
private let dateMemoLock = NSLock()
nonisolated(unsafe) private var dateMemo: [String: Date?] = [:]
func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    dateMemoLock.lock()
    if let hit = dateMemo[s] { dateMemoLock.unlock(); return hit }
    dateMemoLock.unlock()
    let d = isoIn.date(from: s)
    dateMemoLock.lock()
    if dateMemo.count > 20_000 { dateMemo.removeAll(keepingCapacity: true) }
    dateMemo[s] = d
    dateMemoLock.unlock()
    return d
}
func nowString() -> String {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; f.timeZone = .current
    return f.string(from: Date())
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    @Published private(set) var data = DataFile() { didSet { derive() } }
    @Published var tick = Date() { didSet { groupsCache = nil } }   // 每分钟刷新「多久没动」
    private var lastMod: Date?
    private var dirSrc: DispatchSourceFileSystemObject?
    private var fileSrc: DispatchSourceFileSystemObject?

    init() {
        try? FileManager.default.createDirectory(atPath: Paths.home, withIntermediateDirectories: true)
        reload(force: true)
        watchDir()
        watchFile()
        // 只为刷新「多久没动」，允许系统把唤醒推迟 10 秒合并，省电
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick = Date() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
    }

    // MARK: 监听文件变化（系统通知，不轮询；没人写文件时 App 完全不醒）
    /// 目录变化：命令行用「写临时文件再替换」时会触发，替换后要重新盯新文件
    private func watchDir() {
        let fd = Darwin.open(Paths.home, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload(force: false); self?.watchFile() }
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        dirSrc = s
    }
    /// 文件本身被改写
    private func watchFile() {
        fileSrc?.cancel(); fileSrc = nil
        let fd = Darwin.open(Paths.data, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            MainActor.assumeIsolated {
                self?.reload(force: false)
                if let e = s?.data, !e.intersection([.delete, .rename]).isEmpty { self?.watchFile() }
            }
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        fileSrc = s
    }

    // MARK: 读写
    private static func readDisk() -> DataFile {
        guard let d = FileManager.default.contents(atPath: Paths.data),
              let v = try? JSONDecoder().decode(DataFile.self, from: d) else { return DataFile() }
        return v
    }

    func reload(force: Bool) {
        let mod = (try? FileManager.default.attributesOfItem(atPath: Paths.data))?[.modificationDate] as? Date
        if !force && mod == lastMod { return }
        lastMod = mod
        let v = Self.readDisk()
        let oldOpen = Set(data.conversations.filter { $0.isOpen }.map { $0.id + ($0.updatedAt ?? "") })
        data = v
        let newOpen = Set(v.conversations.filter { $0.isOpen }.map { $0.id + ($0.updatedAt ?? "") })
        if !force && !newOpen.subtracting(oldOpen).isEmpty { NotificationCenter.default.post(name: .storeChanged, object: nil) }
    }

    /// 加锁后从磁盘重读、修改、原子写回，和命令行用同一把锁
    func mutate(_ change: (inout DataFile) -> Void) {
        let fd = Darwin.open(Paths.lock, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        var d = Self.readDisk()
        change(&d)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let bytes = try? enc.encode(d) {
            let tmp = Paths.data + ".tmp"
            FileManager.default.createFile(atPath: tmp, contents: bytes)
            _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: Paths.data), withItemAt: URL(fileURLWithPath: tmp))
            if !FileManager.default.fileExists(atPath: Paths.data) { try? FileManager.default.moveItem(atPath: tmp, toPath: Paths.data) }
        }
        lastMod = nil
        reload(force: true)
    }

    // MARK: 查询
    // 进行中 / 已结束 / 分组在数据变化时算一次，界面重画时直接拿，不再每次都把全部对话筛一遍、排一遍
    private(set) var open: [Conv] = []
    private(set) var done: [Conv] = []
    var openCount: Int { open.count }
    private var groupsCache: [(work: String, list: [Conv])]? = nil
    private func derive() {
        open = data.conversations.filter { $0.isOpen }
        done = data.conversations.filter { !$0.isOpen }
        groupsCache = nil
    }
    var workNames: [String] { data.works.map { $0.name } }

    func minutesAgo(_ c: Conv) -> Double {
        guard let d = parseDate(c.updatedAt) else { return 0 }
        return max(0, tick.timeIntervalSince(d) / 60)
    }
    func agoText(_ c: Conv) -> String {
        let m = minutesAgo(c)
        if m < 1 { return "刚刚" }
        if m < 60 { return "\(Int(m)) 分钟前" }
        if m < 1440 { return "\(Int(m / 60)) 小时前" }
        return "\(Int(m / 1440)) 天前"
    }
    /// 已挂多久（分钟）：从对话第一次登记算起
    func hangMinutes(_ c: Conv) -> Double {
        guard let d = parseDate(c.createdAt) else { return 0 }
        return max(0, tick.timeIntervalSince(d) / 60)
    }
    /// 等我的排前面；同样状态下挂得越久越靠前，挂的时间一样再按最久没动排
    func sorted(_ l: [Conv]) -> [Conv] {
        l.sorted { a, b in
            if a.waitingMe != b.waitingMe { return a.waitingMe }
            let ha = hangMinutes(a), hb = hangMinutes(b)
            if ha != hb { return ha > hb }
            return minutesAgo(a) > minutesAgo(b)
        }
    }
    /// 刘海分组：有在等我的工作排前面
    func openGroups() -> [(work: String, list: [Conv])] {
        if let g = groupsCache { return g }
        let g = computeGroups()
        groupsCache = g
        return g
    }
    private func computeGroups() -> [(work: String, list: [Conv])] {
        var names = workNames
        for c in open where !names.contains(c.work) { names.append(c.work) }
        return names.compactMap { w in
            let l = sorted(open.filter { $0.work == w })
            return l.isEmpty ? nil : (w, l)
        }.sorted { a, b in
            let ma = a.list.filter { $0.waitingMe }.count, mb = b.list.filter { $0.waitingMe }.count
            if ma != mb { return ma > mb }
            // 有在等我的先看；再看这一组里挂得最久的那个
            return (a.list.map { hangMinutes($0) }.max() ?? 0) > (b.list.map { hangMinutes($0) }.max() ?? 0)
        }
    }

    // MARK: 操作
    func end(_ id: String) {
        mutate { d in
            if let i = d.conversations.firstIndex(where: { $0.id == id }) {
                d.conversations[i].status = "done"; d.conversations[i].doneAt = nowString(); d.conversations[i].updatedAt = nowString()
            }
        }
    }

    // MARK: 备忘
    var notes: [Note] { data.notes ?? [] }

    func addNote(_ text: String, images: [NSImage] = []) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !images.isEmpty else { return }
        let files = images.compactMap { NoteImages.save($0) }
        guard !t.isEmpty || !files.isEmpty else { return }
        mutate { d in
            var l = d.notes ?? []
            l.insert(Note(id: String(UUID().uuidString.prefix(12)).lowercased(), text: t, createdAt: nowString(),
                          images: files.isEmpty ? nil : files), at: 0)
            d.notes = l
        }
    }
    func editNote(_ id: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        mutate { d in
            guard var l = d.notes, let i = l.firstIndex(where: { $0.id == id }) else { return }
            l[i].text = t; d.notes = l
        }
    }
    func deleteNote(_ id: String) {
        var files: [String] = []
        mutate { d in
            files = d.notes?.first(where: { $0.id == id })?.images ?? []
            d.notes?.removeAll { $0.id == id }
        }
        NoteImages.delete(files)
    }
    func noteAgo(_ n: Note) -> String {
        guard let d = parseDate(n.createdAt) else { return "" }
        let m = max(0, tick.timeIntervalSince(d) / 60)
        if m < 1 { return "刚刚" }
        if m < 60 { return "\(Int(m)) 分钟前" }
        if m < 1440 { return "\(Int(m / 60)) 小时前" }
        return "\(Int(m / 1440)) 天前"
    }
}

extension Notification.Name { static let storeChanged = Notification.Name("storeChanged") }
