import Foundation

/// The user's chosen appearance. SlateMail is dark-first, so `.dark` is the default.
public enum AppearancePreference: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// When the morning briefing should be prepared. Stored now; generation arrives in Milestone 6.
public struct BriefingSchedule: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// Hour of day, 0–23, in the user's current time zone.
    public var hour: Int
    /// Minute of hour, 0–59.
    public var minute: Int
    /// ISO weekday numbers (1 = Monday … 7 = Sunday) on which a briefing is prepared.
    public var weekdays: Set<Int>

    public init(isEnabled: Bool = true, hour: Int = 7, minute: Int = 30, weekdays: Set<Int> = Set(1...5)) {
        self.isEnabled = isEnabled
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.weekdays = weekdays.filter { (1...7).contains($0) }
    }

    public static let `default` = BriefingSchedule()
}

/// What SlateMail may do when the selected on-device AI provider fails.
///
/// Cloud is never used automatically. With `.askEachTime`, the error offers a one-off cloud run that the user must
/// approve after seeing exactly what would leave the Mac; that approval is never remembered.
public enum CloudFallbackPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Never mention cloud when local AI fails. The default.
    case never
    /// Offer to run that one request with the configured cloud provider, after consent.
    case askEachTime

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .never: "Never offer cloud"
        case .askEachTime: "Offer cloud and ask each time"
        }
    }
}

/// Every non-sensitive, user-facing preference.
///
/// Never add secrets or email-derived data here: this value is persisted in `UserDefaults`.
/// New properties must have defaults and be decoded with `decodeIfPresent` so older payloads keep loading.
public struct AppPreferences: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var appearance: AppearancePreference
    public var briefingSchedule: BriefingSchedule
    public var showsAssistantPanel: Bool
    /// Whether a failing on-device provider may offer a one-off cloud run (always with consent).
    public var cloudFallback: CloudFallbackPolicy

    public init(
        appearance: AppearancePreference = .dark,
        briefingSchedule: BriefingSchedule = .default,
        showsAssistantPanel: Bool = false,
        cloudFallback: CloudFallbackPolicy = .never
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.appearance = appearance
        self.briefingSchedule = briefingSchedule
        self.showsAssistantPanel = showsAssistantPanel
        self.cloudFallback = cloudFallback
    }

    public static let `default` = AppPreferences()

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, appearance, briefingSchedule, showsAssistantPanel, cloudFallback
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppPreferences.default
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        appearance = try container.decodeIfPresent(AppearancePreference.self, forKey: .appearance) ?? defaults.appearance
        briefingSchedule = try container.decodeIfPresent(BriefingSchedule.self, forKey: .briefingSchedule) ?? defaults.briefingSchedule
        showsAssistantPanel = try container.decodeIfPresent(Bool.self, forKey: .showsAssistantPanel) ?? defaults.showsAssistantPanel
        cloudFallback = try container.decodeIfPresent(CloudFallbackPolicy.self, forKey: .cloudFallback) ?? defaults.cloudFallback
    }
}
