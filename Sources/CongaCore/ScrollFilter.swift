/// Decides which scroll events to keep from other apps while the workspace overlay is open, so
/// that seeking along the row does not also scroll the window under the pointer.
///
/// The phases are the values of `CGScrollPhase` and `CGMomentumScrollPhase`. A trackpad scroll
/// goes mayBegin/began, changed…, ended, then momentum begin, continue…, end. A mouse wheel
/// sets neither phase.
///
/// Times are in seconds, from any clock that only moves forward.
public struct ScrollFilter: Sendable {
    public static let phaseBegan = 1
    public static let phaseMayBegin = 128
    public static let momentumPhaseEnd = 3
    /// The longest a drain lasts, counted from the first event after the overlay closes.
    /// Trackpads send gesture events whenever a finger touches, whether or not it scrolls,
    /// so a drain that waited only for a new scroll could keep the tap in the way of every
    /// touch indefinitely.
    public static let maximumDrain = 3.0

    /// True while the overlay is open: every scroll and gesture event is dropped.
    public var isBlocking = false {
        didSet {
            if oldValue && !isBlocking {
                isDraining = true
                drainDeadline = nil
            }
        }
    }

    /// After the overlay closes, the rest of the scroll it swallowed, and the momentum that
    /// follows it, is dropped too, until a new scroll starts, the momentum ends, or
    /// `maximumDrain` has passed.
    private var isDraining = false
    private var drainDeadline: Double?

    public init() {}

    /// False once there is nothing left to drop, so events need not be looked at.
    public var isActive: Bool { isBlocking || isDraining }

    /// Returns true if the scroll event, at `time`, should be dropped.
    public mutating func dropsScroll(phase: Int, momentumPhase: Int, at time: Double) -> Bool {
        if isBlocking { return true }
        guard drains(at: time) else { return false }
        let startsNewScroll = phase == Self.phaseBegan || phase == Self.phaseMayBegin
        let isPhaseless = phase == 0 && momentumPhase == 0
        if startsNewScroll || isPhaseless {
            isDraining = false
            return false
        }
        if momentumPhase == Self.momentumPhaseEnd {
            isDraining = false
        }
        return true
    }

    /// Returns true if a gesture event (magnify, rotate, swipe, …) at `time` should be dropped.
    public mutating func dropsGesture(at time: Double) -> Bool {
        if isBlocking { return true }
        _ = drains(at: time)
        return false
    }

    /// Whether the drain is still on at `time`, ending it if it has lasted long enough.
    private mutating func drains(at time: Double) -> Bool {
        guard isDraining else { return false }
        if drainDeadline == nil { drainDeadline = time + Self.maximumDrain }
        if let drainDeadline, time >= drainDeadline { isDraining = false }
        return isDraining
    }
}
