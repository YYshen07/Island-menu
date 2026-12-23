import Foundation

extension WeChatPatrol {
    func run() async throws -> WeChatCheckOutcome {
        let started = ContinuousClock.now
        let initial = try await navigate(read())
        guard initial.screen.markedY != nil else {
            throw PhoneMirrorError.toolFailed("镜像组件缺少静音图标识别，请使用随应用安装的组件")
        }
        var top = try await toTop(initial)
        for round in 1...2 {
            pass = round
            let candidates = try await survey(top)
            let chosen = Self.pick(candidates, settings.phoneCheckMaxChatsPerRun - inspected)
            log.append("pass=\(pass) candidates=\(candidates.count) chosen=\(chosen.map(\.slotId))")
            let before = verifiedTitles.count
            top = try await returnAndInspect(chosen: chosen)
            if inspected >= settings.phoneCheckMaxChatsPerRun || chosen.isEmpty { break }
            if verifiedTitles.count - before == chosen.count { break }
        }
        state.lastCheckedAt = Date().timeIntervalSince1970 * 1000
        let elapsed = started.duration(to: .now)
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        log.append("done inspected=\(inspected) verified=\(verifiedTitles.count) captured=\(payloads.count) tapFailed=\(tapFailed) ms=\(ms)")
        return WeChatCheckOutcome(payloads: payloads, inspectedCount: inspected, checkedAt: Date())
    }

    func survey(_ start: Page) async throws -> [WeChatRowSlot] {
        var page = start
        var candidates: [WeChatRowSlot] = []
        var seen = Set<String>()
        var pinnedLastPage = false
        for index in 0..<20 {
            try Task.checkCancellation()
            let all = slots(page)
            for var slot in all where slot.eligible && !verifiedTitles.contains(slot.row.chatTitle) && seen.insert(slot.row.chatTitle).inserted {
                slot.slotId = candidates.count + 1
                candidates.append(slot)
            }
            let pinned = page.screen.boxes.contains { $0.text.contains("置顶聊天") }
            let marked = all.filter { page.screen.markedY?.contains($0.row.tapY) == true }.count
            let stop = Self.stopReason(all, pinned: pinned || (pinnedLastPage && index > 1))
            pinnedLastPage = pinned
            let stopHere = pass == 2 && stop == "unchanged" ? nil : stop
            log.append("survey=\(index) rows=\(all.count) marked=\(marked) official=\(all.filter(\.isOfficial).count) pinned=\(pinned) stop=\(stopHere ?? "no")")
            if stopHere != nil || index == 19 { break }
            progress("第 \(pass) 轮，正在自动下滑检查第 \(index + 2) 屏…")
            try await Task.sleep(for: .milliseconds(600))
            let next = try await scroll(down: true)
            if next.matches(page) { log.append("stop=stable"); break }
            page = next
        }
        return candidates
    }

    static func stopReason(_ slots: [WeChatRowSlot], pinned: Bool) -> String? {
        guard !pinned else { return nil }
        if slots.count >= 2 && slots.suffix(2).allSatisfy({ $0.row.isLongIdleTime }) { return "old" }
        if slots.count >= 3 && slots.suffix(3).allSatisfy({ !$0.hasLocalUpdate }) { return "unchanged" }
        return nil
    }

    func returnAndInspect(chosen: [WeChatRowSlot]) async throws -> Page {
        var pending = chosen
        var page = try await read()
        if page.kind != .chatList { page = try await navigate(page) }
        for _ in 0..<26 {
            let visible = Set(page.rows.map { Self.cleanedTitle($0.chatTitle) })
            for slot in pending.filter({ visible.contains(Self.cleanedTitle($0.row.chatTitle)) }) {
                let before = inspected
                let beforeTapFail = tapFailed
                page = try await inspect(slot)
                if inspected > before || tapFailed > beforeTapFail {
                    pending.removeAll { $0.slotId == slot.slotId }
                }
            }
            if page.atTop { log.append("top=search pending=\(pending.count)"); return page }
            progress("正在回到列表顶部，剩余 \(pending.count) 个会话待核对…")
            let next = try await scroll(down: false)
            if next.matches(page) { log.append("top=stable pending=\(pending.count)"); return next }
            page = next
        }
        throw PhoneMirrorError.toolFailed("未能确认微信列表顶部")
    }

    static func pick(_ slots: [WeChatRowSlot], _ budget: Int) -> [WeChatRowSlot] {
        let ranked = slots.filter(\.eligible).sorted { a, b in
            if a.isWatchlisted != b.isWatchlisted { return a.isWatchlisted }
            if (a.row.unreadCount > 0) != (b.row.unreadCount > 0) { return a.row.unreadCount > 0 }
            return a.slotId < b.slotId
        }
        return Array(ranked.prefix(max(0, budget)))
    }

    func slots(_ page: Page) -> [WeChatRowSlot] {
        Parser.buildSlots(rows: page.rows, state: state, settings: settings, profile: page.layout, screen: page.screen)
    }

    func toTop(_ start: Page) async throws -> Page {
        progress("正在回到微信消息列表顶部…")
        var page = start
        for _ in 0..<22 {
            if page.atTop { log.append("top=search"); return page }
            let next = try await scroll(down: false)
            if next.matches(page) { log.append("top=stable"); return next }
            page = next
        }
        throw PhoneMirrorError.toolFailed("未能确认微信列表顶部")
    }

    func scroll(down: Bool) async throws -> Page {
        let current = try await read()
        guard current.kind == .chatList else { return try await navigate(current) }
        let p = current.layout
        if p.isSplitView {
            let x = p.safeRowTapXRatio
            _ = try await client.swipe(fromX: x, fromY: down ? 0.7 : 0.35,
                toX: x, toY: down ? 0.35 : 0.7, ms: 550, normalized: true)
        } else {
            _ = try await client.scroll(direction: down ? "down" : "up",
                amount: Double(current.screen.viewHeight) * (pass == 1 ? p.scrollStepFraction : 0.31))
        }
        let after = try await read(settle: true)
        if after.kind == .chatList { return after }
        let retry = try await read(settle: true)
        guard retry.kind == .chatList else {
            log.append("scroll=unconfirmed")
            throw PhoneMirrorError.toolFailed("滑动后无法确认微信列表，已停止操作")
        }
        return retry
    }

    func inspect(_ selected: WeChatRowSlot) async throws -> Page {
        let initial = try await read()
        guard initial.kind == .chatList else { return try await navigate(initial) }
        guard let (slot, detail) = try await openRow(selected, from: initial) else {
            return try await navigate(read())
        }
        inspected += 1
        let identity = attemptID(for: slot.row)
        let (settled, check) = try await verifyWithSettle(slot.row, detail)
        log.append("check=\(identity) pass=\(pass) slot=\(selected.slotId) evidence=\(check.rawValue)")
        if check.accepted {
            verifiedTitles.insert(slot.row.chatTitle)
            log.append("verified=\(selected.slotId)")
            let restored = try await capture(slot.row, settled)
            return try await navigate(restored)
        }
        log.append("skip=unverified detail=\(settled.kind.rawValue)")
        return try await navigate(settled)
    }

    private func relocate(_ selected: WeChatRowSlot, on page: Page) -> WeChatRowSlot? {
        let target = Self.cleanedTitle(selected.row.chatTitle)
        return slots(page).first { $0.eligible && Self.cleanedTitle($0.row.chatTitle) == target }
    }

    private func openRow(_ selected: WeChatRowSlot, from initial: Page) async throws -> (WeChatRowSlot, Page)? {
        var page = initial
        for attempt in 1...2 {
            guard let slot = relocate(selected, on: page) else {
                log.append("skip=stale")
                return nil
            }
            progress("正在查看更新会话（\(inspected + 1)/\(settings.phoneCheckMaxChatsPerRun)）…")
            do {
                _ = try await client.tap(x: slot.tapNormalizedX, y: slot.tapNormalizedY, normalized: true, wait: true)
            } catch PhoneMirrorError.toolFailed(let message) where message.contains("tap target changed") {
                log.append("skip=frame changed before input")
                page = try await read(settle: true)
                if attempt == 1 && page.kind == .chatList { continue }
                return nil
            }
            let detail = try await read(settle: true)
            if detail.kind == .chatList && !detail.layout.isSplitView {
                log.append("tapRetry=\(selected.slotId) attempt=\(attempt)")
                page = detail
                if attempt == 1 { continue }
                tapFailed += 1
                log.append("tapFailed=\(selected.slotId)")
                return nil
            }
            return (slot, detail)
        }
        return nil
    }
}
