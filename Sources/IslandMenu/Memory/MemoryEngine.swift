import AppKit
import Foundation
import IOKit.ps

/// Orchestrates clipboard capture, local summarization, EventKit sync, and `~/.orca-memory/` persistence.
@MainActor
final class MemoryEngine: ObservableObject {
    @Published var isRunning = false
    @Published var isBusy = false
    @Published var modelStatus: MemoryModelStatus = .idle
    @Published var nextRunAt: Date?
    @Published var lastError: String?
    @Published var statusToast: String?
    @Published var probeResult: String?
    @Published var settings: MemorySettings
    @Published var todayKey: String
    @Published var todayClips: [ClipItem] = []
    @Published var summaries: [MemoryEntry] = []
    @Published var calendarIndex: [CalendarDaySummary] = []
    @Published var appleCalendars: [AppleCalendarOption] = []
    @Published var writingScheduleIDs: Set<String> = []

    let store: MemoryStore
    private let inference = LocalInferenceClient()
    private let calendarBridge = AppleCalendarBridge()
    private var capture: ClipboardCapture?
    private var ticker: Timer?
    private var activeSummaryTask: Task<Void, Never>?
    private var clipHashIndex: [String: String] = [:]
    private var ignoredCopyHash: (hash: String, until: Date)?
    private var isSystemSleeping = false
    private var sleepObservers: [NSObjectProtocol] = []
    /// `MemoryLiveActivity` on macOS 27.3+.
    private var liveActivity: AnyObject?

    var todaySummaries: [MemoryEntry] { summaries.filter { $0.dateKey == todayKey } }
    var pendingCount: Int { todayClips.filter { !$0.summarized }.count }
    var isLiveActivityShowing: Bool {
        if #available(macOS 27.3, *) { return (liveActivity as? MemoryLiveActivity)?.isShowing == true }
        return false
    }

    init(store: MemoryStore = MemoryStore()) {
        self.store = store
        self.todayKey = MemoryDate.dateKey()
        let configResult = store.loadConfig()
        var shouldStart = false
        switch configResult {
        case .loaded(let cfg):
            self.settings = cfg.settings
            shouldStart = cfg.running && cfg.settings.autoResume
        case .missing:
            self.settings = MemorySettings()
            shouldStart = false
        case .corrupted(let msg):
            self.settings = MemorySettings()
            self.lastError = msg
            shouldStart = false
        }

        if case .loaded(let loadedClips) = store.loadDayClips(todayKey) {
            self.todayClips = loadedClips
        } else if case .corrupted(let msg) = store.loadDayClips(todayKey) {
            self.lastError = msg
        }

        if case .loaded(let loadedSummaries) = store.loadSummaries() {
            self.summaries = loadedSummaries
        } else if case .corrupted(let msg) = store.loadSummaries() {
            self.lastError = msg
        }

        rebuildHashIndex()
        calendarIndex = store.buildCalendarIndex(todayKey: todayKey, todayClips: todayClips, summaries: summaries)
        self.capture = ClipboardCapture { [weak self] session, payloads in
            Task { @MainActor in self?.handleCaptured(session: session, payloads: payloads) }
        }
        installSleepObservers()
        if #available(macOS 27.3, *) {
            liveActivity = MemoryLiveActivity()
        }
        if shouldStart { startCapture(saveConfig: false) }
        if settings.appleCalendarEnabled && settings.appleCalendarMode == .eventkit {
            Task { await refreshAppleCalendars(silent: true) }
        }
    }

    func shutdown() {
        for token in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        sleepObservers.removeAll()
        activeSummaryTask?.cancel()
        capture?.stop()
        ticker?.invalidate(); ticker = nil
        inference.stopOwnedServer()
        if #available(macOS 27.3, *) { (liveActivity as? MemoryLiveActivity)?.stopSync() }
    }

    func toggleCapture() { isRunning ? pauseCapture() : startCapture() }

    func startCapture(saveConfig: Bool = true) {
        lastError = nil
        isRunning = true
        _ = capture?.start()
        resetNextRun()
        ensureTicker()
        if saveConfig { store.saveConfig(running: true, settings: settings) }
    }

    func pauseCapture() {
        isRunning = false
        nextRunAt = nil
        capture?.stop()
        store.saveConfig(running: false, settings: settings)
    }

    func updateSettings(_ mutate: (inout MemorySettings) -> Void) {
        let oldInterval = settings.intervalMinutes
        let oldEndpoint = (settings.apiPort, settings.apiBaseURL, settings.modelName)
        mutate(&settings)
        store.saveConfig(running: isRunning, settings: settings)
        if oldInterval != settings.intervalMinutes, isRunning { resetNextRun() }
        if oldEndpoint != (settings.apiPort, settings.apiBaseURL, settings.modelName), inference.hasOwnedServer {
            inference.stopOwnedServer()
            modelStatus = .idle
        }
    }

    func copyText(_ text: String) {
        ignoredCopyHash = (ClipboardCapture.sha256(text), Date().addingTimeInterval(6))
        ClipboardCapture.writeTransient(text)
        flashToast("已复制")
    }

    func deleteClip(_ clip: ClipItem) {
        rollDayIfNeeded()
        if clip.dateKey == todayKey {
            todayClips.removeAll { $0.id == clip.id }
            store.saveDayClips(todayKey, todayClips)
        } else if case .loaded(var list) = store.loadDayClips(clip.dateKey) {
            list.removeAll { $0.id == clip.id }
            store.saveDayClips(clip.dateKey, list)
        }
        var summaryChanged = false
        for idx in summaries.indices where summaries[idx].clipIds.contains(clip.id) {
            summaries[idx].clipIds.removeAll { $0 == clip.id }
            summaries[idx].itemCount = summaries[idx].clipIds.count
            summaryChanged = true
        }
        if summaryChanged { store.saveSummaries(summaries) }
        store.deleteImage(for: clip.id)
        rebuildHashIndex()
        updateCalendarDay(clip.dateKey)
    }

    func deleteSummary(_ entry: MemoryEntry) {
        rollDayIfNeeded()
        summaries.removeAll { $0.id == entry.id }
        store.saveSummaries(summaries)
        let stillReferenced = Set(summaries.flatMap(\.clipIds))
        let toRestore = Set(entry.clipIds).subtracting(stillReferenced)
        if !toRestore.isEmpty {
            if entry.dateKey == todayKey {
                restoreClips(toRestore, deletedSummaryId: entry.id, clips: &todayClips)
                store.saveDayClips(todayKey, todayClips)
            } else if case .loaded(var clips) = store.loadDayClips(entry.dateKey) {
                restoreClips(toRestore, deletedSummaryId: entry.id, clips: &clips)
                store.saveDayClips(entry.dateKey, clips)
            }
        }
        updateCalendarDay(entry.dateKey)
        flashToast("已撤销，来源记录已回到待整理")
    }

    func clearAllHistory() {
        let wasRunning = isRunning
        capture?.stop()
        activeSummaryTask?.cancel()
        store.clearAllHistory()
        todayClips = []
        summaries = []
        calendarIndex = []
        clipHashIndex.removeAll()
        if wasRunning { _ = capture?.start() }
        flashToast("已清空全部历史记录")
    }

    func clips(for dateKey: String) -> [ClipItem] {
        rollDayIfNeeded()
        if dateKey == todayKey { return todayClips }
        if case .loaded(let list) = store.loadDayClips(dateKey) { return list }
        return []
    }

    func summaries(for dateKey: String) -> [MemoryEntry] {
        summaries.filter { $0.dateKey == dateKey }
    }

    func runSummaryNow() {
        guard !isBusy else { return }
        activeSummaryTask = Task { await performSummary() }
    }

    func runProbe() {
        guard !isBusy else { return }
        Task { await performProbe() }
    }

    func unloadModel() {
        guard !isBusy else { return }
        if inference.hasOwnedServer {
            inference.stopOwnedServer()
            modelStatus = .idle
            flashToast("已释放本地模型")
        } else {
            flashToast("外部服务由其自身管理")
        }
    }

    func connectAppleCalendar() { Task { await refreshAppleCalendars(silent: false) } }

    func disconnectAppleCalendar() {
        updateSettings {
            $0.appleCalendarEnabled = false
            $0.appleCalendarAuto = false
        }
        appleCalendars = []
        flashToast("已断开 Apple 日历")
    }

    func addScheduleToCalendar(entryId: String, scheduleId: String) {
        Task { await writeSchedule(entryId: entryId, scheduleId: scheduleId, expectedCalendarId: nil, isAuto: false) }
    }

    private func writeSchedule(entryId: String, scheduleId: String, expectedCalendarId: String?, isAuto: Bool) async {
        // Re-check live settings right before writing so disabling/changing calendar mid-inference takes effect immediately.
        let liveCfg = settings
        if isAuto {
            guard liveCfg.appleCalendarEnabled,
                  liveCfg.appleCalendarAuto,
                  liveCfg.appleCalendarMode == .eventkit,
                  !liveCfg.appleCalendarId.isEmpty,
                  expectedCalendarId == nil || liveCfg.appleCalendarId == expectedCalendarId else { return }
        }
        guard !writingScheduleIDs.contains(scheduleId) else { return }
        guard let eIdx = summaries.firstIndex(where: { $0.id == entryId }),
              let sIdx = summaries[eIdx].schedules.firstIndex(where: { $0.id == scheduleId }) else { return }
        let schedule = summaries[eIdx].schedules[sIdx]
        guard !schedule.isAddedToApple else { return }
        writingScheduleIDs.insert(scheduleId)
        defer { writingScheduleIDs.remove(scheduleId) }

        let res = await calendarBridge.addEvent(schedule: schedule, settings: liveCfg, strictAuto: isAuto)
        guard let newEIdx = summaries.firstIndex(where: { $0.id == entryId }),
              let newSIdx = summaries[newEIdx].schedules.firstIndex(where: { $0.id == scheduleId }) else { return }
        if res.ok {
            if res.isDirectWrite {
                var providers = summaries[newEIdx].schedules[newSIdx].addedTo ?? []
                if !providers.contains("apple") { providers.append("apple") }
                summaries[newEIdx].schedules[newSIdx].addedTo = providers
                summaries[newEIdx].schedules[newSIdx].eventIdentifier = res.eventIdentifier
                store.saveSummaries(summaries)
            }
            if !isAuto { flashToast(res.message) }
        } else if !isAuto {
            lastError = res.message
        }
    }

    func exportMarkdownToDisk(dateKey: String? = nil) {
        let exported = store.exportMarkdown(summaries: summaries, dateKey: dateKey)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exported.filename
        panel.allowedContentTypes = [.plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exported.content.write(to: url, atomically: true, encoding: .utf8)
            flashToast("已导出 \(url.lastPathComponent)")
        } catch {
            lastError = "导出失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Capture & Pre-Write Redaction

    private func handleCaptured(session: UInt64, payloads: [CapturedClipPayload]) {
        guard isRunning, !isSystemSleeping, session == capture?.currentSessionID else { return }
        rollDayIfNeeded()
        var changed = false
        for item in payloads {
            if let text = item.text, let ignored = ignoredCopyHash, Date() < ignored.until,
               ClipboardCapture.sha256(text) == ignored.hash { continue }
            if item.imageData == nil, ClipboardCapture.isCopyEcho(text: item.text, summaries: summaries, todayClips: todayClips) {
                continue
            }
            let sanitized = applyPreCaptureRedaction(item)
            let hash = ClipboardCapture.sha256("\(sanitized.kind.rawValue)|\(sanitized.text ?? "")|\(sanitized.ocrText ?? "")|\(sanitized.imageHash ?? "")")
            if let existingId = clipHashIndex[hash], let idx = todayClips.firstIndex(where: { $0.id == existingId }) {
                if todayClips[idx].summarized { continue }
                let now = Date()
                todayClips[idx].count += 1
                todayClips[idx].time = now.timeIntervalSince1970 * 1000
                todayClips[idx].exactTime = MemoryDate.exactTime(for: now)
                changed = true
                continue
            }
            let now = Date()
            let ms = Int64(now.timeIntervalSince1970 * 1000)
            let id = "clip-\(ms)-\(UUID().uuidString.prefix(6).lowercased())"
            if let imgData = sanitized.imageData { store.saveImageData(imgData, for: id) }
            let clip = ClipItem(
                id: id, dateKey: todayKey, time: Double(ms), exactTime: MemoryDate.exactTime(for: now),
                kind: sanitized.kind, app: sanitized.app, text: sanitized.text, ocrText: sanitized.ocrText,
                thumbDataUrl: sanitized.thumbDataUrl, width: sanitized.width, height: sanitized.height,
                url: sanitized.url, language: sanitized.language, count: 1, summarized: false, summaryId: nil
            )
            clipHashIndex[hash] = id
            todayClips.insert(clip, at: 0)
            changed = true
        }
        if changed {
            store.saveDayClips(todayKey, todayClips)
            updateCalendarDay(todayKey)
        }
    }

    private func applyPreCaptureRedaction(_ item: CapturedClipPayload) -> CapturedClipPayload {
        guard settings.preCaptureRedaction else { return item }
        let cats = settings.sensitiveCategories
        let tags = settings.customRuleTags
        guard !cats.isEmpty || !tags.isEmpty else { return item }

        let textRes = item.text.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags) }
        let ocrRes = item.ocrText.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags) }
        let dropImage = ocrRes?.hit == true
        return CapturedClipPayload(
            kind: item.kind, app: item.app,
            text: textRes?.text, url: textRes?.hit == true ? nil : item.url,
            language: item.language, ocrText: ocrRes?.text,
            imageData: dropImage ? nil : item.imageData,
            imageHash: dropImage ? nil : item.imageHash,
            thumbDataUrl: dropImage ? nil : item.thumbDataUrl,
            width: dropImage ? nil : item.width, height: dropImage ? nil : item.height
        )
    }

    // MARK: - Inference & Merge

    private func performSummary() async {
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
            var totalAffectedIds: [String] = []
            var totalProcessedClips = 0

            // Drain all pending clips across batches respecting context budget (cap at 8 batches per run).
            for _ in 0..<8 {
                try Task.checkCancellation()
                rollDayIfNeeded()
                let runDateKey = todayKey
                let pendingOrdered = Array(todayClips.filter { !$0.summarized }.reversed())
                let batch = selectBatch(from: pendingOrdered, contextLength: cfg.contextLength)
                guard !batch.isEmpty else { break }
                let pendingBefore = pendingOrdered.count

                let inputItems = batch.enumerated().map { offset, clip -> InferenceInputItem in
                    let cats = cfg.sensitiveCategories
                    let tags = cfg.customRuleTags
                    let applyRedact = cfg.preCaptureRedaction && (!cats.isEmpty || !tags.isEmpty)
                    let textRes: (text: String, hit: Bool) = applyRedact ? SensitiveRedactor.redact(clip.text ?? "", categories: cats, customTags: tags) : (clip.text ?? "", false)
                    let ocrRes: (text: String, hit: Bool) = applyRedact ? SensitiveRedactor.redact(clip.ocrText ?? "", categories: cats, customTags: tags) : (clip.ocrText ?? "", false)
                    let b64 = ((clip.kind == .image || clip.kind == .pdf) && !ocrRes.hit) ? store.loadImageBase64(for: clip.id) : nil
                    return InferenceInputItem(
                        index: offset + 1, time: "\(clip.dateKey) \(clip.exactTime)",
                        count: clip.count, kind: clip.kind, app: clip.app,
                        text: textRes.text, ocr: ocrRes.text, imageBase64: b64
                    )
                }
                let existingCtx = summaries.filter { $0.dateKey == runDateKey }.prefix(12)
                    .map { ExistingMemoryContext(id: $0.id, title: $0.title, summary: $0.summary) }
                let drafts = try await inference.summarize(items: inputItems, settings: cfg, existingMemories: existingCtx)
                let previousSummaries = summaries
                let previousClips = todayClips
                let affectedIds = applyDrafts(drafts, batch: batch, dateKey: runDateKey, cfg: cfg)
                guard !affectedIds.isEmpty else { break }

                guard store.saveSummaries(summaries) else {
                    summaries = previousSummaries
                    todayClips = previousClips
                    lastError = "保存摘要失败，请检查磁盘空间或权限后重试"
                    modelStatus = .error
                    if #available(macOS 27.3, *) { (liveActivity as? MemoryLiveActivity)?.dismiss() }
                    return
                }
                if runDateKey == todayKey, !store.saveDayClips(todayKey, todayClips) {
                    lastError = "摘要已保存，但更新来源状态失败"
                }
                updateCalendarDay(runDateKey)
                totalAffectedIds.append(contentsOf: affectedIds)
                let pendingAfter = todayClips.filter { !$0.summarized }.count
                totalProcessedClips += max(0, pendingBefore - pendingAfter)
                await autoWriteSchedules(for: affectedIds, initialCalendarId: cfg.appleCalendarId)
                // Stop if no progress was made to prevent infinite looping.
                if pendingAfter >= pendingBefore || pendingAfter == 0 { break }
            }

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

    private func performProbe() async {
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
        let cats = cfg.sensitiveCategories
        let tags = cfg.customRuleTags

        let liveClipIds = Set((dateKey == todayKey ? todayClips : clips(for: dateKey)).map(\.id))

        for draft in drafts {
            let cardClips = draft.sourceIndices.compactMap { idx -> ClipItem? in
                let i = idx - 1
                return batch.indices.contains(i) ? batch[i] : nil
            }
            // Discard any card referencing a clip that was deleted while the model was running.
            guard !cardClips.isEmpty, cardClips.allSatisfy({ liveClipIds.contains($0.id) }) else { continue }
            let cardClipIds = cardClips.map(\.id)
            let safeTitle = SensitiveRedactor.redact(draft.title, categories: cats, customTags: tags)
            let safeSummary = SensitiveRedactor.redact(draft.summary, categories: cats, customTags: tags)
            let schedules = draft.schedules.compactMap { sc -> ScheduleItem? in
                let t = sc.title.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags).text }
                let timeStr = sc.timeText.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags).text }
                let loc = sc.location.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags).text }
                let note = sc.notes.map { SensitiveRedactor.redact($0, categories: cats, customTags: tags).text }
                return ScheduleItem.make(title: t, timeText: timeStr, startIso: sc.startIso, endIso: sc.endIso, allDay: sc.allDay, location: loc, notes: note)
            }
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
                mergeSchedules(into: &target.schedules, incoming: schedules)
                if hasSensitive { target.hasSensitive = true }
                summaries.insert(target, at: 0)
                touchedIds.append(target.id)
                markClipsSummarized(cardClipIds, summaryId: target.id)
            } else {
                let entryId = "mem-\(Int64(ms))-\(UUID().uuidString.prefix(6).lowercased())"
                let entry = MemoryEntry(
                    id: entryId, dateKey: dateKey, createdAt: ms, exactTime: exact,
                    title: safeTitle.text.isEmpty ? "剪贴板摘要 · \(cardClips.count) 条" : safeTitle.text,
                    summary: String(safeSummary.text.prefix(4000)), schedules: schedules,
                    categories: ClipKind.allCases.filter { k in cardClips.contains { $0.kind == k } },
                    clipIds: cardClipIds, itemCount: cardClips.count,
                    imageCount: cardClips.filter { $0.kind == .image || $0.kind == .pdf }.count,
                    hasSensitive: hasSensitive
                )
                summaries.insert(entry, at: 0)
                touchedIds.append(entryId)
                markClipsSummarized(cardClipIds, summaryId: entryId)
            }
        }
        return touchedIds
    }

    private func restoreClips(_ ids: Set<String>, deletedSummaryId: String, clips: inout [ClipItem]) {
        for idx in clips.indices where ids.contains(clips[idx].id) {
            clips[idx].summarized = false
            if clips[idx].summaryId == deletedSummaryId { clips[idx].summaryId = nil }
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

    private func mergeSchedules(into existing: inout [ScheduleItem], incoming: [ScheduleItem]) {
        var seen = Set(existing.map { "\($0.timeText)|\($0.title)" })
        for sc in incoming {
            let key = "\(sc.timeText)|\(sc.title)"
            if !seen.contains(key) { existing.append(sc); seen.insert(key) }
        }
    }

    private func autoWriteSchedules(for entryIds: [String], initialCalendarId: String) async {
        guard !initialCalendarId.isEmpty else { return }
        for eid in entryIds {
            guard settings.appleCalendarEnabled,
                  settings.appleCalendarAuto,
                  settings.appleCalendarMode == .eventkit,
                  settings.appleCalendarId == initialCalendarId else { return }
            guard let eIdx = summaries.firstIndex(where: { $0.id == eid }) else { continue }
            let scIds = summaries[eIdx].schedules.filter { !$0.isAddedToApple }.map(\.id)
            for scId in scIds {
                await writeSchedule(entryId: eid, scheduleId: scId, expectedCalendarId: initialCalendarId, isAuto: true)
            }
        }
    }

    private func refreshAppleCalendars(silent: Bool) async {
        let res = await calendarBridge.requestAccessAndListCalendars()
        guard res.ok else {
            if !silent { lastError = res.message }
            return
        }
        appleCalendars = res.calendars
        let previousId = settings.appleCalendarId
        if !previousId.isEmpty {
            if let matched = res.calendars.first(where: { $0.id == previousId }) {
                updateSettings {
                    $0.appleCalendarEnabled = true
                    $0.appleCalendarName = matched.title
                }
            } else {
                // Previously chosen calendar disappeared: never silently switch to another calendar.
                updateSettings {
                    $0.appleCalendarEnabled = true
                    $0.appleCalendarAuto = false
                    $0.appleCalendarId = ""
                    $0.appleCalendarName = ""
                }
                lastError = "原目标日历已失效，已关闭自动写入，请重新选择目标日历"
                return
            }
        } else {
            let chosen = res.calendars.first { $0.id == res.defaultId } ?? res.calendars.first
            updateSettings {
                $0.appleCalendarEnabled = true
                if let chosen { $0.appleCalendarId = chosen.id; $0.appleCalendarName = chosen.title }
            }
        }
        if !silent { flashToast("已连接 Apple 日历") }
    }

    // MARK: - Scheduling, Power & Sleep

    private func selectBatch(from clips: [ClipItem], contextLength: Int) -> [ClipItem] {
        let budget = min(max(3200, Int(Double(contextLength) * 1.1)), 28000)
        var size = 0, images = 0
        var out: [ClipItem] = []
        for clip in clips where !clip.summarized {
            let len = (clip.text?.count ?? 0) + (clip.ocrText?.count ?? 0) + ((clip.kind == .image || clip.kind == .pdf) ? 1200 : 0)
            if out.count >= 16 || (!out.isEmpty && size + len > budget) { break }
            out.append(clip)
            size += len
            if clip.kind == .image || clip.kind == .pdf {
                images += 1
                if images >= 4 { break }
            }
        }
        return out
    }

    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    private func onTick() {
        rollDayIfNeeded()
        guard isRunning, !isBusy, !isSystemSleeping, let next = nextRunAt, Date() >= next else { return }
        if settings.onlySummarizeOnACPower && !Self.isOnACPower() {
            resetNextRun()
            return
        }
        if pendingCount > 0 {
            activeSummaryTask = Task { await performSummary() }
        } else {
            resetNextRun()
        }
    }

    private func installSleepObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sToken = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = true
                self.capture?.stop()
                self.activeSummaryTask?.cancel()
                self.inference.stopOwnedServer()
                if self.modelStatus == .ready || self.modelStatus == .inferring { self.modelStatus = .idle }
            }
        }
        let wToken = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemSleeping = false
                if self.isRunning {
                    _ = self.capture?.start()
                    self.resetNextRun()
                }
            }
        }
        sleepObservers = [sToken, wToken]
    }

    static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as String? else {
            return true
        }
        return type == kIOPSACPowerValue
    }

    private func resetNextRun() {
        nextRunAt = isRunning ? Date().addingTimeInterval(TimeInterval(settings.intervalMinutes * 60)) : nil
    }

    private func scheduleIdleRelease() {
        inference.scheduleIdleUnload(minutes: settings.warmIdleMinutes) { [weak self] in
            Task { @MainActor in
                if self?.modelStatus == .ready { self?.modelStatus = .idle }
            }
        }
    }

    private func rollDayIfNeeded() {
        let nowKey = MemoryDate.dateKey()
        guard nowKey != todayKey else { return }
        todayKey = nowKey
        if case .loaded(let loaded) = store.loadDayClips(todayKey) { todayClips = loaded } else { todayClips = [] }
        rebuildHashIndex()
        updateCalendarDay(todayKey)
    }

    private func rebuildHashIndex() {
        clipHashIndex = Dictionary(
            todayClips.map { c -> (String, String) in
                let imgHash = (c.kind == .image || c.kind == .pdf)
                    ? (store.imageURL(for: c.id).flatMap { try? Data(contentsOf: $0) }.map(ClipboardCapture.sha256Data) ?? "")
                    : ""
                return (ClipboardCapture.sha256("\(c.kind.rawValue)|\(c.text ?? "")|\(c.ocrText ?? "")|\(imgHash)"), c.id)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func updateCalendarDay(_ dateKey: String) {
        let dayClips = dateKey == todayKey ? todayClips : clips(for: dateKey)
        calendarIndex.removeAll { $0.dateKey == dateKey }
        if let updated = store.daySummary(for: dateKey, clips: dayClips, summaries: summaries) {
            calendarIndex.append(updated)
            calendarIndex.sort { $0.dateKey > $1.dateKey }
        }
    }

    private func flashToast(_ message: String) {
        statusToast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.statusToast == message { self?.statusToast = nil }
        }
    }
}
