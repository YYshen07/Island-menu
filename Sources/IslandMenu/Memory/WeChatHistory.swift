import Foundation

struct ChatLine {
    let y: Int
    let text: String

    var divider: String? {
        guard text.hasPrefix("["), text.hasSuffix("]"), !text.contains("] ") else { return nil }
        return String(text.dropFirst().dropLast())
    }

    var key: String {
        ClipboardCapture.sha256(WeChatPatrol.cleanedTitle(text))
    }
}

struct WeChatHistory {
    typealias Page = WeChatPatrol.Page
    let anchor: [String]
    let newest: [ChatLine]
    var lines: [ChatLine]
    var stop: String?
    var moved = 0

    init(page: Page, previous: WeChatConversationDigest?) {
        anchor = previous?.recentLineHashes ?? []
        newest = Self.readLines(page)
        lines = newest
        trim()
    }

    static func readLines(_ page: Page) -> [ChatLine] {
        let p = page.layout
        return WeChatScreenParser.chatLines(page.screen, p.isSplitView ? p.listWidth : 0,
                                            p.sideRail ? p.listWidth : page.screen.viewWidth)
    }

    static func hashes(_ lines: [ChatLine]) -> [String] {
        lines.filter { $0.divider == nil }.suffix(6).map(\.key)
    }

    // Require a distinctive sequence, never stop on a single "OK" or a time divider.
    mutating func trim() {
        let messages = lines.indices.filter { lines[$0].divider == nil }
        let keys = messages.map { lines[$0].key }
        let size = min(3, anchor.count)
        if size >= 2, keys.count >= size, Set(anchor.suffix(size)).count > 1 {
            let matches = (size...keys.count).filter { keys[($0 - size)..<$0].elementsEqual(anchor.suffix(size)) }
            if matches.count == 1, let end = matches.first {
                lines.removeFirst(messages[end - 1] + 1)
                stop = "baseline"
            }
        }
        let dividers = lines.indices.filter { lines[$0].divider != nil }
        if let old = dividers.last(where: { WeChatScreenParser.isTimestampLongIdle(lines[$0].divider ?? "") }) {
            // The next divider starts the first recent block. Keep the newest screen if OCR missed its time.
            let cut = dividers.first(where: { $0 > old }) ?? max(0, lines.count - newest.count)
            lines.removeFirst(cut)
            stop = "age"
        }
    }

    mutating func prepend(_ page: Page, shift: Int) {
        let cutoff = page.screen.viewHeight * 13 / 100 + shift
        let topExisting = Array(lines.prefix(3))
        let prefix = Self.readLines(page).filter { line in
            guard line.y <= cutoff + 4 else { return false }
            return !topExisting.contains { $0.text == line.text && abs(($0.y + shift) - line.y) <= 12 }
        }
        lines.insert(contentsOf: prefix, at: 0)
        moved += 1
        trim()
    }

    static func compatible(_ a: Page, _ b: Page) -> Bool {
        a.screen.viewWidth == b.screen.viewWidth && a.screen.viewHeight == b.screen.viewHeight &&
            a.layout.deviceLabel == b.layout.deviceLabel && a.layout.listWidth == b.layout.listWidth &&
            (b.kind == .insideChat || b.layout.isSplitView || (a.kind == .notWeChat && b.kind == .notWeChat))
    }

    // Sliding cosine similarity over edge energy. Ignore the header, composer and Duo rail.
    static func displacement(_ recent: Page, _ older: Page) -> (pixels: Int, score: Double)? {
        guard compatible(recent, older) else { return nil }
        let a = recent.screen, b = older.screen
        let h = a.viewHeight / 2, p = recent.layout
        guard h > 40, a.rowEdges.count == h * 16, b.rowEdges.count == h * 16 else { return nil }
        let left = p.isSplitView ? (p.listWidth * 16 + a.viewWidth - 1) / a.viewWidth : 0
        let right = p.sideRail ? p.listWidth * 16 / a.viewWidth : 16
        guard left < right else { return nil }
        let start = h * 14 / 100, end = h * 85 / 100
        var scores: [Double] = []
        for delta in 0...(h / 2) {
            var dot = 0, aa = 0, bb = 0
            for y in start..<(end - delta) {
                for col in left..<right {
                    let i = y * 16 + col
                    let x = Int(a.rowEdges[i]), z = Int(b.rowEdges[i + delta * 16])
                    dot += x * z
                    aa += x * x
                    bb += z * z
                }
            }
            scores.append(min(aa, bb) < 500 ? 0 : Double(dot) / sqrt(Double(aa) * Double(bb)))
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return nil }
        if scores[0] > 0.975 { return (0, scores[0]) }
        let runnerUp = scores.indices.filter { abs($0 - best) > 4 }.map { scores[$0] }.max() ?? 0
        guard scores[best] >= 0.76, scores[best] - runnerUp > 0.04 else { return nil }
        return (best * 2, scores[best])
    }
}
