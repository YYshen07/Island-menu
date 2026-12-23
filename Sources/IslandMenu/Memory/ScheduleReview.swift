import Foundation

extension MemoryEntry {
    mutating func addCandidates(_ drafts: [ParsedScheduleDraft], settings: MemorySettings, clips: [ClipItem]) {
        var seen = Set((schedules + pendingSchedules).map { [$0.title, $0.timeText] })
        for draft in drafts {
            guard draft.owner != "other", var item = draft.redactedItem(settings),
                  seen.insert([item.title, item.timeText]).inserted else { continue }
            if draft.hasCommitment(in: clips) {
                item.autoEligible = true
                schedules.append(item)
            } else {
                pendingSchedules.append(item)
            }
        }
    }

    func allowsAutoWrite(_ item: ScheduleItem) -> Bool {
        !isMixedSource && item.autoEligible == true && !item.isAddedToApple
    }

    mutating func reviewSchedule(id: String, approve: Bool) -> Bool {
        guard let index = pendingSchedules.firstIndex(where: { $0.id == id }) else { return false }
        var item = pendingSchedules.remove(at: index)
        item.autoEligible = false
        if approve { schedules.append(item) }
        return true
    }
}

private extension ParsedScheduleDraft {
    func redactedItem(_ cfg: MemorySettings) -> ScheduleItem? {
        func clean(_ raw: String?) -> String? {
            raw.map { SensitiveRedactor.redact($0, categories: cfg.sensitiveCategories, customTags: cfg.customRuleTags).text }
        }
        return ScheduleItem.make(title: clean(title), timeText: clean(timeText), startIso: clean(startIso),
                                 endIso: clean(endIso), allDay: allDay, location: clean(location), notes: clean(notes))
    }
}

extension MemoryEngine {
    func reviewSchedule(entryId: String, scheduleId: String, approve: Bool) {
        var updated = summaries
        guard let index = updated.firstIndex(where: { $0.id == entryId }),
              updated[index].reviewSchedule(id: scheduleId, approve: approve) else { return }
        guard store.saveSummaries(updated) else {
            lastError = "保存日程审核结果失败，请重试"
            return
        }
        summaries = updated
        updateCalendarDay(updated[index].dateKey)
    }
}

private extension ParsedScheduleDraft {
    // A model label alone cannot authorize an automatic calendar write.
    func hasCommitment(in clips: [ClipItem]) -> Bool {
        guard owner == "self", let evidence, let title, let startIso, !startIso.isEmpty else { return false }
        func normalized(_ line: String) -> String {
            var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.last == "。" || value.last == "." { value.removeLast() }
            return value
        }
        let quote = normalized(evidence)
        guard quote.count >= 4, quote.count <= 180,
              !["转发", "引用", "请问", "？", "?", "可能", "取消", "不参加", "待定", "如果",
                "没", "改期", "看情况", "不", "帮我", "替他", "转述", "他说", "她说", "别人", "同事",
                "：", "吗", "能否", "「", "“", "群公告", "@所有人", "有效期", "请假"].contains(where: quote.contains),
              quote.range(of: #"^(我|本人|我的日程|我的待办|提醒我)"#, options: .regularExpression) != nil,
              quote.range(of: #"参加|出席|出差|开会|组会|负责|提交|交付|预约|复诊|面试|答辩|汇报|安排|确认|我会|我要|我去|提醒我|我的待办|我的日程"#,
                          options: .regularExpression) != nil else { return false }
        let words = Array(title)
        guard zip(words, words.dropFirst()).contains(where: { quote.contains(String([$0, $1])) }) else { return false }
        return clips.contains { clip in
            let lines = (clip.text ?? "").components(separatedBy: .newlines)
            if clip.source == .phoneWeChat {
                return lines.contains { normalized($0) == "- [本人] " + quote }
            }
            // Copied transcripts and screenshots provide no reliable sender identity.
            return lines.filter { !$0.isEmpty }.count == 1 &&
                normalized(clip.text ?? "") == quote &&
                !quote.contains("：") && !quote.contains(": ")
        }
    }
}
