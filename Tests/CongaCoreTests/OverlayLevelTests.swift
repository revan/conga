import CoreGraphics
import Foundation
import Testing

@testable import CongaCore

private final class RecordingRunner: CommandRunning {
    var commands: [String] = []
    func run(_ command: String) { commands.append(command) }
}

private func window(_ id: Int, tracked: Bool = true) -> WorkspaceWindow {
    WorkspaceWindow(id: id, appName: "App", title: "\(id)", isTracked: tracked)
}

@Suite struct OverlayLevelTests {
    private final class Updates {
        var values: [IndicatorUpdate] = []
    }

    /// Workspace 2 is focused, with window 21 focused on it; 4 is empty.
    private static let workspaces = [
        Workspace(name: "1", isFocused: false, windows: [window(10), window(11)]),
        Workspace(
            name: "2", isFocused: true, windows: [window(20), window(21), window(22, tracked: false)], focusedWindow: 21
        ),
        Workspace(name: "3", isFocused: false, windows: [window(30)]),
        Workspace(name: "4", isFocused: false, windows: []),
    ]

    private func makeDispatcher() -> (GestureDispatcher, RecordingRunner, Updates) {
        let runner = RecordingRunner()
        let dispatcher = GestureDispatcher(settings: Settings(), runner: runner)
        dispatcher.workspaces = Self.workspaces
        let updates = Updates()
        dispatcher.onIndicatorUpdate = { updates.values.append($0) }
        return (dispatcher, runner, updates)
    }

    private func last(_ updates: Updates) -> (workspace: String?, level: OverlayLevel, raise: Double)? {
        guard case .show(_, let workspace, let level, let raise, _) = updates.values.last else { return nil }
        return (workspace, level, raise)
    }

    /// Swipes up from the middle of the trackpad, which opens the workspace row.
    private func swipeIntoRow(_ dispatcher: GestureDispatcher) {
        for f in [frame(4), frame(4, y: 0.72), frame(4, y: 0.91)] { dispatcher.handle(f) }
    }

    /// Swipes sideways onto the windows, then up until the workspace row is open, with the
    /// fingers at an offset of 0.01.
    private func raiseIntoRow(_ dispatcher: GestureDispatcher) {
        for f in [frame(4), frame(4, x: 0.61), frame(4, x: 0.61, y: 0.71)] { dispatcher.handle(f) }
    }

    /// Raises the row, outlines workspace 1, and lowers the swipe back into its windows.
    private func dropIntoOne(_ dispatcher: GestureDispatcher) {
        raiseIntoRow(dispatcher)
        for f in [frame(4, x: 0.5, y: 0.71), frame(4, x: 0.5, y: 0.68)] { dispatcher.handle(f) }
    }

    @Test func swipingUpOpensOnTheFocusedWorkspaceInTheRow() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for f in [frame(4), frame(4, y: 0.6)] { dispatcher.handle(f) }
        guard case .show(let progress, "2", .workspaces, 1, nil) = updates.values.last else {
            Issue.record("Not fading in on the row: \(String(describing: updates.values.last))")
            return
        }
        #expect(abs(progress - 1.0 / 3) < 1e-9)
        dispatcher.handle(frame(4, y: 0.72))
        #expect(updates.values.last == .show(progress: 1, workspace: "2", level: .workspaces, raise: 1))
        dispatcher.handle(frame(0))
        // Still on the focused workspace.
        #expect(runner.commands.isEmpty)
    }

    @Test func seekingSidewaysSelectsWindowsAndReleasingFocusesOne() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.61)] { dispatcher.handle(f) }
        #expect(last(updates)?.level == .windows(selected: 21))
        dispatcher.handle(frame(4, x: 0.49))
        #expect(last(updates)?.level == .windows(selected: 20))
        dispatcher.handle(frame(0))
        #expect(updates.values.last == .hide)
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(20)])
    }

    @Test func releasingBackOnTheStartingWindowRunsNothing() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.6), frame(4, x: 0.71), frame(4, x: 0.6)] { dispatcher.handle(f) }
        #expect(last(updates)?.level == .windows(selected: 21))
        dispatcher.handle(frame(0))
        #expect(runner.commands.isEmpty)
    }

    @Test func untrackedWindowsAreFocusedByTheApp() {
        let (dispatcher, runner, _) = makeDispatcher()
        var focused: [Int] = []
        dispatcher.focusUntrackedWindow = { focused.append($0.id) }
        for f in [frame(4), frame(4, x: 0.6), frame(4, x: 0.71), frame(0)] { dispatcher.handle(f) }
        #expect(focused == [22])
        #expect(runner.commands.isEmpty)
    }

    @Test func naturalScrollReversesWindowSeeking() {
        let (dispatcher, _, updates) = makeDispatcher()
        dispatcher.settings.naturalScroll = true
        for f in [frame(4), frame(4, x: 0.6), frame(4, x: 0.71)] { dispatcher.handle(f) }
        #expect(last(updates)?.level == .windows(selected: 20))
    }

    @Test func swipingDownAfterASwipeUpDropsIntoTheWindows() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoRow(dispatcher)
        dispatcher.handle(frame(4, y: 0.88))
        #expect(last(updates)?.workspace == "2" && last(updates)?.level == .windows(selected: 21))
        #expect(abs((last(updates)?.raise ?? 0) - 0.8) < 1e-9)
        dispatcher.handle(frame(0))
        // On the focused window, where it started.
        #expect(runner.commands.isEmpty)
    }

    @Test func swipingDownAfterSeekingTheRowDropsIntoThatWorkspace() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoRow(dispatcher)
        for f in [frame(4, x: 0.61, y: 0.91), frame(4, x: 0.61, y: 0.88)] { dispatcher.handle(f) }
        #expect(last(updates)?.workspace == "3" && last(updates)?.level == .windows(selected: 30))
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(30)])
    }

    @Test func swipingOnUpOpensTheRowOnTheShownWorkspace() throws {
        let (dispatcher, _, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.61), frame(4, x: 0.61, y: 0.6)] { dispatcher.handle(f) }
        let rising = try #require(last(updates))
        #expect(rising.level == .windows(selected: 21) && rising.raise > 0 && rising.raise < 1)
        dispatcher.handle(frame(4, x: 0.61, y: 0.71))
        #expect(updates.values.last == .show(progress: 1, workspace: "2", level: .workspaces, raise: 1))
    }

    @Test func seekingWindowsWhileRisingKeepsTheRaise() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.61), frame(4, x: 0.61, y: 0.6)] { dispatcher.handle(f) }
        let raise = last(updates)?.raise
        dispatcher.handle(frame(4, x: 0.5, y: 0.6))
        #expect(last(updates)?.level == .windows(selected: 20) && last(updates)?.raise == raise)
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(20)])
    }

    @Test func seekingTheRowSwitchesWorkspace() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoRow(dispatcher)
        dispatcher.handle(frame(4, x: 0.61, y: 0.91))
        #expect(last(updates)?.workspace == "3" && last(updates)?.level == .workspaces)
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "3")])
    }

    @Test func theRowStaysOpenUntilTheExitRaise() {
        let (dispatcher, _, updates) = makeDispatcher()
        raiseIntoRow(dispatcher)
        dispatcher.handle(frame(4, x: 0.5, y: 0.71))
        // Lowered to just under fully raised: still open.
        dispatcher.handle(frame(4, x: 0.5, y: 0.69))
        #expect(last(updates)?.workspace == "1" && last(updates)?.level == .workspaces)
        dispatcher.handle(frame(4, x: 0.5, y: 0.68))
        #expect(last(updates)?.workspace == "1" && last(updates)?.level == .windows(selected: 10))
    }

    @Test func droppingIntoAnotherWorkspaceFocusesItsWindowEvenUnmoved() {
        let (dispatcher, runner, _) = makeDispatcher()
        dropIntoOne(dispatcher)
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(10)])
    }

    @Test func seekingAfterDroppingCountsFromThere() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dropIntoOne(dispatcher)
        dispatcher.handle(frame(4, x: 0.61, y: 0.68))
        #expect(last(updates)?.level == .windows(selected: 11))
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(11)])
    }

    @Test func swipingUpAgainSeeksTheRowFromTheShownWorkspace() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dropIntoOne(dispatcher)
        dispatcher.handle(frame(4, x: 0.5, y: 0.71))
        #expect(last(updates)?.workspace == "1" && last(updates)?.level == .workspaces)
        dispatcher.handle(frame(4, x: 0.61, y: 0.71))
        #expect(last(updates)?.workspace == "2")
        dispatcher.handle(frame(0))
        #expect(runner.commands.isEmpty)
    }

    @Test func droppingIntoAnEmptyWorkspaceAndReleasingSwitchesToIt() {
        let (dispatcher, runner, updates) = makeDispatcher()
        raiseIntoRow(dispatcher)
        for f in [frame(4, x: 0.83, y: 0.71), frame(4, x: 0.83, y: 0.6)] { dispatcher.handle(f) }
        #expect(last(updates)?.workspace == "4" && last(updates)?.level == .windows(selected: nil))
        dispatcher.handle(frame(4, x: 0.95, y: 0.6))
        #expect(last(updates)?.workspace == "4")
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "4")])
    }

    @Test func aRefreshBeforeTheOutlineMovesFollowsTheFocusedWindow() {
        let (dispatcher, _, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.61)] { dispatcher.handle(f) }
        var workspaces = Self.workspaces
        workspaces[1].focusedWindow = 20
        dispatcher.workspaces = workspaces
        dispatcher.handle(frame(4, x: 0.61))
        #expect(last(updates)?.level == .windows(selected: 20))
    }

    @Test func onceMovedARefreshKeepsTheOutlinedWindow() {
        let (dispatcher, _, updates) = makeDispatcher()
        for f in [frame(4), frame(4, x: 0.61), frame(4, x: 0.49)] { dispatcher.handle(f) }
        var workspaces = Self.workspaces
        workspaces[1].windows.insert(window(19), at: 0)
        workspaces[1].focusedWindow = 22
        dispatcher.workspaces = workspaces
        dispatcher.handle(frame(4, x: 0.49))
        #expect(last(updates)?.level == .windows(selected: 20))
    }

    @Test func anUnknownFocusSeeksFromWhenItArrives() {
        let (dispatcher, _, updates) = makeDispatcher()
        dispatcher.workspaces = []
        for f in [frame(4), frame(4, x: 0.6), frame(4, x: 0.71)] { dispatcher.handle(f) }
        #expect(updates.values.last == .show(progress: 1, workspace: nil, level: .windows(selected: nil)))
        dispatcher.workspaces = Self.workspaces
        dispatcher.handle(frame(4, x: 0.71))
        #expect(last(updates)?.workspace == "2" && last(updates)?.level == .windows(selected: 21))
        dispatcher.handle(frame(4, x: 0.82))
        #expect(last(updates)?.level == .windows(selected: 22))
    }

    @Test func cancellingForgetsTheLevel() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoRow(dispatcher)
        for f in [frame(4, x: 0.39, y: 0.91), frame(4, x: 0.39, y: 0.3), frame(0)] { dispatcher.handle(f) }
        #expect(updates.values.last == .hide)
        #expect(runner.commands.isEmpty)
        for f in [frame(4), frame(4, x: 0.6)] { dispatcher.handle(f) }
        #expect(last(updates)?.workspace == "2" && last(updates)?.level == .windows(selected: 21))
    }
}

@Suite struct OverlayDataTests {
    @Test func startingWindowIsTheFocusedOneOrTheFirst() {
        #expect(
            Workspace(name: "1", isFocused: true, windows: [window(1), window(2)], focusedWindow: 2).startingWindow == 1
        )
        #expect(Workspace(name: "1", isFocused: false, windows: [window(1), window(2)]).startingWindow == 0)
        #expect(Workspace(name: "1", isFocused: true, windows: [], focusedWindow: 2).startingWindow == nil)
    }

    @Test func focusedWindowIsMarkedOnItsWorkspace() {
        let workspaces = [
            Workspace(name: "1", isFocused: false, windows: [window(1)]),
            Workspace(name: "2", isFocused: true, windows: [window(2)]),
        ]
        let marked = WorkspaceOverview.markFocusedWindow(WorkspaceOverview.focusedWindow(in: "2\n"), in: workspaces)
        #expect(marked.map(\.focusedWindow) == [nil, 2])
        #expect(WorkspaceOverview.focusedWindow(in: "") == nil)
    }

    @Test func refocusKeepsTheFocusedWindow() {
        let workspaces = [
            Workspace(name: "1", isFocused: false, windows: [window(1)]),
            Workspace(name: "2", isFocused: true, windows: [window(2)], focusedWindow: 2),
        ]
        #expect(WorkspaceOverview.refocus(workspaces, on: "1").map(\.focusedWindow) == [nil, 2])
    }

    @Test func visibleWorkspacesAreKeyedByScreen() {
        let screens = WorkspaceOverview.screens(
            inJSON: Data(
                """
                [{"monitor-id": 1, "monitor-appkit-nsscreen-screens-id": 2},
                 {"monitor-id": 2, "monitor-appkit-nsscreen-screens-id": 1}]
                """.utf8))
        #expect(screens == [1: 2, 2: 1])
        let visible = WorkspaceOverview.visibleWorkspaces("3\n7\nB\n", monitors: ["3": 1, "7": 2], screens: screens)
        #expect(visible == [2: "3", 1: "7"])
    }

    @Test func untrackedWindowsJoinTheWorkspaceShownOnTheirScreen() {
        let workspaces = [
            Workspace(name: "1", isFocused: true, windows: [window(1)]),
            Workspace(name: "2", isFocused: false, windows: [window(2)]),
        ]
        let result = WorkspaceOverview.adding(
            untracked: [(window(1), 1), (window(5), 1), (window(6), 2), (window(7), nil), (window(8), 3)],
            to: workspaces,
            visible: [1: "1", 2: "2", 3: "B"]
        )
        #expect(result[0].windows.map(\.id) == [1, 5])
        #expect(result[0].windows.map(\.isTracked) == [true, false])
        #expect(result[1].windows.map(\.id) == [2, 6])
    }

    @Test func previewFramesShareAHeightAndCentre() {
        let frames = WorkspaceOverviewLayout.previewFrames(
            sizes: [CGSize(width: 200, height: 100), CGSize(width: 100, height: 100)],
            centerX: 500, bottom: 300, height: 100, minX: 0, width: 1000, spacing: 10
        )
        #expect(
            frames == [
                CGRect(x: 345, y: 300, width: 200, height: 100), CGRect(x: 555, y: 300, width: 100, height: 100),
            ])
    }

    @Test func previewFramesShrinkToFitAndStayOnScreen() {
        let shrunk = WorkspaceOverviewLayout.previewFrames(
            sizes: Array(repeating: CGSize(width: 100, height: 100), count: 4),
            centerX: 200, bottom: 0, height: 100, minX: 0, width: 220, spacing: 20
        )
        #expect(shrunk.map(\.width) == Array(repeating: 40, count: 4))
        #expect(shrunk.first?.minX == 0 && shrunk.last?.maxX == 220)

        let moved = WorkspaceOverviewLayout.previewFrames(
            sizes: [CGSize(width: 100, height: 100)], centerX: 20, bottom: 0, height: 100, minX: 0, width: 1000,
            spacing: 0
        )
        #expect(moved.first?.minX == 0)
    }

    @Test func rowSeekerStartingAtAnOffsetCountsOnlyLaterMovement() {
        var seeker = RowSeeker(startingAt: 0.35)
        #expect(seeker.select(offset: 0.35, count: 3, start: 1) == 1)
        #expect(seeker.select(offset: 0.46, count: 3, start: 1) == 2)
    }

    @Test func rowSeekerToleratesAStartPastTheEnd() {
        var seeker = RowSeeker()
        #expect(seeker.select(offset: 0, count: 2, start: 5) == 1)
        #expect(seeker.select(offset: -0.1, count: 2, start: 5) == 0)
    }
}
