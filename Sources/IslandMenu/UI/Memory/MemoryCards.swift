import AppKit
import SwiftUI

/// Cached Base64 thumbnail decoder so scrolling and hovering never re-decode images.
enum MemoryThumbCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    static func image(for id: String, dataUrl: String?) -> NSImage? {
        guard let dataUrl else { return nil }
        let key = id as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let range = dataUrl.range(of: "base64,"),
              let data = Data(base64Encoded: String(dataUrl[range.upperBound...])),
              let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}

/// Shared light-card / dark-ink & neon palette for the Clipboard Memory flow.
enum MemoryPalette {
    static let cardFill = Color(red: 0.955, green: 0.96, blue: 0.972)
    static let cardHighlightFill = Color.white
    static let cardSubFill = Color(red: 0.90, green: 0.915, blue: 0.94)
    static let wechatAccent = Color(red: 0.04, green: 0.74, blue: 0.40)
    static let wechatInk = Color(red: 0.03, green: 0.46, blue: 0.25)
    static let wechatNeon = Color(red: 0.14, green: 0.94, blue: 0.56)
    static let wechatCardFill = Color(red: 0.925, green: 0.978, blue: 0.948)
    static let wechatCardHighlightFill = Color(red: 0.968, green: 0.996, blue: 0.980)
    static let wechatSubFill = Color(red: 0.855, green: 0.945, blue: 0.895)
    static let inkPrimary = Color(red: 0.09, green: 0.10, blue: 0.13)
    static let inkSecondary = Color(red: 0.36, green: 0.40, blue: 0.47)
    static let inkTertiary = Color(red: 0.50, green: 0.54, blue: 0.60)

    static let neonColors: [Color] = [
        Color(red: 0.00, green: 0.92, blue: 1.00), // Neon Cyan
        Color(red: 0.78, green: 0.38, blue: 1.00), // Electric Purple
        Color(red: 1.00, green: 0.22, blue: 0.62), // Neon Pink
        Color(red: 0.18, green: 0.95, blue: 0.58), // Laser Green
        Color(red: 1.00, green: 0.66, blue: 0.10), // Neon Amber
    ]

    static func neon(for id: String) -> Color {
        var hash = 5381
        for byte in id.utf8 { hash = ((hash << 5) &+ hash) &+ Int(byte) }
        return neonColors[abs(hash) % neonColors.count]
    }

    static func accent(for entry: MemoryEntry) -> Color {
        entry.isFromPhoneCheck ? wechatNeon : neon(for: entry.id)
    }
}

/// Left-column light-surface clip card with dark ink, adaptive collapse height, and fade mask.
struct ClipNotificationCard: View {
    let clip: ClipItem
    let totalCount: Int
    let accentColor: Color?
    let errorMessage: String?
    let isHighlighted: Bool
    let isDimmedBySelection: Bool
    let onCopy: (String) -> Void
    let onDelete: () -> Void
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    @State private var isExpanded = false
    @State private var isHovering = false

    private var collapsedBodyHeight: CGFloat {
        let hasThumb = clip.thumbDataUrl != nil
        if totalCount <= 3 { return hasThumb ? 64 : 112 }
        if totalCount <= 6 { return hasThumb ? 48 : 84 }
        return hasThumb ? 38 : 64
    }

    private var thumbMaxHeight: CGFloat {
        if isExpanded { return 210 }
        return totalCount >= 7 ? 56 : 82
    }

    private var displayBody: String {
        let primary = clip.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ocr = clip.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !primary.isEmpty && !ocr.isEmpty { return "\(primary)\n\(ocr)" }
        return primary.isEmpty ? ocr : primary
    }

    private var needsCollapse: Bool {
        displayBody.count > 85 || displayBody.components(separatedBy: "\n").count > 3
    }

    private var cardOpacity: Double {
        if isHighlighted || isHovering { return 1.0 }
        if isDimmedBySelection { return 0.44 }
        return clip.summarized ? 0.70 : 0.98
    }

    private var isPhoneWeChat: Bool { clip.source == .phoneWeChat }

    private var surfaceFill: Color {
        if isPhoneWeChat {
            return (isHighlighted || isHovering) ? MemoryPalette.wechatCardHighlightFill : MemoryPalette.wechatCardFill
        }
        return (isHighlighted || isHovering) ? MemoryPalette.cardHighlightFill : MemoryPalette.cardFill
    }

    private var borderStrokeColor: Color {
        if errorMessage != nil { return Color(red: 0.92, green: 0.22, blue: 0.24) }
        if isHighlighted { return isPhoneWeChat ? MemoryPalette.wechatAccent : (accentColor ?? .cyan) }
        return isPhoneWeChat ? MemoryPalette.wechatAccent.opacity(0.32) : Color.black.opacity(0.08)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow
            if let img = MemoryThumbCache.image(for: clip.id, dataUrl: clip.thumbDataUrl) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: thumbMaxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if !displayBody.isEmpty {
                bodySection
            }
            if let errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(red: 0.85, green: 0.16, blue: 0.18))
                        .padding(.top, 1.5)
                    Text(errorMessage)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.78, green: 0.12, blue: 0.15))
                        .lineLimit(2)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(.leading, isPhoneWeChat ? 15 : 12)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(alignment: .leading) {
            if isPhoneWeChat {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(MemoryPalette.wechatAccent)
                    .frame(width: 3.5)
                    .padding(.vertical, 7)
                    .padding(.leading, 4)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    borderStrokeColor,
                    lineWidth: (errorMessage != nil || isHighlighted) ? 1.6 : (isPhoneWeChat ? 1.0 : 0.7)
                )
        )
        .shadow(
            color: errorMessage != nil
                ? Color.red.opacity(0.28)
                : (isHighlighted ? (isPhoneWeChat ? MemoryPalette.wechatAccent : (accentColor ?? .cyan)).opacity(0.32) : .black.opacity(0.14)),
            radius: (errorMessage != nil || isHighlighted) ? 8 : 3,
            y: 2
        )
        .opacity(cardOpacity)
        .animation(.easeOut(duration: 0.16), value: cardOpacity)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { onTap() }
        .onHover { hovering in
            isHovering = hovering
            onHover(hovering)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if isPhoneWeChat {
                HStack(spacing: 3.5) {
                    Image(systemName: "iphone")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("查手机 · 微信")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(MemoryPalette.wechatInk)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(MemoryPalette.wechatAccent.opacity(0.16))
                .clipShape(Capsule())

                Text(clip.chatTitle?.isEmpty == false ? clip.chatTitle! : "微信消息")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MemoryPalette.inkPrimary)
                    .lineLimit(1)
            } else {
                Image(systemName: clip.kind.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(kindTint)
                Text(clip.app?.isEmpty == false ? clip.app! : clip.kind.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MemoryPalette.inkPrimary)
                    .lineLimit(1)
            }
            if let lang = clip.language {
                Text(lang.uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MemoryPalette.inkSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(MemoryPalette.cardSubFill)
                    .clipShape(Capsule())
            }
            if clip.count > 1 {
                Text("×\(clip.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(MemoryPalette.inkSecondary)
            }
            Spacer(minLength: 4)
            if isHovering {
                HStack(spacing: 7) {
                    if !displayBody.isEmpty {
                        Button { onCopy(displayBody) } label: {
                            Image(systemName: "doc.on.doc").font(.system(size: 10.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(MemoryPalette.inkSecondary)
                    }
                    Button { onDelete() } label: {
                        Image(systemName: "trash").font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MemoryPalette.inkSecondary)
                }
            } else {
                Text(clip.exactTime)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(MemoryPalette.inkTertiary)
            }
        }
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayBody)
                .font(clip.kind == .code ? .system(size: 11, design: .monospaced) : .system(size: 12))
                .foregroundStyle(MemoryPalette.inkPrimary.opacity(0.9))
                .lineSpacing(2.2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(maxHeight: (!isExpanded && needsCollapse) ? collapsedBodyHeight : nil, alignment: .top)
                .clipped()
                .mask {
                    if !isExpanded && needsCollapse {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.66),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    } else {
                        Color.black
                    }
                }
            if needsCollapse {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { isExpanded.toggle() }
                } label: {
                    Text(isExpanded ? "收起" : "展开全部")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(MemoryPalette.inkSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var kindTint: Color {
        switch clip.kind {
        case .code: Color(red: 0.0, green: 0.55, blue: 0.78)
        case .link: Color(red: 0.14, green: 0.42, blue: 0.92)
        case .image, .pdf: Color(red: 0.56, green: 0.24, blue: 0.86)
        case .file: Color(red: 0.85, green: 0.45, blue: 0.05)
        case .text: MemoryPalette.inkSecondary
        }
    }
}

/// Right-column light-surface topic summary card with dark ink and neon accent border on focus.
struct SummaryTopicCard: View {
    let entry: MemoryEntry
    let accentColor: Color
    let writingScheduleIDs: Set<String>
    let isHighlighted: Bool
    let isDimmedBySelection: Bool
    let onCopy: (String) -> Void
    let onReviewSchedule: (String, Bool) -> Void
    let onAddCalendar: (String) -> Void
    let onDelete: () -> Void
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    @State private var isHovering = false
    @State private var isSummaryExpanded = false

    private var summaryLines: [String] {
        entry.summary
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var isPhoneCard: Bool { entry.isFromPhoneCheck }

    private var surfaceFill: Color {
        if isPhoneCard {
            return (isHighlighted || isHovering) ? MemoryPalette.wechatCardHighlightFill : MemoryPalette.wechatCardFill
        }
        return (isHighlighted || isHovering) ? MemoryPalette.cardHighlightFill : MemoryPalette.cardFill
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow
            summaryLinesView
            ForEach(entry.pendingSchedules) { reviewRow($0) }
            if !entry.schedules.isEmpty {
                VStack(spacing: 6) {
                    ForEach(entry.schedules) { sc in
                        scheduleRow(sc)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.leading, isPhoneCard ? 17 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(surfaceFill)
        )
        .overlay(alignment: .leading) {
            if isPhoneCard {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(MemoryPalette.wechatAccent)
                    .frame(width: 3.5)
                    .padding(.vertical, 8)
                    .padding(.leading, 4.5)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    isHighlighted ? accentColor : (isPhoneCard ? MemoryPalette.wechatAccent.opacity(0.32) : Color.black.opacity(0.08)),
                    lineWidth: isHighlighted ? 1.6 : (isPhoneCard ? 1.0 : 0.7)
                )
        )
        .shadow(color: isHighlighted ? accentColor.opacity(0.34) : .black.opacity(0.16), radius: isHighlighted ? 10 : 4, y: 2)
        .opacity(isDimmedBySelection && !isHighlighted && !isHovering ? 0.48 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHighlighted)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture { onTap() }
        .onHover { hovering in
            isHovering = hovering
            onHover(hovering)
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle()
                .fill(accentColor)
                .frame(width: 7, height: 7)
                .shadow(color: accentColor.opacity(0.75), radius: 3)
            Text(entry.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(MemoryPalette.inkPrimary)
                .lineLimit(2)
            if isPhoneCard {
                HStack(spacing: 3) {
                    Image(systemName: "iphone").font(.system(size: 9, weight: .semibold))
                    Text(entry.isMixedSource ? "微信 + 剪贴板" : "查手机 · 微信")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(MemoryPalette.wechatInk)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(MemoryPalette.wechatAccent.opacity(0.16))
                .clipShape(Capsule())
            }
            if entry.hasSensitive {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            HStack(spacing: 9) {
                Button { onCopy("\(entry.title)\n\n\(entry.summary)") } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 11.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(MemoryPalette.inkSecondary)
                .help("复制摘要")

                Button { onDelete() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 11.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(MemoryPalette.inkSecondary)
                .help("删除并撤销回待整理")
            }
        }
    }

    private var summaryLinesView: some View {
        let lines = summaryLines
        let collapsed = lines.count > 7 && !isSummaryExpanded
        let shown = collapsed ? Array(lines.prefix(6)) : lines
        return VStack(alignment: .leading, spacing: 4.5) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ")
                let content = isBullet ? String(line.dropFirst(2)) : line
                HStack(alignment: .top, spacing: 6) {
                    if isBullet {
                        Circle()
                            .fill(accentColor.opacity(0.85))
                            .frame(width: 4.5, height: 4.5)
                            .padding(.top, 6.5)
                    }
                    markdownText(content)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MemoryPalette.inkPrimary.opacity(0.92))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if lines.count > 7 {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { isSummaryExpanded.toggle() }
                } label: {
                    Text(isSummaryExpanded ? "收起要点" : "展开其余 \(lines.count - 6) 条")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(MemoryPalette.inkSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func markdownText(_ raw: String) -> Text {
        if let attr = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(raw)
    }
}
