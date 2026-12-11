public enum GestureEvent: Equatable, Sendable {
    /// Four fingers are down and the workspace overlay is showing. `fraction` is 0 at the lower
    /// bound and 1 at the trigger distance (`sidewaysTrigger`, for a sideways swipe). `offset` is how far the fingers have moved sideways
    /// since the overlay could seek, as a fraction of trackpad width, positive to the right.
    /// `raise` is how far the swipe has gone on up towards the window switcher, from 0 to 1.
    case peek(fraction: Double, offset: Double, raise: Double = 0)
    /// Fingers were released while the overlay could seek.
    case peekReleased
    /// The gesture ended without choosing a workspace.
    case cancelled
}

public struct GestureThresholds: Equatable, Sendable {
    /// Travel, as a fraction of the trackpad's width (or height, for a swipe up), at which
    /// the overlay starts to fade in.
    public var lowerBound: Double
    /// Travel at which the overlay is fully shown by a swipe up.
    public var trigger: Double
    /// Travel at which the overlay is fully shown by a sideways swipe, and seeking starts.
    public var sidewaysTrigger: Double
    /// Further vertical travel, once the overlay is fully shown, that raises it into the
    /// window switcher; nil for none. Both directions leave `lowerBound` of slack first, so
    /// overshooting the overlay does not start raising it: a swipe up counts from `trigger`
    /// plus `lowerBound`, a sideways swipe from `lowerBound` of upward travel after its trigger.
    public var raise: Double?

    public init(lowerBound: Double, trigger: Double, sidewaysTrigger: Double? = nil, raise: Double? = nil) {
        self.lowerBound = lowerBound
        self.trigger = trigger
        self.sidewaysTrigger = sidewaysTrigger ?? trigger
        self.raise = raise
    }
}

/// Turns a stream of touch frames from one trackpad into workspace overlay events.
///
/// A swipe up or sideways fades the overlay in, reported as `.peek`. A gesture has one
/// direction, fixed when the swipe first passes the lower bound. A swipe down belongs to
/// someone else.
///
/// A sideways swipe fades the overlay in between the lower bound and `sidewaysTrigger`.
/// Swiping back past the starting point only undoes it; going the other way takes a new touch.
/// The starting point follows the fingers when they do, so swiping in the original direction
/// again starts from wherever they turned around. Releasing before the trigger cancels. Once
/// past the trigger the overlay stays fully shown, every sideways movement from there seeks,
/// and releasing is `.peekReleased`.
///
/// A swipe up seeks from the moment it is recognised. It has no trigger distance: releasing
/// anywhere past the lower bound, where the overlay starts to show, is `.peekReleased`, and
/// swiping back down until it has faded out cancels. Frames that move more sideways than
/// vertically do not change how far up it is, so seeking at an angle does not fade it.
///
/// Once a swipe up has shown the overlay fully, swiping back down fades it out, and while it
/// is fading sideways movement does not seek, so the selection never changes out of sight.
/// Moving `restoreDistance` sideways instead, in frames that move more sideways than
/// vertically, shows the overlay fully again, as if the fingers were at the trigger: seeking
/// carries on, counting that movement, and swiping down fades it out anew.
///
/// Swiping on up while the overlay can seek raises it towards the window switcher, reported
/// as `raise`: a swipe up past its trigger, a sideways swipe past its trigger and then up past
/// the lower bound. Only frames that move more vertically than sideways count, and swiping
/// down lowers it again.
///
/// Touches the framework labels as a palm are dropped before anything else, so a palm resting
/// on the trackpad neither counts as a finger nor stops four fingers starting a gesture.
///
/// The gesture follows the four touches that started it, by identifier. Once its direction is
/// fixed, any other touch, such as a palm brushing the trackpad, is ignored rather than moving
/// the centroid or ending the gesture; lifting any of the four ends it. While seeking it stays
/// held with three of the four, since seeking can slide a finger off the trackpad's edge.
/// Before the direction is fixed, a fifth touch cancels, so five fingers put down together are
/// never a swipe.
///
/// With `startsSeeking` set, as it is while a carried window waits for more seeking, four fingers
/// put down seek sideways at once, with the overlay fully shown, as if past the trigger.
public struct GestureRecognizer: Sendable {
    public static let fingerCount = 4
    /// How many of the four fingers keep a seeking gesture held after the others lift.
    public static let minimumHeldFingers = 3
    /// Sideways travel, as a fraction of trackpad width, that shows a fading swipe up fully
    /// again. Enough that the jitter of a hand swiping down does not.
    public static let restoreDistance = 0.02

    private enum Lock {
        /// Fading the overlay in. `sign` is 1 for fingers moving right, -1 for left.
        case sideways(sign: Double)
        /// The overlay seeks. `originX` is where sideways travel is measured from; `lastX` and
        /// `lastY` are where the fingers were in the previous frame. `isUp` says the gesture
        /// is a swipe up, which fades with vertical travel; a sideways one stays fully shown,
        /// and its `travel` is the vertical travel since it started seeking. `shown` says a
        /// swipe up has reached its trigger, so that falling below it is fading out; `drift`
        /// is the sideways travel, rightwards, since the fingers last moved mostly vertically
        /// while fading out.
        case seeking(originX: Double, lastX: Double, lastY: Double, isUp: Bool, shown: Bool, drift: Double)
    }

    private enum State {
        case idle
        /// `fingers` are the identifiers of the touches being followed. `travel` is the
        /// distance moved in the locked direction from the start, or while seeking, the
        /// vertical distance counted so far.
        case tracking(fingers: Set<Int>, startX: Double, startY: Double, lock: Lock?, travel: Double)
        /// The gesture is over; wait for every finger to lift before starting another.
        case ended
    }

    private var state = State.idle

    /// Four fingers put down skip the fade-in and seek sideways straight away.
    public var startsSeeking = false

    public init() {}

    /// Ends the gesture under way, if any, and ignores input until every finger has lifted.
    public mutating func end() {
        state = .ended
    }

    public mutating func handle(_ frame: TouchFrame, thresholds: GestureThresholds) -> GestureEvent? {
        var frame = frame
        frame.touches.removeAll(where: \.isPalm)
        let count = frame.touches.count

        switch state {
        case .idle:
            if count == Self.fingerCount {
                let (x, y) = centroid(of: frame.touches)
                if startsSeeking {
                    state = .tracking(
                        fingers: Set(frame.touches.map(\.id)), startX: x, startY: y,
                        lock: .seeking(originX: x, lastX: x, lastY: y, isUp: false, shown: true, drift: 0), travel: 0
                    )
                    return .peek(fraction: 1, offset: 0)
                }
                state = .tracking(fingers: Set(frame.touches.map(\.id)), startX: x, startY: y, lock: nil, travel: 0)
            } else if count > Self.fingerCount {
                state = .ended
            }
            return nil

        case .tracking(let fingers, let startX, let startY, let lock, let lastTravel):
            let touches = frame.touches.filter { fingers.contains($0.id) }
            if case .seeking(let originX, let lastX, _, let isUp, let shown, let drift) = lock,
                touches.count < fingers.count,
                touches.count >= Self.minimumHeldFingers
            {
                // A finger slid off the edge while seeking. Follow the rest, and count this
                // frame as no movement, so the centroid jumping to the remaining fingers
                // neither seeks nor fades.
                let (x, y) = centroid(of: touches)
                state = .tracking(
                    fingers: Set(touches.map(\.id)), startX: startX, startY: startY,
                    lock: .seeking(
                        originX: originX + x - lastX, lastX: x, lastY: y, isUp: isUp, shown: shown, drift: drift
                    ),
                    travel: lastTravel
                )
                return seekingPeek(travel: lastTravel, isUp: isUp, offset: lastX - originX, thresholds: thresholds)
            }
            if touches.count < fingers.count {
                state = count == 0 ? .idle : .ended
                if case .seeking(_, _, _, let isUp, _, _) = lock,
                    seekingFraction(of: lastTravel, isUp: isUp, thresholds: thresholds) > 0
                {
                    return .peekReleased
                }
                return .cancelled
            }
            if lock == nil && count > touches.count {
                state = .ended
                return .cancelled
            }

            let (x, y) = centroid(of: touches)
            let dx = x - startX
            let dy = y - startY
            if case nil = lock, abs(dy) >= thresholds.lowerBound && abs(dy) > abs(dx) {
                // The origin is bottom-left, so up is positive. A mostly downward swipe
                // belongs to someone else (App Exposé).
                guard dy > 0 else {
                    state = .ended
                    return .cancelled
                }
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY,
                    lock: .seeking(
                        originX: x, lastX: x, lastY: y, isUp: true, shown: dy >= thresholds.trigger, drift: 0),
                    travel: dy
                )
                return seekingPeek(travel: dy, isUp: true, offset: 0, thresholds: thresholds)
            }

            if case .seeking(var originX, let lastX, let lastY, let isUp, var shown, var drift) = lock {
                // Seeking sideways is rarely level, so a frame that moves more sideways than
                // up or down leaves the vertical travel alone. Below zero is back below the
                // start, and restarts from here.
                let stepX = x - lastX
                let stepY = y - lastY
                let isVertical = abs(stepY) > abs(stepX)
                var travel = isVertical ? max(lastTravel + stepY, 0) : lastTravel
                if isUp && shown && travel < thresholds.trigger {
                    // Fading out: hold the selection, and show the overlay fully again once
                    // the fingers have moved far enough sideways.
                    originX += stepX
                    drift = isVertical ? 0 : drift + stepX
                    if abs(drift) >= Self.restoreDistance {
                        // The movement that showed it seeks too, so the first step takes
                        // no longer than usual.
                        originX -= drift
                        travel = thresholds.trigger
                        drift = 0
                    }
                } else {
                    drift = 0
                }
                if travel >= thresholds.trigger { shown = true }
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY,
                    lock: .seeking(originX: originX, lastX: x, lastY: y, isUp: isUp, shown: shown, drift: drift),
                    travel: travel
                )
                return seekingPeek(travel: travel, isUp: isUp, offset: x - originX, thresholds: thresholds)
            }

            let lockedSign: Double? = if case .sideways(let sign) = lock { sign } else { nil }
            let sign = lockedSign ?? (dx < 0 ? -1 : 1)
            let travel = dx * sign
            if travel < 0 {
                // Behind the start in a fixed direction: restart from here.
                state = .tracking(fingers: fingers, startX: x, startY: y, lock: .sideways(sign: sign), travel: 0)
                return .peek(fraction: 0, offset: 0)
            }
            if travel >= thresholds.sidewaysTrigger {
                // Fully shown. From here on sideways movement seeks, measured from the trigger
                // distance so that a frame jumping past it does not lose the excess, and
                // vertical travel counts afresh, towards the window switcher.
                let originX = startX + sign * thresholds.sidewaysTrigger
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY,
                    lock: .seeking(originX: originX, lastX: x, lastY: y, isUp: false, shown: true, drift: 0), travel: 0
                )
                return .peek(fraction: 1, offset: x - originX)
            }
            guard lockedSign != nil || travel >= thresholds.lowerBound else {
                state = .tracking(fingers: fingers, startX: startX, startY: startY, lock: nil, travel: travel)
                return nil
            }
            state = .tracking(
                fingers: fingers, startX: startX, startY: startY, lock: .sideways(sign: sign), travel: travel)
            return .peek(
                fraction: fraction(of: travel, lowerBound: thresholds.lowerBound, trigger: thresholds.sidewaysTrigger),
                offset: 0)

        case .ended:
            if count == 0 {
                state = .idle
            }
            return nil
        }
    }

    /// How far up a swipe up is, from 0 at the lower bound to 1 at the trigger.
    private func fraction(of travel: Double, thresholds: GestureThresholds) -> Double {
        fraction(of: travel, lowerBound: thresholds.lowerBound, trigger: thresholds.trigger)
    }

    /// How shown the overlay is while seeking: a swipe up fades with its travel, a sideways
    /// swipe only seeks once past its trigger and stays fully shown.
    private func seekingFraction(of travel: Double, isUp: Bool, thresholds: GestureThresholds) -> Double {
        isUp ? fraction(of: travel, thresholds: thresholds) : 1
    }

    /// How far a seeking gesture's vertical travel has raised the overlay towards the window
    /// switcher.
    private func raise(of travel: Double, isUp: Bool, thresholds: GestureThresholds) -> Double {
        guard let span = thresholds.raise else { return 0 }
        let start = isUp ? thresholds.trigger + thresholds.lowerBound : thresholds.lowerBound
        return fraction(of: travel, lowerBound: start, trigger: start + span)
    }

    private func seekingPeek(travel: Double, isUp: Bool, offset: Double, thresholds: GestureThresholds) -> GestureEvent
    {
        .peek(
            fraction: seekingFraction(of: travel, isUp: isUp, thresholds: thresholds),
            offset: offset,
            raise: raise(of: travel, isUp: isUp, thresholds: thresholds)
        )
    }

    private func fraction(of travel: Double, lowerBound: Double, trigger: Double) -> Double {
        let span = trigger - lowerBound
        let past = travel - lowerBound
        return span > 0 ? min(max(past / span, 0), 1) : (past >= 0 ? 1 : 0)
    }

    private func centroid(of touches: [Touch]) -> (x: Double, y: Double) {
        let n = Double(touches.count)
        return (touches.reduce(0) { $0 + $1.x } / n, touches.reduce(0) { $0 + $1.y } / n)
    }
}
