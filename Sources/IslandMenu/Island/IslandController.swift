import AppKit
import Combine
import SwiftUI

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum IslandMode: Equatable {
    case monitor
    case memory
}

/// Shared open/closed state plus the pill size the card morphs from.
@MainActor
final class IslandState: ObservableObject {
    @Published var isOpen = false
    /// Whether the card's content exists. It is created just before the card opens and torn down
    /// once the closing animation has finished.
    @Published var isMounted = false
    @Published var mode: IslandMode = .monitor
    @Published var islandSize = CGSize(width: 120, height: 32)
    /// How far the closed shape's centre is from the screen's; the system island grows unevenly.
    @Published var islandOffset: CGFloat = 0
    /// Pill or notch, and where the closed shape and the open card start below the screen's top edge.
    @Published var style = IslandStyle.island
    var topInset: CGFloat = 0
    var cardTopInset: CGFloat = 0
    /// The display has no notch of its own, so the closed shape is drawn too.
    var drawsNotch = false
    /// Opens the settings window (optionally on a specific tab); set by the app delegate.
    var showSettingsTab: (String?) -> Void = { _ in }
    /// Height of the open card, reported by the view so clicks can be hit-tested against it.
    var cardHeight: CGFloat = 0

    var activeCardWidth: CGFloat {
        mode == .memory ? IslandController.memoryCardWidth : IslandController.cardWidth
    }
}

/// Owns the borderless panel that sits on the Dynamic Island. Closed, the panel hugs the pill and
/// draws nothing; open, it grows to the card frame and the SwiftUI content morphs out of the pill.
@MainActor
final class IslandController {
    static let cardWidth: CGFloat = 440
    static let memoryCardWidth: CGFloat = 820
    private static let closeDuration: TimeInterval = 0.45
    /// Room on each side of the card for its drop shadow.
    private static let shadowMargin: CGFloat = 60
    private static let bottomMargin: CGFloat = 12
    private static let escapeKey: UInt16 = 53
    private static let toggleDebounce: TimeInterval = 0.25
    private static let trimDelay: TimeInterval = 1.5

    private let engine: MetricsEngine
    private let memory: MemoryEngine
    let state = IslandState()
    private var panel: IslandPanel?
    private var island: IslandGeometry?
    private var pendingShrink: DispatchWorkItem?
    private var pendingTrim: DispatchWorkItem?
    private lazy var clickTap = IslandClickTap { [weak self] in self?.toggle() }
    private var lastToggle = Date.distantPast
    private var styleObserver: AnyCancellable?
    private var holdsLiveSampling = false

    init(engine: MetricsEngine, memory: MemoryEngine) {
        self.engine = engine
        self.memory = memory
    }

    func install() {
        let panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        // Setting this explicitly stops AppKit from passing clicks through transparent pixels,
        // which is all the closed panel consists of.
        panel.ignoresMouseEvents = false
        let root = IslandRootView().environmentObject(state).environmentObject(engine).environmentObject(memory)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        memory.onManualPhoneCheck = { [weak self] in self?.setOpen(false) }
        layout()
        panel.orderFrontRegardless()
        installMonitors()
        // Only the system island reacts to clicks and has to be kept from them; a notch does nothing.
        if IslandStyle.current == .island { clickTap.start(prompting: true) }
        styleObserver = Preferences.shared.$islandStyle.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.setOpen(false)
            self?.layout()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
    }

    func setOpen(_ open: Bool) {
        guard open != state.isOpen, let panel else { return }
        pendingShrink?.cancel()
        pendingTrim?.cancel()
        if open {
            if !holdsLiveSampling {
                engine.retainLive()
                holdsLiveSampling = true
            }
            if island?.style == .island { _ = interceptsIslandClicks }
            layout(open: true)
            // The content has to settle in the enlarged panel before the open state changes.
            // Otherwise the resize joins the opening animation and the card grows out of the
            // panel's top-left corner instead of out of the island.
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.makeKey()
            state.isMounted = true
            state.isOpen = true
        } else {
            // The island may have changed while the card was open; shrink into what is there now.
            measureIsland()
            state.isOpen = false
            let shrink = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.state.mode = .monitor
                self.layout(open: false)
                if self.holdsLiveSampling {
                    self.engine.releaseLive()
                    self.holdsLiveSampling = false
                }
                self.state.isMounted = false
                // SceneKit and SwiftUI have just freed tens of megabytes in small blocks; without
                // this the allocator keeps the emptied pages mapped and the footprint stays up.
                let trim = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
                self.pendingTrim = trim
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.trimDelay, execute: trim)
            }
            pendingShrink = shrink
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDuration, execute: shrink)
        }
    }

    private func layout(open: Bool? = nil) {
        guard let panel, let screen = NSScreen.builtIn ?? NSScreen.main else { return }
        let island = IslandGeometry(screen: screen, style: .current)
        self.island = island
        clickTap.update(island: island, screenFrame: screen.frame)
        state.topInset = island.topInset
        state.cardTopInset = island.cardTopInset
        state.drawsNotch = island.isSimulated
        state.style = island.style
        measureIsland()
        guard open ?? state.isOpen else { return panel.setFrame(island.closedFrame, display: true) }
        let width = Self.memoryCardWidth + Self.shadowMargin * 2
        let height = screen.frame.height - Self.bottomMargin
        panel.setFrame(NSRect(x: island.midX - width / 2, y: island.screenTop - height, width: width, height: height), display: true)
    }

    /// Sets the closed shape the card morphs out of and back into. The system island is narrow at
    /// rest and wider, off centre, while it shows a live activity, so it is measured each time.
    private func measureIsland() {
        guard let island else { return }
        var width = island.size.width, offset: CGFloat = 0
        if island.style == .island {
            if let extent = IslandProbe.extent(around: NSPoint(x: island.midX, y: island.pillFrame.midY)) {
                width = extent.upperBound - extent.lowerBound
                offset = (extent.lowerBound + extent.upperBound) / 2 - island.midX
            } else {
                width = island.restingWidth ?? width
            }
        }
        let size = CGSize(width: width, height: island.size.height)
        if state.islandSize != size { state.islandSize = size }
        if state.islandOffset != offset { state.islandOffset = offset }
    }

    func toggle() {
        // A click can arrive through more than one path (event tap, monitors); count it once.
        guard Date().timeIntervalSince(lastToggle) > Self.toggleDebounce else { return }
        lastToggle = Date()
        if !state.isOpen && memory.isLiveActivityShowing {
            state.mode = .memory
        }
        setOpen(!state.isOpen)
    }

    /// Whether island clicks are being kept from the system island. Retries the tap, since the
    /// Accessibility permission may have been granted after launch.
    var interceptsIslandClicks: Bool {
        clickTap.start(prompting: false)
    }

    /// Clicks are handled at the event level rather than by SwiftUI gestures, so they work whether
    /// the click reaches this panel (local) or some other process's window (global).
    private func installMonitors() {
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.handleClick(at: NSEvent.mouseLocation) }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            let isEscape = event.type == .keyDown && event.keyCode == Self.escapeKey
            let isClick = event.type != .keyDown
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if isClick { return self.handleClick(at: NSEvent.mouseLocation) }
                guard isEscape, self.state.isOpen else { return false }
                self.setOpen(false)
                return true
            }
            return consumed ? nil : event
        }
    }

    /// The system island as it is now when that can be told, otherwise the estimated pill.
    private func isOnIsland(_ point: NSPoint) -> Bool {
        guard let island else { return false }
        let strip = island.pillFrame.insetBy(dx: -IslandClickTap.sideMargin, dy: 0)
        guard island.style == .island, strip.contains(point) else { return island.pillFrame.contains(point) }
        return IslandProbe.contains(point) ?? island.pillFrame.contains(point)
    }

    /// Returns true when the click was consumed (it toggled or dismissed the card).
    private func handleClick(at point: NSPoint) -> Bool {
        guard let island else { return false }
        if isOnIsland(point) {
            toggle()
            return true
        }
        // `--pin` keeps the card open through outside clicks, for scripted screenshots.
        guard state.isOpen, !CommandLine.arguments.contains("--pin") else { return false }
        let top = island.screenTop - island.cardTopInset
        let width = state.activeCardWidth
        let card = NSRect(x: island.midX - width / 2, y: top - state.cardHeight, width: width, height: state.cardHeight)
        guard !card.contains(point) else { return false }
        setOpen(false)
        return true
    }
}
