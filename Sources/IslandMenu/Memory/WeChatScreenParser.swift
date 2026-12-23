import Foundation

struct WeChatListRow: Equatable, Sendable {
    let chatTitle: String
    let preview: String
    let timeLabel: String
    let unreadCount: Int
    let tapX: Int
    let tapY: Int

    var normalizedPreview: String {
        preview.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isLongIdleTime: Bool {
        WeChatScreenParser.isTimestampLongIdle(timeLabel)
    }
}

enum WeChatScreenParser {
    static func tab(_ screen: MirrorScreenReadout) -> MirrorOCRBox? {
        screen.boxes.first { $0.cy > screen.viewHeight * 85 / 100 && $0.cx < screen.viewWidth / 3
            && ["微信", "wechat"].contains($0.text.lowercased()) }
    }

    static func escape(_ screen: MirrorScreenReadout) -> MirrorOCRBox? {
        screen.boxes.first { box in
            let top = box.cy < screen.viewHeight / 5
            let left = box.cx < screen.viewWidth / 4
            let right = box.cx > screen.viewWidth * 7 / 10
            if top && (left || right) && ["取消", "关闭", "返回", "cancel", "<", "〈"].contains(box.text.lowercased()) {
                return true
            }
            return screen.boxes.count < 16 && box.cy > screen.viewHeight / 2 &&
                abs(box.cx - screen.viewWidth / 2) < screen.viewWidth / 5 &&
                ["我知道了", "以后再说", "暂不", "取消"].contains(box.text)
        }
    }

    static func screenStructureHash(readout: MirrorScreenReadout) -> String {
        let profile = WeChatLayoutProfile.resolve(readout)
        let tokens = readout.boxes.filter {
            (!profile.sideRail || $0.cx < profile.listWidth) && $0.cy > readout.viewHeight / 22 &&
                $0.conf >= 50 && !looksLikeTimestamp($0.text)
        }.map { $0.text.replacingOccurrences(of: #"[0-9]+"#, with: "", options: .regularExpression) }
        return ClipboardCapture.sha256(tokens.sorted().joined(separator: "|") + String(describing: readout.backY))
    }

    static func detectSplitBoundaryX(readout: MirrorScreenReadout) -> Int? {
        let w = readout.viewWidth
        let h = readout.viewHeight
        let minY = Int(Double(h) * 0.13)
        let maxY = Int(Double(h) * 0.87)
        let midTimes = readout.boxes.filter { b in
            b.cy >= minY && b.cy <= maxY
                && b.cx >= Int(Double(w) * 0.26) && b.cx <= Int(Double(w) * 0.58)
                && looksLikeTimestamp(b.text)
                && readout.boxes.contains {
                    $0 != b && abs($0.cy - b.cy) <= 16 && $0.minX < w * 24 / 100
                        && $0.maxX <= b.minX && !looksLikeTimestamp($0.text)
                }
        }
        let rightTimes = readout.boxes.filter { b in
            b.cy >= minY && b.cy <= maxY
                && b.cx >= Int(Double(w) * 0.68)
                && looksLikeTimestamp(b.text)
        }
        guard midTimes.count >= 2, midTimes.count > rightTimes.count,
              let maxRight = midTimes.map(\.maxX).max() else { return nil }
        return min(w - 1, maxRight + Int(Double(w) * 0.04))
    }

    static func isMenu(_ screen: MirrorScreenReadout) -> Bool {
        let words = Set(screen.boxes.map(\.text))
        let popup = words.contains { $0.contains("发起群聊") } && words.contains { $0.contains("添加朋友") }
        return popup &&
            screen.boxes.contains { $0.text.hasPrefix("微信") && $0.cy < screen.viewHeight / 7 }
    }

    // A clipped first row can be fused with the title by Vision while scrolling.
    static func hasRailList(_ screen: MirrorScreenReadout, _ p: WeChatLayoutProfile,
                            _ rows: [WeChatListRow]) -> Bool {
        guard p.sideRail, rows.count >= 2 else { return false }
        let w = screen.viewWidth, h = screen.viewHeight
        let rail = screen.boxes.filter { $0.cx > p.listWidth }
        let badge = rail.contains { $0.cx > w * 9 / 10 && abs($0.cy - h * 68 / 100) < h / 24 &&
            $0.text.contains(where: { $0.isNumber }) }
        let titleCount = screen.boxes.contains { $0.cy < h / 9 && $0.cx < p.listWidth &&
            $0.text.range(of: #"[（(]\d+\+?[）)]"#, options: .regularExpression) != nil }
        let controls = rail.filter { $0.cy > h / 4 && $0.cy < h / 2 }.count
        // On Duo the entire header can disappear under the clipped first row.
        let pitch = Double(p.listWidth) * 94 / 332
        let aligned = zip(rows, rows.dropFirst()).filter { a, b in
            abs(Double(b.tapY - a.tapY) - pitch) < pitch * 0.12
        }.count
        return badge && (titleCount || (controls >= 2 && rows.count >= 3) || aligned >= 2)
    }

    static func classify(_ screen: MirrorScreenReadout, _ p: WeChatLayoutProfile) -> WeChatPageKind {
        let h = screen.viewHeight
        let boxes = screen.boxes.filter { $0.cx < p.listWidth }
        let top = boxes.filter { Double($0.cy) < Double(h) * p.topBarMaxYRatio }.map { $0.text.lowercased() }
        let bottom = Set(boxes.filter { $0.cy > h * 85 / 100 }.map { $0.text.lowercased() })
        let tabs = bottom.intersection(["微信","通讯录","发现","我","wechat","contacts","discover","me"]).count >= 2
        let title = top.contains { $0.range(of: #"^(微信|wechat)\s*([（(]\d+\+?[）)])?$"#, options: .regularExpression) != nil }
        let words = Set(boxes.map(\.text))
        let search = top.contains { $0.contains("搜索") || $0 == "search" }
        if isMenu(screen) { return .popup }
        if let button = escape(screen), button.text == "取消" || button.text.lowercased() == "cancel" {
            return search ? .searchPage : .popup
        }
        if screen.fullWidthChat { return .insideChat }
        // A plus in the rail can resemble a chevron. Require list evidence before treating it as navigation.
        let rows = parseListRows(screen, p)
        if !rows.isEmpty && (title || screen.chatTabs) { return .chatList }
        if !search && !rows.isEmpty && (tabs || hasRailList(screen, p, rows)) { return .chatList }
        if !search && title && (tabs || screen.chatTabs) { return .chatList }
        if p.sideRail && !screen.backY.isEmpty { return search ? .searchPage : .insideChat }
        if (tabs || p.sideRail) && (top.contains(where: { ["通讯录","发现","contacts","discover"].contains($0) }) ||
            (boxes.contains { $0.text.hasPrefix("微信号") } && !words.isDisjoint(with: ["服务","设置","收藏"])) ||
            (!title && words.intersection(["朋友圈","视频号","扫一扫","看一看","搜一搜","小程序"]).count >= 3)) {
            return .otherTab
        }
        if tabs && !title { return .otherTab }
        if search { return .searchPage }
        if escape(screen) != nil { return .popup }
        if top.contains(where: { $0.contains("小程序") }) { return .miniProgram }
        if !bottom.isDisjoint(with: ["按住说话","发送","send"]) { return .insideChat }
        return boxes.count <= 2 ? .mediaPreview : .notWeChat
    }

    static func buildSlots(rows: [WeChatListRow], state: WeChatCheckState, settings: MemorySettings,
                           profile: WeChatLayoutProfile, screen: MirrorScreenReadout) -> [WeChatRowSlot] {
        let tags = settings.watchlistTags.map { $0.lowercased() }
        let counts = Dictionary(grouping: rows, by: \.chatTitle)
        return rows.enumerated().map { offset, row in
            let watched = matchesWatchlist(row.chatTitle, tags: tags)
            let official = isOfficialOrPromo(row.chatTitle, ignoreNotifications: settings.phoneCheckIgnoreOfficial)
            let changed = rowHasUpdate(row, previous: state.conversations[row.chatTitle])
            let marked = screen.markedY?.contains(row.tapY) ?? true
            let allowed = !official && !marked && !row.isLongIdleTime && changed &&
                (settings.phoneCheckScope == .allUpdated || watched) && counts[row.chatTitle]?.count == 1 &&
                !row.preview.contains("免打扰") && !row.preview.contains("🔕") &&
                extractBracketUnreadCount(row.preview) == 0
            return WeChatRowSlot(slotId: offset + 1, row: row, tapNormalizedX: profile.safeRowTapXRatio,
                tapNormalizedY: Double(row.tapY) / Double(screen.viewHeight), hasLocalUpdate: changed,
                isOfficial: official, isWatchlisted: watched, eligible: allowed)
        }
    }

    static func parseListRows(_ screen: MirrorScreenReadout, _ p: WeChatLayoutProfile) -> [WeChatListRow] {
        let width = p.listWidth, h = screen.viewHeight
        let minY = Int(Double(h) * p.topBarMaxYRatio)
        let maxY = Int(Double(h) * p.bottomBarMinYRatio)
        let body = screen.boxes.filter { $0.cy >= minY && $0.cy < maxY && $0.maxX <= width + 2 }
        let times = body.filter { $0.maxX >= width * 84 / 100 && looksLikeTimestamp($0.text) }
        let span = p.sideRail ? width / 7 : max(23, width / 10)
        return times.sorted { $0.cy < $1.cy }.compactMap { time in
            guard time.cy + span * 3 / 4 < maxY else { return nil }
            if screen.chatTabs && !p.sideRail && time.cy >= h * 63 / 100 { return nil }
            let candidates = body.filter { $0.minX > width / 7 && $0 != time && $0.cx < width * 86 / 100 }
            let titles = candidates.filter { abs($0.cy - time.cy) <= span / 4 && $0.minX < time.minX }
                .sorted { $0.cx < $1.cx }
            guard let first = titles.first, first.minX < width * 42 / 100 else { return nil }
            let title = titles.map(\.text).joined(separator: " ")
            guard title.count <= 40, !title.contains("置顶聊天"), title != "搜索" else { return nil }
            let preview = candidates.filter {
                $0.cy > time.cy + span / 4 && $0.cy <= time.cy + span && $0.minX >= first.minX - 10
            }.sorted { $0.cx < $1.cx }.map(\.text).joined(separator: " ")
            let badge = body.first { $0.cx < width / 4 && abs($0.cy - time.cy) < span / 2 && parseBadgeCount($0.text) > 0 }
            return WeChatListRow(chatTitle: title, preview: preview, timeLabel: time.text,
                unreadCount: badge.map { parseBadgeCount($0.text) } ?? 0, tapX: first.cx, tapY: time.cy)
        }
    }

    static func rowHasUpdate(_ row: WeChatListRow, previous: WeChatConversationDigest?, now: Date = Date()) -> Bool {
        guard !row.isLongIdleTime else { return false }
        guard let previous else { return true }
        let preview = row.normalizedPreview
        let samePreview = !preview.isEmpty && (previous.lastPreview == preview ||
            previous.lastPreview == ClipboardCapture.sha256(preview))
        if !preview.isEmpty && !samePreview { return true }
        if samePreview && !isGenericMediaPreview(preview) {
            if row.timeLabel == previous.lastTimeLabel { return false }
            if isRelativeTime(previous.lastTimeLabel) && clockMatchesSaved(row.timeLabel, savedMs: previous.updatedAt, now: now) {
                return false
            }
        }
        if !isRelativeTime(previous.lastTimeLabel) && isRelativeTime(row.timeLabel) { return true }
        return row.timeLabel != previous.lastTimeLabel && !row.timeLabel.contains("前")
    }

    private static func isRelativeTime(_ label: String) -> Bool {
        label == "刚刚" || label.contains("分钟前")
    }

    private static func isGenericMediaPreview(_ preview: String) -> Bool {
        let compact = WeChatPatrol.compact(preview)
        return ["图片", "语音", "视频", "动画表情", "表情"].contains(compact)
    }

    private static func clockMatchesSaved(_ timeLabel: String, savedMs: Double, now: Date) -> Bool {
        guard savedMs > 0, let minutesAgo = parseTodayMinutesAgo(timeLabel.replacingOccurrences(of: "：", with: ":").filter { !$0.isWhitespace }, now: now) else {
            return false
        }
        let savedAgo = Int((now.timeIntervalSince1970 - savedMs / 1000) / 60)
        return abs(minutesAgo - savedAgo) <= 10
    }

    static func extractTranscript(
        chatTitle: String,
        rowPreview: String,
        timeLabel: String,
        readout: MirrorScreenReadout,
        minContentX: Int = 0, maxContentX: Int
    ) -> (transcript: String, fingerprint: String) {
        let cleaned = chatLines(readout, minContentX, maxContentX).map(\.text)
        let effective = cleaned.isEmpty ? (rowPreview.isEmpty ? ["（新消息，详见手机微信）"] : [rowPreview]) : Array(cleaned.suffix(18))

        let stamp = timeLabel.isEmpty ? MemoryDate.exactTime() : timeLabel
        let header = "【微信会话】\(chatTitle)（\(stamp)）"
        let transcript = ([header] + effective.map { "- \($0)" }).joined(separator: "\n")
        let fingerprint = ClipboardCapture.sha256("\(chatTitle)|\(effective.joined(separator: "\n"))")
        return (transcript, fingerprint)
    }

    static func chatLines(_ readout: MirrorScreenReadout, _ minContentX: Int, _ maxContentX: Int) -> [ChatLine] {
        let w = maxContentX
        let h = readout.viewHeight
        let minY = Int(Double(h) * 0.13)
        let maxY = Int(Double(h) * 0.90)
        let body = readout.boxes
            .filter { $0.cy >= minY && $0.cy <= maxY && $0.minX >= minContentX && $0.maxX <= maxContentX }
            .sorted { ($0.cy, $0.cx) < ($1.cy, $1.cx) }

        var lines: [ChatLine] = []
        var currentLine: [MirrorOCRBox] = []
        let paneWidth = max(1, w - minContentX)
        func line(_ boxes: [MirrorOCRBox]) -> ChatLine {
            let value = formatLine(boxes, minXOffset: minContentX, paneWidth: paneWidth)
            return ChatLine(y: boxes[0].cy, text: value)
        }
        for box in body {
            if let last = currentLine.last, abs(box.cy - last.cy) <= 9 {
                currentLine.append(box)
            } else {
                if !currentLine.isEmpty { lines.append(line(currentLine)) }
                currentLine = [box]
            }
        }
        if !currentLine.isEmpty { lines.append(line(currentLine)) }
        return lines
    }

    private static func formatLine(_ boxes: [MirrorOCRBox], minXOffset: Int, paneWidth: Int) -> String {
        let ordered = boxes.sorted { $0.cx < $1.cx }
        let text = ordered.map(\.text).joined(separator: " ").components(separatedBy: .newlines).joined(separator: " ")
        let minX = (ordered.map(\.minX).min() ?? minXOffset) - minXOffset
        let maxX = (ordered.map(\.maxX).max() ?? minXOffset) - minXOffset
        let isTimeDivider = ordered.count == 1 && !ordered[0].greenBubble &&
            abs(minX + maxX - paneWidth) < paneWidth / 6 &&
            (looksLikeTimestamp(text) || text.range(of: #"^(昨天|前天|星期.|周.|\d+月\d+日)\s*.*\d[:：]\d{2}$"#,
                                                   options: .regularExpression) != nil)
        if isTimeDivider { return "[\(text)]" }
        let rightAligned = maxX > paneWidth * 7 / 10 && maxX < paneWidth * 94 / 100
        if rightAligned && ordered.allSatisfy(\.greenBubble) { return "[本人] \(text)" }
        if minX < paneWidth / 4 && maxX < paneWidth * 3 / 4 { return "[左侧] \(text)" }
        return "[不明] \(text)"
    }

    static func isTimestampLongIdle(_ raw: String, now: Date = Date(), thresholdMinutes: Int = 360) -> Bool {
        let t = raw.replacingOccurrences(of: "：", with: ":").filter { !$0.isWhitespace }
        guard !t.isEmpty else { return false }
        if t.hasSuffix("分钟前"), let minutes = Int(t.dropLast(3)) { return minutes > thresholdMinutes }
        if t == "刚刚" { return false }
        if t.hasPrefix("昨天"), let elapsed = parseTodayMinutesAgo(String(t.dropFirst(2)), now: now) {
            let today = Calendar.current.dateComponents([.hour, .minute], from: now)
            let sinceMidnight = (today.hour ?? 0) * 60 + (today.minute ?? 0)
            return elapsed <= sinceMidnight || elapsed > thresholdMinutes
        }
        if ["昨天", "前天", "星期", "周", "月", "/"].contains(where: { t.contains($0) }) {
            return true
        }
        guard let minutesAgo = parseTodayMinutesAgo(t, now: now) else { return false }
        return minutesAgo > thresholdMinutes
    }

    private static func parseTodayMinutesAgo(_ text: String, now: Date) -> Int? {
        guard let rx = try? NSRegularExpression(pattern: #"^(凌晨|上午|中午|下午|晚上)?\s*(\d{1,2}):(\d{2})$"#),
              let match = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hRange = Range(match.range(at: 2), in: text),
              let mRange = Range(match.range(at: 3), in: text),
              var hour = Int(text[hRange]),
              let minute = Int(text[mRange]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        if match.range(at: 1).location != NSNotFound, let pRange = Range(match.range(at: 1), in: text) {
            let period = String(text[pRange])
            if (period == "下午" || period == "晚上") && hour < 12 { hour += 12 }
            else if period == "中午" && hour < 11 { hour += 12 }
            else if period == "凌晨" && hour == 12 { hour = 0 }
        }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        let nowTotal = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let msgTotal = hour * 60 + minute
        return msgTotal <= nowTotal ? (nowTotal - msgTotal) : (nowTotal + 1440 - msgTotal)
    }

    private static func matchesWatchlist(_ title: String, tags: [String]) -> Bool {
        guard !tags.isEmpty else { return false }
        let lower = title.lowercased()
        return tags.contains { lower.contains($0) }
    }

    static func isFileTransfer(_ title: String) -> Bool {
        let key = WeChatPatrol.compact(title)
        return ["文件传输助手", "文件傳輸助手", "檔案傳輸助手", "filetransfer", "filehelper"].contains { key.contains($0) }
    }

    private static func isOfficialOrPromo(_ title: String, ignoreNotifications: Bool) -> Bool {
        if isFileTransfer(title) { return true }
        let name = title.filter { !$0.isWhitespace }.lowercased()
        let blocked = ["公众号", "公眾號", "服务号", "服務號", "订阅号", "訂閱號", "折叠", "摺疊",
                       "免打扰", "🔕", "officialaccounts", "serviceaccount", "subscriptions"]
        if blocked.contains(where: { name.contains($0) }) { return true }
        return ignoreNotifications && ["服务通知", "微信运动", "微信团队", "腾讯新闻", "微信支付"].contains { name.contains($0) }
    }

    static func looksLikeTimestamp(_ text: String) -> Bool {
        let t = text.replacingOccurrences(of: "：", with: ":").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("昨天"), parseTodayMinutesAgo(String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces), now: Date()) != nil { return true }
        if ["昨天", "前天", "刚刚"].contains(t) || t.range(of: #"^\d+分钟前$"#, options: .regularExpression) != nil { return true }
        let pattern = #"^((?:凌晨|上午|中午|下午|晚上)?\s*\d{1,2}:\d{2}|星期[一二三四五六日天]|周[一二三四五六日天]|\d{1,2}月\d{1,2}日|\d{2,4}/\d{1,2}(/\d{1,2})?)$"#
        return t.range(of: pattern, options: .regularExpression) != nil
    }

    private static func parseBadgeCount(_ text: String) -> Int {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean == "99+" { return 99 }
        guard clean.count <= 3, let n = Int(clean), n > 0 else { return 0 }
        return n
    }

    private static func extractBracketUnreadCount(_ preview: String) -> Int {
        guard let rx = try? NSRegularExpression(pattern: #"[\[【［]\s*(\d+)\+?\s*条[\]】］]?"#),
              let match = rx.firstMatch(in: preview, range: NSRange(preview.startIndex..., in: preview)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: preview) else { return 0 }
        return Int(preview[range]) ?? 0
    }
}
