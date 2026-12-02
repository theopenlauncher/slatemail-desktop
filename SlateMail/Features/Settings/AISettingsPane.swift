import SwiftUI
import SlateMailAI
import SlateMailDesignSystem
import SlateMailDomain
import SlateMailPersistence
import SlateMailSettings

/// Settings → AI: choose a provider and model, test the connection, and (for cloud) review the disclosure.
struct AISettingsPane: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(PreferencesStore.self) private var preferences
    /// The provider whose details are expanded. Expanding a provider never selects it.
    @State private var expanded: AIProviderKind?

    var body: some View {
        let ai = environment.ai
        @Bindable var preferences = preferences
        Form {
            Section {
                InUseRow(ai: ai)
                if let notice = ai.notice {
                    Label(notice, systemImage: "info.circle")
                        .foregroundStyle(SlateColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = ai.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !ai.isStorageAvailable {
                    Label("Local storage is unavailable, so AI settings can't be saved. See Settings → Privacy.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.danger)
                }
            } header: {
                Text("In use")
            } footer: {
                Text("SlateMail uses only the provider and model you choose here. It never switches providers or models on its own. AI features that use them (summaries, tasks, the assistant) arrive in Milestone 5.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }

            Section("On this Mac") {
                ForEach(AIProviderKind.allCases.filter { $0.locality == .onDevice }) { kind in
                    providerRows(kind, ai: ai)
                }
            }

            Section {
                ForEach(AIProviderKind.allCases.filter { $0.locality == .cloud }) { kind in
                    providerRows(kind, ai: ai)
                }
            } header: {
                Text("Cloud")
            } footer: {
                Text("Cloud providers are off unless you choose one. Before one can be used, SlateMail shows what will leave your Mac and asks for your consent.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }

            Section {
                Picker("If AI on this Mac fails", selection: $preferences.preferences.cloudFallback) {
                    ForEach(CloudFallbackPolicy.allCases) { Text($0.displayName).tag($0) }
                }
            } footer: {
                Text(preferences.preferences.cloudFallback == .never
                     ? "SlateMail shows the error and never sends the request to the cloud."
                     : "SlateMail may offer to send that one request to OpenRouter, if it's set up with your consent. You'll see what would be sent and must approve each time; the approval isn't remembered.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            ai.clearMessages()
            if expanded == nil { expanded = ai.selectedConfig?.kind }
        }
    }

    @ViewBuilder
    private func providerRows(_ kind: AIProviderKind, ai: AIController) -> some View {
        ProviderHeaderRow(kind: kind, ai: ai, isExpanded: expanded == kind) {
            withAnimation(.snappy) { expanded = expanded == kind ? nil : kind }
        }
        if expanded == kind {
            switch kind {
            case .openRouter: OpenRouterDetail(ai: ai)
            case .appleFoundationModels: FoundationModelsDetail(ai: ai)
            default: LocalServerDetail(kind: kind, ai: ai)
            }
        }
    }
}

// MARK: - In use

private struct InUseRow: View {
    let ai: AIController

    var body: some View {
        if let selected = ai.selectedProvider {
            LabeledContent {
                HStack(spacing: SlateSpacing.s) {
                    LocalityBadge(selected.kind.locality)
                    Button("Turn Off AI") { ai.turnOff() }
                }
            } label: {
                Text(selected.kind.displayName)
                Text(selected.modelID)
            }
        } else {
            LabeledContent {
                Text("Off").foregroundStyle(SlateColor.textSecondary)
            } label: {
                Text("AI provider")
                Text("Choose a provider below, pick a model, then click Use.")
            }
        }
    }
}

// MARK: - Provider header

private struct ProviderHeaderRow: View {
    let kind: AIProviderKind
    let ai: AIController
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: SlateSpacing.s) {
                Image(systemName: "chevron.right")
                    .font(SlateFont.caption.weight(.semibold))
                    .foregroundStyle(SlateColor.textSecondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                    Text(kind.displayName)
                    Text(subtitle)
                        .font(SlateFont.caption)
                        .foregroundStyle(SlateColor.textSecondary)
                }
                Spacer()
                if ai.selectedConfig?.kind == kind {
                    Text("In use")
                        .font(SlateFont.caption.weight(.medium))
                        .foregroundStyle(SlateColor.accent)
                }
                AvailabilityIndicator(status: ai.status(for: kind))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.displayName), \(subtitle)\(ai.selectedConfig?.kind == kind ? ", in use" : "")")
        .accessibilityHint(isExpanded ? "Hides settings" : "Shows settings")
    }

    private var subtitle: String {
        switch kind {
        case .appleFoundationModels: "Built into macOS 26 with Apple Intelligence"
        case .openRouter: ai.hasAPIKey[.openRouter] == true ? "API key in Keychain" : "Needs an API key"
        default: ai.config(for: kind).effectiveBaseURL?.absoluteString ?? ""
        }
    }
}

/// Coloured dot plus words, never colour alone.
private struct AvailabilityIndicator: View {
    let status: AIController.ProviderStatus

    var body: some View {
        if status.isChecking {
            ProgressView().controlSize(.small)
        } else if let result = status.result {
            let ok = result.availability.isAvailable
            Label(ok ? "Available" : "Unavailable", systemImage: "circle.fill")
                .labelStyle(.titleAndIcon)
                .font(SlateFont.caption)
                .foregroundStyle(ok ? SlateColor.success : SlateColor.danger)
                .imageScale(.small)
        } else {
            Text("Not checked")
                .font(SlateFont.caption)
                .foregroundStyle(SlateColor.textTertiary)
        }
    }
}

// MARK: - Shared pieces

private struct ModelPicker: View {
    let kind: AIProviderKind
    let ai: AIController
    var models: [AIModelInfo]? = nil

    var body: some View {
        let status = ai.status(for: kind)
        let chosen = ai.config(for: kind).modelID
        let list = models ?? status.models
        LabeledContent("Model") {
            HStack(spacing: SlateSpacing.s) {
                if list.isEmpty, chosen == nil {
                    Text(status.hasListedModels ? "No models found" : "Click Refresh to load models")
                        .foregroundStyle(SlateColor.textSecondary)
                } else {
                    Picker("Model", selection: Binding(
                        get: { chosen ?? "" },
                        set: { if !$0.isEmpty { ai.chooseModel($0, for: kind) } })) {
                        if chosen == nil { Text("Choose a model").tag("") }
                        if let chosen, !list.contains(where: { $0.id == chosen }) {
                            Text(status.hasListedModels ? "\(chosen) (not found)" : chosen).tag(chosen)
                        }
                        ForEach(list) { model in
                            Text(label(for: model)).tag(model.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: SlateLayout.settingsFieldMaxWidth)
                }
                Button {
                    Task { await ai.refreshModels(kind) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh the model list")
                .accessibilityLabel("Refresh model list")
                .disabled(status.isChecking)
            }
        }
        if let error = status.listingError {
            ProviderErrorLabel(error: error)
        }
        if let model = list.first(where: { $0.id == chosen }) {
            ModelStateRow(kind: kind, model: model)
        }
    }

    private func label(for model: AIModelInfo) -> String {
        switch model.loadState {
        case .loaded: "\(model.displayName) — loaded"
        case .notLoaded: "\(model.displayName) — not loaded"
        case .unknown: model.displayName
        }
    }
}

private struct ModelStateRow: View {
    let kind: AIProviderKind
    let model: AIModelInfo

    var body: some View {
        let text: String? = switch model.loadState {
        case .loaded: "Loaded in \(kind.displayName) and ready."
        case .notLoaded:
            kind == .ollama ? "Not loaded yet. Ollama loads it on first use, which can take a moment."
                : "Not loaded. Load it in \(kind.displayName), or it loads on first use if just-in-time loading is on."
        case .unknown: nil
        }
        if text != nil || model.contextLength != nil {
            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                if let text {
                    Label(text, systemImage: model.loadState == .loaded ? "checkmark.circle" : "clock")
                        .foregroundStyle(model.loadState == .loaded ? SlateColor.success : SlateColor.textSecondary)
                }
                if let context = model.contextLength {
                    Text("Context window: \(context.formatted()) tokens")
                        .foregroundStyle(SlateColor.textSecondary)
                }
            }
            .font(SlateFont.caption)
        }
    }
}

private struct ProviderErrorLabel: View {
    let error: AIProviderError
    @State private var showsDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.xs) {
            Label(error.errorDescription ?? "Something went wrong.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(SlateColor.danger)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = error.technicalDetail {
                Button(showsDetail ? "Hide Details" : "Show Details") { showsDetail.toggle() }
                    .buttonStyle(.link)
                    .font(SlateFont.caption)
                if showsDetail {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(SlateColor.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct TestConnectionRow: View {
    let kind: AIProviderKind
    let ai: AIController

    var body: some View {
        let status = ai.status(for: kind)
        LabeledContent {
            HStack(spacing: SlateSpacing.s) {
                if status.isChecking { ProgressView().controlSize(.small) }
                Button("Test Connection") { Task { await ai.testConnection(kind) } }
                    .disabled(status.isChecking)
            }
        } label: {
            Text("Connection")
            Text(kind.locality == .onDevice
                 ? "Checks the server, lists models and asks the chosen model for one word. No email is sent."
                 : "Checks your API key and the model list. No email is sent and no credit is used.")
        }
        if let result = status.result, !status.isChecking {
            ConnectionResultView(kind: kind, result: result, modelID: ai.config(for: kind).modelID)
        }
    }
}

private struct ConnectionResultView: View {
    let kind: AIProviderKind
    let result: ConnectionTestResult
    let modelID: String?

    var body: some View {
        switch result.availability {
        case .unavailable(let error):
            ProviderErrorLabel(error: error)
        case .available:
            VStack(alignment: .leading, spacing: SlateSpacing.xs) {
                Label(connectedText, systemImage: "checkmark.circle")
                    .foregroundStyle(SlateColor.success)
                switch result.modelCheck {
                case .responded(let seconds):
                    Label("“\(modelID ?? "")” answered in \(seconds.formatted(.number.precision(.fractionLength(1)))) s.",
                          systemImage: "checkmark.circle")
                        .foregroundStyle(SlateColor.success)
                case .notListed:
                    Label("\(kind.displayName) doesn't list “\(modelID ?? "")”. Choose another model or install it.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.warning)
                case .failed(let error):
                    ProviderErrorLabel(error: error)
                case .skipped:
                    if modelID == nil {
                        Text("Choose a model, then test again to check it answers.")
                            .foregroundStyle(SlateColor.textSecondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var connectedText: String {
        let count = result.models.count
        let models = count == 1 ? "1 model" : "\(count.formatted()) models"
        return kind == .openRouter ? "API key accepted · \(models) available" : "Connected · \(models)"
    }
}

private struct UseProviderRow: View {
    let kind: AIProviderKind
    let ai: AIController

    var body: some View {
        let config = ai.config(for: kind)
        HStack {
            Spacer()
            if config.isSelected {
                Label("In use", systemImage: "checkmark")
                    .foregroundStyle(SlateColor.textSecondary)
            } else {
                Button("Use \(kind.displayName)") { ai.use(kind) }
                    .disabled(config.modelID == nil || !ai.isStorageAvailable)
                    .help(config.modelID == nil ? "Choose a model first" : "Use \(kind.displayName) with \(config.modelID ?? "")")
            }
        }
    }
}

// MARK: - Jan, Ollama, LM Studio

private struct LocalServerDetail: View {
    let kind: AIProviderKind
    let ai: AIController
    @State private var address = ""
    @State private var addressError: String?
    @State private var apiKey = ""

    var body: some View {
        Group {
            Text(setupHint)
                .font(SlateFont.caption)
                .foregroundStyle(SlateColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            LabeledContent("Server address") {
                HStack(spacing: SlateSpacing.s) {
                    TextField("Server address", text: $address, prompt: Text(kind.defaultBaseURL?.absoluteString ?? ""))
                        .labelsHidden()
                        .frame(maxWidth: SlateLayout.settingsFieldMaxWidth)
                        .onSubmit(saveAddress)
                    Button("Save", action: saveAddress)
                        .disabled(address == (ai.config(for: kind).baseURL ?? ""))
                    if ai.config(for: kind).baseURL != nil {
                        Button("Reset") {
                            address = ""
                            saveAddress()
                        }
                    }
                }
            }
            if let addressError {
                Label(addressError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SlateColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LabeledContent {
                HStack(spacing: SlateSpacing.s) {
                    if ai.hasAPIKey[kind] == true {
                        Text("Saved in Keychain").foregroundStyle(SlateColor.textSecondary)
                        Button("Remove") { ai.removeAPIKey(for: kind) }
                    } else {
                        SecureField("API key", text: $apiKey, prompt: Text("Optional"))
                            .labelsHidden()
                            .frame(maxWidth: SlateLayout.settingsFieldMaxWidth)
                            .onSubmit(saveKey)
                        Button("Save", action: saveKey).disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            } label: {
                Text("API key")
                Text(kind == .jan ? "Only if you set one in Jan's Local API Server settings." : "Only if your server requires one.")
            }

            ModelPicker(kind: kind, ai: ai)
            TestConnectionRow(kind: kind, ai: ai)
            UseProviderRow(kind: kind, ai: ai)
        }
        .onAppear { address = ai.config(for: kind).baseURL ?? "" }
    }

    private var setupHint: String {
        switch kind {
        case .jan: "In Jan, open Settings → Local API Server, keep the host 127.0.0.1 and port 1337, and click Start Server. Download a model in Jan's Hub first."
        case .ollama: "Start the Ollama app (or run “ollama serve”) and pull a model, for example “ollama pull llama3.2”."
        case .lmStudio: "In LM Studio, open the Developer tab, load a model and start the server (port 1234)."
        default: ""
        }
    }

    private func saveAddress() {
        addressError = ai.setBaseURL(address, for: kind)
        if addressError == nil { address = ai.config(for: kind).baseURL ?? "" }
    }

    private func saveKey() {
        ai.saveAPIKey(apiKey, for: kind)
        apiKey = ""
    }
}

// MARK: - Apple Foundation Models

private struct FoundationModelsDetail: View {
    let ai: AIController

    var body: some View {
        Group {
            Text("Apple's on-device model runs inside SlateMail on Macs with Apple Intelligence. It has a small context window (about 4,000 tokens), so it suits short emails best.")
                .font(SlateFont.caption)
                .foregroundStyle(SlateColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ModelPicker(kind: .appleFoundationModels, ai: ai)
            TestConnectionRow(kind: .appleFoundationModels, ai: ai)
            UseProviderRow(kind: .appleFoundationModels, ai: ai)
        }
        .task {
            if !ai.status(for: .appleFoundationModels).hasListedModels { await ai.refreshModels(.appleFoundationModels) }
        }
    }
}

// MARK: - OpenRouter

private struct OpenRouterDetail: View {
    let ai: AIController
    @State private var apiKey = ""
    @State private var filter = ""
    @State private var showsConsent = false

    var body: some View {
        let config = ai.config(for: .openRouter)
        Group {
            Text("OpenRouter is a cloud service that forwards requests to many AI companies. Email you use with it leaves this Mac.")
                .font(SlateFont.caption)
                .foregroundStyle(SlateColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            LabeledContent {
                HStack(spacing: SlateSpacing.s) {
                    if ai.hasAPIKey[.openRouter] == true {
                        Text("Saved in Keychain").foregroundStyle(SlateColor.textSecondary)
                        Button("Remove") { ai.removeAPIKey(for: .openRouter) }
                    } else {
                        SecureField("API key", text: $apiKey, prompt: Text("sk-or-…"))
                            .labelsHidden()
                            .frame(maxWidth: SlateLayout.settingsFieldMaxWidth)
                            .onSubmit(saveKey)
                        Button("Save", action: saveKey).disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            } label: {
                Text("API key")
                Link("Create a key at openrouter.ai", destination: URL(string: "https://openrouter.ai/keys")!)  // Constant URL.
                    .font(SlateFont.caption)
            }

            TextField("Filter models", text: $filter, prompt: Text("Filter models, e.g. “gpt” or “llama”"))
            ModelPicker(kind: .openRouter, ai: ai, models: filteredModels)

            Toggle(isOn: Binding(get: { config.requiresZeroDataRetention }, set: { ai.setRequiresZeroDataRetention($0) })) {
                Text("Only use zero-data-retention endpoints")
                Text("SlateMail always asks OpenRouter to avoid providers that collect data. This also requires endpoints that OpenRouter lists as retaining nothing; fewer models qualify.")
            }

            if config.modelID != nil { PrivacySummary(ai: ai, requiresZDR: config.requiresZeroDataRetention) }

            TestConnectionRow(kind: .openRouter, ai: ai)

            if let consentAt = config.cloudConsentAt, let model = config.cloudConsentModelID {
                LabeledContent {
                    Button("Withdraw Consent") { ai.revokeCloudConsent() }
                } label: {
                    Text("Consent")
                    Text("Given \(consentAt.formatted(date: .abbreviated, time: .shortened)) for \(model)")
                }
            }

            HStack {
                Spacer()
                if config.isSelected {
                    Label("In use", systemImage: "checkmark").foregroundStyle(SlateColor.textSecondary)
                } else {
                    Button("Use OpenRouter…") { showsConsent = true }
                        .disabled(config.modelID == nil || ai.hasAPIKey[.openRouter] != true || !ai.isStorageAvailable)
                        .help(ai.hasAPIKey[.openRouter] != true ? "Add an API key first" : config.modelID == nil ? "Choose a model first" : "Review what will be sent")
                }
            }
        }
        .task {
            if !ai.status(for: .openRouter).hasListedModels { await ai.refreshModels(.openRouter) }
            if let model = config.modelID, ai.openRouterPrivacy?.modelID != model { ai.loadOpenRouterPrivacy(modelID: model) }
        }
        .sheet(isPresented: $showsConsent) {
            if let disclosure = ai.cloudDisclosure {
                CloudConsentSheet(disclosure: disclosure, privacy: ai.openRouterPrivacy) {
                    ai.consentAndUseCloud(disclosure)
                    showsConsent = false
                } cancel: {
                    showsConsent = false
                }
            }
        }
    }

    private var filteredModels: [AIModelInfo] {
        let all = ai.status(for: .openRouter).models
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { $0.id.localizedCaseInsensitiveContains(query) || $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    private func saveKey() {
        ai.saveAPIKey(apiKey, for: .openRouter)
        apiKey = ""
    }
}

/// Which companies can serve the chosen model, from OpenRouter's public API.
private struct PrivacySummary: View {
    let ai: AIController
    let requiresZDR: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.s) {
            Text("Who can run this model")
                .font(SlateFont.headline)
            if ai.isLoadingPrivacy {
                ProgressView("Loading provider information…").controlSize(.small)
            } else if let error = ai.openRouterPrivacyError {
                Label("Provider information isn't available: \(error)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SlateColor.warning)
                    .font(SlateFont.caption)
            } else if let info = ai.openRouterPrivacy {
                if requiresZDR, !info.hasZeroDataRetentionEndpoint {
                    Label("None of this model's endpoints are listed as zero data retention, so requests will fail. Choose another model or turn the option off.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(SlateColor.warning)
                        .font(SlateFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(info.endpoints) { endpoint in
                    EndpointRow(endpoint: endpoint)
                }
                Text("From OpenRouter's public listings. Each company's own policy applies, and policies differ; SlateMail can't verify them. OpenRouter picks among these for each request.")
                    .font(SlateFont.caption)
                    .foregroundStyle(SlateColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EndpointRow: View {
    let endpoint: OpenRouterPrivacyInformation.Endpoint

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SlateSpacing.s) {
            VStack(alignment: .leading, spacing: SlateSpacing.xxs) {
                Text(endpoint.providerName)
                let location = [endpoint.headquarters.map { "Based in \($0)" },
                                endpoint.datacenters.isEmpty ? nil : "Data centres: \(endpoint.datacenters.joined(separator: ", "))"]
                    .compactMap(\.self).joined(separator: " · ")
                if !location.isEmpty {
                    Text(location).font(SlateFont.caption).foregroundStyle(SlateColor.textSecondary)
                }
            }
            Spacer()
            if endpoint.isZeroDataRetention {
                Text("Zero data retention")
                    .font(SlateFont.caption.weight(.medium))
                    .foregroundStyle(SlateColor.success)
            }
            if let url = endpoint.privacyPolicyURL {
                Link("Privacy policy", destination: url).font(SlateFont.caption)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The informed-consent step. Nothing is recorded unless the user ticks the box and confirms.
private struct CloudConsentSheet: View {
    let disclosure: CloudDisclosure
    let privacy: OpenRouterPrivacyInformation?
    let accept: () -> Void
    let cancel: () -> Void
    @State private var understands = false

    var body: some View {
        VStack(alignment: .leading, spacing: SlateSpacing.l) {
            HStack(spacing: SlateSpacing.s) {
                Text(disclosure.title).font(SlateFont.title)
                LocalityBadge(.cloud)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: SlateSpacing.m) {
                    ForEach(disclosure.paragraphs, id: \.self) { paragraph in
                        Text(paragraph).fixedSize(horizontal: false, vertical: true)
                    }
                    if let privacy, privacy.modelID == disclosure.modelID, !privacy.endpoints.isEmpty {
                        Text("Companies that may run \(disclosure.modelID): "
                             + privacy.endpoints.map { $0.providerName + ($0.isZeroDataRetention ? " (zero data retention)" : "") }
                                .joined(separator: ", ") + ".")
                            .foregroundStyle(SlateColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: SlateLayout.settingsSheetTextMaxHeight)
            Toggle("I understand that email I use with AI features will leave this Mac.", isOn: $understands)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Use OpenRouter", action: accept)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!understands)
            }
        }
        .padding(SlateSpacing.xl)
        .frame(width: SlateLayout.settingsSheetWidth)
    }
}
