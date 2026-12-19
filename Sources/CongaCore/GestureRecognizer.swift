public enum GestureEvent: Equatable, Sendable {
    /// Four fingers are down and the workspace overlay is showing. `fraction` is 0 at the lower
    /// bound and 1 at the trigger distance (`sidewaysTrigger`, for a sideways swipe). `offset` is how far the fingers have moved sideways
    /// since the overlay could seek, as a fraction of trackpad width, positive to the right,
    /// along the gesture's own sideways (see `GestureAxes`).
    /// `raise` is how far the swipe has gone on up towards the workspace row, from 0 to 1.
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
    /// Further vertical travel, once a sideways swipe is fully shown, that raises it into the
    /// workspace row; nil for no row. It leaves `lowerBound` of slack first, so overshooting
    /// the trigger does not start raising it. A swipe up opens onto the row at once, and
    /// swiping down this far, plus `lowerBound`, takes it back to the trigger.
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
/// A swipe up opens onto the workspace row: its `raise` is 1 while it fades in, so the row and
/// the previews below it fade in together. Once it is fully shown, swiping down lowers the
/// raise, over the same distance as a sideways swipe raises it, and only below that fades the
/// overlay out; movement up beyond the fully raised point is not counted. A sideways swipe past
/// its trigger raises the overlay towards the row by swiping on up past the lower bound. Only
/// frames that move more vertically than sideways count, and swiping down lowers it again.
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
/// Up or sideways is decided by distance on the trackpad (`TouchFrame.aspect`), so it splits
/// at 45 degrees. Once the overlay can seek, movement is read along axes turned to the angle
/// of the swipe that got it there (`GestureAxes`): a sideways swipe's from its start to its
/// trigger, a swipe up's from its start and its movement up until it is fully shown. So a
/// hand swiping up 20 degrees counter-clockwise of the trackpad's up seeks along a sideways
/// turned 20 degrees counter-clockwise too, and raises along its own up.
///
/// With `startsSeeking` set, as it is while a carried window waits for more seeking, four fingers
/// put down seek sideways at once, with the overlay fully shown, as if past the trigger, along
/// the axes of the last gesture that could seek.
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
        /// The overlay seeks.
        case seeking(Seeking)
    }

    /// A gesture that can seek. Its movement is read along `axes`, turned to the angle the
    /// fingers took to get here, so that a hand coming at the trackpad from an angle seeks and
    /// raises along its own sideways and up.
    private struct Seeking {
        /// Sideways travel along `axes` since the overlay could seek, as a fraction of
        /// trackpad width, positive to the right.
        var offset: Double
        /// Where the fingers were in the previous frame.
        var lastX: Double
        var lastY: Double
        /// The gesture is a swipe up, which fades with vertical travel; a sideways one stays
        /// fully shown, and its `travel` is the vertical travel since it started seeking.
        var isUp: Bool
        /// A swipe up has reached its trigger, so that falling below it is fading out.
        var shown: Bool
        /// Sideways travel, rightwards, since the fingers last moved mostly vertically while
        /// fading out.
        var drift: Double
        var axes: GestureAxes
        /// While a swipe up fades in, the sum of its movement up, in trackpad heights, from
        /// which `axes` is taken; nil once the axes are fixed.
        var reach: (x: Double, y: Double)?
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

    /// The axes of the last gesture that could seek, for one started by `startsSeeking`, which
    /// has no first swipe to take its own from.
    private var lastAxes = GestureAxes(tilt: 0)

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
        let aspect = frame.aspect

        switch state {
        case .idle:
            if count == Self.fingerCount {
                let (x, y) = centroid(of: frame.touches)
                if startsSeeking {
                    let seeking = Seeking(
                        offset: 0, lastX: x, lastY: y, isUp: false, shown: true, drift: 0, axes: lastAxes, reach: nil)
                    state = .tracking(
                        fingers: Set(frame.touches.map(\.id)), startX: x, startY: y, lock: .seeking(seeking), travel: 0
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
            if case .seeking(var seeking) = lock,
                touches.count < fingers.count,
                touches.count >= Self.minimumHeldFingers
            {
                // A finger slid off the edge while seeking. Follow the rest, and count this
                // frame as no movement, so the centroid jumping to the remaining fingers
                // neither seeks nor fades.
                (seeking.lastX, seeking.lastY) = centroid(of: touches)
                state = .tracking(
                    fingers: Set(touches.map(\.id)), startX: startX, startY: startY, lock: .seeking(seeking),
                    travel: lastTravel)
                return seekingPeek(travel: lastTravel, seeking: seeking, thresholds: thresholds)
            }
            if touches.count < fingers.count {
                state = count == 0 ? .idle : .ended
                if case .seeking(let seeking) = lock,
                    seekingFraction(of: lastTravel, isUp: seeking.isUp, thresholds: thresholds) > 0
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
            // Up or sideways is decided by distance on the trackpad, not by fractions of its
            // width and height, so that it splits at 45 degrees.
            if case nil = lock, abs(dy) >= thresholds.lowerBound && abs(dy) > abs(dx) * aspect {
                // The origin is bottom-left, so up is positive. A mostly downward swipe
                // belongs to someone else (App Exposé).
                guard dy > 0 else {
                    state = .ended
                    return .cancelled
                }
                let axes = GestureAxes(up: dx * aspect, dy)
                lastAxes = axes
                var travel = axes.split(dx * aspect, dy).across
                let shown = travel >= thresholds.trigger
                if shown, let top = Self.rowTop(thresholds) { travel = top }
                let seeking = Seeking(
                    offset: 0, lastX: x, lastY: y, isUp: true, shown: shown, drift: 0, axes: axes,
                    reach: shown ? nil : (dx * aspect, dy))
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY, lock: .seeking(seeking), travel: travel)
                return seekingPeek(travel: travel, seeking: seeking, thresholds: thresholds)
            }

            if case .seeking(var seeking) = lock {
                // Seeking sideways is rarely level, so a frame that moves more sideways than
                // up or down leaves the vertical travel alone. Below zero is back below the
                // start, and restarts from here.
                let stepX = (x - seeking.lastX) * aspect
                let stepY = y - seeking.lastY
                let (along, across) = seeking.axes.split(stepX, stepY)
                let sideways = along / aspect
                let isVertical = abs(across) > abs(along)
                var travel = isVertical ? max(lastTravel + across, 0) : lastTravel
                if let reach = seeking.reach, isVertical, across > 0 {
                    // Still fading in: the movement up refines the axes.
                    seeking.reach = (reach.x + stepX, reach.y + stepY)
                    seeking.axes = GestureAxes(up: reach.x + stepX, reach.y + stepY)
                    lastAxes = seeking.axes
                }
                if seeking.isUp && seeking.shown && travel < thresholds.trigger {
                    // Fading out: hold the selection, and show the overlay fully again once
                    // the fingers have moved far enough sideways.
                    seeking.drift = isVertical ? 0 : seeking.drift + sideways
                    if abs(seeking.drift) >= Self.restoreDistance {
                        // The movement that showed it seeks too, so the first step takes
                        // no longer than usual.
                        seeking.offset += seeking.drift
                        travel = thresholds.trigger
                        seeking.drift = 0
                    }
                } else {
                    seeking.offset += sideways
                    seeking.drift = 0
                }
                if travel >= thresholds.trigger {
                    if seeking.isUp && !seeking.shown, let top = Self.rowTop(thresholds) { travel = top }
                    seeking.shown = true
                    seeking.reach = nil
                }
                if seeking.isUp && seeking.shown, let top = Self.rowTop(thresholds) {
                    // Any further up is lost, so that swiping down drops out of the row at once.
                    travel = min(travel, top)
                }
                seeking.lastX = x
                seeking.lastY = y
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY, lock: .seeking(seeking), travel: travel)
                return seekingPeek(travel: travel, seeking: seeking, thresholds: thresholds)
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
                // vertical travel counts afresh, towards the workspace row. The axes are
                // turned to the way the fingers came.
                let offset = dx - sign * thresholds.sidewaysTrigger
                let axes = GestureAxes(sideways: travel * aspect, dy * sign)
                lastAxes = axes
                let seeking = Seeking(
                    offset: offset, lastX: x, lastY: y, isUp: false, shown: true, drift: 0, axes: axes, reach: nil)
                state = .tracking(
                    fingers: fingers, startX: startX, startY: startY, lock: .seeking(seeking), travel: 0)
                return .peek(fraction: 1, offset: offset)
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

    /// The vertical travel at which a swipe up is fully raised into the workspace row, where
    /// it is put once fully shown; nil for no row. Below it the raise falls, until the
    /// trigger plus the lower bound, and below the trigger the overlay fades.
    private static func rowTop(_ thresholds: GestureThresholds) -> Double? {
        thresholds.raise.map { thresholds.trigger + thresholds.lowerBound + $0 }
    }

    /// How far a seeking gesture has raised the overlay towards the workspace row: a swipe up
    /// is on it while fading in, and once shown lowers from it as the fingers come down; a
    /// sideways swipe rises by its vertical travel.
    private func raise(of travel: Double, seeking: Seeking, thresholds: GestureThresholds) -> Double {
        guard let span = thresholds.raise else { return 0 }
        if seeking.isUp && !seeking.shown { return 1 }
        let start = seeking.isUp ? thresholds.trigger + thresholds.lowerBound : thresholds.lowerBound
        return fraction(of: travel, lowerBound: start, trigger: start + span)
    }

    private func seekingPeek(travel: Double, seeking: Seeking, thresholds: GestureThresholds) -> GestureEvent {
        .peek(
            fraction: seekingFraction(of: travel, isUp: seeking.isUp, thresholds: thresholds),
            offset: seeking.offset,
            raise: raise(of: travel, seeking: seeking, thresholds: thresholds)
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
