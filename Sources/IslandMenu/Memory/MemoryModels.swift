import Foundation

enum ClipKind: String, Codable, CaseIterable, Hashable {
    case text, code, link, image, file, pdf

    var label: String {
        switch self {
        case .text: "文本"
        case .code: "代码"
        case .link: "链接"
        case .image: "图片"
        case .file: "文件"
        case .pdf: "PDF"
        }
    }

    var symbol: String {
        switch self {
        case .text: "doc.plaintext"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .image: "photo"
        case .file: "doc"
        case .pdf: "doc.richtext"
        }
    }
}

enum SensitiveCategory: String, Codable, CaseIterable, Hashable {
    case secrets, passwords, otp
    case personalId = "personal_id"
    case finance, medical

    var title: String {
        switch self {
        case .secrets: "密钥 / Token"
        case .passwords: "账号密码"
        case .otp: "验证码"
        case .personalId: "个人证件 / 手机"
        case .finance: "银行 / 财务"
        case .medical: "健康 / 病历"
        }
    }

    var promptLabel: String {
        switch self {
        case .secrets: "API 密钥 / Token / 私钥 / 凭证"
        case .passwords: "账号密码 / 登录口令"
        case .otp: "短信或双因素验证码"
        case .personalId: "手机号 / 身份证号 / 家庭住址"
        case .finance: "银行卡号 / 支付账号 / 财务账户"
        case .medical: "病历 / 诊断 / 个人健康隐私"
        }
    }
}

enum AppleCalendarMode: String, Codable, CaseIterable {
    case eventkit
    case ics

    var title: String {
        switch self {
        case .eventkit: "EventKit 直写"
        case .ics: ".ics 确认"
        }
    }
}

enum LongClipStrategy: String, Codable, CaseIterable {
    case split
    case skip

    var title: String {
        switch self {
        case .split: "分段拆分总结"
        case .skip: "超过上限不总结"
        }
    }
}

enum SummaryStyle: String, Codable, CaseIterable {
    case concise
    case balanced
    case detailed

    var title: String {
        switch self {
        case .concise: "极简"
        case .balanced: "均衡"
        case .detailed: "详尽"
        }
    }

    var promptRule: String {
        switch self {
        case .concise:
            "每张卡片输出 2~4 条极简要点，每条一句话抓核心结论与待办，省略次要背景。"
        case .balanced:
            "每张卡片输出 3~6 条简明要点，语言精炼、保留关键结论、重要数据与行动项，不照抄大段原文。"
        case .detailed:
            "每张卡片输出结构化要点，完整保留关键上下文、技术细节、数据指标、决策依据与待办事项。"
        }
    }
}

enum MemoryModelStatus: String, Equatable {
    case idle, starting, ready, inferring, external, error

    var label: String {
        switch self {
        case .idle: "模型按需待命"
        case .starting: "启动本地模型…"
        case .ready: "本地模型就绪"
        case .inferring: "本地整理中…"
        case .external: "复用外部服务"
        case .error: "模型异常"
        }
    }
}

struct AppleCalendarOption: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let title: String
    var source: String = ""
    var label: String
}

struct ClipItem: Codable, Identifiable, Equatable {
    let id: String
    let dateKey: String
    var time: Double
    var exactTime: String
    var kind: ClipKind
    var app: String?
    var text: String?
    var ocrText: String?
    var thumbDataUrl: String?
    var width: Int?
    var height: Int?
    var url: String?
    var language: String?
    var count: Int
    var summarized: Bool
    var summaryId: String?

    init(
        id: String, dateKey: String, time: Double, exactTime: String, kind: ClipKind,
        app: String? = nil, text: String? = nil, ocrText: String? = nil, thumbDataUrl: String? = nil,
        width: Int? = nil, height: Int? = nil, url: String? = nil, language: String? = nil,
        count: Int = 1, summarized: Bool = false, summaryId: String? = nil
    ) {
        self.id = id
        self.dateKey = dateKey
        self.time = time
        self.exactTime = exactTime
        self.kind = kind
        self.app = app
        self.text = text
        self.ocrText = ocrText
        self.thumbDataUrl = thumbDataUrl
        self.width = width
        self.height = height
        self.url = url
        self.language = language
        self.count = count
        self.summarized = summarized
        self.summaryId = summaryId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        dateKey = try c.decode(String.self, forKey: .dateKey)
        time = try c.decode(Double.self, forKey: .time)
        exactTime = try c.decode(String.self, forKey: .exactTime)
        kind = (try? c.decode(ClipKind.self, forKey: .kind)) ?? .text
        app = try c.decodeIfPresent(String.self, forKey: .app)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText)
        thumbDataUrl = try c.decodeIfPresent(String.self, forKey: .thumbDataUrl)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        summarized = try c.decodeIfPresent(Bool.self, forKey: .summarized) ?? false
        summaryId = try c.decodeIfPresent(String.self, forKey: .summaryId)
    }
}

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
    var categories: [ClipKind]
    var clipIds: [String]
    var itemCount: Int
    var imageCount: Int
    var hasSensitive: Bool
    var legacy: Bool?

    init(
        id: String, dateKey: String, createdAt: Double, exactTime: String, title: String,
        summary: String, schedules: [ScheduleItem], categories: [ClipKind], clipIds: [String],
        itemCount: Int, imageCount: Int, hasSensitive: Bool, legacy: Bool? = nil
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
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        dateKey = try c.decode(String.self, forKey: .dateKey)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        exactTime = try c.decode(String.self, forKey: .exactTime)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "剪贴板摘要"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        schedules = try c.decodeIfPresent([ScheduleItem].self, forKey: .schedules) ?? []
        let rawKinds = try c.decodeIfPresent([String].self, forKey: .categories) ?? []
        categories = rawKinds.compactMap(ClipKind.init(rawValue:))
        clipIds = try c.decodeIfPresent([String].self, forKey: .clipIds) ?? []
        itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? clipIds.count
        imageCount = try c.decodeIfPresent(Int.self, forKey: .imageCount) ?? 0
        hasSensitive = try c.decodeIfPresent(Bool.self, forKey: .hasSensitive) ?? false
        legacy = try c.decodeIfPresent(Bool.self, forKey: .legacy)
    }
}

struct CalendarDaySummary: Identifiable, Equatable {
    var id: String { dateKey }
    let dateKey: String
    var clipCount: Int
    var imageCount: Int
    var summaryCount: Int
}

struct MemorySettings: Codable, Equatable {
    static let intervalOptions = [5, 15, 30, 60]
    static let warmIdleOptions = [0, 5, 15, 30]
    static let contextOptions = [4096, 8192, 16384, 32768]
    static let maxOutputOptions = [512, 1024, 2048, 4096]

    var intervalMinutes: Int = 15
    var warmIdleMinutes: Int = 5
    var autoResume: Bool = true
    var onlySummarizeOnACPower: Bool = false
    var longClipStrategy: LongClipStrategy = .split
    var summaryStyle: SummaryStyle = .balanced
    var strictLocalOnly: Bool = true
    var apiBaseURL: String = ""
    var apiPort: Int = 18764
    var portLocked: Bool = false
    var modelName: String = ""
    var enginePythonPath: String = ""
    var contextLength: Int = 8192
    var maxOutputTokens: Int = 1024
    var enableThinking: Bool = false
    var privacyModelEnabled: Bool = true
    var preCaptureRedaction: Bool = true
    var sensitiveCategories: [SensitiveCategory] = SensitiveCategory.allCases
    var customSensitiveRules: String = ""
    var appleCalendarEnabled: Bool = false
    var appleCalendarAuto: Bool = false
    var appleCalendarMode: AppleCalendarMode = .eventkit
    var appleCalendarId: String = ""
    var appleCalendarName: String = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = MemorySettings()
        let iv = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? def.intervalMinutes
        intervalMinutes = Self.intervalOptions.contains(iv) ? iv : def.intervalMinutes
        let wi = try c.decodeIfPresent(Int.self, forKey: .warmIdleMinutes) ?? def.warmIdleMinutes
        warmIdleMinutes = Self.warmIdleOptions.contains(wi) ? wi : def.warmIdleMinutes
        autoResume = try c.decodeIfPresent(Bool.self, forKey: .autoResume) ?? def.autoResume
        onlySummarizeOnACPower = try c.decodeIfPresent(Bool.self, forKey: .onlySummarizeOnACPower) ?? def.onlySummarizeOnACPower
        longClipStrategy = (try? c.decodeIfPresent(LongClipStrategy.self, forKey: .longClipStrategy)) ?? def.longClipStrategy
        summaryStyle = (try? c.decodeIfPresent(SummaryStyle.self, forKey: .summaryStyle)) ?? def.summaryStyle
        strictLocalOnly = try c.decodeIfPresent(Bool.self, forKey: .strictLocalOnly) ?? def.strictLocalOnly
        apiBaseURL = try c.decodeIfPresent(String.self, forKey: .apiBaseURL) ?? ""
        let port = try c.decodeIfPresent(Int.self, forKey: .apiPort) ?? def.apiPort
        apiPort = (1024...65535).contains(port) ? port : def.apiPort
        portLocked = try c.decodeIfPresent(Bool.self, forKey: .portLocked) ?? def.portLocked
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        enginePythonPath = try c.decodeIfPresent(String.self, forKey: .enginePythonPath) ?? ""
        let ctx = try c.decodeIfPresent(Int.self, forKey: .contextLength) ?? def.contextLength
        contextLength = Self.contextOptions.contains(ctx) ? ctx : def.contextLength
        let out = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? def.maxOutputTokens
        maxOutputTokens = Self.maxOutputOptions.contains(out) ? out : def.maxOutputTokens
        enableThinking = try c.decodeIfPresent(Bool.self, forKey: .enableThinking) ?? def.enableThinking
        privacyModelEnabled = try c.decodeIfPresent(Bool.self, forKey: .privacyModelEnabled) ?? def.privacyModelEnabled
        preCaptureRedaction = try c.decodeIfPresent(Bool.self, forKey: .preCaptureRedaction) ?? def.preCaptureRedaction
        if let rawCats = try c.decodeIfPresent([String].self, forKey: .sensitiveCategories) {
            sensitiveCategories = rawCats.compactMap(SensitiveCategory.init(rawValue:))
        }
        customSensitiveRules = try c.decodeIfPresent(String.self, forKey: .customSensitiveRules) ?? ""
        appleCalendarEnabled = try c.decodeIfPresent(Bool.self, forKey: .appleCalendarEnabled) ?? false
        appleCalendarAuto = try c.decodeIfPresent(Bool.self, forKey: .appleCalendarAuto) ?? false
        appleCalendarMode = (try? c.decodeIfPresent(AppleCalendarMode.self, forKey: .appleCalendarMode)) ?? .eventkit
        appleCalendarId = try c.decodeIfPresent(String.self, forKey: .appleCalendarId) ?? ""
        appleCalendarName = try c.decodeIfPresent(String.self, forKey: .appleCalendarName) ?? ""
    }

    /// Normalized OpenAI-compatible base URL (strips trailing slash and `/v1`).
    var resolvedBaseURL: String {
        var base = apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return "http://127.0.0.1:\(apiPort)" }
        while base.hasSuffix("/") { base.removeLast() }
        if base.lowercased().hasSuffix("/v1") { base = String(base.dropLast(3)) }
        return base
    }

    var isLoopbackEndpoint: Bool {
        guard let url = URL(string: resolvedBaseURL), let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    var customRuleTags: [String] {
        customSensitiveRules
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" || $0 == ";" || $0 == "；" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    mutating func setCustomRuleTags(_ tags: [String]) {
        var unique: [String] = []
        for tag in tags {
            let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, !unique.contains(clean) { unique.append(clean) }
        }
        customSensitiveRules = unique.joined(separator: ", ")
    }
}

struct MemoryConfigFile: Codable {
    var running: Bool = false
    var settings: MemorySettings = MemorySettings()
}

enum MemoryDate {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func dateKey(for date: Date = Date()) -> String { dayFormatter.string(from: date) }
    static func exactTime(for date: Date = Date()) -> String { timeFormatter.string(from: date) }
}
