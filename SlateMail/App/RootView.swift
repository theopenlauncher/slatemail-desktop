import SwiftUI
import SlateMailDomain
import SlateMailDesignSystem
import SlateMailSettings

struct RootView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(NavigationModel.self) private var navigation
    @Environment(PreferencesStore.self) private var preferencesStore
    @Environment(\.openSettings) private var openSettings
    @State private var hasAcknowledgedStorageError = false

    private var storageAlertBinding: Binding<Bool> {
        Binding(
            get: { environment.storageError != nil && !hasAcknowledgedStorageError },
            set: { if !$0 { hasAcknowledgedStorageError = true } })
    }

    var body: some View {
        @Bindable var navigation = navigation
        @Bindable var preferencesStore = preferencesStore

        // The preview banner sits inside the detail column, below the toolbar. Placing it above the
        // split view made its fill bleed into the unified title bar.
        Group {
            NavigationSplitView {
                SidebarView(selection: $navigation.selection)
                    .navigationSplitViewColumnWidth(
                        min: SlateLayout.sidebarMinWidth, ideal: SlateLayout.sidebarIdealWidth, max: 300)
            } detail: {
                DestinationView(destination: navigation.selection)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if environment.previewContent != nil {
                            PreviewDataBanner()
                        }
                    }
                    .inspector(isPresented: $preferencesStore.preferences.showsAssistantPanel) {
                        AssistantPanel()
                            .inspectorColumnWidth(
                                min: SlateLayout.inspectorMinWidth, ideal: SlateLayout.inspectorIdealWidth, max: 420)
                    }
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button {
                                preferencesStore.preferences.showsAssistantPanel.toggle()
                            } label: {
                                Label("Assistant Panel", systemImage: "sidebar.trailing")
                            }
                            .help("Show or hide the Assistant panel (⌥⌘A)")
                        }
                    }
            }
        }
        .task { environment.applyAppearance() }
        .alert("Local Storage Unavailable", isPresented: storageAlertBinding, presenting: environment.storageError) { _ in
            Button("Open Privacy Settings") {
                navigation.settingsTab = .privacy
                openSettings()
            }
            Button("Not Now", role: .cancel) {}
        } message: { error in
            Text(error.localizedDescription)
        }
        .onChange(of: preferencesStore.preferences.appearance) { environment.applyAppearance() }
    }
}

private struct DestinationView: View {
    let destination: SidebarDestination

    var body: some View {
        Group {
            switch destination {
            case .briefing: BriefingView()
            case .inbox, .important, .newsletters: MailboxView(kind: destination.mailbox ?? .inbox)
            case .tasks: TasksView()
            case .followUps: FollowUpsView()
            case .assistant: AssistantView()
            }
        }
        .navigationTitle(destination.title)
    }
}
