import AppKit

extension MemoryEngine {
    func performSummary() async {
        rollDayIfNeeded()
        let cfg = settings
        let initialPending = todayClips.filter { !$0.summarized }.count
        guard initialPending > 0 else { flashToast("暂无待整理记录"); return }

        isBusy = true
        lastError = nil
        modelStatus = inference.hasOwnedServer ? .inferring : .starting
        if #available(macOS 27.3, *) {
            (liveActivity as? MemoryLiveActivity)?.showSummarizing(itemCount: initialPending)
        }
        defer {
            isBusy = false
            resetNextRun()
            scheduleIdleRelease()
        }

        do {
            let owned = try await inference.ensureReady(settings: cfg)
            modelStatus = .inferring
            let (totalAffectedIds, totalProcessedClips) = try await drainPending(cfg)
            modelStatus = owned ? .ready : .external
            if !totalAffectedIds.isEmpty {
                if #available(macOS 27.3, *) {
                    let firstTitle = totalAffectedIds.last.flatMap { id in summaries.first(where: { $0.id == id })?.title } ?? ""
                    (liveActivity as? MemoryLiveActivity)?.showCompleted(
                        itemCount: max(totalProcessedClips, 1),
                        cardCount: Set(totalAffectedIds).count,
                        headline: firstTitle
                    )
                }
            } else {
                if #available(macOS 27.3, *) { (liveActivity as? MemoryLiveActivity)?.dismiss() }
            }
        } catch is CancellationError {
            modelStatus = inference.hasOwnedServer ? .ready : .idle
            if #available(macOS 27.3, *) { (liveActivity as? MemoryLiveActivity)?.dismiss() }
        } catch {
            lastError = error.localizedDescription
            modelStatus = .error
            if #available(macOS 27.3, *) { (liveActivity as? MemoryLiveActivity)?.dismiss() }
        }
    }

    private func drainPending(_ cfg: MemorySettings) async throws -> ([String], Int) {
        var totalAffectedIds: [String] = []
        var totalProcessedClips = 0

        var skippedClipIds: Set<String> = []
        var failedThisRun = 0
        for _ in 0..<24 {
            try Task.checkCancellation()
            rollDayIfNeeded()
            let runDateKey = todayKey
            let pendingOrdered = Array(todayClips.filter { !$0.summarized && !skippedClipIds.contains($0.id) }.reversed())
            guard !pendingOrdered.isEmpty else { break }

            let perItemLimit = singleClipCharLimit(contextLength: cfg.contextLength)
            let first = pendingOrdered[0]
            let firstLen = (first.text?.count ?? 0) + (first.ocrText?.count ?? 0)
            if firstLen > perItemLimit {
                if cfg.longClipStrategy == .skip {
                    skippedClipIds.insert(first.id)
                    failedClipErrors[first.id] = "超过上下文上限（\(firstLen) 字），已按设置跳过"
                    continue
                }
                do {
                    let affected = try await summarizeOversizedClip(first, dateKey: runDateKey, cfg: cfg, limit: perItemLimit)
                    if affected.isEmpty {
                        skippedClipIds.insert(first.id)
                        failedClipErrors[first.id] = "未生成有效摘要"
                        failedThisRun += 1
                        continue
                    }
                    failedClipErrors.removeValue(forKey: first.id)
                    totalAffectedIds.append(contentsOf: affected)
                    totalProcessedClips += 1
                    await autoWriteSchedules(for: affected, initialCalendarId: cfg.appleCalendarId)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    skippedClipIds.insert(first.id)
                    failedClipErrors[first.id] = error.localizedDescription
                    failedThisRun += 1
                }
                continue
            }

            try await processBatch(pendingOrdered, cfg, runDateKey, perItemLimit, &skippedClipIds,
                                   &totalAffectedIds, &totalProcessedClips, &failedThisRun)
        }
        reportFailures(failedThisRun, skippedClipIds, totalAffectedIds)
        return (totalAffectedIds, totalProcessedClips)
    }

    private func reportFailures(_ failedThisRun: Int, _ skippedClipIds: Set<String>, _ totalAffectedIds: [String]) {
        if failedThisRun > 0 && totalAffectedIds.isEmpty {
            lastError = "\(failedThisRun) 条总结失败，已在左侧标红"
        } else if !skippedClipIds.isEmpty && totalAffectedIds.isEmpty {
            flashToast("已跳过 \(skippedClipIds.count) 条超长记录")
        }
    }

    private func processBatch(_ pendingOrdered: [ClipItem], _ cfg: MemorySettings, _ runDateKey: String,
                              _ perItemLimit: Int, _ skippedClipIds: inout Set<String>, _ totalAffectedIds: inout [String],
                              _ totalProcessedClips: inout Int, _ failedThisRun: inout Int) async throws {
        let batch = selectBatch(from: pendingOrdered, contextLength: cfg.contextLength, perItemLimit: perItemLimit)
        guard !batch.isEmpty else { return }
        let pendingBefore = pendingOrdered.count
        do {
            let affectedIds = try await summarizeNormalBatch(batch, dateKey: runDateKey, cfg: cfg)
            guard !affectedIds.isEmpty else {
                for c in batch {
                    skippedClipIds.insert(c.id)
                    failedClipErrors[c.id] = "未生成有效摘要"
                }
                failedThisRun += batch.count
                return
            }
            for c in batch { failedClipErrors.removeValue(forKey: c.id) }
            totalAffectedIds.append(contentsOf: affectedIds)
            let pendingAfter = todayClips.filter { !$0.summarized && !skippedClipIds.contains($0.id) }.count
            totalProcessedClips += max(0, pendingBefore - pendingAfter)
            await autoWriteSchedules(for: affectedIds, initialCalendarId: cfg.appleCalendarId)
            if pendingAfter >= pendingBefore {
                // Mark uncovered clips in this batch so we don't spin infinitely.
                for c in batch where !todayClips.contains(where: { $0.id == c.id && $0.summarized }) {
                    skippedClipIds.insert(c.id)
                    failedClipErrors[c.id] = "模型未归属该条记录，请重试"
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            for c in batch {
                skippedClipIds.insert(c.id)
                failedClipErrors[c.id] = error.localizedDescription
            }
            failedThisRun += batch.count
        }
    }

    func performProbe() async {
        let cfg = settings
        isBusy = true; lastError = nil; probeResult = nil
        modelStatus = inference.hasOwnedServer ? .inferring : .starting
        defer {
            isBusy = false
            scheduleIdleRelease()
        }
        do {
            guard let fixture = ClipboardCapture.runSyntheticOCRFixture() else { throw LocalInferenceError.emptyResponse }
            let owned = try await inference.ensureReady(settings: cfg)
            modelStatus = .inferring
            let answer = try await inference.probe(ocrText: fixture.ocr, imageBase64: fixture.jpegBase64, settings: cfg)
            probeResult = "通过 · OCR：「\(fixture.ocr)」 · 模型：\(answer.prefix(60))"
            modelStatus = owned ? .ready : .external
        } catch {
            probeResult = "失败：\(error.localizedDescription)"
            lastError = error.localizedDescription
            modelStatus = .error
        }
    }

    private func applyDrafts(_ drafts: [ParsedCardDraft], batch: [ClipItem], dateKey: String, cfg: MemorySettings) -> [String] {
        let now = Date()
        let ms = Double(Int64(now.timeIntervalSince1970 * 1000))
        let exact = MemoryDate.exactTime(for: now)
        var touchedIds: [String] = []
        let liveClipIds = Set((dateKey == todayKey ? todayClips : clips(for: dateKey)).map(\.id))

        for draft in drafts {
            let cardClips = draft.sourceIndices.compactMap { idx -> ClipItem? in
                let i = idx - 1
                return batch.indices.contains(i) ? batch[i] : nil
            }
            // Discard any card referencing a clip that was deleted while the model was running.
            guard !cardClips.isEmpty, cardClips.allSatisfy({ liveClipIds.contains($0.id) }) else { continue }
            let id = applyCard(draft, cardClips, cfg, dateKey, ms, exact)
            touchedIds.append(id)
            markClipsSummarized(cardClips.map(\.id), summaryId: id)
        }
        return touchedIds
    }

    private func applyCard(_ draft: ParsedCardDraft, _ cardClips: [ClipItem], _ cfg: MemorySettings,
                           _ dateKey: String, _ ms: Double, _ exact: String) -> String {
        let cats = cfg.sensitiveCategories
        let tags = cfg.customRuleTags
        let cardClipIds = cardClips.map(\.id)
        let safeTitle = SensitiveRedactor.redact(draft.title, categories: cats, customTags: tags)
        let safeSummary = SensitiveRedactor.redact(draft.summary, categories: cats, customTags: tags)
        let hasSensitive = draft.hasSensitive || safeTitle.hit || safeSummary.hit

        if let mergeId = draft.mergeWithId, let targetIdx = summaries.firstIndex(where: { $0.id == mergeId }) {
            var target = summaries.remove(at: targetIdx)
            let oldSet = Set(target.clipIds)
            let addedImgs = cardClips.filter { !oldSet.contains($0.id) && ($0.kind == .image || $0.kind == .pdf) }.count
            target.title = safeTitle.text.isEmpty ? target.title : safeTitle.text
            target.summary = String(safeSummary.text.prefix(4000))
            target.createdAt = ms; target.exactTime = exact
            target.clipIds = Array(NSOrderedSet(array: target.clipIds + cardClipIds)) as? [String] ?? (target.clipIds + cardClipIds)
            target.itemCount = target.clipIds.count
            target.imageCount += addedImgs
            let mergedKinds = Set(target.categories).union(cardClips.map(\.kind))
            target.categories = ClipKind.allCases.filter { mergedKinds.contains($0) }
            let mergedSources = Set(target.sources).union(cardClips.map(\.source))
            target.sources = MemorySource.allCases.filter { mergedSources.contains($0) }
            target.addCandidates(draft.schedules, settings: cfg, clips: cardClips)
            if hasSensitive { target.hasSensitive = true }
            summaries.insert(target, at: 0)
            return target.id
        } else {
            let entryId = "mem-\(Int64(ms))-\(UUID().uuidString.prefix(6).lowercased())"
            let entrySources = MemorySource.allCases.filter { src in cardClips.contains { $0.source == src } }
            let fallbackTitle = entrySources == [.phoneWeChat]
                ? "微信消息摘要 · \(cardClips.count) 个会话"
                : "剪贴板摘要 · \(cardClips.count) 条"
            var entry = MemoryEntry(
                id: entryId, dateKey: dateKey, createdAt: ms, exactTime: exact,
                title: safeTitle.text.isEmpty ? fallbackTitle : safeTitle.text,
                summary: String(safeSummary.text.prefix(4000)), schedules: [],
                categories: ClipKind.allCases.filter { k in cardClips.contains { $0.kind == k } },
                clipIds: cardClipIds, itemCount: cardClips.count,
                imageCount: cardClips.filter { $0.kind == .image || $0.kind == .pdf }.count,
                hasSensitive: hasSensitive,
                sources: entrySources.isEmpty ? [.clipboard] : entrySources
            )
            entry.addCandidates(draft.schedules, settings: cfg, clips: cardClips)
            summaries.insert(entry, at: 0)
            return entry.id
        }
    }

    private func markClipsSummarized(_ ids: [String], summaryId: String) {
        for id in ids {
            if let idx = todayClips.firstIndex(where: { $0.id == id }) {
                todayClips[idx].summarized = true
                todayClips[idx].summaryId = summaryId
            }
        }
    }

    private func summarizeNormalBatch(_ batch: [ClipItem], dateKey: String, cfg: MemorySettings) async throws -> [String] {
        let inputItems = batch.enumerated().map { offset, clip in
            makeInferenceItem(clip, index: offset + 1, overrideText: nil, includeImage: true, cfg: cfg)
        }
        let existingCtx = summaries.filter { $0.dateKey == dateKey && $0.isFromPhoneCheck == (batch.first?.source == .phoneWeChat) }.prefix(12)
            .map { ExistingMemoryContext(id: $0.id, title: $0.title, summary: $0.summary) }
        let drafts: [ParsedCardDraft]
        do {
            drafts = try await inference.summarize(items: inputItems, settings: cfg, existingMemories: existingCtx)
        } catch LocalInferenceError.outputTruncated where batch.count > 1 {
            // Auto-halve batch when multi-item output gets truncated.
            let half = Array(batch.prefix(max(1, batch.count / 2)))
            return try await summarizeNormalBatch(half, dateKey: dateKey, cfg: cfg)
        } catch LocalInferenceError.invalidOutput where batch.count > 1 {
            // Auto-halve batch so one problematic clip does not fail the entire batch.
            let half = Array(batch.prefix(max(1, batch.count / 2)))
            return try await summarizeNormalBatch(half, dateKey: dateKey, cfg: cfg)
        }
        return try commitDrafts(drafts, batch: batch, dateKey: dateKey, cfg: cfg)
    }

    private func summarizeOversizedClip(_ clip: ClipItem, dateKey: String, cfg: MemorySettings, limit: Int) async throws -> [String] {
        let fullText = [clip.text ?? "", clip.ocrText ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        let chunks = Self.splitTextIntoChunks(fullText, maxChars: max(2000, limit - 400))
        var targetEntryId: String?
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let header = "[长内容分段 \(i + 1)/\(chunks.count)]\n\(chunk)"
            let item = makeInferenceItem(clip, index: 1, overrideText: header, includeImage: i == 0, cfg: cfg)
            let existingCtx = summaries.filter { $0.dateKey == dateKey && $0.isFromPhoneCheck == (clip.source == .phoneWeChat) }.prefix(12)
                .map { ExistingMemoryContext(id: $0.id, title: $0.title, summary: $0.summary) }
            var drafts = try await inference.summarize(items: [item], settings: cfg, existingMemories: existingCtx)
            if let anchorId = targetEntryId {
                drafts = drafts.map { d in
                    ParsedCardDraft(
                        mergeWithId: anchorId, sourceIndices: d.sourceIndices,
                        title: d.title, summary: d.summary, schedules: d.schedules, hasSensitive: d.hasSensitive
                    )
                }
            }
            let affected = try commitDrafts(drafts, batch: [clip], dateKey: dateKey, cfg: cfg)
            if targetEntryId == nil { targetEntryId = affected.first }
        }
        return targetEntryId.map { [$0] } ?? []
    }

    private func makeInferenceItem(_ clip: ClipItem, index: Int, overrideText: String?, includeImage: Bool, cfg: MemorySettings) -> InferenceInputItem {
        let cats = cfg.sensitiveCategories
        let tags = cfg.customRuleTags
        let applyRedact = cfg.preCaptureRedaction && (!cats.isEmpty || !tags.isEmpty)
        let rawText = overrideText ?? (clip.text ?? "")
        let rawOcr = overrideText == nil ? (clip.ocrText ?? "") : ""
        let textRes: (text: String, hit: Bool) = applyRedact ? SensitiveRedactor.redact(rawText, categories: cats, customTags: tags) : (rawText, false)
        let ocrRes: (text: String, hit: Bool) = applyRedact ? SensitiveRedactor.redact(rawOcr, categories: cats, customTags: tags) : (rawOcr, false)
        let b64 = (includeImage && (clip.kind == .image || clip.kind == .pdf) && !ocrRes.hit) ? store.loadImageBase64(for: clip.id) : nil
        return InferenceInputItem(
            index: index, time: "\(clip.dateKey) \(clip.exactTime)",
            count: clip.count, kind: clip.kind, app: clip.app,
            text: textRes.text, ocr: ocrRes.text, imageBase64: b64,
            source: clip.source, chatTitle: clip.chatTitle
        )
    }

    private func commitDrafts(_ drafts: [ParsedCardDraft], batch: [ClipItem], dateKey: String, cfg: MemorySettings) throws -> [String] {
        let previousSummaries = summaries
        let previousClips = todayClips
        let affectedIds = applyDrafts(drafts, batch: batch, dateKey: dateKey, cfg: cfg)
        guard !affectedIds.isEmpty else { return [] }
        guard store.saveSummaries(summaries) else {
            summaries = previousSummaries
            todayClips = previousClips
            throw NSError(domain: "IslandMenu.Memory", code: 1, userInfo: [NSLocalizedDescriptionKey: "保存摘要失败，请检查磁盘空间或权限后重试"])
        }
        if dateKey == todayKey, !store.saveDayClips(todayKey, todayClips) {
            lastError = "摘要已保存，但更新来源状态失败"
        }
        updateCalendarDay(dateKey)
        return affectedIds
    }

    private func singleClipCharLimit(contextLength: Int) -> Int {
        min(max(2800, Int(Double(contextLength) * 0.5)), 8000)
    }

    private static func splitTextIntoChunks(_ text: String, maxChars: Int) -> [String] {
        guard text.count > maxChars else { return [text] }
        var chunks: [String] = []
        var current = ""
        for para in text.components(separatedBy: "\n") {
            if para.count > maxChars {
                if !current.isEmpty { chunks.append(current); current = "" }
                var start = para.startIndex
                while start < para.endIndex {
                    let end = para.index(start, offsetBy: maxChars, limitedBy: para.endIndex) ?? para.endIndex
                    chunks.append(String(para[start..<end]))
                    start = end
                }
            } else if !current.isEmpty && current.count + para.count + 1 > maxChars {
                chunks.append(current)
                current = para
            } else {
                current = current.isEmpty ? para : "\(current)\n\(para)"
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    // MARK: - Scheduling, Power & Sleep

    /// Long clips (>1500 chars) and image/PDF clips run 1-by-1; only short snippets batch together (max 5 items / 3500 chars).
    private func selectBatch(from clips: [ClipItem], contextLength: Int, perItemLimit: Int) -> [ClipItem] {
        let shortBatchBudget = min(perItemLimit, 3500)
        var size = 0
        var out: [ClipItem] = []
        for clip in clips where !clip.summarized {
            if let first = out.first, clip.source != first.source { break }
            let len = (clip.text?.count ?? 0) + (clip.ocrText?.count ?? 0)
            let isHeavy = len > 1500 || clip.kind == .image || clip.kind == .pdf
            if isHeavy {
                return out.isEmpty ? [clip] : out
            }
            if out.count >= 5 || (!out.isEmpty && size + len > shortBatchBudget) { break }
            out.append(clip)
            size += len
        }
        return out
    }
}
