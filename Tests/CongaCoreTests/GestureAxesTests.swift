import Foundation
import Testing

@testable import CongaCore

private let raising = GestureThresholds(lowerBound: 0.05, trigger: 0.20, sidewaysTrigger: 0.10, raise: 0.15)
private let tilt = 20.0 * .pi / 180

/// Four fingers centred on (`x`, `y`) on a trackpad `aspect` times as wide as it is tall.
private func fingers(_ x: Double, _ y: Double, aspect: Double = 1) -> TouchFrame {
    var result = frame(4, x: x, y: y)
    result.aspect = aspect
    return result
}

/// Where fingers are after moving `along` sideways and `across` up from (`x`, `y`), on axes
/// turned counter-clockwise by `tilt`, in trackpad heights on a trackpad `aspect` wide.
private func moved(
    _ x: Double, _ y: Double, along: Double = 0, across: Double = 0, tilt: Double = tilt, aspect: Double = 1
) -> (x: Double, y: Double) {
    let dx = along * cos(tilt) - across * sin(tilt)
    let dy = along * sin(tilt) + across * cos(tilt)
    return (x + dx / aspect, y + dy)
}

private func peek(_ event: GestureEvent?) -> (fraction: Double, offset: Double, raise: Double)? {
    if case .peek(let fraction, let offset, let raise) = event { (fraction, offset, raise) } else { nil }
}

private func close(_ value: Double?, _ expected: Double) -> Bool {
    value.map { abs($0 - expected) < 1e-9 } ?? false
}

private func events(_ points: [(x: Double, y: Double)], aspect: Double = 1) -> [GestureEvent?] {
    var recognizer = GestureRecognizer()
    return points.map { recognizer.handle(fingers($0.x, $0.y, aspect: aspect), thresholds: raising) }
}

@Suite struct GestureAxesTests {
    @Test func splitsAlongTurnedAxes() {
        let axes = GestureAxes(tilt: tilt)
        let (along, across) = axes.split(cos(tilt), sin(tilt))
        #expect(close(along, 1) && close(across, 0))
        let up = axes.split(-sin(tilt), cos(tilt))
        #expect(close(up.along, 0) && close(up.across, 1))
    }

    @Test func upAndSidewaysGiveTheSameTilt() {
        #expect(close(GestureAxes(up: -sin(tilt), cos(tilt)).tilt, tilt))
        #expect(close(GestureAxes(sideways: cos(tilt), sin(tilt)).tilt, tilt))
        #expect(close(GestureAxes(up: 0, 1).tilt, 0))
    }

    @Test func tiltIsCapped() {
        let steep = 40.0 * .pi / 180
        #expect(GestureAxes(up: -sin(steep), cos(steep)).tilt == GestureAxes.maximumTilt)
        #expect(GestureAxes(sideways: cos(steep), -sin(steep)).tilt == -GestureAxes.maximumTilt)
    }

    @Test func swipeUpAtAnAngleSeeksAlongItsOwnSideways() throws {
        let start = (x: 0.5, y: 0.3)
        let lock = moved(start.x, start.y, across: 0.1)
        let shown = moved(start.x, start.y, across: 0.25)
        let seek = moved(shown.x, shown.y, along: 0.2)
        let result = events([start, lock, shown, seek])
        let last = try #require(peek(result.last ?? nil))
        #expect(last.fraction == 1)
        #expect(close(last.offset, 0.2))
        #expect(close(last.raise, 0))
    }

    @Test func levelMovementAfterAnAngledSwipeUpSeeksLess() throws {
        let start = (x: 0.5, y: 0.3)
        let shown = moved(start.x, start.y, across: 0.25)
        let result = events([start, moved(start.x, start.y, across: 0.1), shown, (shown.x + 0.2, shown.y)])
        let last = try #require(peek(result.last ?? nil))
        #expect(close(last.offset, 0.2 * cos(tilt)))
    }

    @Test func swipeUpAtAnAngleRaisesAlongItsOwnUp() throws {
        let start = (x: 0.5, y: 0.2)
        let result = events([
            start, moved(start.x, start.y, across: 0.1), moved(start.x, start.y, across: 0.25),
            moved(start.x, start.y, across: 0.4),
        ])
        let last = try #require(peek(result.last ?? nil))
        #expect(close(last.raise, 1))
        #expect(abs(last.offset) < 1e-9)
    }

    @Test func sidewaysSwipeAtAnAngleRaisesAlongItsOwnUp() throws {
        let start = (x: 0.3, y: 0.4)
        let trigger = moved(start.x, start.y, along: 0.12)
        let result = events([
            start, moved(start.x, start.y, along: 0.06), trigger, moved(trigger.x, trigger.y, across: 0.2),
        ])
        let atTrigger = try #require(peek(result[2]))
        let last = try #require(peek(result.last ?? nil))
        #expect(close(atTrigger.offset, 0.12 * cos(tilt) - 0.1))
        #expect(close(last.raise, 1))
        #expect(close(last.offset, atTrigger.offset))
    }

    @Test func sidewaysMovementWhileFadingInDoesNotTurnTheAxes() throws {
        let result = events([(0.5, 0.3), (0.5, 0.4), (0.6, 0.4), (0.6, 0.55), (0.8, 0.55)])
        let last = try #require(peek(result.last ?? nil))
        #expect(close(last.offset, 0.3))
        #expect(close(last.raise, 0))
    }

    @Test func anglesAreMeasuredOnTheTrackpadNotInFractions() throws {
        let aspect = 1.5
        let start = (x: 0.5, y: 0.3)
        let shown = moved(start.x, start.y, across: 0.25, aspect: aspect)
        let seek = moved(shown.x, shown.y, along: 0.3, aspect: aspect)
        let result = events(
            [start, moved(start.x, start.y, across: 0.1, aspect: aspect), shown, seek], aspect: aspect)
        let last = try #require(peek(result.last ?? nil))
        // 0.3 trackpad heights is 0.2 of its width.
        #expect(close(last.offset, 0.2))
        #expect(close(last.raise, 0))
    }

    @Test func upOrSidewaysSplitsAt45DegreesOnTheTrackpad() {
        // 0.04 of the width is 0.06 heights, more than the 0.05 up: not a swipe up.
        let points = [(x: 0.5, y: 0.5), (x: 0.54, y: 0.55), (x: 0.56, y: 0.55)]
        var wide = GestureRecognizer()
        var square = GestureRecognizer()
        for point in points {
            _ = wide.handle(fingers(point.x, point.y, aspect: 1.5), thresholds: raising)
            _ = square.handle(fingers(point.x, point.y), thresholds: raising)
        }
        #expect(wide.handle(frame(0), thresholds: raising) == .cancelled)
        #expect(square.handle(frame(0), thresholds: raising) == .peekReleased)
    }

    @Test func seekingAtOnceUsesTheLastGesturesAxes() throws {
        var recognizer = GestureRecognizer()
        let start = (x: 0.5, y: 0.3)
        for point in [start, moved(start.x, start.y, across: 0.1), moved(start.x, start.y, across: 0.25)] {
            _ = recognizer.handle(fingers(point.x, point.y), thresholds: raising)
        }
        _ = recognizer.handle(frame(0), thresholds: raising)
        recognizer.startsSeeking = true
        _ = recognizer.handle(fingers(0.4, 0.5), thresholds: raising)
        let seek = moved(0.4, 0.5, along: 0.2)
        let last = try #require(peek(recognizer.handle(fingers(seek.x, seek.y), thresholds: raising)))
        #expect(close(last.offset, 0.2))
    }
}
