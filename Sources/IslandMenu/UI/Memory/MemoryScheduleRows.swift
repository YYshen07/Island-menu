import SwiftUI

extension SummaryTopicCard {
    func reviewRow(_ item: ScheduleItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("日程待确认 · " + item.title).font(.system(size: 12, weight: .semibold))
            Text([item.timeText, item.location].compactMap { $0 }.joined(separator: " · "))
            if let notes = item.notes { Text(notes).foregroundStyle(MemoryPalette.inkSecondary) }
            HStack {
                Button("是我的") { onReviewSchedule(item.id, true) }
                Button("忽略") { onReviewSchedule(item.id, false) }
                Text("确认后可手动写入日历").foregroundStyle(MemoryPalette.inkSecondary)
            }
            .buttonStyle(.bordered)
        }
        .font(.system(size: 11))
        .foregroundStyle(MemoryPalette.inkPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.10)))
    }

    func scheduleRow(_ sc: ScheduleItem) -> some View {
        let busy = writingScheduleIDs.contains(sc.id)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sc.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MemoryPalette.inkPrimary)
                    .lineLimit(1)
                Text(sc.location.map { "\(sc.timeText) · \($0)" } ?? sc.timeText)
                    .font(.system(size: 11))
                    .foregroundStyle(MemoryPalette.inkSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button { onAddCalendar(sc.id) } label: {
                Text(busy ? "写入中" : (sc.isAddedToApple ? "已写入" : "写入日历"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(sc.isAddedToApple ? Color(red: 0.08, green: 0.56, blue: 0.28) : MemoryPalette.inkPrimary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(sc.isAddedToApple ? Color.green.opacity(0.16) : Color.white)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(busy || sc.isAddedToApple)

            Button { onCopy(sc.copyText) } label: {
                Text("复制")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MemoryPalette.inkSecondary)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.white.opacity(0.75))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(entry.isFromPhoneCheck ? MemoryPalette.wechatSubFill : MemoryPalette.cardSubFill))
    }
}
