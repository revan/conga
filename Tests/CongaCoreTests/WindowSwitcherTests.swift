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

@Suite struct WindowSwitcherTests {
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

    private func last(_ updates: Updates) -> (selected: String?, raise: Double, window: Int?)? {
        guard case .showWorkspaces(_, let selected, _, let raise, let window) = updates.values.last else { return nil }
        return (selected, raise, window)
    }

    /// Swipes up from the middle of the trackpad until the switcher is fully raised.
    private func swipeIntoSwitcher(_ dispatcher: GestureDispatcher) {
        for y in [0.3, 0.45, 0.6, 0.75] { dispatcher.handle(frame(4, y: y)) }
    }

    @Test func swipingUpFarEnoughOpensOnTheFocusedWindow() throws {
        let (dispatcher, _, updates) = makeDispatcher()
        dispatcher.handle(frame(4, y: 0.3))
        dispatcher.handle(frame(4, y: 0.45))
        #expect(last(updates)?.raise == 0)
        dispatcher.handle(frame(4, y: 0.6))
        let rising = try #require(last(updates))
        #expect(rising.selected == "2" && rising.raise > 0 && rising.raise < 1 && rising.window == nil)
        dispatcher.handle(frame(4, y: 0.75))
        let open = try #require(last(updates))
        #expect(open.selected == "2" && open.raise == 1 && open.window == 21)
    }

    @Test func seekingSidewaysSelectsWindowsAndReleasingFocusesOne() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoSwitcher(dispatcher)
        dispatcher.handle(frame(4, x: 0.39, y: 0.75))
        #expect(last(updates)?.window == 20)
        dispatcher.handle(frame(4, x: 0.2, y: 0.75))
        #expect(last(updates)?.window == 20)
        // Past the end drags the start along, so turning back takes effect at once.
        dispatcher.handle(frame(4, x: 0.31, y: 0.75))
        #expect(last(updates)?.window == 21)
        dispatcher.handle(frame(0))
        #expect(updates.values.last == .hide)
        #expect(runner.commands == [WorkspaceOverview.focusWindowCommand(21)])
    }

    @Test func untrackedWindowsAreFocusedByTheApp() {
        let (dispatcher, runner, _) = makeDispatcher()
        var focused: [Int] = []
        dispatcher.focusUntrackedWindow = { focused.append($0.id) }
        swipeIntoSwitcher(dispatcher)
        dispatcher.handle(frame(4, x: 0.61, y: 0.75))
        dispatcher.handle(frame(0))
        #expect(focused == [22])
        #expect(runner.commands.isEmpty)
    }

    @Test func naturalScrollReversesWindowSeeking() {
        let (dispatcher, _, updates) = makeDispatcher()
        dispatcher.settings.naturalScroll = true
        swipeIntoSwitcher(dispatcher)
        dispatcher.handle(frame(4, x: 0.61, y: 0.75))
        #expect(last(updates)?.window == 20)
    }

    @Test func seekingSidewaysWhileRisingSwitchesWorkspaceAndKeepsTheRaise() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for x in [0.5, 0.6, 0.71] { dispatcher.handle(frame(4, x: x)) }
        #expect(last(updates)?.selected == "3")
        dispatcher.handle(frame(4, x: 0.71, y: 0.6))
        let raise = try? #require(last(updates)?.raise)
        #expect(raise ?? 0 > 0 && raise ?? 1 < 1)
        dispatcher.handle(frame(4, x: 0.82, y: 0.6))
        #expect(last(updates)?.selected == "4" && last(updates)?.raise == raise)
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "4")])
    }

    @Test func closingTheSwitcherSeeksOnFromTheRaisedWorkspace() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoSwitcher(dispatcher)
        // Among the windows, then lowered out of the switcher.
        dispatcher.handle(frame(4, x: 0.2, y: 0.75))
        dispatcher.handle(frame(4, x: 0.2, y: 0.6))
        #expect(last(updates)?.window == nil && last(updates)?.selected == "2")
        dispatcher.handle(frame(4, x: 0.31, y: 0.6))
        #expect(last(updates)?.selected == "3")
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "3")])
    }

    @Test func anotherWorkspaceOpensOnItsFirstWindow() {
        let (dispatcher, _, updates) = makeDispatcher()
        for x in [0.5, 0.4, 0.29] { dispatcher.handle(frame(4, x: x)) }
        dispatcher.handle(frame(4, x: 0.29, y: 0.71))
        #expect(last(updates)?.selected == "1" && last(updates)?.window == 10)
    }

    @Test func swipingDownClosesTheSwitcherOnlyPastTheExitRaise() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for x in [0.5, 0.4, 0.29] { dispatcher.handle(frame(4, x: x)) }
        dispatcher.handle(frame(4, x: 0.29, y: 0.71))
        // Lowered to 0.19 of vertical travel, just under fully raised: still open.
        dispatcher.handle(frame(4, x: 0.29, y: 0.69))
        #expect(last(updates)?.window == 10)
        dispatcher.handle(frame(4, x: 0.29, y: 0.68))
        #expect(last(updates)?.selected == "1" && last(updates)?.window == nil)
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "1")])
    }

    @Test func releasingWhileRisingSwitchesWorkspace() {
        let (dispatcher, runner, _) = makeDispatcher()
        for x in [0.5, 0.6, 0.71] { dispatcher.handle(frame(4, x: x)) }
        dispatcher.handle(frame(4, x: 0.71, y: 0.6))
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "3")])
    }

    @Test func anEmptyWorkspaceRaisesWithNoWindowAndReleasingSwitches() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for x in [0.5, 0.6, 0.81] { dispatcher.handle(frame(4, x: x)) }
        dispatcher.handle(frame(4, x: 0.81, y: 0.71))
        #expect(last(updates)?.selected == "4" && last(updates)?.raise == 1 && last(updates)?.window == nil)
        dispatcher.handle(frame(4, x: 0.95, y: 0.71))
        #expect(last(updates)?.selected == "4")
        dispatcher.handle(frame(0))
        #expect(runner.commands == [WorkspaceOverview.switchCommand(to: "4")])
    }

    @Test func fullyRaisedOnAnEmptyWorkspaceSeeksWorkspacesAndOpensOnArrival() {
        let (dispatcher, _, updates) = makeDispatcher()
        for x in [0.5, 0.6, 0.81] { dispatcher.handle(frame(4, x: x)) }
        dispatcher.handle(frame(4, x: 0.81, y: 0.71))
        #expect(last(updates)?.selected == "4" && last(updates)?.raise == 1 && last(updates)?.window == nil)
        // Back to 3, which has a window: the switcher opens on it.
        dispatcher.handle(frame(4, x: 0.7, y: 0.71))
        #expect(last(updates)?.selected == "3" && last(updates)?.window == 30)
        dispatcher.handle(frame(4, x: 0.5, y: 0.71))
        #expect(last(updates)?.selected == "3" && last(updates)?.window == 30)
    }

    @Test func cancellingForgetsTheSwitcher() {
        let (dispatcher, runner, updates) = makeDispatcher()
        swipeIntoSwitcher(dispatcher)
        dispatcher.handle(frame(4, y: 0.25))
        dispatcher.handle(frame(0))
        #expect(updates.values.last == .hide)
        #expect(runner.commands.isEmpty)
        for x in [0.5, 0.6, 0.71] { dispatcher.handle(frame(4, x: x)) }
        #expect(last(updates)?.selected == "3" && last(updates)?.window == nil)
    }
}

@Suite struct WindowSwitcherDataTests {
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

    @Test func switcherFramesShareAHeightAndCentre() {
        let frames = WorkspaceOverviewLayout.switcherFrames(
            sizes: [CGSize(width: 200, height: 100), CGSize(width: 100, height: 100)],
            centerX: 500, bottom: 300, height: 100, minX: 0, width: 1000, spacing: 10
        )
        #expect(
            frames == [
                CGRect(x: 345, y: 300, width: 200, height: 100), CGRect(x: 555, y: 300, width: 100, height: 100),
            ])
    }

    @Test func switcherFramesShrinkToFitAndStayOnScreen() {
        let shrunk = WorkspaceOverviewLayout.switcherFrames(
            sizes: Array(repeating: CGSize(width: 100, height: 100), count: 4),
            centerX: 200, bottom: 0, height: 100, minX: 0, width: 220, spacing: 20
        )
        #expect(shrunk.map(\.width) == Array(repeating: 40, count: 4))
        #expect(shrunk.first?.minX == 0 && shrunk.last?.maxX == 220)

        let moved = WorkspaceOverviewLayout.switcherFrames(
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
