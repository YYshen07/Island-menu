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
    @Published var failedClipErrors: [String: String] = [:]
    @Published var phoneCheckStatus: PhoneCheckStatus = .idle
    @Published var isCheckingPhone = false
    @Published var nextPhoneCheckAt: Date?
    @Published var phoneProbeResult: String?

    let store: MemoryStore
    let inference = LocalInferenceClient()
    let calendarBridge = AppleCalendarBridge()
    private var capture: ClipboardCapture?
    private var ticker: Timer?
    var activeSummaryTask: Task<Void, Never>?
    private var activePhoneCheckTask: Task<Void, Never>?
    private var clipHashIndex: [String: String] = [:]
    private var ignoredCopyHash: (hash: String, until: Date)?
    private var isSystemSleeping = false
    private var sleepObservers: [NSObjectProtocol] = []
    /// `MemoryLiveActivity` on macOS 27.3+.
    var liveActivity: AnyObject?
    var phoneActivity: AnyObject?
    var onManualPhoneCheck: (() -> Void)?

    var todaySummaries: [MemoryEntry] { summaries.filter { $0.dateKey == todayKey } }
    var pendingCount: Int { todayClips.filter { !$0.summarized }.count }
    var isLiveActivityShowing: Bool {
        if #available(macOS 27.3, *) {
            return (liveActivity as? MemoryLiveActivity)?.isShowing == true || (phoneActivity as? PhoneLiveActivity)?.isShowing == true
        }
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
            phoneActivity = PhoneLiveActivity()
        }
        if shouldStart { startCapture(saveConfig: false) }
        if settings.phoneCheckEnabled {
            resetNextPhoneCheck()
            ensureTicker()
        }
        if settings.appleCalendarEnabled && settings.appleCalendarMode == .eventkit {
            Task { await refreshAppleCalendars(silent: true) }
        }
    }

    func shutdown() {
        for token in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        sleepObservers.removeAll()
        activeSummaryTask?.cancel()
        activePhoneCheckTask?.cancel()
        capture?.stop()
        ticker?.invalidate(); ticker = nil
        inference.stopOwnedServer()
        if #available(macOS 27.3, *) {
            (phoneActivity as? PhoneLiveActivity)?.stopSync()
            (liveActivity as? MemoryLiveActivity)?.stopSync()
        }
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
        let oldPhone = (settings.phoneCheckEnabled, settings.phoneCheckIntervalMinutes)
        let oldEndpoint = (settings.apiPort, settings.apiBaseURL, settings.modelName)
        mutate(&settings)
        store.saveConfig(running: isRunning, settings: settings)
        if oldInterval != settings.intervalMinutes, isRunning { resetNextRun() }
        if oldPhone != (settings.phoneCheckEnabled, settings.phoneCheckIntervalMinutes) {
            resetNextPhoneCheck()
            if settings.phoneCheckEnabled { ensureTicker() }
        }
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
        failedClipErrors.removeValue(forKey: clip.id)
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
        failedClipErrors.removeAll()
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

    func runPhoneCheckNow(isScheduled: Bool = false) {
        guard !isCheckingPhone else { return }
        if !isScheduled { onManualPhoneCheck?() }
        isCheckingPhone = true
        activePhoneCheckTask = Task { await performPhoneCheck(isManual: !isScheduled) }
    }

    func probePhoneMirror() {
        guard !isCheckingPhone else { return }
        isCheckingPhone = true
        phoneProbeResult = nil
        Task {
            defer { isCheckingPhone = false }
            do {
                let raw = try await WeChatPhoneChecker.probeStatus(settings: settings, store: store)
                phoneProbeResult = raw
            } catch {
                phoneProbeResult = "自检失败：\(error.localizedDescription)"
            }
        }
    }

    func requestPhoneMirrorPermissions() {
        let ready = IPhoneMirrorMCPClient.runPermissionsPrompt(customPath: settings.phoneCheckMCPPath)
        if ready {
            flashToast("屏幕录制与辅助功能权限均已就绪")
        } else {
            flashToast("已打开系统权限设置，勾选（或重开）Island Menu 后即可生效")
        }
    }

    func resetWeChatBaseline() {
        store.clearWeChatState()
        phoneCheckStatus = .idle
        flashToast("已重置微信已读基线")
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
        _ = ingestPayloads(payloads, filterCopyEcho: true)
    }

    @discardableResult
    func ingestPayloads(_ payloads: [CapturedClipPayload], filterCopyEcho: Bool) -> Int {
        rollDayIfNeeded()
        var added = 0
        var changed = false
        for item in payloads {
            if filterCopyEcho, let text = item.text, let ignored = ignoredCopyHash, Date() < ignored.until,
               ClipboardCapture.sha256(text) == ignored.hash { continue }
            if filterCopyEcho, item.imageData == nil, ClipboardCapture.isCopyEcho(text: item.text, summaries: summaries, todayClips: todayClips) {
                continue
            }
            let sanitized = applyPreCaptureRedaction(item)
            let hash = ClipboardCapture.sha256("\(sanitized.source.rawValue)|\(sanitized.kind.rawValue)|\(sanitized.chatTitle ?? "")|\(sanitized.text ?? "")|\(sanitized.ocrText ?? "")|\(sanitized.imageHash ?? "")")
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
            let prefix = sanitized.source == .phoneWeChat ? "wx" : "clip"
            let id = "\(prefix)-\(ms)-\(UUID().uuidString.prefix(6).lowercased())"
            if let imgData = sanitized.imageData { store.saveImageData(imgData, for: id) }
            let clip = ClipItem(
                id: id, dateKey: todayKey, time: Double(ms), exactTime: MemoryDate.exactTime(for: now),
                kind: sanitized.kind, app: sanitized.app, text: sanitized.text, ocrText: sanitized.ocrText,
                thumbDataUrl: sanitized.thumbDataUrl, width: sanitized.width, height: sanitized.height,
                url: sanitized.url, language: sanitized.language, count: 1, summarized: false, summaryId: nil,
                source: sanitized.source, chatTitle: sanitized.chatTitle
            )
            clipHashIndex[hash] = id
            todayClips.insert(clip, at: 0)
            added += 1
            changed = true
        }
        if changed {
            store.saveDayClips(todayKey, todayClips)
            updateCalendarDay(todayKey)
        }
        return added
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
            width: dropImage ? nil : item.width, height: dropImage ? nil : item.height,
            source: item.source, chatTitle: item.chatTitle
        )
    }

    private func restoreClips(_ ids: Set<String>, deletedSummaryId: String, clips: inout [ClipItem]) {
        for idx in clips.indices where ids.contains(clips[idx].id) {
            clips[idx].summarized = false
            if clips[idx].summaryId == deletedSummaryId { clips[idx].summaryId = nil }
        }
    }

    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    private func onTick() {
        rollDayIfNeeded()
        guard !isSystemSleeping else { return }
        if isRunning, !isBusy, let next = nextRunAt, Date() >= next {
            if settings.onlySummarizeOnACPower && !Self.isOnACPower() {
                resetNextRun()
            } else if pendingCount > 0 {
                activeSummaryTask = Task { await performSummary() }
            } else {
                resetNextRun()
            }
        }
        if settings.phoneCheckEnabled, !isCheckingPhone, let nextPhone = nextPhoneCheckAt, Date() >= nextPhone {
            runPhoneCheckNow(isScheduled: true)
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
                self.activePhoneCheckTask?.cancel()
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
                if self.settings.phoneCheckEnabled {
                    self.resetNextPhoneCheck()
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

    func resetNextRun() {
        nextRunAt = isRunning ? Date().addingTimeInterval(TimeInterval(settings.intervalMinutes * 60)) : nil
    }

    func resetNextPhoneCheck() {
        nextPhoneCheckAt = settings.phoneCheckEnabled
            ? Date().addingTimeInterval(TimeInterval(settings.phoneCheckIntervalMinutes * 60))
            : nil
    }

    static func hmString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    func scheduleIdleRelease() {
        inference.scheduleIdleUnload(minutes: settings.warmIdleMinutes) { [weak self] in
            Task { @MainActor in
                if self?.modelStatus == .ready { self?.modelStatus = .idle }
            }
        }
    }

    func rollDayIfNeeded() {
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
                return (ClipboardCapture.sha256("\(c.source.rawValue)|\(c.kind.rawValue)|\(c.chatTitle ?? "")|\(c.text ?? "")|\(c.ocrText ?? "")|\(imgHash)"), c.id)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func updateCalendarDay(_ dateKey: String) {
        let dayClips = dateKey == todayKey ? todayClips : clips(for: dateKey)
        calendarIndex.removeAll { $0.dateKey == dateKey }
        if let updated = store.daySummary(for: dateKey, clips: dayClips, summaries: summaries) {
            calendarIndex.append(updated)
            calendarIndex.sort { $0.dateKey > $1.dateKey }
        }
    }

    func flashToast(_ message: String) {
        statusToast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.statusToast == message { self?.statusToast = nil }
        }
    }
}
