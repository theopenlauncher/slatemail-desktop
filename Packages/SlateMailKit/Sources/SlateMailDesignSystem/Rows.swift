import SwiftUI
import SlateMailDomain

/// Mail-style message list row. See DESIGN.md §5.
public struct MessageRow: View {
    private let message: MessageSummary

    public init(message: MessageSummary) {
        self.message = message
    }

    public var body: some View {
        HStack(alignment: .top, spacing: SlateSpacing.s) {
            Circle()
                .fill(message.isRead ? Color.clear : SlateColor.accent)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.from.displayName)
                        .font(SlateFont.headline.weight(message.isRead ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: SlateSpacing.s)
                    if message.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(SlateFont.caption)
                            .foregroundStyle(SlateColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    if message.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(SlateFont.caption)
                            .foregroundStyle(SlateColor.warning)
                            .accessibilityHidden(true)
                    }
                    Text(Self.relativeDate(message.date))
                        .font(SlateFont.caption)
                        .foregroundStyle(SlateColor.textSecondary)
                        .monospacedDigit()
                }
                Text(message.displaySubject)
                    .font(SlateFont.subheadline)
                    .lineLimit(1)
                Text(message.snippet)
                    .font(SlateFont.subheadline)
                    .foregroundStyle(SlateColor.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, SlateSpacing.xs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if !message.isRead { parts.append("Unread") }
        if message.isFlagged { parts.append("Flagged") }
        parts.append("From \(message.from.displayName)")
        parts.append(message.displaySubject)
        parts.append(message.date.formatted(date: .abbreviated, time: .shortened))
        if message.hasAttachments { parts.append("Has attachments") }
        return parts.joined(separator: ". ")
    }

    /// Mail-style dates: time today, "Yesterday", weekday within a week, otherwise a short date.
    static func relativeDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7, days >= 0 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

/// Section label used in dashboards and grouped lists.
public struct SectionHeader<Accessory: View>: View {
    private let title: String
    private let count: Int?
    private let accessory: Accessory

    public init(_ title: String, count: Int? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.count = count
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.s) {
            Text(title)
                .font(SlateFont.headline)
            if let count {
                Text(count, format: .number)
                    .font(SlateFont.caption.weight(.medium))
                    .foregroundStyle(SlateColor.textSecondary)
                    .monospacedDigit()
            }
            Spacer()
            accessory
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SectionHeader where Accessory == EmptyView {
    public init(_ title: String, count: Int? = nil) {
        self.init(title, count: count) { EmptyView() }
    }
}

/// Label/value row for Settings and Privacy.
public struct KeyValueRow: View {
    private let label: String
    private let value: String
    private let systemImage: String?
    private let tint: Color

    public init(_ label: String, value: String, systemImage: String? = nil, tint: Color = SlateColor.textSecondary) {
        self.label = label
        self.value = value
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        LabeledContent(label) {
            HStack(spacing: SlateSpacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .foregroundStyle(SlateColor.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}
