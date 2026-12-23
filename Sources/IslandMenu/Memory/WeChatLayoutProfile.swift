import Foundation

enum PhoneLayoutPreset: String, Codable, CaseIterable {
    case auto
    case iphoneDuo = "iphone_duo"
    case iphoneStandard = "iphone_standard"

    var title: String {
        switch self {
        case .auto: "自动识别"
        case .iphoneDuo: "iPhone Duo"
        case .iphoneStandard: "直板 iPhone"
        }
    }
}

enum WeChatPageKind: String, Sendable, Equatable {
    case chatList = "chat_list"
    case otherTab = "other_tab"
    case insideChat = "inside_chat"
    case searchPage = "search_page"
    case mediaPreview = "media_preview"
    case miniProgram = "mini_program"
    case popup = "popup"
    case notWeChat = "not_wechat"
}

enum WeChatNavAction: String, Hashable, Sendable {
    case tapWeChatTabOCR = "tap_wechat_tab_ocr"
    case tapWeChatTabPreset = "tap_wechat_tab_preset"
    case spotlightResult
    case dismissMenu
    case tapEscapeText = "tap_ocr_button"
    case swipeBack = "swipe_back"
    case tapNavBackPrimary = "tap_back"
    case tapNavBackAlt = "tap_back_alt"
    case dismissMedia = "dismiss_media"
    case closeMiniProgram = "close_miniprogram"
    case openWeChat = "open_wechat"
    case homeAndOpenWeChat = "home_reopen"
}

struct WeChatRowSlot: Sendable, Equatable {
    var slotId: Int
    let row: WeChatListRow
    let tapNormalizedX: Double
    let tapNormalizedY: Double
    let hasLocalUpdate: Bool
    let isOfficial: Bool
    let isWatchlisted: Bool
    let eligible: Bool
}

/// Pre-designed per-device normalized click layout for WeChat on iPhone Mirroring.
struct WeChatLayoutProfile: Sendable {
    let deviceLabel: String
    let isSplitView: Bool
    let navBack: (x: Double, y: Double)
    let navBackAlt: (x: Double, y: Double)
    let miniProgramClose: (x: Double, y: Double)
    let tabWeChat: (x: Double, y: Double)
    let sideRail: Bool
    let listWidth: Int
    let topBarMaxYRatio: Double
    let bottomBarMinYRatio: Double
    let safeRowTapXRatio: Double
    let scrollStepFraction: Double

    static func resolve(_ screen: MirrorScreenReadout, preset: PhoneLayoutPreset = .auto) -> Self {
        let w = screen.viewWidth, h = screen.viewHeight
        let duo = preset == .iphoneDuo || (preset == .auto && Double(h) / Double(w) <= 1.68)
        let rail = screen.boxes.filter { $0.cx > w * 84 / 100 && $0.cy < h * 32 / 100 }
        let status = rail.contains { $0.cy > h / 10 && WeChatScreenParser.looksLikeTimestamp($0.text) }
            && rail.filter { $0.cy > h / 6 && $0.w < w / 10 }.count >= 1
        let fullList = screen.chatTabs && screen.boxes.contains {
            $0.cx > w * 84 / 100 && $0.cy > h / 5 && $0.cy < h * 66 / 100 &&
                WeChatScreenParser.looksLikeTimestamp($0.text)
        }
        let railRows = screen.boxes.filter {
            $0.cx > w * 67 / 100 && $0.cx < w * 78 / 100 && WeChatScreenParser.looksLikeTimestamp($0.text)
        }
        let pinned = screen.boxes.contains { $0.text.contains("置顶聊天") }
        let railBadge = screen.boxes.contains { $0.cx > w * 85 / 100 && $0.cy > h / 8 && $0.cy < h * 85 / 100 }
        let railHeader = screen.boxes.contains {
            $0.cy > h / 28 && $0.cy < h * 11 / 100 && abs($0.cx - w * 41 / 100) <= w / 10 && $0.maxX <= w * 83 / 100
        }
        let side = !screen.fullWidthChat && duo && !fullList &&
            (status || screen.chatTabs || (pinned && !railRows.isEmpty) || !screen.backY.isEmpty || (railBadge && railHeader))
        let split = (side || screen.fullWidthChat || fullList) ? nil : WeChatScreenParser.detectSplitBoundaryX(readout: screen)
        let width = split ?? (side ? w * 82 / 100 : w)
        let label = duo ? "iPhone Duo" : "直板 iPhone"
        return Self(
            deviceLabel: label + (side ? "右侧栏" : fullList ? "悬浮栏" : screen.fullWidthChat ? "全宽聊天" : split != nil ? "分栏" : "底栏"),
            isSplitView: split != nil,
            navBack: screen.fullWidthChat ? (0.089, 0.061) : side ? (0.897, screen.backY.contains(0.354) ? 0.354 : 0.292) : (0.075, duo ? 0.104 : 0.08),
            navBackAlt: side ? (0.897, 0.375) : (0.075, duo ? 0.082 : 0.10),
            miniProgramClose: (side ? 0.755 : 0.915, duo ? 0.104 : 0.08),
            tabWeChat: side ? (0.897, 0.697) : (0.135, duo ? 0.925 : 0.935),
            sideRail: side, listWidth: width,
            topBarMaxYRatio: (side || fullList || screen.fullWidthChat) ? 0.11 : duo ? 0.165 : 0.145,
            bottomBarMinYRatio: side ? 1 : duo ? 0.87 : 0.88,
            safeRowTapXRatio: Double(width) / Double(w) * 0.52,
            scrollStepFraction: duo ? 0.36 : 0.38
        )
    }
}
