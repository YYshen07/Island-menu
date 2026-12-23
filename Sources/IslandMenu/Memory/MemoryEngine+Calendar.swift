import AppKit

extension MemoryEngine {
    func connectAppleCalendar() { Task { await refreshAppleCalendars(silent: false) } }

    func disconnectAppleCalendar() {
        updateSettings {
            $0.appleCalendarEnabled = false
            $0.appleCalendarAuto = false
        }
        appleCalendars = []
        flashToast("已断开 Apple 日历")
    }

    func addScheduleToCalendar(entryId: String, scheduleId: String) {
        Task { await writeSchedule(entryId: entryId, scheduleId: scheduleId, expectedCalendarId: nil, isAuto: false) }
    }

    private func writeSchedule(entryId: String, scheduleId: String, expectedCalendarId: String?, isAuto: Bool) async {
        // Re-check live settings right before writing so disabling/changing calendar mid-inference takes effect immediately.
        let liveCfg = settings
        if isAuto {
            guard liveCfg.appleCalendarEnabled,
                  liveCfg.appleCalendarAuto,
                  liveCfg.appleCalendarMode == .eventkit,
                  !liveCfg.appleCalendarId.isEmpty,
                  expectedCalendarId == nil || liveCfg.appleCalendarId == expectedCalendarId else { return }
        }
        guard !writingScheduleIDs.contains(scheduleId) else { return }
        guard let eIdx = summaries.firstIndex(where: { $0.id == entryId }),
              let sIdx = summaries[eIdx].schedules.firstIndex(where: { $0.id == scheduleId }) else { return }
        let schedule = summaries[eIdx].schedules[sIdx]
        guard !schedule.isAddedToApple, !isAuto || summaries[eIdx].allowsAutoWrite(schedule) else { return }
        writingScheduleIDs.insert(scheduleId)
        defer { writingScheduleIDs.remove(scheduleId) }

        let res = await calendarBridge.addEvent(schedule: schedule, settings: liveCfg, strictAuto: isAuto)
        guard let newEIdx = summaries.firstIndex(where: { $0.id == entryId }),
              let newSIdx = summaries[newEIdx].schedules.firstIndex(where: { $0.id == scheduleId }) else { return }
        if res.ok {
            if res.isDirectWrite {
                var providers = summaries[newEIdx].schedules[newSIdx].addedTo ?? []
                if !providers.contains("apple") { providers.append("apple") }
                summaries[newEIdx].schedules[newSIdx].addedTo = providers
                summaries[newEIdx].schedules[newSIdx].eventIdentifier = res.eventIdentifier
                store.saveSummaries(summaries)
            }
            if !isAuto { flashToast(res.message) }
        } else if !isAuto {
            lastError = res.message
        }
    }

    func autoWriteSchedules(for entryIds: [String], initialCalendarId: String) async {
        guard !initialCalendarId.isEmpty else { return }
        for eid in entryIds {
            guard settings.appleCalendarEnabled,
                  settings.appleCalendarAuto,
                  settings.appleCalendarMode == .eventkit,
                  settings.appleCalendarId == initialCalendarId else { return }
            guard let eIdx = summaries.firstIndex(where: { $0.id == eid }) else { continue }
            let scIds = summaries[eIdx].schedules.filter { summaries[eIdx].allowsAutoWrite($0) }.map(\.id)
            for scId in scIds {
                await writeSchedule(entryId: eid, scheduleId: scId, expectedCalendarId: initialCalendarId, isAuto: true)
            }
        }
    }

    func refreshAppleCalendars(silent: Bool) async {
        let res = await calendarBridge.requestAccessAndListCalendars()
        guard res.ok else {
            if !silent { lastError = res.message }
            return
        }
        appleCalendars = res.calendars
        let previousId = settings.appleCalendarId
        if !previousId.isEmpty {
            if let matched = res.calendars.first(where: { $0.id == previousId }) {
                updateSettings {
                    $0.appleCalendarEnabled = true
                    $0.appleCalendarName = matched.title
                }
            } else {
                // Previously chosen calendar disappeared: never silently switch to another calendar.
                updateSettings {
                    $0.appleCalendarEnabled = true
                    $0.appleCalendarAuto = false
                    $0.appleCalendarId = ""
                    $0.appleCalendarName = ""
                }
                lastError = "原目标日历已失效，已关闭自动写入，请重新选择目标日历"
                return
            }
        } else {
            let chosen = res.calendars.first { $0.id == res.defaultId } ?? res.calendars.first
            updateSettings {
                $0.appleCalendarEnabled = true
                if let chosen { $0.appleCalendarId = chosen.id; $0.appleCalendarName = chosen.title }
            }
        }
        if !silent { flashToast("已连接 Apple 日历") }
    }
}
