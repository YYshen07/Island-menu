import ActivityKit
import AppKit
import IslandShared
import os

@available(macOS 27.3, *)
typealias MemoryLiveActivity = MemoryActivityDriver<MemoryActivityAttributes>

@available(macOS 27.3, *)
typealias PhoneLiveActivity = MemoryActivityDriver<PhoneCheckActivityAttributes>

/// Each activity type owns its own lifecycle and stale activity cleanup.
@available(macOS 27.3, *)
@MainActor
final class MemoryActivityDriver<Attributes: ActivityAttributes> {
    let attributes: Attributes
    private var activity: Activity<Attributes>?
    private var pendingTask: Task<Void, Never>?
    private var dismissWork: DispatchWorkItem?
    private var latestState: Attributes.ContentState?
    private var generation: UInt64 = 0

    var isShowing: Bool { activity != nil || pendingTask != nil }

    init(_ attributes: Attributes) {
        self.attributes = attributes
        let stale = Activity<Attributes>.activities
        Task { for old in stale { await old.end(nil, dismissalPolicy: .immediate) } }
    }

    func dismiss() {
        generation &+= 1
        latestState = nil
        dismissWork?.cancel()
        dismissWork = nil
        pendingTask?.cancel()
        pendingTask = nil
        guard let current = activity else { return }
        activity = nil
        Task {
            await current.end(nil, dismissalPolicy: .immediate)
            ActivityOptions.logger.info("Live Activity ended: \(String(describing: Attributes.self), privacy: .public)")
        }
    }

    func stopSync() {
        generation &+= 1
        latestState = nil
        dismissWork?.cancel()
        dismissWork = nil
        pendingTask?.cancel()
        pendingTask = nil
        guard let current = activity else { return }
        activity = nil
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await current.end(nil, dismissalPolicy: .immediate)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    private func present(_ state: Attributes.ContentState) {
        guard state != latestState || !isShowing else { return }
        latestState = state
        if let current = activity {
            Task { await current.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        guard pendingTask == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let gen = generation
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        pendingTask = Task { @MainActor [weak self] in
            defer {
                if let previous, previous != NSRunningApplication.current { previous.activate() }
                if self?.generation == gen { self?.pendingTask = nil }
            }
            for _ in 0..<ActivityOptions.foregroundAttempts {
                guard let self, self.generation == gen, !Task.isCancelled else { return }
                try? await Task.sleep(for: ActivityOptions.foregroundPoll)
                guard self.generation == gen, !Task.isCancelled, let desired = self.latestState else { return }
                guard NSApp.isActive else { continue }
                do {
                    let created = try Activity.request(
                        attributes: attributes,
                        content: ActivityContent(state: desired, staleDate: nil),
                        pushType: nil
                    )
                    if self.generation != gen || Task.isCancelled {
                        await created.end(nil, dismissalPolicy: .immediate)
                        return
                    }
                    self.activity = created
                    ActivityOptions.logger.info("Live Activity started: \(String(describing: Attributes.self), privacy: .public)")
                    if let newer = self.latestState, newer != desired {
                        await created.update(ActivityContent(state: newer, staleDate: nil))
                    }
                    return
                } catch {
                    ActivityOptions.logger.error("memory live activity failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }
}

@available(macOS 27.3, *)
extension MemoryActivityDriver where Attributes == MemoryActivityAttributes {
    convenience init() { self.init(MemoryActivityAttributes()) }

    func showSummarizing(itemCount: Int) {
        dismissWork?.cancel()
        dismissWork = nil
        let state = MemoryActivityAttributes.ContentState(phase: .summarizing, itemCount: itemCount, cardCount: 0, headline: "")
        present(state)
    }

    func showCompleted(itemCount: Int, cardCount: Int, headline: String) {
        dismissWork?.cancel()
        let state = MemoryActivityAttributes.ContentState(
            phase: .completed, itemCount: itemCount, cardCount: cardCount, headline: String(headline.prefix(36))
        )
        present(state)
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ActivityOptions.completedAutoDismissSeconds, execute: work)
    }

}

@available(macOS 27.3, *)
extension MemoryActivityDriver where Attributes == PhoneCheckActivityAttributes {
    convenience init() { self.init(PhoneCheckActivityAttributes()) }

    func showCheck(_ step: String = "") {
        if step.contains("聊天记录") { present(.history) }
        else if step.contains("查看更新") { present(.reading) }
        else if step.contains("顶部") { present(.returning) }
        else if step.contains("列表") || step.contains("下滑") { present(.scanning) }
        else { present(.connecting) }
    }
}

private enum ActivityOptions {
    static let logger = Logger(subsystem: "dev.yan.islandmenu", category: "memory-activity")
    static let foregroundAttempts = 6
    static let foregroundPoll = Duration.milliseconds(200)
    static let completedAutoDismissSeconds: TimeInterval = 8
}
