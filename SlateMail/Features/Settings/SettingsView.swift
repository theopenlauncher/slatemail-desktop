import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem
import SlateMailPersistence
import SlateMailSettings

struct SettingsView: View {
    @Environment(NavigationModel.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.settingsTab) {
            GeneralSettingsPane()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            AccountsSettingsPane()
                .tabItem { Label("Accounts", systemImage: "at") }
                .tag(SettingsTab.accounts)
            AISettingsPane()
                .tabItem { Label("AI", systemImage: "cpu") }
                .tag(SettingsTab.ai)
            BriefingSettingsPane()
                .tabItem { Label("Briefing", systemImage: "sun.horizon") }
                .tag(SettingsTab.briefing)
            PrivacySettingsPane()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(SettingsTab.privacy)
        }
        .frame(width: 560)
        .frame(minHeight: 380)
    }
}

// MARK: - General

private struct GeneralSettingsPane: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(PreferencesStore.self) private var store
    @State private var confirmsReset = false

    var body: some View {
        @Bindable var store = store
        let launchAtLogin = environment.launchAtLogin

        Form {
            Section {
                Picker("Appearance", selection: $store.preferences.appearance) {
                    ForEach(AppearancePreference.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("Open SlateMail at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }))
                .disabled(launchAtLogin.status == .unavailable)
                if launchAtLogin.status == .requiresApproval {
                    HStack {
                        Text("Approve SlateMail in Login Items to finish.")
                            .foregroundStyle(SlateColor.textSecondary)
                        Spacer()
                        Button("Open Login Items…") { launchAtLogin.openSystemSettings() }
                    }
                } else if launchAtLogin.status == .unavailable {
                    Text("Launch at login isn't available for this build of SlateMail.")
                        .foregroundStyle(SlateColor.textSecondary)
                }
                if let message = launchAtLogin.lastErrorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.danger)
                }
            }

            Section {
                if let error = store.lastError {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.warning)
                }
                LabeledContent("Preferences") {
                    Button("Reset to Defaults…") { confirmsReset = true }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin.refresh() }
        .confirmationDialog("Reset all preferences?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive) {
                store.resetToDefaults()
                store.clearError()
            }
        } message: {
            Text("Appearance, briefing schedule and layout preferences return to their defaults. Accounts and email are not affected.")
        }
    }
}

// MARK: - Accounts

private struct AccountsSettingsPane: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        Form {
            Section("Connected account") {
                if let account = environment.account {
                    KeyValueRow(account.provider.displayName, value: account.emailAddress)
                } else {
                    Text("No account connected. SlateMail works with one account at a time.")
                        .foregroundStyle(SlateColor.textSecondary)
                }
            }
            Section("Providers") {
                ForEach(EmailProviderKind.allCases) { provider in
                    MilestoneNotice(
                        milestone: provider.plannedMilestone,
                        title: provider.displayName,
                        message: Self.description(for: provider))
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func description(for provider: EmailProviderKind) -> String {
        switch provider {
        case .gmail: "Secure Google sign-in (OAuth). SlateMail never sees your password."
        case .outlook: "Microsoft sign-in (OAuth) for Outlook.com and Microsoft 365."
        case .iCloud: "Uses an app-specific password generated at account.apple.com."
        case .imap: "Any IMAP server, with configurable server and authentication settings."
        }
    }
}

// MARK: - AI

private struct AISettingsPane: View {
    var body: some View {
        Form {
            Section {
                MilestoneNotice(
                    milestone: 4,
                    title: "AI providers",
                    message: "Choose a provider and model, test the connection and see whether the model is available. SlateMail never switches providers or models on its own.")
            }
            Section("On this Mac") {
                ForEach(AIProviderKind.allCases.filter { $0.locality == .onDevice }) { provider in
                    providerRow(provider)
                }
            }
            Section("Cloud") {
                ForEach(AIProviderKind.allCases.filter { $0.locality == .cloud }) { provider in
                    providerRow(provider)
                }
                Text("Cloud providers are off unless you enable one. Before any email content is sent, SlateMail shows exactly what will leave your Mac and asks for your consent.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
        }
        .formStyle(.grouped)
    }

    private func providerRow(_ provider: AIProviderKind) -> some View {
        LabeledContent {
            LocalityBadge(provider.locality)
        } label: {
            Text(provider.displayName)
            if let url = provider.defaultBaseURL {
                Text(url.absoluteString)
            } else if provider == .appleFoundationModels {
                Text("Requires macOS 26 and Apple Intelligence")
            }
        }
    }
}

// MARK: - Briefing

private struct BriefingSettingsPane: View {
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        @Bindable var store = store
        let schedule = $store.preferences.briefingSchedule

        Form {
            Section {
                Toggle("Prepare a daily briefing", isOn: schedule.isEnabled)
                DatePicker("Time", selection: timeBinding(schedule), displayedComponents: .hourAndMinute)
                    .disabled(!schedule.wrappedValue.isEnabled)
                LabeledContent("Days") {
                    HStack(spacing: SlateSpacing.xs) {
                        ForEach(1...7, id: \.self) { iso in
                            Toggle(WeekdayFormatting.shortSymbol(iso: iso), isOn: weekdayBinding(schedule, iso))
                                .toggleStyle(.button)
                        }
                    }
                    .disabled(!schedule.wrappedValue.isEnabled)
                }
            } footer: {
                Text("Your schedule is saved now. Briefings are generated while SlateMail or its menu bar companion is running. If your Mac is asleep at the scheduled time, the briefing is prepared when it wakes.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
            Section {
                MilestoneNotice(milestone: 6, title: "Briefing generation and notifications",
                                message: "Generating briefings, native notifications and briefing history arrive with the Morning Briefing milestone.")
            }
        }
        .formStyle(.grouped)
    }

    private func timeBinding(_ schedule: Binding<BriefingSchedule>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: schedule.wrappedValue.hour, minute: schedule.wrappedValue.minute,
                                  second: 0, of: .now) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            schedule.wrappedValue.hour = parts.hour ?? schedule.wrappedValue.hour
            schedule.wrappedValue.minute = parts.minute ?? schedule.wrappedValue.minute
        }
    }

    private func weekdayBinding(_ schedule: Binding<BriefingSchedule>, _ iso: Int) -> Binding<Bool> {
        Binding {
            schedule.wrappedValue.weekdays.contains(iso)
        } set: { isOn in
            if isOn { schedule.wrappedValue.weekdays.insert(iso) } else { schedule.wrappedValue.weekdays.remove(iso) }
        }
    }
}

// MARK: - Privacy

private struct PrivacySettingsPane: View {
    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let report = environment.privacyReport
        Form {
            Section("Current configuration") {
                KeyValueRow("Email account", value: report.account?.emailAddress ?? "None")
                KeyValueRow("AI provider", value: report.aiProvider?.kind.displayName ?? "None")
                KeyValueRow("Model", value: report.aiProvider?.modelID ?? "None")
                if let provider = report.aiProvider {
                    LabeledContent("Processing") { LocalityBadge(provider.kind.locality) }
                } else {
                    KeyValueRow("Processing", value: "No AI processing")
                }
            }
            Section("What SlateMail is doing") {
                ForEach(report.statements) { statement in
                    HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.s) {
                        Image(systemName: symbol(for: statement.status))
                            .foregroundStyle(color(for: statement.status))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                            Text(statement.title).font(SlateFont.headline)
                            Text(statement.detail)
                                .font(SlateFont.subheadline)
                                .foregroundStyle(SlateColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            StoredDataSection()
        }
        .formStyle(.grouped)
    }

    private func symbol(for status: PrivacyReport.Status) -> String {
        switch status {
        case .good: "checkmark.shield"
        case .attention: "exclamationmark.triangle"
        case .neutral: "info.circle"
        }
    }

    private func color(for status: PrivacyReport.Status) -> Color {
        switch status {
        case .good: SlateColor.success
        case .attention: SlateColor.warning
        case .neutral: SlateColor.textSecondary
        }
    }
}

private struct StoredDataSection: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var confirmsDeleteAI = false
    @State private var confirmsErase = false

    var body: some View {
        Section {
            if let error = environment.storageError {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SlateColor.danger)
                if error.isUnrecoverable {
                    Text("Erasing local data lets SlateMail start fresh. Your email stays on your provider's servers and will sync again once an account is connected.")
                        .font(SlateFont.caption)
                        .foregroundStyle(SlateColor.textSecondary)
                }
            } else {
                let stats = environment.storageStatistics
                KeyValueRow("Encryption", value: "SQLCipher, key in your Keychain", systemImage: "lock.fill", tint: SlateColor.success)
                KeyValueRow("Messages", value: stats.messageCount.formatted())
                KeyValueRow("Downloaded attachments", value: stats.downloadedAttachmentCount.formatted())
                KeyValueRow("AI-generated items", value: stats.aiItemCount.formatted())
                Text("Local data is excluded from Time Machine backups.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
            if let message = environment.dataControlError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SlateColor.danger)
            }
            HStack {
                Button("Delete AI-Generated Data…") { confirmsDeleteAI = true }
                    .disabled(environment.database == nil || environment.storageStatistics.aiItemCount == 0)
                Spacer()
                Button("Erase All Local Data…", role: .destructive) { confirmsErase = true }
                    .disabled(environment.storageLocation == nil)
            }
        } header: {
            Text("Stored on this Mac")
        }
        .onAppear { environment.refreshStorageStatistics() }
        .confirmationDialog("Delete all AI-generated data?", isPresented: $confirmsDeleteAI) {
            Button("Delete", role: .destructive) { environment.deleteAIGeneratedData() }
        } message: {
            Text("Summaries, extracted tasks, deadlines, events, follow-ups and briefings are permanently deleted from this Mac. Your email is not affected.")
        }
        .confirmationDialog("Erase all local data?", isPresented: $confirmsErase) {
            Button("Erase", role: .destructive) { environment.eraseAllLocalData() }
        } message: {
            Text("All email cached on this Mac, downloaded attachments, AI-generated data and the encryption key are permanently deleted. This can't be undone. Email on your provider's servers is not affected.")
        }
    }
}
