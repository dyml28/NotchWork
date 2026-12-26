import AppKit
import Vision
import ImageIO
import SwiftUI

private extension Character {
    var isHan: Bool { unicodeScalars.first.map { (0x3400...0x9FFF).contains($0.value) } ?? false }
}

enum LocalOCR {
    // 用小幅合成图片预热中英文模型，不读屏，也不阻塞启动。
    @MainActor static func warmUp() {
        let image = NSImage(size: NSSize(width: 224, height: 64), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("文字 OCR 123" as NSString).draw(at: NSPoint(x: 12, y: 12),
                withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
            return true
        }
        guard let data = image.tiffRepresentation else { return }
        Task.detached(priority: .utility) { _ = try? recognize(data) }
    }

    static func recognize(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }
            .map { spaced($0, image: image) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Vision 偶尔吞掉中文与数字、英文之间的空格。仅在交界处确有连续空白时补一个。
    static func spaced(_ candidate: VNRecognizedText, image: CGImage) -> String {
        let s = candidate.string
        var out = ""
        for i in s.indices {
            if i != s.startIndex {
                let a = s[s.index(before: i)], b = s[i]
                if ((a.isASCII && (a.isNumber || a.isLetter) && b.isHan) ||
                    (b.isASCII && (b.isNumber || b.isLetter) && a.isHan)),
                   let box = try? candidate.boundingBox(for: i..<s.index(after: i)),
                   hasGap(image, box.boundingBox) {
                    out.append(" ")
                }
            }
            out.append(s[i])
        }
        return out
    }

    private static func hasGap(_ image: CGImage, _ box: CGRect) -> Bool {
        let h = box.height * CGFloat(image.height)
        let x = box.minX * CGFloat(image.width)
        let y = (1 - box.maxY) * CGFloat(image.height)
        guard h >= 10, let strip = image.cropping(to: CGRect(x: x - h * 0.45, y: y + h * 0.05,
                                                              width: h * 0.9, height: h * 0.9)) else { return false }
        let w = strip.width, rows = strip.height
        var pixels = [UInt8](repeating: 0, count: w * rows)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.draw(strip, in: CGRect(x: 0, y: 0, width: w, height: rows))
            var run = 0
            for col in 0..<w {
                var low = 255, high = 0
                for row in 0..<rows {
                    let value = Int(buffer[row * w + col])
                    low = min(low, value)
                    high = max(high, value)
                    if high - low > 30 { break }
                }
                run = high - low <= 30 ? run + 1 : 0
                if CGFloat(run) >= h * 0.26 && col >= w / 3 && col - run <= 2 * w / 3 { return true }
            }
            return false
        }
    }
}

/// 每次框选独立保存状态。旧任务返回时只更新自己的结果，不会重新打开窗口。
@MainActor
final class ScreenTextSession: ObservableObject {
    private let image: Data
    @Published private(set) var local: String?
    @Published private(set) var ai: String?
    @Published private(set) var running: String?
    @Published private(set) var message: String?
    @Published var useAI = false
    var text: String { (useAI ? ai : local) ?? "" }

    init(_ image: Data) { self.image = image }

    func recognize() async {
        let data = image
        do {
            local = try await Task.detached(priority: .userInitiated) {
                try LocalOCR.recognize(data)
            }.value
        } catch {
            local = ""
            message = "本地识别失败，可尝试 AI 精确识别。"
        }
    }

    func refine() async {
        guard running == nil, ai == nil, local != nil else { return }
        guard let runtime = FeatureAI.screenText.current() else { message = AIPrefs.noneMsg; return }
        message = nil
        running = runtime.label
        defer { running = nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = dir.appendingPathComponent("selection.png")
            try image.write(to: file)
            switch await PetCapture.extract(file, runtime: runtime) {
            case .success(let text):
                ai = text
                useAI = true
            case .failure(let error): message = error.msg
            }
        } catch { message = error.localizedDescription }
    }
}

struct CaptureResultView: View {
    @ObservedObject var session: ScreenTextSession
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.local == nil {
                ProgressView("正在本机提取文字…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    if session.ai != nil {
                        Picker("识别结果", selection: $session.useAI) {
                            Text("本地识别").tag(false)
                            Text("AI 精确识别").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
                    } else if let name = session.running {
                        ProgressView().controlSize(.small)
                        Text("正在用\(name)精确识别…")
                    } else {
                        Label("本地识别", systemImage: "macwindow")
                    }
                    Spacer()
                    if !session.text.isEmpty {
                        Text("\(session.text.count) 字符").foregroundStyle(.secondary).font(.caption)
                    }
                }
                if session.text.isEmpty {
                    ContentUnavailableView("未识别到文字", systemImage: "text.viewfinder",
                                           description: Text("可重新框选或尝试 AI 精确识别。"))
                } else {
                    ScrollView {
                        Text(verbatim: session.text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }.background(.background, in: RoundedRectangle(cornerRadius: 8))
                }
                if let message = session.message {
                    ScrollView { Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 56)
                }
                HStack {
                    if session.ai == nil {
                        Button {
                            Task { await session.refine() }
                        } label: { Label("AI 精确识别", systemImage: "sparkles") }
                        .disabled(session.running != nil)
                        .help("将本次截图交给设置中配置的 AI 运行时，可能通过云端处理")
                    }
                    Spacer()
                    Button(copied ? "已复制" : "复制全部") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(session.text, forType: .string)
                    }.keyboardShortcut(.defaultAction).disabled(session.text.isEmpty)
                }
            }
        }.padding(16).frame(minWidth: 360, idealWidth: 480, minHeight: 260, idealHeight: 320)
            .onChange(of: session.useAI) { _, _ in copied = false }
    }
}
