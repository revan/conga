/// Which of the overlay's two levels the outline is on.
public enum OverlayLevel: Equatable, Sendable {
    /// The window previews along the bottom, with the window `selected` outlined, if any.
    case windows(selected: Int?)
    /// The row of workspaces above them, with the workspace whose windows are shown outlined.
    case workspaces
}

public enum IndicatorUpdate: Equatable, Sendable {
    /// Show the overlay. `workspace` names the workspace whose windows are previewed along the
    /// bottom, which is the one outlined once the row is open. `raise` is how far the swipe
    /// has gone on up towards the workspace row, from 0 to 1. `carrying` is the ID of the window
    /// being carried to another workspace, if any.
    case show(progress: Double, workspace: String?, level: OverlayLevel, raise: Double = 0, carrying: Int? = nil)
    case hide
}

/// Feeds touch frames through a recognizer per trackpad and reports what the overlay should
/// display. It has two levels: previews of one workspace's windows along the bottom, and a row
/// of workspaces above them.
///
/// A sideways swipe opens the windows level on the focused workspace, with its focused window
/// outlined, and sideways movement, in the direction `Settings.naturalScroll` says, outlines
/// its neighbours. Swiping on up opens the workspace row, outlining the workspace whose
/// windows were shown; sideways movement then seeks workspaces, and the previews below follow
/// the outline. Swiping back down until the raise falls below `rowExitRaise` drops the outline
/// into the outlined workspace's windows. A swipe up opens onto the row directly, on the
/// focused workspace, with the windows below fading in at the same time; once it is fully
/// shown, swiping down drops into the windows the same way.
///
/// Releasing on the windows level focuses the outlined window, unless it is the one the
/// outline started on in the focused workspace, when nothing runs; on an empty workspace it
/// switches to the workspace. Releasing on the row switches to the outlined workspace.
///
/// A swipe made while a click is held on a window carries that window instead, on the row
/// alone. The touch that clicked is left out, so four more fingers make the swipe. Lifting them
/// leaves the overlay open, and four fingers put down again seek on from the selection.
/// Releasing the click moves the window to the selected workspace; releasing it while the
/// fingers are still down leaves the window where it is.
public final class GestureDispatcher {
    /// How far the raise has to fall, once the workspace row is open, to drop back to the
    /// windows. Below 1, so that jitter at the top does not switch back and forth.
    public static let rowExitRaise = 0.9
    /// The shortest time, in seconds, between two taps on one trackpad. An accelerated swipe
    /// can step every frame, and a tap every frame feels like a buzz.
    public static let minimumTapInterval = 0.03

    public var settings: Settings

    /// The workspaces the overlay chooses between, in the order they are displayed. Whoever
    /// shows them keeps this up to date.
    public var workspaces: [Workspace] = []

    public var onIndicatorUpdate: ((IndicatorUpdate) -> Void)?

    /// Asked to tap the trackpad with this device identifier, while fingers are on it: when the
    /// overlay is first fully shown, when the fingers move the outline to another window or
    /// workspace, and when the outline moves between the windows and the workspace row. Never
    /// with `Settings.hapticFeedback` off.
    public var onHaptic: ((Int) -> Void)?

    /// Asked once per held click, when four more fingers come down: the ID of the window to
    /// carry, or nil to treat the swipe as an ordinary one. Whoever answers neutralises the click.
    public var carryWindow: (() -> Int?)?

    /// Asked to focus a window AeroSpace does not manage, which its CLI cannot focus.
    public var focusUntrackedWindow: ((WorkspaceWindow) -> Void)?

    private enum Click {
        /// The button is down; nobody has asked about carrying yet.
        case held
        /// Four fingers came down while it was held, and this window, if any, is carried.
        case decided(window: Int?)
    }

    private struct Carry {
        var device: Int
        var window: Int
        /// The four fingers have lifted; the overlay waits for them or the click.
        var fingersLifted = false
    }

    /// The windows level, on the workspace named `workspace`: nil until the focused one is
    /// known. `start` is the ID of the window the outline started on, once fixed; until the
    /// fingers move it the workspace's `startingWindow`, as the latest list says.
    private struct Windows {
        var workspace: String?
        var start: Int?
        var seeker: RowSeeker
    }

    private enum Level {
        case windows(Windows)
        case workspaces(WorkspaceSeeker)
    }

    /// What the outline is on.
    private enum Outline: Equatable {
        case window(Int?)
        case workspace(String?)

        var isRow: Bool {
            if case .workspace = self { true } else { false }
        }
    }

    /// What a frame showed, to tell from the next whether to tap.
    private struct Shown {
        var outline: Outline
        /// How many steps the fingers have moved the outline on this level; nil for none to take.
        var steps: Int?
        /// The overlay has been fully shown during this gesture.
        var hasBeenFull: Bool
    }

    /// What `seek` arrived at: the workspace whose windows are shown, the level, and how far
    /// the fingers have moved the outline on it.
    private struct Seek {
        var workspace: String?
        var level: OverlayLevel
        var steps: Int?
    }

    private let runner: any CommandRunning
    private var recognizers: [Int: GestureRecognizer] = [:]
    private var levels: [Int: Level] = [:]
    /// Each trackpad's latest frame, as it came.
    private var lastFrames: [Int: TouchFrame] = [:]
    /// The touches that were down on each trackpad when the click began, left out of its frames
    /// until they lift.
    private var anchors: [Int: Set<Int>] = [:]
    private var click: Click?
    private var carry: Carry?
    private var shown: [Int: Shown] = [:]
    /// When each trackpad was last tapped, in frame timestamps.
    private var lastTaps: [Int: Double] = [:]

    public init(settings: Settings, runner: any CommandRunning) {
        self.settings = settings
        self.runner = runner
    }

    public func handle(_ frame: TouchFrame, device: Int = 0) {
        lastFrames[device] = frame
        var frame = frame
        if let held = anchors[device] {
            let down = held.intersection(frame.touches.map(\.id))
            anchors[device] = down.isEmpty ? nil : down
            frame.touches.removeAll { down.contains($0.id) }
        }
        if case .held = click, frame.touches.filter({ !$0.isPalm }).count >= GestureRecognizer.fingerCount {
            click = .decided(window: carryWindow?())
        }

        let event = recognizers[device, default: GestureRecognizer()].handle(frame, thresholds: settings.thresholds)
        switch event {
        case .peek(let fraction, let offset, let raise):
            if carry == nil, case .decided(let window?) = click {
                carry = Carry(device: device, window: window)
            }
            if carry?.device == device { carry?.fingersLifted = false }
            let carrying = carry?.device == device ? carry?.window : nil
            // A carried window goes to a workspace, not a window: the row is all there is.
            let raise = carry == nil ? raise : 1
            let offset = settings.naturalScroll ? -offset : offset
            let result = seek(
                device: device, offset: offset, timestamp: frame.timestamp, raise: raise, carrying: carrying != nil)
            onIndicatorUpdate?(
                .show(
                    progress: fraction, workspace: result.workspace, level: result.level, raise: raise,
                    carrying: carrying))
            show(result, fraction: fraction, device: device, timestamp: frame.timestamp, carrying: carrying != nil)
        case .peekReleased:
            if carry?.device == device {
                // The overlay stays up until the click is released.
                carry?.fingersLifted = true
                if case .workspaces(var seeker) = levels[device] {
                    seeker.resume()
                    levels[device] = .workspaces(seeker)
                }
                recognizers[device]?.startsSeeking = true
                return
            }
            onIndicatorUpdate?(.hide)
            shown[device] = nil
            release(levels.removeValue(forKey: device))
        case .cancelled:
            if carry?.device == device { carry = nil }
            levels[device] = nil
            shown[device] = nil
            onIndicatorUpdate?(.hide)
        case nil:
            break
        }
    }

    /// Moves the outline for fingers at `offset` with the swipe raised to `raise`, opening or
    /// leaving the workspace row as it passes, and returns the workspace shown and the level.
    private func seek(
        device: Int, offset: Double, timestamp: Double, raise: Double, carrying: Bool
    ) -> Seek {
        let acceleration = settings.workspaceAcceleration
        switch levels[device] {
        case .workspaces(var seeker):
            if carrying || raise >= Self.rowExitRaise {
                let selected = seeker.select(offset: offset, timestamp: timestamp, in: workspaces)
                levels[device] = .workspaces(seeker)
                return Seek(workspace: selected?.name, level: .workspaces, steps: seeker.steps(in: workspaces))
            }
            // Down into the outlined workspace's windows, seeking from here.
            let windows = Windows(
                workspace: seeker.selection(in: workspaces)?.name,
                seeker: RowSeeker(acceleration: acceleration, startingAt: offset, timestamp: timestamp))
            return seekWindows(windows, device: device, offset: offset, timestamp: timestamp)
        case .windows(let windows) where !carrying && raise < 1:
            return seekWindows(windows, device: device, offset: offset, timestamp: timestamp)
        case .windows(let windows):
            // Up into the row, from the workspace whose windows were shown.
            var seeker = WorkspaceSeeker(
                acceleration: acceleration, from: windows.workspace, startingAt: offset, timestamp: timestamp)
            let selected = seeker.select(offset: offset, timestamp: timestamp, in: workspaces)
            levels[device] = .workspaces(seeker)
            return Seek(workspace: selected?.name, level: .workspaces, steps: seeker.steps(in: workspaces))
        case nil:
            if carrying {
                var seeker = WorkspaceSeeker(acceleration: acceleration)
                let selected = seeker.select(offset: offset, timestamp: timestamp, in: workspaces)
                levels[device] = .workspaces(seeker)
                return Seek(workspace: selected?.name, level: .workspaces, steps: seeker.steps(in: workspaces))
            }
            // On the windows, or straight through them if the first frame is already raised.
            levels[device] = .windows(
                Windows(
                    workspace: nil,
                    seeker: RowSeeker(acceleration: acceleration, startingAt: offset, timestamp: timestamp)))
            return seek(device: device, offset: offset, timestamp: timestamp, raise: raise, carrying: carrying)
        }
    }

    /// Selects one of the windows level's windows for fingers at `offset`.
    private func seekWindows(
        _ windows: Windows, device: Int, offset: Double, timestamp: Double
    ) -> Seek {
        var windows = windows
        if windows.workspace == nil, let focused = workspaces.first(where: \.isFocused) {
            // The focused workspace has just become known: seek its windows from here.
            windows.workspace = focused.name
            windows.seeker = RowSeeker(
                acceleration: settings.workspaceAcceleration, startingAt: offset, timestamp: timestamp)
        }
        guard let workspace = windows.workspace.flatMap({ name in workspaces.first { $0.name == name } }) else {
            levels[device] = .windows(windows)
            return Seek(workspace: windows.workspace, level: .windows(selected: nil))
        }
        let start = startIndex(of: windows, in: workspace)
        let index = windows.seeker.select(
            offset: offset, timestamp: timestamp, count: workspace.windows.count, start: start)
        if windows.start == nil, let start, index != start {
            // Moving off it fixes where the outline started, so a refresh cannot move it.
            windows.start = workspace.windows[start].id
        }
        levels[device] = .windows(windows)
        return Seek(
            workspace: workspace.name, level: .windows(selected: index.map { workspace.windows[$0].id }),
            steps: windows.seeker.steps(count: workspace.windows.count, start: start))
    }

    /// Notes what a frame showed and taps if it differs from the last in a way the fingers
    /// should feel: the overlay fully shown for the first time, the outline moved by the
    /// fingers, or the outline gone between the windows and the row. A refresh moving the
    /// outline, or fingers pushing past the end of a row, does not tap. A swipe up, which
    /// opens onto the row, taps once, when fully shown; a carry taps as soon as the row opens.
    private func show(_ result: Seek, fraction: Double, device: Int, timestamp: Double, carrying: Bool) {
        let outline: Outline =
            switch result.level {
            case .windows(let selected): .window(selected)
            case .workspaces: .workspace(result.workspace)
            }
        let previous = shown[device]
        let current = Shown(
            outline: outline, steps: result.steps, hasBeenFull: (previous?.hasBeenFull ?? false) || fraction >= 1)
        shown[device] = current

        let taps: Bool
        if let previous {
            let moved =
                current.outline != previous.outline && current.steps != nil && previous.steps != nil
                && current.steps != previous.steps
            taps =
                current.hasBeenFull != previous.hasBeenFull || current.outline.isRow != previous.outline.isRow || moved
        } else {
            taps = current.hasBeenFull || (carrying && current.outline.isRow)
        }
        guard taps, settings.hapticFeedback else { return }
        if let last = lastTaps[device], timestamp - last < Self.minimumTapInterval { return }
        lastTaps[device] = timestamp
        onHaptic?(device)
    }

    /// The index the outline counts from among `workspace`'s windows: the window it started
    /// on, if fixed and still there, or else the workspace's starting window.
    private func startIndex(of windows: Windows, in workspace: Workspace) -> Int? {
        windows.start.flatMap { id in workspace.windows.firstIndex { $0.id == id } } ?? workspace.startingWindow
    }

    /// Acts on the level the fingers were released on, from the workspaces as they are now.
    private func release(_ level: Level?) {
        switch level {
        case .workspaces(let seeker):
            if let selected = seeker.selection(in: workspaces), !selected.isFocused {
                runner.run(WorkspaceOverview.switchCommand(to: selected.name))
            }
        case .windows(let windows):
            guard let workspace = windows.workspace.flatMap({ name in workspaces.first { $0.name == name } })
            else { return }
            let start = startIndex(of: windows, in: workspace)
            guard let index = windows.seeker.selection(count: workspace.windows.count, start: start) else {
                // No windows: the workspace itself is the choice.
                if !workspace.isFocused { runner.run(WorkspaceOverview.switchCommand(to: workspace.name)) }
                return
            }
            // Still on the window it started on, where it already is: nothing to do.
            if workspace.isFocused && index == start { return }
            focus(workspace.windows[index])
        case nil:
            break
        }
    }

    /// Brings `window` to the front, through AeroSpace if it manages it.
    private func focus(_ window: WorkspaceWindow) {
        if window.isTracked {
            runner.run(WorkspaceOverview.focusWindowCommand(window.id))
        } else {
            focusUntrackedWindow?(window)
        }
    }

    /// The left button went down. The touches down at the time are the clicking finger.
    public func clickBegan() {
        click = .held
        for (device, frame) in lastFrames {
            let down = Set(frame.touches.filter { !$0.isPalm }.map(\.id))
            anchors[device] = down.isEmpty ? nil : down
        }
    }

    /// The left button went up. A carried window whose fingers have lifted moves to the
    /// selected workspace, unless it is already there.
    public func clickEnded() {
        click = nil
        guard let carry else { return }
        self.carry = nil
        recognizers[carry.device]?.startsSeeking = false
        if carry.fingersLifted {
            if case .workspaces(let seeker) = levels[carry.device],
                let selected = seeker.selection(in: workspaces),
                !selected.windows.contains(where: { $0.id == carry.window })
            {
                runner.run(WorkspaceOverview.moveWindowCommand(carry.window, to: selected.name))
            }
        } else {
            recognizers[carry.device]?.end()
        }
        levels[carry.device] = nil
        shown[carry.device] = nil
        onIndicatorUpdate?(.hide)
    }
}
