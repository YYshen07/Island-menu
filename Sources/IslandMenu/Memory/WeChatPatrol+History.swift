import Foundation

extension WeChatPatrol {
    func capture(_ row: WeChatListRow, _ detail: Page) async throws -> Page {
        guard !Parser.isFileTransfer(row.chatTitle),
              !Self.headerBoxes(detail, detail.screen.boxes).contains(where: { Parser.isFileTransfer($0.text) })
        else { log.append("skip=fileTransfer"); return detail }
        let previous = state.conversations[row.chatTitle]
        var history = WeChatHistory(page: detail, previous: previous)
        let p = detail.layout
        let result = Parser.extractTranscript(chatTitle: row.chatTitle, rowPreview: row.preview,
            timeLabel: row.timeLabel, readout: detail.screen, minContentX: p.isSplitView ? p.listWidth : 0,
            maxContentX: p.sideRail ? p.listWidth : detail.screen.viewWidth)
        if previous?.lastDetailFingerprint == result.fingerprint { history.stop = "duplicate" }
        if detail.screen.rowEdges.isEmpty || history.newest.isEmpty { history.stop = "single" }
        let page = try await readEarlier(row, detail, &history)
        log.append("history pages=\(1 + history.moved) stop=\(history.stop ?? "limit") lines=\(history.lines.count)")
        state.conversations[row.chatTitle] = WeChatConversationDigest(chatTitle: row.chatTitle,
            lastPreview: ClipboardCapture.sha256(row.normalizedPreview), lastTimeLabel: row.timeLabel,
            lastDetailFingerprint: result.fingerprint, recentLineHashes: WeChatHistory.hashes(history.newest),
            updatedAt: Date().timeIntervalSince1970 * 1000)
        guard previous?.lastDetailFingerprint != result.fingerprint else { return page }
        let header = result.transcript.components(separatedBy: "\n")[0]
        let text = history.newest.isEmpty ? result.transcript :
            ([header] + history.lines.map { "- " + $0.text }).joined(separator: "\n")
        guard history.newest.isEmpty || history.lines.contains(where: { $0.divider == nil }) else { return page }
        payloads.append(CapturedClipPayload(kind: .text, app: "微信", text: text,
            url: nil, language: nil, ocrText: nil, imageData: nil, imageHash: nil, thumbDataUrl: nil,
            width: nil, height: nil, source: .phoneWeChat, chatTitle: row.chatTitle))
        return page
    }

    private func readEarlier(_ row: WeChatListRow, _ start: Page, _ history: inout WeChatHistory) async throws -> Page {
        var page = start
        var steps = 0
        let started = ContinuousClock.now
        let budget = min(remainingHistoryTime, .seconds(20))
        defer { remainingHistoryTime -= started.duration(to: .now) }
        var seen = Set([WeChatHistory.hashes(history.newest)])
        while history.stop == nil && steps < 8 {
            if started.duration(to: .now) >= budget { history.stop = "budget"; break }
            progress("正在核对第 \(steps + 2) 屏聊天记录…")
            let next = try await moveHistory(page, earlier: true)
            guard WeChatHistory.compatible(page, next) else { history.stop = "pageChanged"; return next }
            steps += 1
            guard let match = WeChatHistory.displacement(page, next) else {
                history.stop = "uncertain"
                page = next
                break
            }
            log.append("overlap shift=\(match.pixels) score=\(Int(match.score * 100))")
            if match.pixels < 8 {
                steps -= 1
                history.stop = "stable"
                page = next
                break
            }
            guard try await sameConversation(row, page, next, match.pixels) else {
                history.stop = "identity"
                return next
            }
            let keys = WeChatHistory.hashes(WeChatHistory.readLines(next))
            if Set(keys).count >= 2 && !seen.insert(keys).inserted {
                history.stop = "repeat"
                page = next
                break
            }
            history.prepend(next, shift: match.pixels)
            page = next
        }
        return try await restoreHistory(start, page, steps, started)
    }

    private func restoreHistory(_ start: Page, _ current: Page, _ steps: Int, _ started: ContinuousClock.Instant) async throws -> Page {
        var page = current
        for _ in 0..<steps {
            if started.duration(to: .now) >= .seconds(40) { log.append("restore=budget"); break }
            let next = try await moveHistory(page, earlier: false)
            guard WeChatHistory.compatible(page, next) else { return next }
            page = next
            if let match = WeChatHistory.displacement(start, page), match.pixels < 8 { log.append("restore=matched"); break }
        }
        return page
    }

    private func sameConversation(_ row: WeChatListRow, _ a: Page, _ b: Page, _ shift: Int) async throws -> Bool {
        if Self.matchesDetail(row, b, boxes: b.screen.boxes) { return true }
        let previous = WeChatHistory.readLines(a)
        let aligned = WeChatHistory.readLines(b).filter { line in
            line.divider == nil && previous.contains { abs($0.y + shift - line.y) <= 6 && $0.text == line.text }
        }
        if Set(aligned.map(\.text)).count >= 2 { return true }
        return try await verify(row, b).accepted
    }

    private func moveHistory(_ page: Page, earlier: Bool) async throws -> Page {
        try Task.checkCancellation()
        if page.layout.isSplitView {
            let x = (1 + Double(page.layout.listWidth) / Double(page.screen.viewWidth)) / 2
            _ = try await client.swipe(fromX: x, fromY: earlier ? 0.32 : 0.62, toX: x,
                                       toY: earlier ? 0.62 : 0.32, ms: 550, normalized: true)
        } else {
            _ = try await client.scroll(direction: earlier ? "up" : "down",
                                        amount: Double(page.screen.viewHeight) * 0.32)
        }
        return try await read(settle: true)
    }
}
