import Foundation

extension WeChatPatrol {
    enum Evidence: String {
        case title, header, titleAndPreview, groupPrefixAndPreview
        case wrongPage, noHeader, noTitleMatch, missingPreview, ambiguousPreview

        var accepted: Bool {
            [.title, .header, .titleAndPreview, .groupPrefixAndPreview].contains(self)
        }
    }

    // Run-local ordinals let us count retries without persisting names or hashes.
    func attemptID(for row: WeChatListRow) -> Int {
        let key = Self.cleanedTitle(row.chatTitle)
        if let existing = attemptedNames[key] { return existing }
        let id = attemptedNames.count + 1
        attemptedNames[key] = id
        return id
    }

    func verifyWithSettle(_ row: WeChatListRow, _ initial: Page) async throws -> (Page, Evidence) {
        let first = try await verify(row, initial)
        if first.accepted { return (initial, first) }
        let transient = first == .noHeader || first == .noTitleMatch ||
            Self.headerBoxes(initial, initial.screen.boxes).contains {
                $0.text.contains("收取中") || $0.text.contains("连接中") || $0.text.contains("加载中")
            }
        guard transient, initial.kind == .insideChat || initial.layout.isSplitView else {
            return (initial, first)
        }
        let settled = try await read(settle: true)
        let second = try await verify(row, settled)
        return (settled, second)
    }

    func verify(_ row: WeChatListRow, _ page: Page) async throws -> Evidence {
        let p = page.layout
        guard p.isSplitView || page.kind == .insideChat || (!p.sideRail && page.kind == .notWeChat) else {
            return .wrongPage
        }
        if Self.matchesDetail(row, page, boxes: page.screen.boxes) { return .title }
        let header = try await client.readHeader(width: p.sideRail ? p.listWidth : page.screen.viewWidth,
            height: Int(Double(page.screen.viewHeight) * p.topBarMaxYRatio))
        if Self.matchesDetail(row, page, boxes: header) { return .header }
        let combined = page.screen.boxes + header
        return Self.compare(row, page, combined)
    }

    static func cleanedTitle(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
            .filter { !$0.isWhitespace && $0 != "\u{200B}" }
    }

    static func stripGroupSuffix(_ text: String) -> String {
        cleanedTitle(text).replacingOccurrences(of: #"[\(\[]\d+\+?[\)\]]?$"#, with: "", options: .regularExpression)
    }

    static func headerBoxes(_ page: Page, _ boxes: [MirrorOCRBox]) -> [MirrorOCRBox] {
        let p = page.layout
        let h = page.screen.viewHeight
        let left = p.isSplitView ? p.listWidth : 0
        let right = p.sideRail ? p.listWidth : page.screen.viewWidth
        let paneW = max(1, right - left)
        return boxes.filter { box in
            guard box.minX >= left, box.maxX <= right, box.cy > h / 28,
                  Double(box.cy) < Double(h) * p.topBarMaxYRatio else { return false }
            if p.sideRail {
                return abs(box.cx - right / 2) <= right / 6 &&
                    abs(box.cy - h * 43 / 590) <= max(11, h / 50)
            }
            return box.minX >= left + paneW * 12 / 100 && box.maxX <= left + paneW * 88 / 100
        }
    }

    static func headerCandidates(_ page: Page, _ boxes: [MirrorOCRBox]) -> [String] {
        let p = page.layout
        let h = page.screen.viewHeight
        let left = p.isSplitView ? p.listWidth : 0
        let right = p.sideRail ? p.listWidth : page.screen.viewWidth
        let band = boxes.filter { box in
            guard box.minX >= left, box.maxX <= right, box.cy > h / 28,
                  Double(box.cy) < Double(h) * p.topBarMaxYRatio else { return false }
            if p.sideRail { return abs(box.cy - h * 43 / 590) <= max(13, h / 42) }
            return box.minX >= left + (right - left) * 12 / 100 && box.maxX <= left + (right - left) * 88 / 100
        }.sorted { ($0.cy, $0.cx) < ($1.cy, $1.cx) }
        var rows: [[MirrorOCRBox]] = []
        for box in band {
            if let last = rows.last?.first, abs(box.cy - last.cy) <= 7 { rows[rows.count - 1].append(box) }
            else { rows.append([box]) }
        }
        var out = headerBoxes(page, boxes).map(\.text)
        let joinedRows: [String] = rows.compactMap { row in
            let ordered = row.sorted { $0.cx < $1.cx }
            let rowCenter = ((ordered.first?.minX ?? 0) + (ordered.last?.maxX ?? 0)) / 2
            if p.sideRail && abs(rowCenter - right / 2) > right / 6 { return nil }
            return ordered.map(\.text).joined(separator: " ")
        }
        out.append(contentsOf: joinedRows)
        if joinedRows.count >= 2 && joinedRows[1].hasPrefix("@") {
            out.append(joinedRows[0] + " " + joinedRows[1])
        }
        var seen = Set<String>()
        return out.filter { seen.insert(cleanedTitle($0)).inserted }
    }

    static func matchesDetail(_ row: WeChatListRow, _ page: Page, boxes: [MirrorOCRBox]) -> Bool {
        guard page.layout.isSplitView || page.kind != .chatList else { return false }
        let name = cleanedTitle(row.chatTitle)
        guard !name.isEmpty else { return false }
        let strippedName = stripGroupSuffix(row.chatTitle)
        return headerCandidates(page, boxes).contains { candidate in
            let title = cleanedTitle(candidate)
            let stripped = stripGroupSuffix(candidate)
            return title == name || stripped == name || (!strippedName.isEmpty && stripped == strippedName)
        }
    }

    static func compact(_ text: String) -> String {
        cleanedTitle(text).filter { $0.isLetter || $0.isNumber }
    }

    static func compare(_ row: WeChatListRow, _ page: Page, _ header: [MirrorOCRBox]) -> Evidence {
        guard page.kind == .insideChat, !page.layout.isSplitView else { return .wrongPage }
        let candidates = headerCandidates(page, header)
        guard !candidates.isEmpty else { return .noHeader }
        let name = compact(row.chatTitle)
        let recent = detailRecentLines(page)
        let previewBody = cleanPreview(row.normalizedPreview)
        let previewCompact = compact(previewBody)
        let exact = !previewCompact.isEmpty && (recent.contains(previewCompact) ||
            (previewCompact.count >= 4 && recent.joined().contains(previewCompact)))
        let strong = previewOverlap(previewBody, recent: recent)
        var reason: Evidence = .noTitleMatch
        for candidate in candidates {
            let raw = cleanedTitle(candidate)
            let title = compact(stripGroupSuffix(candidate))
            let short = min(title.count, name.count)
            guard short >= 2 else { continue }
            let near = short >= 3 && editDistance(title, name) <= 1
            let enterprise = short >= 2 && row.chatTitle.contains("@") && name.hasPrefix(title)
            let prefix = (short >= 4 && title.prefix(4) == name.prefix(4)) ||
                (short >= 3 && (row.chatTitle.contains("…") || row.chatTitle.contains("...")) && title.hasPrefix(name))
            let clipped = name.count >= 4 && title.contains(name) && raw.contains("(")
            guard near || enterprise || prefix || clipped else { continue }
            guard previewCompact.count >= 2, !["图片", "表情", "语音", "视频", "动画表情"].contains(previewCompact) else {
                reason = .ambiguousPreview
                continue
            }
            if exact && (near || enterprise || previewCompact.count >= 4) { return .titleAndPreview }
            if strong && (near || enterprise || prefix || clipped) { return .groupPrefixAndPreview }
            reason = .missingPreview
        }
        return reason
    }

    private static func detailRecentLines(_ page: Page) -> [String] {
        let p = page.layout
        let left = p.isSplitView ? p.listWidth : 0
        let right = p.sideRail ? p.listWidth : page.screen.viewWidth
        let ordered = WeChatScreenParser.chatLines(page.screen, left, right).suffix(12).map { compact($0.text) }
        let h = page.screen.viewHeight
        let raw = page.screen.boxes.filter {
            $0.minX >= left && $0.maxX <= right && $0.cy > h / 10 && $0.cy < h * 9 / 10
        }.sorted { ($0.cy / 10, $0.cx) < ($1.cy / 10, $1.cx) }.suffix(12).map { compact($0.text) }
        return ordered + raw
    }

    private static func cleanPreview(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"^(\s*[\[【［][^\]】］]{1,10}[\]】］])+"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Group previews include a sender and often end with an ellipsis.
    static func previewOverlap(_ text: String, recent: [String]) -> Bool {
        let cleaned = cleanPreview(text)
        let tail = cleaned.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0 == "：" }).last
        let variants = [compact(String(tail ?? "")), compact(cleaned)]
        let body = recent.joined()
        for message in variants {
            guard message.count >= 4, !message.allSatisfy(\.isNumber),
                  !["图片", "表情", "语音", "视频", "动画表情"].contains(message) else { continue }
            if body.contains(message) { return true }
            if message.count >= 10 && body.contains(String(message.prefix(9))) { return true }
            let needed = min(6, max(4, message.count - 1))
            if longestCommonSubstring(message, body) >= needed { return true }
        }
        return false
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        if abs(s.count - t.count) > 2 { return abs(s.count - t.count) }
        var dp = Array(0...t.count)
        for i in 1...s.count {
            var prev = dp[0]
            dp[0] = i
            for j in 1...t.count {
                let saved = dp[j]
                dp[j] = s[i - 1] == t[j - 1] ? prev : min(prev, dp[j], dp[j - 1]) + 1
                prev = saved
            }
        }
        return dp[t.count]
    }

    private static func longestCommonSubstring(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        guard !s.isEmpty, !t.isEmpty else { return 0 }
        var row = Array(repeating: 0, count: t.count + 1)
        var best = 0
        for i in 1...s.count {
            for j in stride(from: t.count, through: 1, by: -1) {
                if s[i - 1] == t[j - 1] {
                    row[j] = row[j - 1] + 1
                    if row[j] > best { best = row[j] }
                } else {
                    row[j] = 0
                }
            }
        }
        return best
    }
}
