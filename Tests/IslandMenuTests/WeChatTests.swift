import Foundation
import Testing
@testable import IslandMenu

struct WeChatTests {
    typealias Page = WeChatPatrol.Page

    func box(_ text: String, _ x: Int, _ y: Int, _ width: Int = 44) -> MirrorOCRBox {
        MirrorOCRBox(text: text, cx: x, cy: y, w: width, h: 16, conf: 100)
    }

    func duo(_ items: [MirrorOCRBox], marks: [Int] = [], back: [Double] = []) -> Page {
        let rail = [box("16:30", 364, 91), box("5G", 363, 134, 16), box("56", 386, 401, 20)]
        return Page(MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: rail + items,
            markedY: marks, backY: back), preset: .auto)
    }

    @Test func realRailGeometry() {
        let search = duo([box("搜索", 117, 43)], back: [0.375])
        #expect(search.kind == .searchPage)
        #expect(WeChatPatrol.next(search, opened: false, tried: []) == .tapNavBackAlt)
        #expect(WeChatPatrol.next(search, opened: true, tried: [.tapNavBackAlt]) == .swipeBack)
        let me = duo([box("微信号：示例", 172, 115), box("服务", 95, 273), box("收藏", 95, 338)])
        #expect(me.kind == .otherTab)
        #expect(WeChatPatrol.next(me, opened: false, tried: []) == .tapWeChatTabPreset)
        #expect(duo([box("发现", 166, 43)]).kind == .otherTab)
        #expect(duo([], back: [0.292]).kind == .insideChat)
    }

    @Test func exclusionBeatsWatchlist() {
        var items = [box("微信（56）", 175, 43), box("折叠置顶聊天", 111, 282)]
        let names = ["公众号", "服务号", "示例群", "示例好友", "折叠的群聊"]
        for (i, name) in names.enumerated() {
            let y = [96, 190, 346, 440, 534][i]
            items += [box(name, 121, y), box("刚刚", 298, y), box("私密内容", 132, y + 29)]
        }
        let page = duo(items, marks: [346])
        #expect(page.kind == .chatList)
        #expect(page.rows.map(\.chatTitle) == names)
        var settings = MemorySettings()
        settings.phoneCheckIgnoreOfficial = false
        settings.setWatchlistTags(names)
        let slots = WeChatScreenParser.buildSlots(rows: page.rows, state: WeChatCheckState(), settings: settings,
            profile: page.layout, screen: page.screen)
        #expect(WeChatPatrol.pick(slots, 8).map(\.slotId) == [4])
        #expect(WeChatPatrol.pick(slots, 0).isEmpty)
    }

    @Test func standardTitleAndCancel() {
        var screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 860, boxes: [
            box("微信", 50, 88), box("好友", 110, 190), box("刚刚", 365, 190),
            box("微信", 54, 797), box("发现", 255, 797)
        ])
        #expect(Page(screen, preset: .auto).kind == .chatList)
        screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 860, boxes: screen.boxes + [box("取消", 365, 90)])
        #expect(Page(screen, preset: .auto).kind == .popup)
    }

    @Test func ageAndIncrement() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 16, minute: 30))!
        #expect(!WeChatScreenParser.isTimestampLongIdle("下午1：30", now: now))
        #expect(!WeChatScreenParser.isTimestampLongIdle("10:30", now: now))
        #expect(WeChatScreenParser.isTimestampLongIdle("10:29", now: now))
        let night = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 2))!
        #expect(!WeChatScreenParser.isTimestampLongIdle("昨天 22:00", now: night))
        #expect(WeChatScreenParser.isTimestampLongIdle("昨天 01:00", now: night))
        #expect(WeChatScreenParser.isTimestampLongIdle("昨天"))
        let row = WeChatListRow(chatTitle: "A", preview: "B", timeLabel: "刚刚", unreadCount: 0, tapX: 0, tapY: 0)
        let previous = WeChatConversationDigest(chatTitle: "A", lastPreview: ClipboardCapture.sha256("B"),
            lastTimeLabel: "刚刚", lastDetailFingerprint: "", updatedAt: 1)
        #expect(!WeChatScreenParser.rowHasUpdate(row, previous: previous))
    }
}

private actor ReplayMirror: WeChatMirror {
    let screens: [MirrorScreenReadout]
    var index = 0
    var events: [String] = []

    init(_ pages: [WeChatPatrol.Page]) { screens = pages.map(\.screen) }

    func readScreen(accurate: Bool) async throws -> MirrorScreenReadout { screens[index] }

    func readHeader(width: Int, height: Int) async throws -> [MirrorOCRBox] {
        events.append("header")
        return [WeChatTests().box("目标", 166, 43)]
    }

    func transition(_ event: String) throws -> String {
        guard index + 1 < screens.count else { throw PhoneMirrorError.invalidReadout }
        index += 1
        events.append(event)
        return "ok"
    }

    func tap(x: Double, y: Double, normalized: Bool, wait: Bool) async throws -> String {
        guard normalized else { throw PhoneMirrorError.invalidReadout }
        return try transition("tap-\(Int((y * 590).rounded()))")
    }

    func scroll(direction: String, amount: Double?) async throws -> String { try transition(direction) }

    func home() async throws -> String { throw PhoneMirrorError.invalidReadout }
    func openApp(_ name: String) async throws -> String { throw PhoneMirrorError.invalidReadout }
    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, ms: Int, normalized: Bool) async throws -> String {
        throw PhoneMirrorError.invalidReadout
    }
}

extension WeChatTests {
    @Test func surveyBeforeOpeningAndRelocateOnReturn() async throws {
        let header = [box("微信", 175, 43), box("搜索", 165, 98)]
        let first = duo(header + [box("目标", 113, 227), box("刚刚", 298, 227),
            box("旧甲", 110, 322), box("昨天", 298, 322), box("旧乙", 110, 416),
            box("昨天", 298, 416), box("折叠置顶聊天", 168, 538)])
        let last = duo([box("微信", 175, 43), box("普通", 113, 130), box("刚刚", 298, 130),
            box("旧丙", 110, 225), box("昨天", 298, 225), box("旧丁", 110, 320), box("昨天", 298, 320)])
        let moved = duo(header + [box("其他", 113, 227), box("刚刚", 298, 227),
            box("目标", 113, 322), box("刚刚", 298, 322)])
        let detail = duo([box("示例消息", 160, 230)], back: [0.292])
        let mirror = ReplayMirror([first, last, moved, detail, moved])
        var settings = MemorySettings()
        settings.phoneCheckMaxChatsPerRun = 1
        settings.setWatchlistTags(["目标"])
        let patrol = WeChatPatrol(client: mirror, settings: settings, state: WeChatCheckState()) { _ in }
        let result = try await patrol.run()
        let actions = await mirror.events
        #expect(actions == ["down", "up", "tap-322", "header", "tap-172"])
        #expect(result.payloads.map(\.chatTitle) == ["目标"])
        #expect(patrol.state.conversations.count == 1)
        #expect(!patrol.log.joined().contains("示例消息"))
    }

    @Test func unchangedNeedsNoActions() async throws {
        var state = WeChatCheckState()
        var items = [box("微信", 175, 43), box("搜索", 165, 98)]
        for (i, name) in ["甲", "乙", "丙"].enumerated() {
            let y = 227 + 94 * i
            items += [box(name, 112, y), box("刚刚", 298, y), box("相同", 112, y + 29)]
            state.conversations[name] = WeChatConversationDigest(chatTitle: name,
                lastPreview: ClipboardCapture.sha256("相同"), lastTimeLabel: "刚刚",
                lastDetailFingerprint: "abc", updatedAt: Date().timeIntervalSince1970 * 1000)
        }
        let mirror = ReplayMirror([duo(items)])
        let patrol = WeChatPatrol(client: mirror, settings: MemorySettings(), state: state) { _ in }
        let outcome = try await patrol.run()
        let actions = await mirror.events
        #expect(actions.isEmpty)
        #expect(outcome.inspectedCount == 0 && outcome.payloads.isEmpty)
    }
}

extension WeChatTests {
    @Test func unrelatedServiceScreenNeverGetsPageTaps() {
        let page = duo([box("服务消息", 123, 47), box("扫一扫", 112, 145),
                        box("收付款", 190, 145), box("搜索", 220, 48)])
        #expect(!WeChatPatrol.hasWeChatControls(page))
        #expect(WeChatPatrol.next(page, opened: false, tried: []) == .openWeChat)
        #expect(WeChatPatrol.next(page, opened: false, tried: [.openWeChat]) == nil)
    }
}

extension WeChatTests {
    @Test func collapsedRowFusedWithHeader() {
        let page = duo([box("折叠…（55）", 150, 44, 122), box("示例甲", 154, 137, 127), box("14:46", 297, 137),
                        box("示例乙", 143, 231, 106), box("14:44", 297, 231), box("示例丙", 165, 325, 149), box("14:21", 299, 324)])
        #expect(page.kind == .chatList)
        #expect(page.rows.count == 3)
    }
}

extension WeChatTests {
    @Test func fullyObscuredRailHeader() {
        let page = duo([box("残行", 164, 51), box("甲", 166, 151, 148), box("刚刚", 298, 151),
                        box("乙", 165, 248, 149), box("刚刚", 297, 244), box("服务号", 122, 339, 65),
                        box("刚刚", 298, 338), box("55", 383, 400, 33)], marks: [151])
        #expect(page.kind == .chatList)
        #expect(page.rows.count == 3)
    }
}

extension WeChatTests {
    @Test func articleAndSpotlightFallback() {
        let screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("17:06", 364, 133), box("5G", 363, 175, 16)
        ], markedY: [], backY: [0.354])
        let article = Page(screen, preset: .auto)
        #expect(article.kind == .insideChat)
        #expect(WeChatPatrol.point(.tapNavBackPrimary, article)?.y == 0.354)
        let spotlight = duo([box("微信", 56, 129), box("WeChat", 93, 224)])
        #expect(WeChatPatrol.spotlightIcon(spotlight.screen) != nil)
        #expect(WeChatPatrol.spotlightIcon(duo([box("微信", 56, 129)]).screen) == nil)
    }
}

extension WeChatTests {
    @Test func requirePreviewForShortenedTitle() {
        let row = WeChatListRow(chatTitle: "示例甲乙", preview: "明天见", timeLabel: "刚刚",
                                unreadCount: 0, tapX: 168, tapY: 228)
        let header = [box("示例甲", 155, 43)]
        let valid = duo([box("明天见", 110, 494)], back: [0.354])
        let wrong = duo([box("其他内容", 110, 494)], back: [0.354])
        #expect(WeChatPatrol.compare(row, valid, header).accepted)
        #expect(!WeChatPatrol.compare(row, wrong, header).accepted)
        #expect(!WeChatPatrol.compare(row, valid, [box("不同名", 155, 43)]).accepted)
    }
}

extension WeChatTests {
    @Test func fallbackActionsStayBounded() {
        let media = duo([])
        #expect(WeChatPatrol.next(media, opened: true, tried: []) == .dismissMedia)
        #expect(WeChatPatrol.next(media, opened: true, tried: [.dismissMedia]) == .swipeBack)
        let mini = duo([box("微信小程序", 174, 43), box("微信公众平台", 166, 200)])
        #expect(WeChatPatrol.next(mini, opened: false, tried: []) == .closeMiniProgram)
        let popup = duo([box("微信搜一搜", 120, 43), box("取消", 305, 43)])
        #expect(WeChatPatrol.next(popup, opened: false, tried: []) == .tapEscapeText)
        let a = duo([box("聊天信息", 166, 43)], back: [0.292])
        let b = duo([box("聊天信息", 166, 44)], back: [0.292])
        #expect(WeChatScreenParser.screenStructureHash(readout: a.screen) ==
                WeChatScreenParser.screenStructureHash(readout: b.screen))
        #expect(WeChatPatrol.next(a, opened: true, tried: [.tapNavBackPrimary, .swipeBack, .homeAndOpenWeChat]) == nil)
    }

    @Test func splitPaneSeparatesTranscript() {
        let screen = MirrorScreenReadout(viewWidth: 600, viewHeight: 720, boxes: [
            box("微信", 75, 55), box("甲", 78, 155), box("刚刚", 205, 155),
            box("乙", 78, 240), box("昨天", 205, 240), box("右栏正文", 400, 200)
        ], markedY: [])
        let page = Page(screen, preset: .auto)
        #expect(page.layout.isSplitView)
        #expect(page.rows.map(\.chatTitle) == ["甲", "乙"])
        let result = WeChatScreenParser.extractTranscript(chatTitle: "甲", rowPreview: "", timeLabel: "刚刚",
            readout: screen, minContentX: page.layout.listWidth, maxContentX: screen.viewWidth)
        #expect(result.transcript.contains("右栏正文") && !result.transcript.contains("乙"))
    }
}

extension WeChatTests {
    @Test func groupNeedsIndependentMessageEvidence() {
        let row = WeChatListRow(chatTitle: "示例项目讨论…", preview: "甲：明天下午开会讨论…",
                                timeLabel: "刚刚", unreadCount: 0, tapX: 170, tapY: 240)
        let title = [box("示例项目讨论群（18）", 170, 43)]
        let good = duo([box("明天下午开会讨论安排", 161, 410)], back: [0.354])
        let bad = duo([box("明天下午不上班", 161, 410)], back: [0.354])
        #expect(WeChatPatrol.compare(row, good, title) == .groupPrefixAndPreview)
        #expect(WeChatPatrol.compare(row, bad, title) == .missingPreview)
        #expect(WeChatPatrol.compare(row, good, [box("其他群（18）", 167, 43)]) == .noTitleMatch)
    }

    @Test func rejectBackgroundAndOffCenterText() {
        let row = WeChatListRow(chatTitle: "甲乙", preview: "收到", timeLabel: "刚刚", unreadCount: 0, tapX: 172, tapY: 234)
        let detail = duo([box("上条消息甲乙内容", 162, 47)], back: [0.354])
        #expect(!WeChatPatrol.matchesDetail(row, detail, boxes: detail.screen.boxes))
        #expect(!WeChatPatrol.matchesDetail(row, detail, boxes: [box("甲乙", 91, 43), box("甲乙", 165, 61)]))
        #expect(WeChatPatrol.matchesDetail(row, detail, boxes: [box("甲乙", 165, 42)]))
    }
}

extension WeChatTests {
    @Test func historyScrollRestoresAndKeepsOnlyNewLines() async throws {
        let samples = WeChatHistoryTests()
        let old = samples.page(0, [("旧消息甲", 100), ("旧消息乙", 150)])
        let recent = samples.page(0, [("消息二", 100), ("消息三", 180)])
        let earlier = samples.page(180, [("旧消息甲", 95), ("旧消息乙", 140),
                                          ("消息一", 200), ("消息二", 280), ("消息三", 360)])
        let mirror = ReplayMirror([recent, earlier, recent])
        var state = WeChatCheckState()
        state.conversations["目标"] = WeChatConversationDigest(chatTitle: "目标", lastPreview: "",
            lastTimeLabel: "", lastDetailFingerprint: "", recentLineHashes: WeChatHistory.hashes(WeChatHistory.readLines(old)),
            updatedAt: 0)
        let patrol = WeChatPatrol(client: mirror, settings: MemorySettings(), state: state) { _ in }
        let row = WeChatListRow(chatTitle: "目标", preview: "消息三", timeLabel: "刚刚", unreadCount: 0, tapX: 1, tapY: 1)
        let restored = try await patrol.capture(row, recent)
        let actions = await mirror.events
        #expect(actions == ["up", "down"])
        #expect(restored.screen.boxes == recent.screen.boxes)
        let text = try #require(patrol.payloads.first?.text)
        #expect(!text.contains("旧消息"))
        #expect(text.components(separatedBy: "消息二").count == 2)
        #expect(text.contains("消息一") && text.contains("消息三"))
        #expect(!patrol.log.joined().contains("消息一"))
    }
}

extension WeChatTests {
    @Test func historyBudgetStopsBeforeInput() async throws {
        let recent = WeChatHistoryTests().page(0, [("消息甲", 100), ("消息乙", 180)])
        let mirror = ReplayMirror([recent])
        let patrol = WeChatPatrol(client: mirror, settings: MemorySettings(), state: .init()) { _ in }
        patrol.remainingHistoryTime = .zero
        let row = WeChatListRow(chatTitle: "目标", preview: "消息乙", timeLabel: "刚刚", unreadCount: 0, tapX: 1, tapY: 1)
        _ = try await patrol.capture(row, recent)
        let events = await mirror.events
        #expect(events.isEmpty)
        #expect(patrol.log.contains { $0.contains("stop=budget") })
    }

    @Test func repeatedScreenStopsWithoutExtraScroll() async throws {
        let recent = WeChatHistoryTests().page(0, [("消息甲", 100), ("消息乙", 180)])
        let mirror = ReplayMirror([recent, recent])
        let patrol = WeChatPatrol(client: mirror, settings: MemorySettings(), state: .init()) { _ in }
        let row = WeChatListRow(chatTitle: "目标", preview: "消息乙", timeLabel: "刚刚", unreadCount: 0, tapX: 1, tapY: 1)
        _ = try await patrol.capture(row, recent)
        let events = await mirror.events
        #expect(events == ["up"])
        #expect(patrol.log.contains { $0.contains("stop=stable") })
    }
}

extension WeChatTests {
    @Test func fullWidthDuoChatUsesConfirmedArrow() {
        var screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590,
            boxes: [box("标题", 155, 37), box("18:35", 203, 447), box("18:36", 203, 500)])
        screen.fullWidthChat = true
        let page = Page(screen, preset: .auto)
        #expect(page.kind == .insideChat)
        #expect(!page.layout.isSplitView)
        #expect(WeChatPatrol.hasWeChatControls(page))
        #expect(WeChatPatrol.next(page, opened: true, tried: []) == .tapNavBackPrimary)
        #expect(page.layout.navBack.x == 0.089 && page.layout.navBack.y == 0.061)
    }
}

extension WeChatTests {
    @Test func sameSizedDuoListsWithAndWithoutInset() {
        for inset in [true, false] {
            let x = inset ? 292 : 363
            var screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590,
                boxes: [box("甲会话", 145, 135, 100), box("星期六", x, 135),
                        box("乙会话", 145, 226, 100), box("星期一", x, 226),
                        box("丙会话", 145, 409, 100), box("刚刚", x, 409),
                        box("折叠置顶聊天", 167, 548)], markedY: [])
            screen.chatTabs = true
            let page = Page(screen, preset: .auto)
            #expect(page.layout.sideRail == inset)
            #expect(page.kind == .chatList)
            #expect(page.rows.count == (inset ? 3 : 2))
        }
    }
}

extension WeChatTests {
    @Test func plusButtonCannotOverrideList() {
        let page = duo([box("微信（57）", 175, 43), box("搜索", 167, 98), box("会话", 132, 228),
                        box("刚刚", 298, 228)], back: [0.375])
        #expect(page.kind == .chatList)
        let menu = duo([box("微信（57）", 175, 43), box("＋ 发起群聊", 275, 243),
                        box("＋ 添加朋友", 275, 306)])
        #expect(menu.kind == .popup)
    }
}

extension WeChatTests {
    @Test func duoRailWithoutStatusClockStaysInChat() {
        let screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("群聊（4）", 166, 43), box("16:50", 166, 70), box("17:50", 167, 274),
            box("59", 381, 156, 23), box("…", 364, 225, 23)
        ], markedY: [], backY: [0.292])
        let page = Page(screen, preset: .auto)
        #expect(page.kind == .insideChat && page.layout.sideRail)
        #expect(WeChatPatrol.next(page, opened: true, tried: []) == .tapNavBackPrimary)
    }
}

extension WeChatTests {
    @Test func railWithIconsOnlyAndTwoCenteredTimes() {
        let screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("示例（18）", 166, 43), box("17:43", 166, 119), box("18:29", 167, 274)
        ], markedY: [], backY: [0.292])
        let page = Page(screen, preset: .auto)
        #expect(page.kind == .insideChat && page.layout.sideRail && !page.layout.isSplitView)
    }
}

extension WeChatTests {
    @Test func fileTransferIsNeverSelected() {
        let names = ["文件传输助手", "文件 传输 助手（2）", "檔案傳輸助手", "File Transfer", "File Transfer Assistant", "filehelper"]
        var settings = MemorySettings()
        settings.phoneCheckIgnoreOfficial = false
        settings.setWatchlistTags(names)
        let page = duo([box("微信", 175, 43)])
        let rows = names.map { WeChatListRow(chatTitle: $0, preview: "新文件", timeLabel: "刚刚", unreadCount: 2,
                                             tapX: 115, tapY: 230) }
        let slots = WeChatScreenParser.buildSlots(rows: rows, state: .init(), settings: settings,
                                                  profile: page.layout, screen: page.screen)
        #expect(WeChatPatrol.pick(slots, 12).isEmpty)
        #expect(!WeChatScreenParser.isFileTransfer("文件传输项目组"))
    }
}
