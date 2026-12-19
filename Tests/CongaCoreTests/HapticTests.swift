import Testing

@testable import CongaCore

private final class NoRunner: CommandRunning {
    func run(_ command: String) {}
}

private func window(_ id: Int) -> WorkspaceWindow {
    WorkspaceWindow(id: id, appName: "App", title: "\(id)")
}

@Suite struct HapticTests {
    private final class Taps {
        var frames: [Int] = []
    }

    /// Workspace 2 is focused, with window 21 focused on it.
    private static let workspaces = [
        Workspace(name: "1", isFocused: false, windows: [window(10), window(11)]),
        Workspace(name: "2", isFocused: true, windows: [window(20), window(21), window(22)], focusedWindow: 21),
        Workspace(name: "3", isFocused: false, windows: [window(30)]),
    ]

    private func makeDispatcher(_ settings: Settings = Settings()) -> GestureDispatcher {
        let dispatcher = GestureDispatcher(settings: settings, runner: NoRunner())
        dispatcher.workspaces = Self.workspaces
        return dispatcher
    }

    /// Feeds `frames`, `interval` seconds apart, and returns the indices of those that tapped.
    private func taps(
        _ frames: [TouchFrame], interval: Double = 0.1, on dispatcher: GestureDispatcher? = nil
    ) -> [Int] {
        let dispatcher = dispatcher ?? makeDispatcher()
        let taps = Taps()
        var index = 0
        dispatcher.onHaptic = { _ in taps.frames.append(index) }
        for (i, frame) in frames.enumerated() {
            index = i
            dispatcher.handle(TouchFrame(timestamp: Double(i) * interval, touches: frame.touches))
        }
        return taps.frames
    }

    @Test func sidewaysSwipeTapsAtTheTriggerAndOnEachStep() {
        let frames = [
            frame(4),
            frame(4, x: 0.55),  // fading in
            frame(4, x: 0.61),  // past the trigger, on window 21
            frame(4, x: 0.62),
            frame(4, x: 0.49),  // window 20
            frame(4, x: 0.39),  // pushing past the start of the row
        ]
        #expect(taps(frames) == [2, 4])
    }

    @Test func tapsComeNoCloserThanTheMinimumInterval() {
        let frames = [
            frame(4), frame(4, x: 0.61), frame(4, x: 0.49), frame(4, x: 0.39), frame(4, x: 0.39), frame(4, x: 0.5),
        ]
        // 10 ms apart: the trigger taps and the step to 20 right after does not; the step back
        // to 21, 40 ms after the trigger, does.
        #expect(taps(frames, interval: 0.01) == [1, 5])
    }

    @Test func swipingUpTapsOnceAsTheRowIsFullyShown() {
        let frames = [
            frame(4),
            frame(4, y: 0.6),  // fading in, on the row
            frame(4, y: 0.72),  // fully shown
            frame(4, y: 0.91),
            frame(4, x: 0.39, y: 0.91),  // workspace 1
        ]
        #expect(taps(frames) == [2, 4])
    }

    @Test func raisingIntoTheRowAndBackTapsAtEachLevelAndStep() {
        let frames = [
            frame(4),
            frame(4, x: 0.61),  // fully shown, on the windows
            frame(4, x: 0.61, y: 0.71),  // the row opens
            frame(4, x: 0.5, y: 0.71),  // workspace 1
            frame(4, x: 0.5, y: 0.68),  // down into its windows
        ]
        #expect(taps(frames) == [1, 2, 3, 4])
    }

    @Test func droppingFromASwipeUpIntoTheWindowsAndBackTaps() {
        let frames = [frame(4), frame(4, y: 0.72), frame(4, y: 0.69), frame(4, y: 0.72)]
        #expect(taps(frames) == [1, 2, 3])
    }

    @Test func fadingOutAndBackDoesNotTapAgain() {
        let frames = [
            frame(4),
            frame(4, y: 0.72),  // fully shown, on the row
            frame(4, y: 0.69),  // down into the windows
            frame(4, y: 0.45),  // fading out
            frame(4, y: 0.69),  // shown again, on the windows
        ]
        #expect(taps(frames) == [1, 2])
    }

    @Test func aRefreshMovingTheOutlineDoesNotTap() {
        let dispatcher = makeDispatcher()
        let updates = Updates()
        dispatcher.onIndicatorUpdate = { updates.values.append($0) }
        let taps = Taps()
        dispatcher.onHaptic = { _ in taps.frames.append(0) }
        dispatcher.handle(TouchFrame(timestamp: 0, touches: frame(4).touches))
        dispatcher.handle(TouchFrame(timestamp: 0.1, touches: frame(4, x: 0.61).touches))
        #expect(taps.frames.count == 1)
        var workspaces = Self.workspaces
        workspaces[1].focusedWindow = 20
        dispatcher.workspaces = workspaces
        dispatcher.handle(TouchFrame(timestamp: 0.2, touches: frame(4, x: 0.61).touches))
        guard case .show(_, _, let level, _, _) = updates.values.last else {
            Issue.record("Overlay not shown")
            return
        }
        #expect(level == .windows(selected: 20))
        #expect(taps.frames.count == 1)
    }

    @Test func eachGestureTapsAfresh() {
        let swipe = [frame(4), frame(4, x: 0.61), frame(0)]
        #expect(taps(swipe + swipe) == [1, 4])
    }

    @Test func turnedOffNothingTaps() {
        var settings = Settings()
        settings.hapticFeedback = false
        let frames = [frame(4), frame(4, y: 0.72), frame(4, y: 0.91), frame(4, x: 0.39, y: 0.91)]
        #expect(taps(frames, on: makeDispatcher(settings)).isEmpty)
    }

    @Test func carryingAWindowTapsAsTheRowOpensAndAtTheTrigger() {
        let anchor = Touch(id: 50, x: 0.5, y: 0.1)
        let dispatcher = makeDispatcher()
        dispatcher.carryWindow = { 21 }
        dispatcher.handle(TouchFrame(touches: [anchor]))
        dispatcher.clickBegan()
        let frames = [frame(4), frame(4, x: 0.56), frame(4, x: 0.61)].map {
            TouchFrame(touches: $0.touches + [anchor])
        }
        #expect(taps(frames, on: dispatcher) == [1, 2])
    }

    private final class Updates {
        var values: [IndicatorUpdate] = []
    }
}
