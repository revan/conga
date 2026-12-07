import Foundation

public struct Settings: Equatable, Sendable {
    public static let triggerRange = 0.05...0.80
    public static let minimumIndicatorStart = 0.01
    /// The indicator must start at least this far below the trigger.
    public static let minimumSpan = 0.01
    public static let accelerationRange = 0.0...5.0
    public static let windowSwitcherRange = 0.05...0.40
    /// A sideways swipe shows the overlay fully in this fraction of `triggerFraction`, so that
    /// seeking along it does not take most of the trackpad's width.
    public static let sidewaysTriggerScale = 0.5

    /// When set, the fingers push the content: moving them left moves the workspace overlay's
    /// selection right, and the reverse.
    public var naturalScroll = false
    /// Fraction of trackpad height at which a swipe up shows the workspace overlay fully. A
    /// sideways swipe takes `sidewaysTriggerScale` of it, as a fraction of width, and seeks
    /// from there.
    public var triggerFraction = 0.20
    /// Fraction of trackpad width (or height) at which the workspace overlay starts to fade in.
    public var indicatorStartFraction = 0.05
    /// How much faster sideways movement moves the workspace overlay's selection further.
    /// 0 is one workspace per `WorkspaceSeeker.step` at any speed.
    public var workspaceAcceleration = 1.5
    /// Fraction of trackpad height that swiping on up, once the workspace overlay is fully
    /// shown, takes to raise it into the window switcher.
    public var windowSwitcherFraction = 0.15
    /// When set, the workspace overlay shows only the lowest-numbered empty workspace on each
    /// monitor (and the focused one), not every empty numbered workspace. Never while a
    /// window is carried (see `hidesDuplicateEmptyWorkspaces(carrying:)`).
    public var hideDuplicateEmptyWorkspaces = false

    public init() {}

    public var thresholds: GestureThresholds {
        GestureThresholds(
            lowerBound: indicatorStartFraction,
            trigger: triggerFraction,
            sidewaysTrigger: max(triggerFraction * Self.sidewaysTriggerScale, indicatorStartFraction),
            raise: windowSwitcherFraction
        )
    }

    /// Whether the overlay leaves out duplicate empty workspaces. A carried window can go to
    /// any empty workspace, so while one is carried they are all shown.
    public func hidesDuplicateEmptyWorkspaces(carrying: Bool) -> Bool {
        hideDuplicateEmptyWorkspaces && !carrying
    }

    /// How shown the window switcher's previews are at `raise`. They fade in over the last
    /// stretch of the raise, as long as the overlay takes to fade in on a swipe up and never
    /// longer than the raise, so they become fully shown just as the switcher opens.
    public func switcherOpacity(raise: Double) -> Double {
        let fade = min(triggerFraction - indicatorStartFraction, windowSwitcherFraction)
        guard fade > 0 else { return raise >= 1 ? 1 : 0 }
        let start = 1 - fade / windowSwitcherFraction
        return min(max((raise - start) / (1 - start), 0), 1)
    }

    /// A copy with the thresholds forced into range and the indicator start below the trigger.
    public func normalized() -> Settings {
        var copy = self
        copy.triggerFraction = min(max(triggerFraction, Self.triggerRange.lowerBound), Self.triggerRange.upperBound)
        copy.indicatorStartFraction = min(
            max(indicatorStartFraction, Self.minimumIndicatorStart),
            copy.triggerFraction - Self.minimumSpan
        )
        copy.workspaceAcceleration = min(
            max(workspaceAcceleration, Self.accelerationRange.lowerBound),
            Self.accelerationRange.upperBound
        )
        copy.windowSwitcherFraction = min(
            max(windowSwitcherFraction, Self.windowSwitcherRange.lowerBound),
            Self.windowSwitcherRange.upperBound
        )
        return copy
    }
}

public final class SettingsStore {
    private enum Key {
        static let naturalScroll = "naturalScroll"
        static let triggerFraction = "triggerFraction"
        static let indicatorStartFraction = "indicatorStartFraction"
        static let workspaceAcceleration = "workspaceAcceleration"
        static let windowSwitcherFraction = "windowSwitcherFraction"
        static let hideDuplicateEmptyWorkspaces = "hideDuplicateEmptyWorkspaces"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> Settings {
        var settings = Settings()
        if let value = defaults.object(forKey: Key.naturalScroll) as? Bool { settings.naturalScroll = value }
        if let value = defaults.object(forKey: Key.triggerFraction) as? Double { settings.triggerFraction = value }
        if let value = defaults.object(forKey: Key.indicatorStartFraction) as? Double {
            settings.indicatorStartFraction = value
        }
        if let value = defaults.object(forKey: Key.workspaceAcceleration) as? Double {
            settings.workspaceAcceleration = value
        }
        if let value = defaults.object(forKey: Key.windowSwitcherFraction) as? Double {
            settings.windowSwitcherFraction = value
        }
        if let value = defaults.object(forKey: Key.hideDuplicateEmptyWorkspaces) as? Bool {
            settings.hideDuplicateEmptyWorkspaces = value
        }
        return settings.normalized()
    }

    public func save(_ settings: Settings) {
        let settings = settings.normalized()
        defaults.set(settings.naturalScroll, forKey: Key.naturalScroll)
        defaults.set(settings.triggerFraction, forKey: Key.triggerFraction)
        defaults.set(settings.indicatorStartFraction, forKey: Key.indicatorStartFraction)
        defaults.set(settings.workspaceAcceleration, forKey: Key.workspaceAcceleration)
        defaults.set(settings.windowSwitcherFraction, forKey: Key.windowSwitcherFraction)
        defaults.set(settings.hideDuplicateEmptyWorkspaces, forKey: Key.hideDuplicateEmptyWorkspaces)
    }
}
