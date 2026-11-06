/// Keeps track of whether an event tap is on, so that it is switched only when that changes.
///
/// Switching a tap is a round trip to the window server, and switching one off can itself
/// deliver a "tap disabled" event to the tap. Answering that event by switching the tap off
/// again made a loop that kept a core busy, so a tap is switched only when its state differs
/// from what was last asked, and a "tap disabled" event turns it back on only if it is wanted.
public struct TapSwitch: Sendable {
    /// What the tap was last switched to, as far as this switch knows.
    public private(set) var isEnabled: Bool

    /// `isEnabled` is true for a tap just created, which starts out enabled.
    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    /// Returns the state to switch the tap to so that it matches `wanted`, or nil if it already does.
    public mutating func set(_ wanted: Bool) -> Bool? {
        guard wanted != isEnabled else { return nil }
        isEnabled = wanted
        return wanted
    }

    /// Records that the tap was switched off by the system, or by switching it off, and returns
    /// the state to switch it to: true if it is `wanted`, nil if it should stay off.
    public mutating func disabled(wanted: Bool) -> Bool? {
        isEnabled = false
        return set(wanted)
    }
}
