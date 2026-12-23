import Foundation
import Testing
@testable import IslandMenu

struct WeChatVerificationTests {
    typealias Page = WeChatPatrol.Page

    private func box(_ text: String, _ x: Int, _ y: Int, _ width: Int = 44) -> MirrorOCRBox {
        MirrorOCRBox(text: text, cx: x, cy: y, w: width, h: 16, conf: 100)
    }

    private func duo(_ items: [MirrorOCRBox], marks: [Int] = [], back: [Double] = []) -> Page {
        WeChatTests().duo(items, marks: marks, back: back)
    }

    @Test func centeredTimeDividersDoNotTriggerSplitView() {
        let screen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("好友甲", 202, 37),
            box("17:43", 202, 160),
            box("收到，明天见", 110, 220, 120),
            box("18:29", 202, 340),
            box("按住说话", 202, 550, 90),
        ])
        let page = Page(screen, preset: .auto)
        #expect(!page.layout.isSplitView)
        #expect(page.kind == .insideChat)
    }

    @Test func scrolledListBeatsPlusButtonBackHint() {
        let page = duo([
            box("残行", 164, 51),
            box("甲会话", 150, 151, 100), box("刚刚", 298, 151),
            box("乙会话", 150, 245, 100), box("刚刚", 298, 245),
            box("丙会话", 150, 339, 100), box("18:10", 298, 339),
            box("55", 383, 400, 33),
        ], marks: [], back: [0.375])
        #expect(page.kind == .chatList)
        #expect(page.rows.count == 3)
    }

    @Test func groupSettingsAndMomentsRecognizedAsWeChat() {
        let settings = Page(MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("聊天信息（18）", 202, 37, 110),
            box("查找聊天记录", 110, 220, 100),
            box("消息免打扰", 110, 280, 90),
        ]), preset: .auto)
        #expect(WeChatPatrol.hasWeChatControls(settings))
        let moments = Page(MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("朋友圈", 202, 40, 60),
        ]), preset: .auto)
        #expect(WeChatPatrol.hasWeChatControls(moments))
    }

    @Test func multiBoxHeaderAndOneCharOCRTypo() {
        let multiRow = WeChatListRow(chatTitle: "Lab 讨论群", preview: "收到", timeLabel: "刚刚",
                                     unreadCount: 0, tapX: 150, tapY: 220)
        let detail = duo([box("Lab", 112, 43, 36), box("讨论群（12）", 198, 43, 86)], back: [0.292])
        #expect(WeChatPatrol.matchesDetail(multiRow, detail, boxes: detail.screen.boxes))

        let typoRow = WeChatListRow(chatTitle: "张三丰", preview: "下午三点开会", timeLabel: "刚刚",
                                    unreadCount: 0, tapX: 150, tapY: 220)
        let good = duo([box("下午三点开会", 130, 320, 110)], back: [0.292])
        let bad = duo([box("完全无关消息", 130, 320, 110)], back: [0.292])
        #expect(WeChatPatrol.compare(typoRow, good, [box("张三王", 166, 43)]).accepted)
        #expect(!WeChatPatrol.compare(typoRow, bad, [box("张三王", 166, 43)]).accepted)
        #expect(!WeChatPatrol.compare(typoRow, good, [box("李四五", 166, 43)]).accepted)
    }

    @Test func listOnlyPreviewTagsAndFullWidthUnreadBadge() {
        let groupRow = WeChatListRow(chatTitle: "项目组讨论…", preview: "[有人@我] 张三：[链接] 2026年度总结安排",
                                     timeLabel: "刚刚", unreadCount: 1, tapX: 150, tapY: 220)
        let body = duo([box("2026年度总结安排方案", 160, 340, 150)], back: [0.292])
        #expect(WeChatPatrol.compare(groupRow, body, [box("项目组讨论群（18）", 166, 43)]) == .groupPrefixAndPreview)

        var fullScreen = MirrorScreenReadout(viewWidth: 405, viewHeight: 590, boxes: [
            box("56", 46, 36, 22),
            box("好友乙", 202, 36, 56),
        ])
        fullScreen.fullWidthChat = true
        let fullPage = Page(fullScreen, preset: .auto)
        let headers = WeChatPatrol.headerBoxes(fullPage, fullScreen.boxes).map(\.text)
        #expect(headers == ["好友乙"])
    }

    @Test func agedTimestampAndTraditionalExclusions() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 19, minute: 5))!
        let saved = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 18, minute: 50))!
        let digest = WeChatConversationDigest(chatTitle: "好友", lastPreview: ClipboardCapture.sha256("明天见"),
                                              lastTimeLabel: "刚刚", lastDetailFingerprint: "fp",
                                              updatedAt: saved.timeIntervalSince1970 * 1000)
        let agedRow = WeChatListRow(chatTitle: "好友", preview: "明天见", timeLabel: "18:50", unreadCount: 0, tapX: 0, tapY: 0)
        #expect(!WeChatScreenParser.rowHasUpdate(agedRow, previous: digest, now: now))

        let newerRow = WeChatListRow(chatTitle: "好友", preview: "", timeLabel: "刚刚", unreadCount: 0, tapX: 0, tapY: 0)
        let clockDigest = WeChatConversationDigest(chatTitle: "好友", lastPreview: ClipboardCapture.sha256("明天见"),
                                                   lastTimeLabel: "14:00", lastDetailFingerprint: "fp",
                                                   updatedAt: saved.timeIntervalSince1970 * 1000)
        #expect(WeChatScreenParser.rowHasUpdate(newerRow, previous: clockDigest, now: now))

        let page = duo([box("微信", 175, 43)])
        var settings = MemorySettings()
        settings.phoneCheckIgnoreOfficial = false
        let rows = [
            WeChatListRow(chatTitle: "公眾號", preview: "推送", timeLabel: "刚刚", unreadCount: 1, tapX: 115, tapY: 230),
            WeChatListRow(chatTitle: "摺疊的群聊", preview: "消息", timeLabel: "刚刚", unreadCount: 1, tapX: 115, tapY: 320),
            WeChatListRow(chatTitle: "普通群", preview: "[ 3 条] 张三：测试", timeLabel: "刚刚", unreadCount: 0, tapX: 115, tapY: 410),
        ]
        let slots = WeChatScreenParser.buildSlots(rows: rows, state: .init(), settings: settings,
                                                  profile: page.layout, screen: page.screen)
        #expect(WeChatPatrol.pick(slots, 5).isEmpty)
    }

    @Test func historySeamDropsBoundaryDuplicate() {
        let samples = WeChatHistoryTests()
        let recent = samples.page(0, [("边界消息", 80), ("最新消息", 180)])
        var history = WeChatHistory(page: recent, previous: nil)
        let older = samples.page(180, [("更早消息", 120), ("边界消息", 260), ("最新消息", 360)])
        history.prepend(older, shift: 180)
        let texts = history.lines.map(\.text)
        #expect(texts.filter { $0.contains("边界消息") }.count == 1)
        #expect(texts.contains { $0.contains("更早消息") })
    }

    @Test func announcementAndValidityBlockedFromAutoSchedule() {
        var card = MemoryEntry(id: "1", dateKey: "", createdAt: 0, exactTime: "", title: "", summary: "",
                               schedules: [], categories: [], clipIds: [], itemCount: 1, imageCount: 0,
                               hasSensitive: false, sources: [.phoneWeChat])
        for quote in ["我明天参加群公告活动", "我明天请假休息", "我明天确认有效期截止"] {
            let draft = ParsedScheduleDraft(title: "明天活动", timeText: "明天", startIso: "2026-12-24T10:00:00",
                                            endIso: nil, allDay: false, location: nil, notes: nil,
                                            owner: "self", evidence: quote)
            let clip = ClipItem(id: "1", dateKey: "", time: 0, exactTime: "", kind: .text,
                                text: "- [本人] \(quote)", source: .phoneWeChat)
            card.addCandidates([draft], settings: .init(), clips: [clip])
        }
        #expect(card.schedules.isEmpty)
        #expect(card.pendingSchedules.count == 1)
    }

    @Test func agedTimeLabelRelocatesAndClickMissDistinguished() async throws {
        let header = [box("微信", 175, 43), box("搜索", 165, 98)]
        let first = duo(header + [box("目标甲", 113, 227), box("刚刚", 298, 227),
                                  box("旧乙", 110, 322), box("昨天", 298, 322),
                                  box("旧丙", 110, 416), box("昨天", 298, 416)])
        let aged = duo(header + [box("目标甲", 113, 227), box("1分钟前", 298, 227),
                                 box("旧乙", 110, 322), box("昨天", 298, 322),
                                 box("旧丙", 110, 416), box("昨天", 298, 416)])
        let detail = duo([box("目标甲", 166, 43), box("新内容", 120, 260)], back: [0.292])
        // Survey stops on `first` (0 scrolls); 1st tap stays on `aged` (click miss), 2nd tap enters `detail`, back returns to `aged`.
        let mirror = VerificationReplayMirror([first, aged, detail, aged])
        var settings = MemorySettings()
        settings.phoneCheckMaxChatsPerRun = 2
        let patrol = WeChatPatrol(client: mirror, settings: settings, state: .init()) { _ in }
        let outcome = try await patrol.run()
        #expect(outcome.inspectedCount == 1)
        #expect(outcome.payloads.map(\.chatTitle) == ["目标甲"])
        #expect(patrol.tapFailed == 0)
        #expect(patrol.log.contains { $0.contains("tapRetry=1") })
    }
}

private actor VerificationReplayMirror: WeChatMirror {
    let screens: [MirrorScreenReadout]
    var index = 0
    init(_ pages: [WeChatPatrol.Page]) { screens = pages.map(\.screen) }
    func readScreen(accurate: Bool) async throws -> MirrorScreenReadout { screens[index] }
    func readHeader(width: Int, height: Int) async throws -> [MirrorOCRBox] { [] }
    func tap(x: Double, y: Double, normalized: Bool, wait: Bool) async throws -> String {
        if index + 1 < screens.count { index += 1 }
        return "ok"
    }
    func scroll(direction: String, amount: Double?) async throws -> String {
        if index + 1 < screens.count { index += 1 }
        return "ok"
    }
    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, ms: Int, normalized: Bool) async throws -> String { "ok" }
    func home() async throws -> String { "ok" }
    func openApp(_ name: String) async throws -> String { "ok" }
}
