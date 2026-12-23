import AppKit
import CryptoKit
import Foundation
import Vision

struct CapturedClipPayload: Sendable {
    let kind: ClipKind
    let app: String?
    let text: String?
    let url: String?
    let language: String?
    let ocrText: String?
    let imageData: Data?
    let imageHash: String?
    let thumbDataUrl: String?
    let width: Int?
    let height: Int?
    var source: MemorySource = .clipboard
    var chatTitle: String? = nil
}

/// Deterministic local redactor executed before disk write / model send and on model output.
enum SensitiveRedactor {
    static let placeholder = "[敏感内容已脱敏]"

    static func redact(
        _ input: String,
        categories: [SensitiveCategory],
        customTags: [String]
    ) -> (text: String, hit: Bool) {
        var out = input
        var hit = false

        for tag in customTags where !tag.isEmpty {
            let escaped = NSRegularExpression.escapedPattern(for: tag)
            if let rx = try? NSRegularExpression(pattern: escaped, options: [.caseInsensitive]) {
                let range = NSRange(out.startIndex..., in: out)
                if rx.firstMatch(in: out, range: range) != nil {
                    out = rx.stringByReplacingMatches(in: out, range: range, withTemplate: placeholder)
                    hit = true
                }
            }
        }

        let patterns = regexPatterns(for: categories)
        for pattern in patterns {
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            if rx.firstMatch(in: out, range: range) != nil {
                out = rx.stringByReplacingMatches(in: out, range: range, withTemplate: placeholder)
                hit = true
            }
        }
        return (out, hit)
    }

    private static func regexPatterns(for categories: [SensitiveCategory]) -> [String] {
        var list: [String] = []
        if categories.contains(.secrets) {
            list.append(contentsOf: [
                #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
                #"\b(?:sk|pk|rk|ghp|gho|ghu|ghs|glpat|xoxb|xoxp|AKIA)[-_A-Za-z0-9]{16,}\b"#,
                #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
            ])
        }
        if categories.contains(.passwords) {
            list.append(#"(?:password|passwd|pwd|密码|口令)\s*[:：=]\s*\S{4,}"#)
        }
        if categories.contains(.otp) {
            list.append(#"(?:验证码|校验码|动态码|OTP|verification code)[^\d]{0,12}\d{4,8}"#)
        }
        if categories.contains(.personalId) {
            list.append(contentsOf: [
                #"\b[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx]\b"#,
                #"(?<!\d)1[3-9]\d{9}(?!\d)"#,
            ])
        }
        if categories.contains(.finance) {
            list.append(#"(?<!\d)(?:62\d{14,17}|4\d{15}|5[1-5]\d{14})(?!\d)"#)
        }
        if categories.contains(.medical) {
            list.append(#"(?:病历号|住院号|门诊号|就诊卡号|诊断结果|病理诊断|检验报告)\s*[:：=]?\s*[^\n]{2,40}"#)
        }
        return list
    }
}

/// In-process clipboard monitor (600 ms changeCount poll), Vision OCR, code detection, and loop guard.
final class ClipboardCapture {
    static let internalMarkerType = NSPasteboard.PasteboardType("org.orca-memory.internal")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let maxBinaryBytes = 16_000_000

    private let workQueue = DispatchQueue(label: "dev.yan.islandmenu.clipboard", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var isRunning = false
    private var sessionID: UInt64 = 0
    private let onCapture: @Sendable (UInt64, [CapturedClipPayload]) -> Void

    init(onCapture: @escaping @Sendable (UInt64, [CapturedClipPayload]) -> Void) {
        self.onCapture = onCapture
    }

    var currentSessionID: UInt64 { sessionID }

    @discardableResult
    func start() -> UInt64 {
        if isRunning { return sessionID }
        isRunning = true
        sessionID &+= 1
        let activeSession = sessionID
        lastChangeCount = NSPasteboard.general.changeCount
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + 0.6, repeating: 0.6, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            self?.pollPasteboard(session: activeSession)
        }
        source.resume()
        timer = source
        return activeSession
    }

    func stop() {
        isRunning = false
        sessionID &+= 1
        timer?.cancel()
        timer = nil
    }

    static func writeTransient(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transientType)
        item.setData(Data(), forType: internalMarkerType)
        pb.writeObjects([item])
    }

    private func pollPasteboard(session: UInt64) {
        guard isRunning, session == sessionID else { return }
        let pb = NSPasteboard.general
        let next = pb.changeCount
        guard next != lastChangeCount else { return }
        let types = (pb.types ?? []).map { $0.rawValue.lowercased() }
        if types.contains("org.orca-memory.internal")
            || types.contains(where: { t in ["concealed", "transient", "autogenerated"].contains(where: t.contains) }) {
            lastChangeCount = next
            return
        }
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName
        let rawItems = extractRawItems(from: pb)
        guard pb.changeCount == next else { return }
        lastChangeCount = next
        guard !rawItems.isEmpty else { return }
        workQueue.async { [onCapture] in
            autoreleasepool {
                let payloads = rawItems.compactMap { Self.processRawItem($0, appName: appName) }
                if !payloads.isEmpty { onCapture(session, payloads) }
            }
        }
    }

    private struct RawItem: Sendable {
        let fileName: String?
        let text: String?
        let rtfData: Data?
        let imageData: Data?
        let pdfData: Data?
        let fallbackTypes: [String]
    }

    private func extractRawItems(from pb: NSPasteboard) -> [RawItem] {
        (pb.pasteboardItems ?? []).prefix(24).map { item in
            let fileName = item.string(forType: .fileURL).flatMap { URL(string: $0)?.lastPathComponent }
            let text = (item.string(forType: .string) ?? item.string(forType: .URL)).map { String($0.prefix(12000)) }
            let imgData = item.data(forType: .png)
                ?? item.data(forType: .tiff)
                ?? item.data(forType: NSPasteboard.PasteboardType("public.jpeg"))
            let validImg = imgData.flatMap { $0.count <= Self.maxBinaryBytes ? $0 : nil }
            let rtfData = (text == nil && validImg == nil)
                ? item.data(forType: .rtf).flatMap { $0.count <= Self.maxBinaryBytes ? $0 : nil }
                : nil
            let pdfData = (text == nil && validImg == nil && rtfData == nil)
                ? item.data(forType: .pdf).flatMap { $0.count <= Self.maxBinaryBytes ? $0 : nil }
                : nil
            return RawItem(fileName: fileName, text: text, rtfData: rtfData, imageData: validImg, pdfData: pdfData, fallbackTypes: item.types.prefix(3).map(\.rawValue))
        }
    }

    private static func processRawItem(_ raw: RawItem, appName: String?) -> CapturedClipPayload? {
        if let fileName = raw.fileName {
            return CapturedClipPayload(kind: .file, app: appName, text: fileName, url: nil, language: nil, ocrText: nil, imageData: nil, imageHash: nil, thumbDataUrl: nil, width: nil, height: nil)
        }
        var kind: ClipKind?
        var text = raw.text
        var url: String?
        var language: String?
        if let t = text {
            if let detected = isLikelyURL(t) { kind = .link; url = detected }
            else if let lang = detectCodeLanguage(t) { kind = .code; language = lang }
            else { kind = .text }
        }
        var encodedImg: EncodedImage?
        if let imgBytes = raw.imageData, let nsImage = NSImage(data: imgBytes) {
            encodedImg = processImage(nsImage)
            if encodedImg != nil, kind == nil { kind = .image }
        }
        if text == nil, encodedImg == nil, let rtf = raw.rtfData,
           let rich = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            let plain = String(rich.string.prefix(12000))
            text = plain
            if let detected = isLikelyURL(plain) { kind = .link; url = detected }
            else if let lang = detectCodeLanguage(plain) { kind = .code; language = lang }
            else { kind = .text }
        }
        if text == nil, encodedImg == nil, let pdf = raw.pdfData,
           let provider = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(provider) {
            kind = .pdf
            text = "PDF（共 \(doc.numberOfPages) 页，首页预览）"
            if let nsImage = NSImage(data: pdf) { encodedImg = processImage(nsImage) }
        }
        if text == nil, encodedImg == nil {
            kind = .text
            text = "未解析格式 " + raw.fallbackTypes.joined(separator: ",")
        }
        return CapturedClipPayload(
            kind: kind ?? .text, app: appName, text: text, url: url, language: language,
            ocrText: encodedImg?.ocr.isEmpty == false ? encodedImg?.ocr : nil,
            imageData: encodedImg?.jpegData,
            imageHash: encodedImg.map { sha256Data($0.jpegData) },
            thumbDataUrl: encodedImg.map { "data:image/jpeg;base64,\($0.thumbBase64)" },
            width: encodedImg?.width, height: encodedImg?.height
        )
    }

    private struct EncodedImage {
        let jpegData: Data
        let thumbBase64: String
        let width: Int
        let height: Int
        let ocr: String
    }

    private static func processImage(_ image: NSImage) -> EncodedImage? {
        guard let main = renderBitmap(image, maxSide: 1400),
              let jpegData = main.rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else {
            return nil
        }
        var thumbB64 = jpegData.base64EncodedString()
        if let small = renderBitmap(image, maxSide: 320),
           let sData = small.rep.representation(using: .jpeg, properties: [.compressionFactor: 0.65]) {
            thumbB64 = sData.base64EncodedString()
        }
        let ocr = main.rep.cgImage.map(runVisionOCR) ?? ""
        return EncodedImage(jpegData: jpegData, thumbBase64: thumbB64, width: main.width, height: main.height, ocr: ocr)
    }

    private static func renderBitmap(_ image: NSImage, maxSide: CGFloat) -> (rep: NSBitmapImageRep, width: Int, height: Int)? {
        let sz = image.size
        guard sz.width > 0, sz.height > 0 else { return nil }
        let scale = min(1.0, maxSide / max(sz.width, sz.height))
        let w = max(1, Int((sz.width * scale).rounded()))
        let h = max(1, Int((sz.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let bounds = NSRect(x: 0, y: 0, width: w, height: h)
        NSColor.white.setFill()
        bounds.fill()
        image.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        return (rep, w, h)
    }

    static func runVisionOCR(_ cgImage: CGImage) -> String {
        var lines: [String] = []
        let request = VNRecognizeTextRequest { req, _ in
            guard let obs = req.results as? [VNRecognizedTextObservation] else { return }
            for item in obs {
                if let top = item.topCandidates(1).first {
                    let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { lines.append(s) }
                }
            }
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        return String(lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000))
    }

    static func runSyntheticOCRFixture() -> (ocr: String, jpegBase64: String)? {
        let w = 480, h = 140
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: NSColor.black]
        NSAttributedString(string: "Island Menu 2026 会议", attributes: attrs).draw(at: NSPoint(x: 24, y: 50))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage,
              let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return nil }
        return (runVisionOCR(cg), jpeg.base64EncodedString())
    }

    static func isLikelyURL(_ str: String) -> String? {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains(" ") else { return nil }
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
              let url = URL(string: trimmed), url.host != nil else { return nil }
        return trimmed
    }

    static func detectCodeLanguage(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 12 else { return nil }
        let lines = t.components(separatedBy: "\n")
        if (t.hasPrefix("{") && t.hasSuffix("}")) || (t.hasPrefix("[") && t.hasSuffix("]")),
           let data = t.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return "json"
        }
        if matches(t, #"^(import|export)\s+.*\s+from\s+['"]|:\s*(string|number|boolean|Promise<)|interface\s+\w+\s*\{"#) { return "typescript" }
        if lines.count >= 2, matches(t, #"^(const|let|var|function|async function)\s+\w+|=>\s*\{"#) { return "javascript" }
        if matches(t, #"(?m)^(def |class |from \w+ import |import \w+$)"#), matches(t, #"(?m):\s*$"#) { return "python" }
        if matches(t, #"(?m)^(import (Foundation|AppKit|SwiftUI|UIKit|Vision)|func \w+\(|struct \w+\s*:)"#) { return "swift" }
        if matches(t, #"(?i)^(SELECT|INSERT|UPDATE|DELETE|CREATE TABLE|WITH)\b"#), matches(t, #"(?i)\b(FROM|INTO|SET|WHERE)\b"#) { return "sql" }
        if matches(t, #"(?m)^(#!\/bin\/(ba)?sh|\$\s+\w+|curl\s+-|git\s+(commit|push|pull|checkout|status)|npm\s+|pnpm\s+|orca\s+)"#) { return "bash" }
        if lines.count >= 2, matches(t, #"(?m)^<\w+[\s>]|<\/\w+>$"#) { return "html" }
        return nil
    }

    static func normalizeEcho(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isCopyEcho(text: String?, summaries: [MemoryEntry], todayClips: [ClipItem]) -> Bool {
        guard let text else { return false }
        let norm = normalizeEcho(text)
        guard norm.count >= 4 else { return false }
        for s in summaries.prefix(24) {
            let full = normalizeEcho("\(s.title)\n\n\(s.summary)")
            let body = normalizeEcho(s.summary)
            if norm == full || norm == body || norm == normalizeEcho(s.title) { return true }
            if norm.count >= 12, full.contains(norm) || body.contains(norm) { return true }
            for sc in s.schedules {
                let scText = normalizeEcho(sc.copyText)
                if norm == scText { return true }
            }
        }
        for c in todayClips where c.summarized {
            if let t = c.text, normalizeEcho(t) == norm { return true }
            if let o = c.ocrText, normalizeEcho(o) == norm { return true }
        }
        return false
    }

    static func sha256(_ input: String) -> String {
        sha256Data(Data(input.utf8))
    }

    static func sha256Data(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
