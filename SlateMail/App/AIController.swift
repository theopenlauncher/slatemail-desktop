import Foundation
import Observation
import OSLog
import SlateMailAI
import SlateMailDomain
import SlateMailPersistence
import SlateMailSecurity
import SlateMailSettings

/// Owns AI provider configuration, connection tests, cloud consent and the router (Milestone 4).
///
/// Selection is always explicit: a provider becomes active only through `use(_:)` or `consentAndUseCloud()`.
/// Nothing here ever switches provider or model on its own.
@MainActor
@Observable
final class AIController {
    /// Progress and outcome of Test Connection / model listing for one provider.
    struct ProviderStatus: Equatable {
        var isChecking = false
        var models: [AIModelInfo] = []
        var result: ConnectionTestResult?
        /// When the model list failed to load (outside a full connection test).
        var listingError: AIProviderError?
        var hasListedModels = false
    }

    /// The configuration of every provider, keyed by kind. Providers never configured have no entry.
    private(set) var configs: [AIProviderKind: AIProviderConfigRecord] = [:]
    private(set) var statuses: [AIProviderKind: ProviderStatus] = [:]
    /// Whether an API key is stored in the Keychain, per provider.
    private(set) var hasAPIKey: [AIProviderKind: Bool] = [:]
    private(set) var openRouterPrivacy: OpenRouterPrivacyInformation?
    private(set) var openRouterPrivacyError: String?
    private(set) var isLoadingPrivacy = false
    /// The last failure of a settings action (saving, Keychain), shown in Settings → AI.
    private(set) var lastError: String?
    /// Something the user should know after a change (e.g. cloud was turned off because the model changed).
    private(set) var notice: String?
    private(set) var isStorageAvailable = false

    @ObservationIgnored private var store: AIProviderConfigStore?
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let factory: AIProviderFactory
    @ObservationIgnored private let preferences: PreferencesStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "AI")
    @ObservationIgnored private var privacyTask: Task<Void, Never>?

    init(secrets: any SecretStore, preferences: PreferencesStore) {
        // Ephemeral: no cookies, cache or credentials persist between requests to any AI provider.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        self.secrets = secrets
        self.preferences = preferences
        factory = AIProviderFactory(secrets: secrets, session: session)
        for kind in AIProviderKind.allCases { hasAPIKey[kind] = Self.keyExists(kind, in: secrets) }
    }

    // MARK: Storage lifecycle

    /// Called whenever local storage opens (launch, or after "Erase All Local Data").
    func attach(database: AppDatabase?) {
        store = database.map(AIProviderConfigStore.init)
        isStorageAvailable = store != nil
        statuses = [:]
        openRouterPrivacy = nil
        reload()
        for kind in AIProviderKind.allCases { hasAPIKey[kind] = Self.keyExists(kind, in: secrets) }
    }

    private func reload() {
        guard let store else {
            configs = [:]
            return
        }
        do {
            configs = Dictionary(uniqueKeysWithValues: try store.all().map { ($0.kind, $0) })
        } catch {
            lastError = "SlateMail couldn't read its AI settings. \(error.localizedDescription)"
        }
    }

    /// Routes requests to the selected provider. `nil` while local storage is unavailable. Used by AI features (Milestone 5).
    var router: AIRouter? {
        guard let store else { return nil }
        let preferences = preferences
        return AIRouter(configs: store, factory: factory, fallbackPolicy: { await MainActor.run { preferences.preferences.cloudFallback } })
    }

    // MARK: Reading state

    var selectedConfig: AIProviderConfigRecord? { configs.values.first(where: \.isSelected) }

    /// What the Privacy report and the rest of the app show as the active AI configuration.
    var selectedProvider: SelectedAIProvider? {
        guard let config = selectedConfig, let modelID = config.modelID else { return nil }
        return SelectedAIProvider(
            kind: config.kind, modelID: modelID,
            hasCloudConsent: config.hasCloudConsent(modelID: modelID, version: CloudDisclosure.currentVersion),
            endpoint: config.kind == .appleFoundationModels ? nil : config.effectiveBaseURL?.absoluteString,
            requiresZeroDataRetention: config.kind == .openRouter && config.requiresZeroDataRetention)
    }

    func config(for kind: AIProviderKind) -> AIProviderConfigRecord {
        configs[kind] ?? AIProviderConfigRecord(kind: kind)
    }

    func status(for kind: AIProviderKind) -> ProviderStatus { statuses[kind] ?? ProviderStatus() }

    func clearMessages() {
        lastError = nil
        notice = nil
    }

    // MARK: Editing configuration

    /// Saves an endpoint override for an on-device HTTP provider. Only addresses on this Mac are accepted.
    /// - Returns: an error message, or `nil` if saved.
    func setBaseURL(_ text: String, for kind: AIProviderKind) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var config = config(for: kind)
        if trimmed.isEmpty || trimmed == kind.defaultBaseURL?.absoluteString {
            config.baseURL = nil
        } else {
            do {
                config.baseURL = try LocalEndpoint.validate(trimmed, provider: kind).absoluteString
            } catch {
                return error.errorDescription
            }
        }
        guard save(config) else { return lastError }
        statuses[kind] = nil
        return nil
    }

    /// Chooses the model for a provider. Never selects the provider.
    func chooseModel(_ modelID: String, for kind: AIProviderKind) {
        var config = config(for: kind)
        guard config.modelID != modelID else { return }
        config.modelID = modelID
        guard save(config) else { return }
        if kind == .openRouter {
            loadOpenRouterPrivacy(modelID: modelID)
            // Consent covers one model. Using another needs the disclosure again, so cloud stops until then.
            if config.isSelected, !config.hasCloudConsent(modelID: modelID, version: CloudDisclosure.currentVersion) {
                turnOff()
                notice = "AI is off until you review the disclosure for \(modelID). Click “Use OpenRouter…” to continue."
            }
        }
    }

    func setRequiresZeroDataRetention(_ isOn: Bool) {
        var config = config(for: .openRouter)
        guard config.requiresZeroDataRetention != isOn else { return }
        config.requiresZeroDataRetention = isOn
        guard save(config) else { return }
        // Consent was given to a disclosure that described zero data retention. Relaxing it needs consent again.
        if !isOn, config.isSelected, config.cloudConsentAt != nil {
            do {
                try store?.revokeCloudConsent(kind: .openRouter)
            } catch {
                lastError = "Couldn't update consent. \(error.localizedDescription)"
            }
            reload()
            notice = "AI is off because zero data retention was turned off. Click “Use OpenRouter…” to review the disclosure again."
        }
    }

    @discardableResult
    private func save(_ config: AIProviderConfigRecord) -> Bool {
        guard let store else {
            lastError = "Local storage is unavailable, so AI settings can't be saved. See Settings → Privacy."
            return false
        }
        do {
            try store.save(config)
            reload()
            lastError = nil
            return true
        } catch {
            lastError = "Couldn't save AI settings. \(error.localizedDescription)"
            return false
        }
    }

    // MARK: API keys (Keychain only)

    func saveAPIKey(_ key: String, for kind: AIProviderKind) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try secrets.set(Data(trimmed.utf8), for: AIProviderConfigRecord.apiKeyAccount(for: kind))
            hasAPIKey[kind] = true
            if configs[kind] == nil { save(config(for: kind)) }
            statuses[kind] = nil
            lastError = nil
        } catch {
            lastError = "Couldn't save the API key to your Keychain. \(error.localizedDescription)"
        }
    }

    func removeAPIKey(for kind: AIProviderKind) {
        do {
            try secrets.delete(AIProviderConfigRecord.apiKeyAccount(for: kind))
            hasAPIKey[kind] = false
            statuses[kind] = nil
            if kind == .openRouter, selectedConfig?.kind == .openRouter {
                turnOff()
                notice = "AI is off because the OpenRouter API key was removed."
            }
        } catch {
            lastError = "Couldn't remove the API key from your Keychain. \(error.localizedDescription)"
        }
    }

    /// Removes every AI API key from the Keychain. Part of "Erase All Local Data".
    func deleteAllAPIKeys() throws {
        for kind in AIProviderKind.allCases {
            try secrets.delete(AIProviderConfigRecord.apiKeyAccount(for: kind))
            hasAPIKey[kind] = false
        }
    }

    private static func keyExists(_ kind: AIProviderKind, in secrets: any SecretStore) -> Bool {
        do {
            return try secrets.data(for: AIProviderConfigRecord.apiKeyAccount(for: kind)) != nil
        } catch {
            return false  // Shown as "no key"; saving one surfaces any Keychain error.
        }
    }

    // MARK: Connection test and models

    private func makeProvider(_ kind: AIProviderKind) throws(AIProviderError) -> any AIProvider {
        try factory.makeProvider(for: config(for: kind))
    }

    /// Availability, model list and (on this Mac) one tiny generation with a fixed prompt that contains no email.
    func testConnection(_ kind: AIProviderKind) async {
        var status = status(for: kind)
        status.isChecking = true
        statuses[kind] = status
        let result: ConnectionTestResult
        do {
            result = await ConnectionTest.run(provider: try makeProvider(kind), modelID: config(for: kind).modelID)
        } catch {
            result = ConnectionTestResult(availability: .unavailable(error), models: [], modelCheck: .skipped)
        }
        status.isChecking = false
        status.result = result
        status.listingError = nil
        if result.availability.isAvailable {
            status.models = result.models
            status.hasListedModels = true
        }
        statuses[kind] = status
        logger.info("Connection test for \(kind.rawValue, privacy: .public): \(result.availability.isAvailable ? "available" : "unavailable", privacy: .public)")
    }

    /// Loads the model list without running a generation.
    func refreshModels(_ kind: AIProviderKind) async {
        var status = status(for: kind)
        status.isChecking = true
        statuses[kind] = status
        do {
            status.models = try await makeProvider(kind).listModels()
            status.listingError = nil
            status.hasListedModels = true
        } catch {
            status.listingError = error
        }
        status.isChecking = false
        statuses[kind] = status
    }

    func loadOpenRouterPrivacy(modelID: String) {
        privacyTask?.cancel()
        openRouterPrivacy = nil
        openRouterPrivacyError = nil
        isLoadingPrivacy = true
        let provider = OpenRouterProvider(apiKey: nil, requiresZeroDataRetention: false, session: session)
        privacyTask = Task {
            do throws(AIProviderError) {
                let info = try await provider.privacyInformation(modelID: modelID)
                guard !Task.isCancelled else { return }
                openRouterPrivacy = info
            } catch {
                guard !Task.isCancelled else { return }
                openRouterPrivacyError = error.errorDescription
            }
            isLoadingPrivacy = false
        }
    }

    // MARK: Selection and consent

    /// Makes an on-device provider the active one, with its chosen model.
    func use(_ kind: AIProviderKind) {
        // Cloud providers are selected only through consentAndUseCloud().
        guard kind.locality == .onDevice, let store, config(for: kind).modelID != nil else { return }
        if configs[kind] == nil, !save(config(for: kind)) { return }
        do {
            try store.select(kind)
            reload()
            notice = nil
            lastError = nil
        } catch {
            lastError = "Couldn't switch AI provider. \(error.localizedDescription)"
        }
    }

    /// The disclosure to show before OpenRouter can be used with its chosen model.
    var cloudDisclosure: CloudDisclosure? {
        let config = config(for: .openRouter)
        guard let modelID = config.modelID else { return nil }
        return CloudDisclosure(providerKind: .openRouter, modelID: modelID, requiresZeroDataRetention: config.requiresZeroDataRetention)
    }

    /// Records consent for the disclosure the user just accepted, then selects OpenRouter.
    func consentAndUseCloud(_ disclosure: CloudDisclosure) {
        guard let store, disclosure == cloudDisclosure, hasAPIKey[.openRouter] == true else {
            lastError = "OpenRouter settings changed while the disclosure was open. Review it again."
            return
        }
        do {
            try store.recordCloudConsent(kind: .openRouter, modelID: disclosure.modelID, version: CloudDisclosure.currentVersion)
            try store.select(.openRouter)
            reload()
            notice = nil
            lastError = nil
            logger.info("Cloud AI consent recorded and OpenRouter selected")
        } catch {
            lastError = "Couldn't save your consent. \(error.localizedDescription)"
        }
    }

    /// Withdraws cloud consent. If OpenRouter was in use, AI turns off.
    func revokeCloudConsent() {
        do {
            try store?.revokeCloudConsent(kind: .openRouter)
            reload()
        } catch {
            lastError = "Couldn't withdraw consent. \(error.localizedDescription)"
        }
    }

    /// No provider selected: AI features stop and nothing is sent anywhere.
    func turnOff() {
        do {
            try store?.clearSelection()
            reload()
        } catch {
            lastError = "Couldn't turn AI off. \(error.localizedDescription)"
        }
    }
}
