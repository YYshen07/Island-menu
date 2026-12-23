import Foundation
import Testing
@testable import IslandMenu

struct WeChatHistoryTests {
    typealias Page = WeChatPatrol.Page

    func page(_ shift: Int, _ lines: [(String, Int)], seed: Int = 1) -> Page {
        let t = WeChatTests()
        var screen = t.duo([t.box("目标", 166, 43)] + lines.map { t.box($0.0, 110, $0.1) }, back: [0.292]).screen
        var random = UInt64(seed)
        var values = [UInt8]()
        for _ in 0..<(295 * 16) {
            random = random &* 6364136223846793005 &+ 1
            values.append(random >> 61 > 5 ? UInt8(random >> 57) : 0)
        }
        screen.rowEdges = Array(repeating: 0, count: shift * 8) + Array(values.dropLast(shift * 8))
        return Page(screen, preset: .auto)
    }

    @Test func verticalShiftAndStationary() throws {
        let initial = page(0, [])
        let older = page(180, [])
        let shift = try #require(WeChatHistory.displacement(initial, older))
        #expect(shift.pixels == 180)
        #expect(WeChatHistory.displacement(initial, initial)?.pixels == 0)
        #expect(WeChatHistory.displacement(initial, page(0, [], seed: 5)) == nil)
    }

    @Test func chronologicalOverlapStopsAtStoredMessages() {
        let first = page(0, [("历史甲", 100), ("历史乙", 150), ("历史丙", 200)])
        let keys = WeChatHistory.hashes(WeChatHistory.readLines(first))
        let previous = WeChatConversationDigest(chatTitle: "目标", lastPreview: "", lastTimeLabel: "",
            lastDetailFingerprint: "", recentLineHashes: keys, updatedAt: 0)
        let latest = page(0, [("消息二", 100), ("消息三", 180)])
        var history = WeChatHistory(page: latest, previous: previous)
        let older = page(180, [("历史甲", 90), ("历史乙", 130), ("历史丙", 175),
                               ("消息一", 210), ("消息二", 280), ("消息三", 360)])
        history.prepend(older, shift: 180)
        #expect(history.stop == "baseline")
        #expect(history.lines.map { String($0.text.suffix(3)) } == ["消息一", "消息二", "消息三"])
    }

    @Test func ageAndRepeatedAcknowledgments() {
        let t = WeChatTests()
        let screen = t.duo([t.box("昨天 11:20", 166, 110), t.box("旧消息", 87, 170),
                            t.box("刚刚", 166, 260), t.box("好", 89, 340), t.box("好", 89, 415)], back: [0.292])
        let history = WeChatHistory(page: screen, previous: nil)
        #expect(history.stop == "age")
        #expect(history.lines.count == 3)
        #expect(!history.lines.contains { $0.text.contains("旧消息") })
        let repeated = WeChatHistory.hashes(history.lines)
        let previous = WeChatConversationDigest(chatTitle: "目标", lastPreview: "", lastTimeLabel: "",
            lastDetailFingerprint: "", recentLineHashes: repeated, updatedAt: 0)
        let next = WeChatHistory(page: page(0, [("好", 100), ("好", 140)]), previous: previous)
        #expect(next.stop == nil)
    }
}
