import Foundation
import Testing
@testable import SlateMailDomain

@Suite("AppPreferences")
struct PreferencesTests {
    @Test func defaultsAreDarkFirst() {
        #expect(AppPreferences.default.appearance == .dark)
        #expect(AppPreferences.default.briefingSchedule.isEnabled)
        #expect(AppPreferences.default.briefingSchedule.weekdays == Set(1...5))
    }

    @Test func roundTripsThroughJSON() throws {
        let original = AppPreferences(
            appearance: .light,
            briefingSchedule: BriefingSchedule(isEnabled: false, hour: 6, minute: 15, weekdays: [1, 7]),
            showsAssistantPanel: true)
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: data) == original)
    }

    @Test func decodesOlderPayloadsMissingFields() throws {
        let json = Data(#"{"appearance":"system"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: json)
        #expect(decoded.appearance == .system)
        #expect(decoded.briefingSchedule == .default)
        #expect(decoded.showsAssistantPanel == false)
        #expect(decoded.schemaVersion == AppPreferences.currentSchemaVersion)
    }

    @Test func rejectsUnknownAppearance() {
        let json = Data(#"{"appearance":"sepia"}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(AppPreferences.self, from: json)
        }
    }

    @Test func briefingScheduleClampsOutOfRangeValues() {
        let schedule = BriefingSchedule(hour: 30, minute: -5, weekdays: [0, 3, 9])
        #expect(schedule.hour == 23)
        #expect(schedule.minute == 0)
        #expect(schedule.weekdays == [3])
    }
}

@Suite("Providers")
struct ProviderTests {
    @Test func onlyOpenRouterIsCloud() {
        for kind in AIProviderKind.allCases {
            #expect((kind.locality == .cloud) == (kind == .openRouter))
        }
    }

    @Test func localHTTPProvidersUseLoopback() throws {
        for kind in [AIProviderKind.jan, .ollama, .lmStudio] {
            let url = try #require(kind.defaultBaseURL)
            #expect(url.host() == "127.0.0.1")
        }
        #expect(AIProviderKind.appleFoundationModels.defaultBaseURL == nil)
    }

    @Test func localProviderImpliesConsent() {
        #expect(SelectedAIProvider(kind: .jan, modelID: "m", hasCloudConsent: false).hasCloudConsent)
        #expect(!SelectedAIProvider(kind: .openRouter, modelID: "m", hasCloudConsent: false).hasCloudConsent)
    }

    @Test func emailAddressDisplayNameFallsBackToAddress() {
        #expect(EmailAddress(name: "  ", address: "a@b.c").displayName == "a@b.c")
        #expect(EmailAddress(name: "Alex", address: "a@b.c").displayName == "Alex")
    }
}

@Suite("PrivacyReport")
struct PrivacyReportTests {
    @Test func freshInstallMakesNoExternalClaims() {
        let report = PrivacyReport(account: nil, aiProvider: nil, storesEmailLocally: false)
        let ai = try! #require(report.statements.first { $0.id == "ai" })
        #expect(ai.title == "No AI provider configured")
        #expect(ai.status == .good)
        #expect(report.statements.first { $0.id == "storage" }?.title == "No email stored")
    }

    @Test func cloudProviderIsFlagged() {
        let report = PrivacyReport(
            account: ConnectedAccount(id: "1", provider: .gmail, emailAddress: "me@example.com"),
            aiProvider: SelectedAIProvider(kind: .openRouter, modelID: "some/model", hasCloudConsent: true),
            storesEmailLocally: true)
        let ai = report.statements.first { $0.id == "ai" }
        #expect(ai?.status == .attention)
        #expect(ai?.detail.contains("OpenRouter") == true)
        // The account statement must not claim independence from the email provider.
        #expect(report.statements.first { $0.id == "account" }?.detail.contains("still processes") == true)
    }

    @Test func localProviderIsReportedAsOnDevice() {
        let report = PrivacyReport(
            account: nil,
            aiProvider: SelectedAIProvider(kind: .jan, modelID: "llama", hasCloudConsent: false),
            storesEmailLocally: false)
        #expect(report.statements.first { $0.id == "ai" }?.title == "AI runs on this Mac")
    }
}
