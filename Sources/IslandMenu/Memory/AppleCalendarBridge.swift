import AppKit
import EventKit
import Foundation

struct CalendarWriteResult {
    let ok: Bool
    let isDirectWrite: Bool
    let eventIdentifier: String?
    let message: String
}

/// Native EventKit & `.ics` bridge for Apple Calendar (auto-syncs iCloud / Outlook via macOS accounts).
final class AppleCalendarBridge {
    private let store = EKEventStore()

    func requestAccessAndListCalendars() async -> (ok: Bool, calendars: [AppleCalendarOption], defaultId: String, message: String) {
        let granted = await requestFullAccess()
        guard granted else {
            return (false, [], "", "未获得 Apple 日历权限，请在「系统设置 → 隐私与安全性 → 日历」中允许访问，或改用 .ics 确认模式")
        }
        let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
        let titleCounts = Dictionary(grouping: writable, by: \.title).mapValues(\.count)
        let items = writable.map { cal -> AppleCalendarOption in
            let dup = (titleCounts[cal.title] ?? 0) > 1
            let src = cal.source?.title ?? ""
            let display = (dup && !src.isEmpty) ? "\(cal.title) (\(src))" : cal.title
            return AppleCalendarOption(id: cal.calendarIdentifier, title: display, source: src, label: display)
        }
        let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier ?? items.first?.id ?? ""
        return (true, items, defaultId, items.isEmpty ? "未找到可写入的日历" : "已连接 Apple 日历")
    }

    func addEvent(schedule: ScheduleItem, settings: MemorySettings, strictAuto: Bool = false) async -> CalendarWriteResult {
        let title = schedule.title.isEmpty ? "剪贴板日程" : schedule.title
        let allDay = schedule.allDay ?? false
        let parsedStart = Self.parseLocalISO(schedule.startIso)
        if strictAuto && parsedStart == nil {
            return CalendarWriteResult(ok: false, isDirectWrite: false, eventIdentifier: nil, message: "日程时间不明确，已跳过自动写入")
        }
        let start = parsedStart ?? Date().addingTimeInterval(3600)
        let fallbackEnd = allDay
            ? (Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400))
            : start.addingTimeInterval(3600)
        let parsedEnd = Self.parseLocalISO(schedule.endIso)
        let end = (parsedEnd.map { $0 > start ? $0 : fallbackEnd }) ?? fallbackEnd

        if settings.appleCalendarMode == .ics {
            return openICS(title: title, start: start, end: end, allDay: allDay, location: schedule.location, notes: schedule.notes)
        }
        let granted = await requestFullAccess()
        guard granted else {
            return CalendarWriteResult(ok: false, isDirectWrite: false, eventIdentifier: nil, message: "未获得 Apple 日历权限，请授权或切换为 .ics 模式")
        }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        event.location = schedule.location
        event.notes = schedule.notes
        guard let calendar = resolveCalendar(id: settings.appleCalendarId, name: settings.appleCalendarName, strict: strictAuto) else {
            return CalendarWriteResult(ok: false, isDirectWrite: false, eventIdentifier: nil, message: "指定日历不可用，请在设置中重新选择目标日历")
        }
        event.calendar = calendar
        do {
            try store.save(event, span: .thisEvent, commit: true)
            return CalendarWriteResult(ok: true, isDirectWrite: true, eventIdentifier: event.eventIdentifier, message: "已写入「\(calendar.title)」")
        } catch {
            return CalendarWriteResult(ok: false, isDirectWrite: false, eventIdentifier: nil, message: "写入失败：\(error.localizedDescription)")
        }
    }

    private func resolveCalendar(id: String, name: String, strict: Bool) -> EKCalendar? {
        // Never silently fall back to another calendar when a previously chosen calendar ID no longer exists.
        if !id.isEmpty {
            guard let target = store.calendar(withIdentifier: id), target.allowsContentModifications else { return nil }
            return target
        }
        if strict { return nil }
        if !name.isEmpty,
           let target = store.calendars(for: .event).first(where: {
               $0.title.caseInsensitiveCompare(name) == .orderedSame && $0.allowsContentModifications
           }) {
            return target
        }
        if let def = store.defaultCalendarForNewEvents, def.allowsContentModifications { return def }
        return store.calendars(for: .event).first(where: \.allowsContentModifications)
    }

    private func requestFullAccess() async -> Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .fullAccess { return true }
        if status == .denied || status == .restricted {
            await MainActor.run {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            }
            return false
        }
        await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
        return await withCheckedContinuation { continuation in
            store.requestFullAccessToEvents { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    private func openICS(title: String, start: Date, end: Date, allDay: Bool, location: String?, notes: String?) -> CalendarWriteResult {
        let uid = "\(UUID().uuidString)@island-menu.local"
        let dtStart = allDay ? "DTSTART;VALUE=DATE:\(Self.formatICSDate(start, allDay: true))" : "DTSTART:\(Self.formatICSDate(start, allDay: false))"
        let dtEnd = allDay ? "DTEND;VALUE=DATE:\(Self.formatICSDate(end, allDay: true))" : "DTEND:\(Self.formatICSDate(end, allDay: false))"
        var lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Island Menu//macOS//CN",
            "BEGIN:VEVENT", "UID:\(uid)", "DTSTAMP:\(Self.formatICSDate(Date(), allDay: false))",
            dtStart, dtEnd, "SUMMARY:\(Self.icsEscape(title))",
        ]
        if let location, !location.isEmpty { lines.append("LOCATION:\(Self.icsEscape(location))") }
        if let notes, !notes.isEmpty { lines.append("DESCRIPTION:\(Self.icsEscape(notes))") }
        lines.append(contentsOf: ["END:VEVENT", "END:VCALENDAR"])
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("island-memory-\(UUID().uuidString).ics")
        do {
            try lines.joined(separator: "\r\n").write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
                try? FileManager.default.removeItem(at: url)
            }
            return CalendarWriteResult(ok: true, isDirectWrite: false, eventIdentifier: nil, message: "已打开 .ics，请在日历中确认导入")
        } catch {
            return CalendarWriteResult(ok: false, isDirectWrite: false, eventIdentifier: nil, message: "生成 .ics 失败")
        }
    }

    private static func parseLocalISO(_ iso: String?) -> Date? {
        guard let s = iso?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return ISO8601DateFormatter().date(from: s)
    }

    private static func formatICSDate(_ date: Date, allDay: Bool) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = allDay ? .current : TimeZone(secondsFromGMT: 0)
        f.dateFormat = allDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    private static func icsEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
