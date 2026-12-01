import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem
import SlateMailSettings

/// The content of a generated briefing. Produced by the briefing generator (Milestone 6).
struct BriefingContent {
    struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let trailing: String?
        let messageID: String?
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let items: [Item]
    }

    let generatedAt: Date
    let overview: String
    let sections: [Section]
}

struct BriefingView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @Environment(PreferencesStore.self) private var preferencesStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SlateSpacing.xl) {
                header
                if let content = environment.previewContent {
                    AIContentBlock(title: "Overview", modelName: content.modelName, locality: .onDevice,
                                   generatedAt: content.briefing.generatedAt) {
                        Text(content.briefing.overview)
                    }
                    ForEach(content.briefing.sections) { section in
                        BriefingSectionView(section: section) { messageID in
                            open(messageID)
                        }
                    }
                } else {
                    SlateEmptyState("No Briefing Yet", systemImage: "sun.horizon",
                                    message: "Connect an email account and choose an AI model to get your first briefing.") {
                        Button("Open Account Settings") {
                            navigation.settingsTab = .accounts
                            openSettings()
                        }
                    }
                    .padding(.top, SlateSpacing.xxxl)
                }
            }
            .frame(maxWidth: SlateLayout.readableWidth + 120, alignment: .leading)
            .padding(.horizontal, SlateSpacing.xxl)
            .padding(.vertical, SlateSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .background(SlateColor.canvas)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.xs) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(SlateFont.largeTitle)
            Text(scheduleDescription)
                .font(SlateFont.subheadline)
                .foregroundStyle(SlateColor.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var scheduleDescription: String {
        let schedule = preferencesStore.preferences.briefingSchedule
        guard schedule.isEnabled, !schedule.weekdays.isEmpty else { return "Scheduled briefings are off." }
        var components = DateComponents()
        components.hour = schedule.hour
        components.minute = schedule.minute
        let time = Calendar.current.date(from: components)?.formatted(date: .omitted, time: .shortened) ?? ""
        return "Briefing scheduled for \(time), \(WeekdayFormatting.summary(schedule.weekdays))."
    }

    private func open(_ messageID: String) {
        guard let kind = environment.previewContent?.mailbox(containing: messageID) else { return }
        navigation.selection = SidebarDestination(rawValue: kind.rawValue) ?? .inbox
    }
}

private struct BriefingSectionView: View {
    let section: BriefingContent.Section
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.s) {
            SectionHeader(section.title, count: section.items.count)
            VStack(spacing: 0) {
                ForEach(section.items) { item in
                    Button {
                        if let id = item.messageID { open(id) }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.m) {
                            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                                Text(item.title).font(SlateFont.body)
                                Text(item.detail)
                                    .font(SlateFont.subheadline)
                                    .foregroundStyle(SlateColor.textSecondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            if let trailing = item.trailing {
                                Text(trailing)
                                    .font(SlateFont.caption)
                                    .foregroundStyle(SlateColor.textSecondary)
                            }
                            if item.messageID != nil {
                                Image(systemName: "chevron.right")
                                    .font(SlateFont.caption)
                                    .foregroundStyle(SlateColor.textTertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, SlateSpacing.s)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(item.messageID == nil)
                    .accessibilityHint(item.messageID == nil ? "" : "Opens the email")
                    if item.id != section.items.last?.id {
                        Divider()
                    }
                }
            }
        }
    }
}

enum WeekdayFormatting {
    /// ISO weekday (1 = Monday) → localised short symbol.
    static func shortSymbol(iso: Int, calendar: Calendar = .current) -> String {
        calendar.shortWeekdaySymbols[iso % 7]
    }

    static func summary(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        if weekdays == Set(1...7) { return "every day" }
        if weekdays == Set(1...5) { return "weekdays" }
        if weekdays == [6, 7] { return "weekends" }
        return weekdays.sorted().map { shortSymbol(iso: $0, calendar: calendar) }.formatted(.list(type: .and))
    }
}
