import Foundation
import Observation
import OSLog
import SlateMailDomain

/// Loads, exposes and persists `AppPreferences`.
///
/// Preferences are stored as a single JSON payload under one key, which keeps writes atomic and makes
/// schema evolution explicit (see `AppPreferences.init(from:)`).
@MainActor
@Observable
public final class PreferencesStore {
    public static let storageKey = "SlateMail.preferences"

    /// The current preferences. Assigning persists immediately.
    public var preferences: AppPreferences {
        didSet {
            guard preferences != oldValue else { return }
            persist()
        }
    }

    /// The most recent load or save failure, if any. Shown in Settings → General.
    public private(set) var lastError: PreferencesError?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = Logger(subsystem: "xyz.elipseday.slatemail", category: "Preferences")

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        switch Self.load(from: defaults) {
        case .success(let loaded):
            preferences = loaded
            lastError = nil
        case .failure(let error):
            preferences = .default
            lastError = error
            logger.error("Failed to decode stored preferences; using defaults. \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Restores every preference to its default value.
    public func resetToDefaults() {
        preferences = .default
    }

    public func clearError() {
        lastError = nil
    }

    private static func load(from defaults: UserDefaults) -> Result<AppPreferences, PreferencesError> {
        guard let data = defaults.data(forKey: storageKey) else { return .success(.default) }
        do {
            return .success(try JSONDecoder().decode(AppPreferences.self, from: data))
        } catch {
            return .failure(.decodingFailed(String(describing: error)))
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(preferences)
            defaults.set(data, forKey: Self.storageKey)
        } catch {
            lastError = .encodingFailed(String(describing: error))
            logger.error("Failed to save preferences. \(error.localizedDescription, privacy: .public)")
        }
    }
}

public enum PreferencesError: Error, Equatable, LocalizedError {
    case decodingFailed(String)
    case encodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .decodingFailed: "Your saved preferences couldn't be read, so defaults are being used."
        case .encodingFailed: "Your preferences couldn't be saved."
        }
    }

    public var technicalDetail: String {
        switch self {
        case .decodingFailed(let detail), .encodingFailed(let detail): detail
        }
    }
}
