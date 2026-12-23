import Foundation
import Testing
@testable import IslandMenu

struct ScheduleReviewTests {
    func entry(_ sources: [MemorySource]) -> MemoryEntry {
        MemoryEntry(id: "1", dateKey: "", createdAt: 0, exactTime: "", title: "", summary: "",
                    schedules: [], categories: [], clipIds: [], itemCount: 1, imageCount: 0,
                    hasSensitive: false, sources: sources)
    }

    func draft(_ owner: String?) -> ParsedScheduleDraft {
        ParsedScheduleDraft(title: "会议", timeText: "明天", startIso: nil, endIso: nil,
                            allDay: nil, location: nil, notes: nil, owner: owner)
    }

    @Test func unprovenSelfRequiresReview() throws {
        for sources: [MemorySource] in [[.phoneWeChat], [.clipboard, .phoneWeChat], [.clipboard]] {
            var card = entry(sources)
            card.addCandidates([draft("self"), draft("self")], settings: .init(), clips: [])
            #expect(card.schedules.isEmpty)
            #expect(card.pendingSchedules.count == 1)
            let id = try #require(card.pendingSchedules.first?.id)
            let encoded = try JSONEncoder().encode(card)
            card = try JSONDecoder().decode(MemoryEntry.self, from: encoded)
            let approved = card.reviewSchedule(id: id, approve: true)
            #expect(approved)
            let repeated = card.reviewSchedule(id: id, approve: true)
            #expect(!repeated)
            #expect(card.pendingSchedules.isEmpty)
            #expect(card.schedules.count == 1)
            #expect(!card.allowsAutoWrite(card.schedules[0]))
        }
    }

    @Test func ownershipAndRejection() throws {
        var card = entry([.clipboard])
        card.addCandidates([draft("other")], settings: .init(), clips: [])
        #expect(card.schedules.isEmpty && card.pendingSchedules.isEmpty)
        for owner in ["uncertain", nil, "invalid"] {
            card.addCandidates([draft(owner)], settings: .init(), clips: [])
            let id = try #require(card.pendingSchedules.first?.id)
            let rejected = card.reviewSchedule(id: id, approve: false)
            #expect(rejected)
            #expect(card.schedules.isEmpty && card.pendingSchedules.isEmpty)
        }
        card.addCandidates([commitment], settings: .init(), clips: [source("我明天参加会议", .clipboard)])
        let item = try #require(card.schedules.first)
        #expect(card.allowsAutoWrite(item))
        card.sources.append(.phoneWeChat)
        #expect(!card.allowsAutoWrite(item))
    }

    @Test func legacyDataHasNoAutoApproval() throws {
        let json = #"{"id":"1","dateKey":"","createdAt":0,"exactTime":"","schedules":[{"title":"会议"}]}"#
        let card = try JSONDecoder().decode(MemoryEntry.self, from: Data(json.utf8))
        #expect(card.pendingSchedules.isEmpty)
        let item = try #require(card.schedules.first)
        #expect(!card.allowsAutoWrite(item))
    }
}

extension ScheduleReviewTests {
    @Test func parsedCandidatesStayOutOfExport() throws {
        let json = """
        {"cards":[{"source_indices":[1],"summary":"- 测试","schedules":[
            {"title":"同事出差","owner":"other"},{"title":"可能参加","owner":"uncertain"},
            {"title":"已确认","owner":"self"},{"title":"未知来源"}]}]}
        """
        let parsed = try InferenceOutputParser.parseCards(rawText: json, finishReason: "stop",
                                                          validIndices: [1], allowedMergeIds: [])
        var card = entry([.clipboard, .phoneWeChat])
        let draft = try #require(parsed.first)
        card.addCandidates(draft.schedules, settings: .init(), clips: [])
        #expect(card.pendingSchedules.map(\.title) == ["可能参加", "已确认", "未知来源"])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MemoryStore(baseURL: dir, importLegacyIfEmpty: false)
        #expect(store.saveSummaries([card]))
        guard case .loaded(let entries) = store.loadSummaries() else {
            Issue.record("Missing saved card")
            return
        }
        #expect(entries == [card])
        #expect(!store.exportMarkdown(summaries: entries).content.contains("提取的日程"))
    }
}

extension ScheduleReviewTests {
    var commitment: ParsedScheduleDraft {
        ParsedScheduleDraft(title: "会议", timeText: "明天", startIso: "2026-12-24T10:00:00", endIso: nil,
                            allDay: nil, location: nil, notes: nil, owner: "self", evidence: "我明天参加会议")
    }

    func source(_ text: String, _ kind: MemorySource) -> ClipItem {
        ClipItem(id: "1", dateKey: "", time: 0, exactTime: "", kind: .text, text: text, source: kind)
    }

    @Test func onlyVerifiedSpeakerCanAuthorizeSchedule() throws {
        for marker in ["本人", "左侧", "我", "不明"] {
            var card = entry([.phoneWeChat])
            let clip = source("- [\(marker)] 我明天参加会议", .phoneWeChat)
            card.addCandidates([commitment], settings: .init(), clips: [clip])
            #expect(card.schedules.count == (marker == "本人" ? 1 : 0))
            #expect(card.pendingSchedules.count == (marker == "本人" ? 0 : 1))
            if let sc = card.schedules.first { #expect(card.allowsAutoWrite(sc)) }
        }
    }

    @Test func rightAlignedTextAloneDoesNotProveSender() throws {
        for green in ["[]", "[[245,200]]"] {
            let raw = """
            {"view":[405,590],"items":[["我明天参加会议",245,200,90,16]],"greenCenters":\(green)}
            """
            let screen = try #require(MirrorScreenReadout.parse(from: raw))
            let result = WeChatScreenParser.extractTranscript(chatTitle: "测试", rowPreview: "", timeLabel: "刚刚",
                                                              readout: screen, maxContentX: 332)
            #expect(result.transcript.contains("[本人]") == (green != "[]"))
        }
    }
}

extension ScheduleReviewTests {
    @Test func qwenMayOmitFinalPeriodButNotQualification() {
        let meeting = ParsedScheduleDraft(title: "组会", timeText: "明天下午三点", startIso: "2026-12-24T15:00:00",
                                          endIso: nil, allDay: false, location: nil, notes: nil,
                                          owner: "self", evidence: "我明天下午三点参加组会")
        for suffix in ["。", "？", "，还不一定。"] {
            var card = entry([.phoneWeChat])
            let clip = source("- [本人] 我明天下午三点参加组会" + suffix, .phoneWeChat)
            card.addCandidates([meeting], settings: .init(), clips: [clip])
            #expect(card.schedules.isEmpty == (suffix != "。"))
        }
    }
}
