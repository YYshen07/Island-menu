import Foundation

struct ScheduleItem: Codable, Identifiable, Equatable, Hashable {
    var id: String
    var title: String
    var timeText: String
    var startIso: String?
    var endIso: String?
    var allDay: Bool?
    var location: String?
    var notes: String?
    var copyText: String
    var addedTo: [String]?
    var eventIdentifier: String?
    var autoEligible: Bool?

    var isAddedToApple: Bool {
        addedTo?.contains("apple") == true
    }

    init(
        id: String = UUID().uuidString, title: String, timeText: String,
        startIso: String? = nil, endIso: String? = nil, allDay: Bool? = nil,
        location: String? = nil, notes: String? = nil, copyText: String,
        addedTo: [String]? = nil, eventIdentifier: String? = nil
    ) {
        self.id = id
        self.title = title
        self.timeText = timeText
        self.startIso = startIso
        self.endIso = endIso
        self.allDay = allDay
        self.location = location
        self.notes = notes
        self.copyText = copyText
        self.addedTo = addedTo
        self.eventIdentifier = eventIdentifier
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "待办事项"
        timeText = try c.decodeIfPresent(String.self, forKey: .timeText) ?? "待定"
        startIso = try c.decodeIfPresent(String.self, forKey: .startIso)
        endIso = try c.decodeIfPresent(String.self, forKey: .endIso)
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        copyText = try c.decodeIfPresent(String.self, forKey: .copyText) ?? "【日程】\(title)"
        addedTo = try c.decodeIfPresent([String].self, forKey: .addedTo)
        autoEligible = try c.decodeIfPresent(Bool.self, forKey: .autoEligible)
        eventIdentifier = try c.decodeIfPresent(String.self, forKey: .eventIdentifier)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "sc-\(title.hashValue)-\(timeText.hashValue)"
    }

    static func make(
        title: String?, timeText: String?, startIso: String?, endIso: String?,
        allDay: Bool?, location: String?, notes: String?
    ) -> ScheduleItem? {
        let cleanTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTime = (timeText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty || !cleanTime.isEmpty else { return nil }
        let finalTitle = cleanTitle.isEmpty ? "待办事项" : cleanTitle
        let finalTime = cleanTime.isEmpty ? "待定" : cleanTime
        let loc = nonEmpty(location)
        let note = nonEmpty(notes)
        var parts = ["【日程】\(finalTitle)"]
        if !cleanTime.isEmpty { parts.append("时间：\(cleanTime)") }
        if let loc { parts.append("地点：\(loc)") }
        if let note { parts.append("备注：\(note)") }
        return ScheduleItem(
            id: UUID().uuidString, title: finalTitle, timeText: finalTime,
            startIso: nonEmpty(startIso), endIso: nonEmpty(endIso), allDay: allDay,
            location: loc, notes: note, copyText: parts.joined(separator: "\n")
        )
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let trimmed = s?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

struct MemoryEntry: Codable, Identifiable, Equatable {
    let id: String
    let dateKey: String
    var createdAt: Double
    var exactTime: String
    var title: String
    var summary: String
    var schedules: [ScheduleItem]
    var pendingSchedules: [ScheduleItem] = []
    var categories: [ClipKind]
    var clipIds: [String]
    var itemCount: Int
    var imageCount: Int
    var hasSensitive: Bool
    var legacy: Bool?
    var sources: [MemorySource] = [.clipboard]

    var isFromPhoneCheck: Bool { sources.contains(.phoneWeChat) }
    var isMixedSource: Bool { sources.contains(.phoneWeChat) && sources.contains(.clipboard) }

    init(
        id: String, dateKey: String, createdAt: Double, exactTime: String, title: String,
        summary: String, schedules: [ScheduleItem], categories: [ClipKind], clipIds: [String],
        itemCount: Int, imageCount: Int, hasSensitive: Bool, legacy: Bool? = nil,
        sources: [MemorySource] = [.clipboard]
    ) {
        self.id = id
        self.dateKey = dateKey
        self.createdAt = createdAt
        self.exactTime = exactTime
        self.title = title
        self.summary = summary
        self.schedules = schedules
        self.categories = categories
        self.clipIds = clipIds
        self.itemCount = itemCount
        self.imageCount = imageCount
        self.hasSensitive = hasSensitive
        self.legacy = legacy
        self.sources = sources.isEmpty ? [.clipboard] : sources
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        dateKey = try c.decode(String.self, forKey: .dateKey)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        exactTime = try c.decode(String.self, forKey: .exactTime)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "剪贴板摘要"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        pendingSchedules = try c.decodeIfPresent([ScheduleItem].self, forKey: .pendingSchedules) ?? []
        schedules = try c.decodeIfPresent([ScheduleItem].self, forKey: .schedules) ?? []
        let rawKinds = try c.decodeIfPresent([String].self, forKey: .categories) ?? []
        categories = rawKinds.compactMap(ClipKind.init(rawValue:))
        clipIds = try c.decodeIfPresent([String].self, forKey: .clipIds) ?? []
        itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? clipIds.count
        imageCount = try c.decodeIfPresent(Int.self, forKey: .imageCount) ?? 0
        hasSensitive = try c.decodeIfPresent(Bool.self, forKey: .hasSensitive) ?? false
        legacy = try c.decodeIfPresent(Bool.self, forKey: .legacy)
        let decodedSources = (try? c.decodeIfPresent([String].self, forKey: .sources))?.compactMap(MemorySource.init(rawValue:)) ?? []
        sources = decodedSources.isEmpty ? [.clipboard] : decodedSources
    }
}
