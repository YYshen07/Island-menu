import ActivityKit
import AppKit
import IslandShared
import os

/// Drives the Dynamic Island Live Activity for Clipboard Memory summarization on macOS 27.3+.
@available(macOS 27.3, *)
@MainActor
final class MemoryLiveActivity {
    private static let logger = Logger(subsystem: "dev.yan.islandmenu", category: "memory-activity")
    private static let foregroundAttempts = 6
    private static let foregroundPoll = Duration.milliseconds(200)
    private static let completedAutoDismissSeconds: TimeInterval = 8

    private var activity: Activity<MemoryActivityAttributes>?
    private var pendingTask: Task<Void, Never>?
    private var dismissWork: DispatchWorkItem?
    private var latestState: MemoryActivityAttributes.ContentState?
    private var generation: UInt64 = 0

    var isShowing: Bool { activity != nil || pendingTask != nil }

    init() {
        let stale = Activity<MemoryActivityAttributes>.activities
        Task { for old in stale { await old.end(nil, dismissalPolicy: .immediate) } }
    }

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
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.completedAutoDismissSeconds, execute: work)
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
        Task { await current.end(nil, dismissalPolicy: .immediate) }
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

    private func present(_ state: MemoryActivityAttributes.ContentState) {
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
                self?.pendingTask = nil
            }
            for _ in 0..<Self.foregroundAttempts {
                guard let self, self.generation == gen, !Task.isCancelled else { return }
                try? await Task.sleep(for: Self.foregroundPoll)
                guard self.generation == gen, !Task.isCancelled, let desired = self.latestState else { return }
                guard NSApp.isActive else { continue }
                do {
                    let created = try Activity.request(
                        attributes: MemoryActivityAttributes(),
                        content: ActivityContent(state: desired, staleDate: nil),
                        pushType: nil
                    )
                    if self.generation != gen || Task.isCancelled {
                        await created.end(nil, dismissalPolicy: .immediate)
                        return
                    }
                    self.activity = created
                    if let newer = self.latestState, newer != desired {
                        await created.update(ActivityContent(state: newer, staleDate: nil))
                    }
                    return
                } catch {
                    Self.logger.error("memory live activity failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }
}
