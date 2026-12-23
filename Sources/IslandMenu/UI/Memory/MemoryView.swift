import SwiftUI

private struct ClipFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct SummaryFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Dual-column relationship flow with light cards, dark ink, and neon Bezier connectors + dots.
struct MemoryView: View {
    @EnvironmentObject private var memory: MemoryEngine
    @EnvironmentObject private var state: IslandState

    @State private var showCalendar = false
    @State private var clipFrames: [String: CGRect] = [:]
    @State private var summaryFrames: [String: CGRect] = [:]
    @State private var hoveredClipId: String?
    @State private var hoveredSummaryId: String?
    @State private var pinnedSummaryId: String?
    @State private var connectionsVisible = false

    private static let flowSpace = "memoryFlowSpace"

    private var activeSummaryId: String? {
        if let sid = hoveredSummaryId, memory.todaySummaries.contains(where: { $0.id == sid }) { return sid }
        if let cid = hoveredClipId, let clip = memory.todayClips.first(where: { $0.id == cid }) { return clip.summaryId }
        if let pid = pinnedSummaryId, memory.todaySummaries.contains(where: { $0.id == pid }) { return pid }
        return nil
    }

    private var activeClipIds: Set<String> {
        guard let sid = activeSummaryId,
              let entry = memory.todaySummaries.first(where: { $0.id == sid }) else { return [] }
        return Set(entry.clipIds)
    }

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            if showCalendar {
                MemoryCalendarView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                dualColumnFlow
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.bottom, 8)
        .onAppear {
            connectionsVisible = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                withAnimation(.easeOut(duration: 0.2)) { connectionsVisible = true }
            }
        }
        .onDisappear { connectionsVisible = false }
    }

    private var topToolbar: some View {
        HStack(spacing: 10) {
            Button {
                connectionsVisible = false
                withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) { state.mode = .monitor }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("监控").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Circle()
                    .fill(memory.isRunning ? MemoryPalette.neonColors[3] : Color.gray.opacity(0.6))
                    .frame(width: 7, height: 7)
                    .shadow(color: memory.isRunning ? MemoryPalette.neonColors[3].opacity(0.8) : .clear, radius: 4)
                Text(memory.isRunning ? "采集中" : "已暂停")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.primary)
                if memory.pendingCount > 0 {
                    Text("\(memory.pendingCount) 待整理")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.white.opacity(0.08))
                        .clipShape(Capsule())
                }
            }

            Spacer(minLength: 8)

            topStatusIndicator

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                phoneCheckButton

                toolbarIconButton(
                    symbol: memory.isRunning ? "pause.fill" : "play.fill",
                    help: memory.isRunning ? "暂停采集" : "开始采集"
                ) { memory.toggleCapture() }

                toolbarIconButton(
                    symbol: memory.isBusy ? "hourglass" : "bolt.fill",
                    tint: memory.isBusy ? MemoryPalette.neonColors[4] : Theme.primary,
                    help: "立即总结"
                ) { memory.runSummaryNow() }
                .disabled(memory.isBusy || memory.pendingCount == 0)

                toolbarIconButton(
                    symbol: showCalendar ? "rectangle.split.2x1" : "calendar",
                    tint: showCalendar ? MemoryPalette.neonColors[0] : Theme.primary,
                    help: showCalendar ? "返回关系流" : "记忆日历"
                ) {
                    withAnimation(.easeOut(duration: 0.18)) { showCalendar.toggle() }
                }

                toolbarIconButton(symbol: "gearshape.fill", help: "记忆设置") {
                    state.showSettingsTab("memory")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private var phoneCheckButton: some View {
        Button { memory.runPhoneCheckNow() } label: {
            HStack(spacing: 4) {
                Image(systemName: memory.isCheckingPhone ? "hourglass" : "iphone")
                    .font(.system(size: 11, weight: .semibold))
                Text(memory.isCheckingPhone ? "查手机中…" : "查手机")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(MemoryPalette.wechatNeon)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(MemoryPalette.wechatNeon.opacity(0.16))
            .overlay(Capsule().stroke(MemoryPalette.wechatNeon.opacity(0.45), lineWidth: 0.8))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(memory.isCheckingPhone)
        .help("手动查一次微信更新")
    }

    private func toolbarIconButton(symbol: String, tint: Color = Theme.primary, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(.white.opacity(0.08))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var dualColumnFlow: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { pinnedSummaryId = nil }

            HStack(alignment: .top, spacing: 46) {
                leftClipsColumn.frame(maxWidth: .infinity)
                rightSummariesColumn.frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)

            connectionCanvas
                .opacity(connectionsVisible ? 1 : 0)
                .allowsHitTesting(false)
        }
        .coordinateSpace(name: Self.flowSpace)
        .onPreferenceChange(ClipFrameKey.self) { clipFrames = $0 }
        .onPreferenceChange(SummaryFrameKey.self) { summaryFrames = $0 }
    }

    private var leftClipsColumn: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if memory.todayClips.isEmpty {
                emptyPlaceholder(memory.isRunning ? "今日暂无采集" : "采集已暂停，点右上角开始", symbol: "doc.on.clipboard")
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(memory.todayClips) { clip in
                        let isLinked = activeClipIds.contains(clip.id) || hoveredClipId == clip.id
                        let linkedEntry = clip.summaryId.flatMap { sid in memory.todaySummaries.first(where: { $0.id == sid }) }
                        let accent = linkedEntry.map(MemoryPalette.accent(for:)) ?? (clip.source == .phoneWeChat ? MemoryPalette.wechatNeon : nil)
                        ClipNotificationCard(
                            clip: clip,
                            totalCount: memory.todayClips.count,
                            accentColor: accent,
                            errorMessage: memory.failedClipErrors[clip.id],
                            isHighlighted: isLinked,
                            isDimmedBySelection: activeSummaryId != nil && !isLinked,
                            onCopy: { memory.copyText($0) },
                            onDelete: {
                                if hoveredClipId == clip.id { hoveredClipId = nil }
                                memory.deleteClip(clip)
                            },
                            onHover: { hovering in
                                hoveredClipId = hovering ? clip.id : (hoveredClipId == clip.id ? nil : hoveredClipId)
                            },
                            onTap: {
                                if let sid = clip.summaryId {
                                    pinnedSummaryId = (pinnedSummaryId == sid) ? nil : sid
                                }
                            }
                        )
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: ClipFrameKey.self, value: [clip.id: geo.frame(in: .named(Self.flowSpace))])
                        })
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var rightSummariesColumn: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if memory.todaySummaries.isEmpty {
                emptyPlaceholder("点击闪电立即归纳今日记忆", symbol: "sparkles")
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(memory.todaySummaries) { entry in
                        let isHighlighted = activeSummaryId == entry.id
                        let accent = MemoryPalette.accent(for: entry)
                        SummaryTopicCard(
                            entry: entry,
                            accentColor: accent,
                            writingScheduleIDs: memory.writingScheduleIDs,
                            isHighlighted: isHighlighted,
                            isDimmedBySelection: activeSummaryId != nil && !isHighlighted,
                            onCopy: { memory.copyText($0) },
                            onReviewSchedule: { memory.reviewSchedule(entryId: entry.id, scheduleId: $0, approve: $1) },
                            onAddCalendar: { memory.addScheduleToCalendar(entryId: entry.id, scheduleId: $0) },
                            onDelete: {
                                if pinnedSummaryId == entry.id { pinnedSummaryId = nil }
                                if hoveredSummaryId == entry.id { hoveredSummaryId = nil }
                                memory.deleteSummary(entry)
                            },
                            onHover: { hovering in
                                hoveredSummaryId = hovering ? entry.id : (hoveredSummaryId == entry.id ? nil : hoveredSummaryId)
                            },
                            onTap: {
                                pinnedSummaryId = (pinnedSummaryId == entry.id) ? nil : entry.id
                            }
                        )
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: SummaryFrameKey.self, value: [entry.id: geo.frame(in: .named(Self.flowSpace))])
                        })
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var connectionCanvas: some View {
        Canvas { context, size in
            let viewport = CGRect(origin: .zero, size: size)
            let focusedId = activeSummaryId
            for entry in memory.todaySummaries {
                guard let target = summaryFrames[entry.id], target.intersects(viewport) else { continue }
                let neon = MemoryPalette.accent(for: entry)
                let isFocused = focusedId == entry.id
                let opacity: Double = focusedId == nil ? 0.65 : (isFocused ? 1.0 : 0.14)
                let lineWidth: CGFloat = isFocused ? 2.2 : 1.35
                let dotRadius: CGFloat = isFocused ? 4.0 : 3.0
                let endY = min(max(target.midY, 10), size.height - 10)
                let end = CGPoint(x: target.minX, y: endY)

                var drawnAny = false
                for clipId in entry.clipIds {
                    guard let source = clipFrames[clipId], source.intersects(viewport) else { continue }
                    let startY = min(max(source.midY, 10), size.height - 10)
                    let start = CGPoint(x: source.maxX, y: startY)
                    let ctrl = max(24, (end.x - start.x) * 0.48)
                    var path = Path()
                    path.move(to: start)
                    path.addCurve(to: end, control1: CGPoint(x: start.x + ctrl, y: start.y), control2: CGPoint(x: end.x - ctrl, y: end.y))

                    if isFocused {
                        context.stroke(path, with: .color(neon.opacity(0.35)), lineWidth: lineWidth + 3.5)
                    }
                    context.stroke(path, with: .color(neon.opacity(opacity)), lineWidth: lineWidth)
                    let startDot = CGRect(x: start.x - dotRadius, y: start.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
                    context.fill(Path(ellipseIn: startDot), with: .color(neon.opacity(opacity)))
                    drawnAny = true
                }
                if drawnAny {
                    let endDot = CGRect(x: end.x - dotRadius, y: end.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
                    context.fill(Path(ellipseIn: endDot), with: .color(neon.opacity(opacity)))
                }
            }
        }
    }

    private var topStatusIndicator: some View {
        HStack(spacing: 6) {
            if memory.isCheckingPhone {
                Text(memory.phoneCheckStatus.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MemoryPalette.wechatNeon)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let err = memory.lastError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let toast = memory.statusToast {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
            } else if case .error(let phoneErr) = memory.phoneCheckStatus {
                Text("查手机：\(phoneErr)")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text(memory.modelStatus.label)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                if memory.settings.phoneCheckEnabled, let nextPhone = memory.nextPhoneCheckAt {
                    Text("·")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    Text("查手机 \(Self.hmString(nextPhone))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(MemoryPalette.wechatNeon.opacity(0.9))
                        .lineLimit(1)
                } else if memory.isRunning {
                    Text("·")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    if memory.settings.onlySummarizeOnACPower && !MemoryEngine.isOnACPower() {
                        Text("待插电总结")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    } else if let next = memory.nextRunAt {
                        Text("下次 \(Self.hmString(next))")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: 320)
    }

    private func emptyPlaceholder(_ title: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Theme.tertiary)
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private static func hmString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}
