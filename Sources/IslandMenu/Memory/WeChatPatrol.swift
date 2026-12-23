import Foundation

protocol WeChatMirror: Sendable {
    func readScreen(accurate: Bool) async throws -> MirrorScreenReadout
    func readHeader(width: Int, height: Int) async throws -> [MirrorOCRBox]
    func tap(x: Double, y: Double, normalized: Bool, wait: Bool) async throws -> String
    func scroll(direction: String, amount: Double?) async throws -> String
    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, ms: Int, normalized: Bool) async throws -> String
    func home() async throws -> String
    func openApp(_ name: String) async throws -> String
}

extension IPhoneMirrorMCPClient: WeChatMirror {
    func readHeader(width: Int, height: Int) async throws -> [MirrorOCRBox] {
        let region = ["x": 0, "y": 0, "w": width, "h": height]
        let raw = try await callTool(name: "read_screen", arguments: ["fast": false, "region": region])
        return MirrorScreenReadout.parse(from: raw)?.boxes ?? []
    }
}

/// One instance per run. Only locally verified pages may produce taps or memory.
final class WeChatPatrol {
    typealias Parser = WeChatScreenParser
    let client: any WeChatMirror
    let settings: MemorySettings
    var state: WeChatCheckState
    let progress: @Sendable (String) -> Void
    var log: [String] = []
    var payloads: [CapturedClipPayload] = []
    var inspected = 0
    var tapFailed = 0
    var remainingHistoryTime: Duration = .seconds(150)
    var attemptedNames: [String: Int] = [:]
    var verifiedTitles = Set<String>()
    var pass = 1

    init(client: any WeChatMirror, settings: MemorySettings,
         state: WeChatCheckState, progress: @escaping @Sendable (String) -> Void) {
        self.client = client
        self.settings = settings
        self.state = state
        self.progress = progress
    }

    struct Page {
        let screen: MirrorScreenReadout
        let layout: WeChatLayoutProfile
        let kind: WeChatPageKind
        let rows: [WeChatListRow]

        init(_ screen: MirrorScreenReadout, preset: PhoneLayoutPreset) {
            self.screen = screen
            layout = .resolve(screen, preset: preset)
            kind = Parser.classify(screen, layout)
            rows = kind == .chatList ? Parser.parseListRows(screen, layout) : []
        }

        var atTop: Bool {
            screen.boxes.contains { $0.cy < screen.viewHeight / 4 && $0.text.contains("搜索") &&
                $0.cy < (rows.first?.tapY ?? 0) }
        }

        func matches(_ other: Page) -> Bool {
            guard let a = rows.first, let b = other.rows.first else { return false }
            return a.chatTitle == b.chatTitle && abs(a.tapY - b.tapY) < 8 && layout.deviceLabel == other.layout.deviceLabel
        }
    }

    func read(settle: Bool = false) async throws -> Page {
        try Task.checkCancellation()
        if settle { try await Task.sleep(for: .milliseconds(450)) }
        return Page(try await client.readScreen(accurate: true), preset: settings.phoneLayoutPreset)
    }

    func navigate(_ start: Page) async throws -> Page {
        var page = start
        var launched = false
        var weChatOpened = false
        var stale = 0
        var history: [String: Set<WeChatNavAction>] = [:]
        for step in 1...16 {
            if page.kind == .chatList { return page }
            let hash = Parser.screenStructureHash(readout: page.screen)
            let tried = history[hash, default: []]
            let confirmed = Self.hasWeChatControls(page)
            let action: WeChatNavAction
            if launched && !confirmed, Self.spotlightIcon(page.screen) != nil, !tried.contains(.spotlightResult) {
                action = .spotlightResult
            } else {
                guard let next = Self.next(page, opened: confirmed || weChatOpened, tried: tried) else { break }
                action = next
            }
            history[hash, default: []].insert(action)
            log.append("nav=\(step) layout=\(page.layout.deviceLabel) action=\(action.rawValue)")
            progress("正在返回微信消息列表（第 \(step) 步）…")
            do {
                try await execute(action, page)
                let isLaunch = [.openWeChat, .homeAndOpenWeChat, .spotlightResult].contains(action)
                launched = isLaunch
                if isLaunch { weChatOpened = true }
            } catch PhoneMirrorError.toolFailed(let message) where message.contains("tap target changed") {
                stale += 1
                if stale <= 1 { history[hash]?.remove(action) }
                log.append("nav=frame changed before input")
            } catch PhoneMirrorError.toolFailed(let message) where
                (action == .openWeChat || action == .homeAndOpenWeChat) &&
                (message.contains("未在 iPhone 聚焦") || message.contains("screen unchanged")) {
                log.append("launch not confirmed")
            }
            page = try await read(settle: true)
        }
        if page.kind == .chatList { return page }
        throw PhoneMirrorError.toolFailed("无法确认微信消息列表，已停止操作（\(page.layout.deviceLabel)）")
    }

    static func hasWeChatControls(_ page: Page) -> Bool {
        let s = page.screen
        if page.kind == .otherTab || page.kind == .miniProgram || Parser.isMenu(s) || Parser.tab(s) != nil { return true }
        if s.fullWidthChat || (page.layout.sideRail && !s.backY.isEmpty) { return true }
        let words = Set(s.boxes.map(\.text))
        let controls = ["按住说话", "聊天信息", "微信搜一搜", "微信公众平台", "轻触更换封面"]
        if s.boxes.contains(where: { controls.contains($0.text) || $0.text.hasPrefix("聊天信息") }) { return true }
        if words.contains("查找聊天记录") && (words.contains("消息免打扰") || words.contains("置顶聊天")) { return true }
        if words.contains("阅读原文") && (words.contains("赞") || words.contains("在看")) { return true }
        return s.boxes.contains { $0.cy < s.viewHeight / 7 && $0.text == "朋友圈" }
    }

    static func next(_ page: Page, opened: Bool, tried: Set<WeChatNavAction>) -> WeChatNavAction? {
        let p = page.layout, s = page.screen
        var actions: [WeChatNavAction] = []
        if page.kind == .otherTab {
            if Parser.tab(s) != nil { actions.append(.tapWeChatTabOCR) }
            actions.append(.tapWeChatTabPreset)
        }
        if !opened && !hasWeChatControls(page) {
            actions.append(.openWeChat)
        } else {
            if s.fullWidthChat { actions.append(.tapNavBackPrimary) }
            if Parser.isMenu(s) { actions.append(.dismissMenu) }
            if Parser.escape(s) != nil { actions.append(.tapEscapeText) }
            if p.sideRail, let back = s.backY.first {
                actions.append(back == p.navBackAlt.y ? .tapNavBackAlt : .tapNavBackPrimary)
            }
            if page.kind == .mediaPreview { actions.append(.dismissMedia) }
            if page.kind == .miniProgram { actions.append(.closeMiniProgram) }
            actions.append(.swipeBack)
            let hasHomeTitle = s.boxes.contains {
                Double($0.cy) < Double(s.viewHeight) * p.topBarMaxYRatio &&
                    $0.text.lowercased().range(of: #"^(微信|wechat)\s*([（(]\d+\+?[）)])?$"#, options: .regularExpression) != nil
            }
            if !p.sideRail && !hasHomeTitle { actions += [.tapNavBackPrimary, .tapNavBackAlt] }
            if page.kind == .notWeChat { actions.append(.dismissMedia) }
            actions.append(.homeAndOpenWeChat)
        }
        return actions.first { candidate in
            guard !tried.contains(candidate) else { return false }
            guard let a = point(candidate, page) else { return true }
            return !tried.compactMap { point($0, page) }.contains { abs(a.x - $0.x) < 0.03 && abs(a.y - $0.y) < 0.015 }
        }
    }

    static func spotlightIcon(_ screen: MirrorScreenReadout) -> (x: Double, y: Double)? {
        let w = screen.viewWidth, h = screen.viewHeight
        guard screen.boxes.contains(where: { $0.text.lowercased() == "wechat" && $0.cy > h / 4 }),
              let label = screen.boxes.first(where: {
                  $0.text == "微信" && $0.cx < w / 4 && $0.cy > h / 6 && $0.cy < h / 4
              }) else { return nil }
        return (Double(label.cx) / Double(w), Double(label.cy) / Double(h) - 0.063)
    }

    static func point(_ action: WeChatNavAction, _ page: Page) -> (x: Double, y: Double)? {
        let p = page.layout, s = page.screen
        switch action {
        case .spotlightResult: return spotlightIcon(s)
        case .dismissMenu: return (0.2, 0.11)
        case .tapNavBackPrimary: return p.navBack
        case .tapNavBackAlt: return p.navBackAlt
        case .tapWeChatTabPreset: return p.tabWeChat
        case .closeMiniProgram: return p.miniProgramClose
        case .tapEscapeText, .tapWeChatTabOCR:
            guard let box = action == .tapEscapeText ? Parser.escape(s) : Parser.tab(s) else { return nil }
            return (Double(box.cx) / Double(s.viewWidth), Double(box.cy) / Double(s.viewHeight))
        default: return nil
        }
    }

    func execute(_ action: WeChatNavAction, _ page: Page) async throws {
        try Task.checkCancellation()
        if let point = Self.point(action, page) {
            _ = try await client.tap(x: point.x, y: point.y, normalized: true, wait: true)
            return
        }
        switch action {
        case .swipeBack:
            _ = try await client.swipe(fromX: 0.018, fromY: 0.52, toX: 0.84, toY: 0.52, ms: 280, normalized: true)
        case .dismissMedia:
            _ = try await client.swipe(fromX: 0.48, fromY: 0.26, toX: 0.48, toY: 0.82, ms: 280, normalized: true)
        case .openWeChat, .homeAndOpenWeChat:
            // Spotlight can return to the previous app if invoked during an animation.
            _ = try await client.home()
            try await Task.sleep(for: .milliseconds(650))
            _ = try await client.openApp("WeChat")
        default: throw PhoneMirrorError.invalidReadout
        }
    }
}
