import Foundation
import Testing

@testable import CongaCore

@Suite struct SettingsTests {
    /// A store backed by a throwaway defaults domain.
    private func withStore(_ body: (SettingsStore) -> Void) {
        let suite = "CongaTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(SettingsStore(defaults: defaults))
    }

    @Test func defaults() {
        withStore { store in
            let settings = store.load()
            #expect(!settings.naturalScroll)
            #expect(settings.triggerFraction == 0.20)
            #expect(settings.indicatorStartFraction == 0.05)
            #expect(settings.workspaceAcceleration == 1.5)
            #expect(settings.workspaceRowFraction == 0.15)
            #expect(!settings.hideDuplicateEmptyWorkspaces)
            #expect(settings.hapticFeedback)
        }
    }

    @Test func roundTrip() {
        withStore { store in
            var settings = Settings()
            settings.naturalScroll = true
            settings.triggerFraction = 0.4
            settings.indicatorStartFraction = 0.1
            settings.workspaceAcceleration = 3.5
            settings.workspaceRowFraction = 0.25
            settings.hideDuplicateEmptyWorkspaces = true
            settings.hapticFeedback = false
            store.save(settings)
            #expect(store.load() == settings)
        }
    }

    @Test func carryingAWindowShowsEveryEmptyWorkspace() {
        var settings = Settings()
        #expect(!settings.hidesDuplicateEmptyWorkspaces(carrying: false))
        #expect(!settings.hidesDuplicateEmptyWorkspaces(carrying: true))
        settings.hideDuplicateEmptyWorkspaces = true
        #expect(settings.hidesDuplicateEmptyWorkspaces(carrying: false))
        #expect(!settings.hidesDuplicateEmptyWorkspaces(carrying: true))
    }

    @Test func thresholdsMirrorFractions() {
        var settings = Settings()
        settings.triggerFraction = 0.3
        settings.indicatorStartFraction = 0.1
        #expect(
            settings.thresholds == GestureThresholds(lowerBound: 0.1, trigger: 0.3, sidewaysTrigger: 0.15, raise: 0.15))
    }

    @Test func theRowFadesInOverTheOverlaysFadeDistanceAtTheEndOfTheRaise() {
        var settings = Settings()
        settings.indicatorStartFraction = 0.02
        settings.triggerFraction = 0.10
        settings.workspaceRowFraction = 0.16
        // 0.08 of fade in a 0.16 raise: hidden until halfway up, then fading in.
        #expect(settings.rowOpacity(raise: 0) == 0)
        #expect(settings.rowOpacity(raise: 0.25) == 0)
        #expect(settings.rowOpacity(raise: 0.5) == 0)
        #expect(settings.rowOpacity(raise: 0.75) == 0.5)
        #expect(settings.rowOpacity(raise: 1) == 1)
    }

    @Test func theRowFadesInNoSlowerThanTheRaise() {
        var settings = Settings()
        settings.indicatorStartFraction = 0.05
        settings.triggerFraction = 0.60
        settings.workspaceRowFraction = 0.10
        #expect(settings.rowOpacity(raise: 0) == 0)
        #expect(settings.rowOpacity(raise: 0.5) == 0.5)
        #expect(settings.rowOpacity(raise: 1) == 1)
    }

    @Test func sidewaysTriggerIsNeverBelowTheIndicatorStart() {
        var settings = Settings()
        settings.triggerFraction = 0.1
        settings.indicatorStartFraction = 0.08
        #expect(settings.thresholds.sidewaysTrigger == 0.08)
    }

    @Test func indicatorStartIsKeptBelowTrigger() {
        var settings = Settings()
        settings.triggerFraction = 0.10
        settings.indicatorStartFraction = 0.50
        let normalized = settings.normalized()
        #expect(normalized.triggerFraction == 0.10)
        #expect(normalized.indicatorStartFraction < normalized.triggerFraction)
    }

    @Test func outOfRangeValuesAreClamped() {
        var settings = Settings()
        settings.triggerFraction = 5
        settings.indicatorStartFraction = -1
        settings.workspaceAcceleration = 99
        settings.workspaceRowFraction = 2
        let normalized = settings.normalized()
        #expect(normalized.workspaceRowFraction == Settings.workspaceRowRange.upperBound)
        #expect(normalized.triggerFraction == Settings.triggerRange.upperBound)
        #expect(normalized.indicatorStartFraction == Settings.minimumIndicatorStart)
        #expect(normalized.workspaceAcceleration == Settings.accelerationRange.upperBound)
        settings.workspaceAcceleration = -1
        #expect(settings.normalized().workspaceAcceleration == 0)
    }

    @Test func loadNormalizesStoredValues() {
        withStore { store in
            var settings = Settings()
            settings.triggerFraction = 0.2
            settings.indicatorStartFraction = 0.9
            store.save(settings)
            #expect(store.load().indicatorStartFraction < 0.2)
        }
    }
}
