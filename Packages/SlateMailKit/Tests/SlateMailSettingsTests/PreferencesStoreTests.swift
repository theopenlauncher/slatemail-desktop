import Foundation
import Testing
import SlateMailDomain
@testable import SlateMailSettings

@MainActor
@Suite("PreferencesStore")
struct PreferencesStoreTests {
    private func makeDefaults() -> UserDefaults {
        let name = "SlateMailTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func startsWithDefaultsWhenEmpty() {
        let store = PreferencesStore(defaults: makeDefaults())
        #expect(store.preferences == .default)
        #expect(store.lastError == nil)
    }

    @Test func persistsChangesAcrossInstances() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        store.preferences.appearance = .light
        store.preferences.briefingSchedule.hour = 6

        let reloaded = PreferencesStore(defaults: defaults)
        #expect(reloaded.preferences.appearance == .light)
        #expect(reloaded.preferences.briefingSchedule.hour == 6)
    }

    @Test func corruptPayloadFallsBackToDefaultsAndReportsError() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: PreferencesStore.storageKey)
        let store = PreferencesStore(defaults: defaults)
        #expect(store.preferences == .default)
        guard case .decodingFailed = store.lastError else {
            Issue.record("Expected a decoding error, got \(String(describing: store.lastError))")
            return
        }
    }

    @Test func resetRestoresDefaults() {
        let store = PreferencesStore(defaults: makeDefaults())
        store.preferences.appearance = .system
        store.resetToDefaults()
        #expect(store.preferences == .default)
    }
}

@MainActor
@Suite("LaunchAtLoginModel")
struct LaunchAtLoginModelTests {
    final class FakeController: LaunchAtLoginControlling {
        var status: LaunchAtLoginStatus = .disabled
        var error: (any Error)?
        func setEnabled(_ enabled: Bool) throws {
            if let error { throw error }
            status = enabled ? .enabled : .disabled
        }
        func openSystemLoginItemsSettings() {}
    }

    struct Failure: LocalizedError { var errorDescription: String? { "Operation not permitted" } }

    @Test func reflectsControllerStatus() {
        let controller = FakeController()
        let model = LaunchAtLoginModel(controller: controller)
        model.setEnabled(true)
        #expect(model.status == .enabled)
        #expect(model.isEnabled)
        #expect(model.lastErrorMessage == nil)
    }

    @Test func surfacesErrors() {
        let controller = FakeController()
        controller.error = Failure()
        let model = LaunchAtLoginModel(controller: controller)
        model.setEnabled(true)
        #expect(model.status == .disabled)
        #expect(model.lastErrorMessage == "Operation not permitted")
    }

    @Test func requiresApprovalCountsAsEnabledIntent() {
        let controller = FakeController()
        controller.status = .requiresApproval
        #expect(LaunchAtLoginModel(controller: controller).isEnabled)
    }
}
