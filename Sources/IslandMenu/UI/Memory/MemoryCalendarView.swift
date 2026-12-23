import AppKit
import SwiftUI

/// Built-in 7-column monthly memory calendar with neon markers and light-card day timeline.
struct MemoryCalendarView: View {
    @EnvironmentObject private var memory: MemoryEngine
    @State private var displayedMonth = Date()
    @State private var selectedDateKey = MemoryDate.dateKey()

    private let calendar = Calendar.current
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    private var indexByDate: [String: CalendarDaySummary] {
        Dictionary(uniqueKeysWithValues: memory.calendarIndex.map { ($0.dateKey, $0) })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ScrollView(.vertical, showsIndicators: false) {
                monthGridPane
            }
            .frame(width: 280)

            dayTimelinePane
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var monthGridPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(monthTitle(displayedMonth))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Spacer()
                Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
                Button("今") {
                    displayedMonth = Date()
                    selectedDateKey = MemoryDate.dateKey()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 6)
                Button { shiftMonth(1) } label: { Image(systemName: "chevron.right").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(weekdays, id: \.self) { w in
                    Text(w).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.tertiary)
                }
                ForEach(monthDays(), id: \.id) { cell in
                    dayCell(cell)
                }
            }
        }
    }

    private func dayCell(_ cell: DayCell) -> some View {
        Group {
            if let dk = cell.dateKey, let dayNum = cell.dayNumber {
                let info = indexByDate[dk]
                let isSelected = dk == selectedDateKey
                let isToday = dk == memory.todayKey
                Button { selectedDateKey = dk } label: {
                    VStack(spacing: 3) {
                        Text("\(dayNum)")
                            .font(.system(size: 11.5, weight: isToday || isSelected ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? MemoryPalette.inkPrimary : Theme.primary)
                        HStack(spacing: 2.5) {
                            if (info?.clipCount ?? 0) > 0 {
                                Circle().fill(MemoryPalette.neonColors[0]).frame(width: 4, height: 4)
                            }
                            if (info?.phoneClipCount ?? 0) > 0 {
                                Circle().fill(MemoryPalette.wechatNeon).frame(width: 4, height: 4)
                            }
                            if (info?.imageCount ?? 0) > 0 {
                                Circle().fill(MemoryPalette.neonColors[1]).frame(width: 4, height: 4)
                            }
                            if (info?.summaryCount ?? 0) > 0 {
                                Circle().fill(MemoryPalette.neonColors[3]).frame(width: 4, height: 4)
                            }
                        }
                        .frame(height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? MemoryPalette.cardHighlightFill : (isToday ? .white.opacity(0.14) : .white.opacity(info != nil ? 0.06 : 0.02)))
                    )
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(height: 34)
            }
        }
    }

    private var dayTimelinePane: some View {
        let dayClips = memory.clips(for: selectedDateKey)
        let daySummaries = memory.summaries(for: selectedDateKey)
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(selectedDateKey)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.primary)
                    Spacer()
                    Text("\(dayClips.count) 采集 · \(daySummaries.count) 摘要")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }

                if daySummaries.isEmpty && dayClips.isEmpty {
                    Text("当天暂无记录")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
                } else {
                    ForEach(daySummaries) { entry in
                        SummaryTopicCard(
                            entry: entry,
                            accentColor: MemoryPalette.accent(for: entry),
                            writingScheduleIDs: memory.writingScheduleIDs,
                            isHighlighted: false, isDimmedBySelection: false,
                            onCopy: { memory.copyText($0) },
                            onReviewSchedule: { memory.reviewSchedule(entryId: entry.id, scheduleId: $0, approve: $1) },
                            onAddCalendar: { memory.addScheduleToCalendar(entryId: entry.id, scheduleId: $0) },
                            onDelete: { memory.deleteSummary(entry) },
                            onHover: { _ in }, onTap: {}
                        )
                    }
                    ForEach(dayClips) { clip in
                        ClipNotificationCard(
                            clip: clip, totalCount: min(dayClips.count, 5),
                            accentColor: clip.source == .phoneWeChat ? MemoryPalette.wechatNeon : clip.summaryId.map(MemoryPalette.neon(for:)),
                            errorMessage: memory.failedClipErrors[clip.id],
                            isHighlighted: false, isDimmedBySelection: false,
                            onCopy: { memory.copyText($0) },
                            onDelete: { memory.deleteClip(clip) },
                            onHover: { _ in }, onTap: {}
                        )
                    }
                }
            }
        }
    }

    private struct DayCell: Identifiable {
        let id: String
        let dayNumber: Int?
        let dateKey: String?
    }

    private func monthDays() -> [DayCell] {
        let comps = calendar.dateComponents([.year, .month], from: displayedMonth)
        guard let firstDay = calendar.date(from: comps),
              let range = calendar.range(of: .day, in: .month, for: firstDay) else { return [] }
        let leading = (calendar.component(.weekday, from: firstDay) + 5) % 7
        var cells: [DayCell] = (0..<leading).map { DayCell(id: "empty-\($0)", dayNumber: nil, dateKey: nil) }
        for day in range {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: firstDay) {
                let dk = MemoryDate.dateKey(for: date)
                cells.append(DayCell(id: dk, dayNumber: day, dateKey: dk))
            }
        }
        return cells
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        displayedMonth = next
        let comps = calendar.dateComponents([.year, .month], from: next)
        if let first = calendar.date(from: comps) {
            selectedDateKey = MemoryDate.dateKey(for: first)
        }
    }

    private func monthTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f.string(from: date)
    }
}
