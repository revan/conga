public enum IndicatorUpdate: Equatable, Sendable {
    /// Show the workspace overlay, with the workspace named `selected` outlined. `carrying` is
    /// the ID of the window being carried to another workspace, if any. `raise` is how far the
    /// selected workspace is raised into the window switcher, from 0 to 1; `selectedWindow`,
    /// the window outlined there, once it is fully raised.
    case showWorkspaces(
        progress: Double, selected: String?, carrying: Int? = nil, raise: Double = 0, selectedWindow: Int? = nil
    )
    case hide
}

/// Feeds touch frames through a recognizer per trackpad and reports what the workspace overlay
/// should display. The overlay selects the focused workspace to begin with, then its neighbours
/// as the fingers move sideways, in the direction `Settings.naturalScroll` says. Releasing
/// switches to the selection.
///
/// A swipe made while a click is held on a window carries that window instead. The touch that
/// clicked is left out, so four more fingers make the swipe. Lifting them leaves the overlay
/// open, and four fingers put down again seek on from the selection. Releasing the click moves
/// the window to the selected workspace; releasing it while the fingers are still down leaves
/// the window where it is.
///
/// Swiping on up while the overlay can seek raises the selected workspace into the window
/// switcher. While it rises, sideways movement still seeks workspaces. Once a workspace with
/// windows is fully raised, as soon as the outline reaches it, the outline moves to one of its windows, the focused one or else the first, sideways movement
/// selects among them instead, and releasing focuses the selected window. Swiping down until
/// the raise falls below `switcherExitRaise` returns to the workspaces, from the raised one.
public final class GestureDispatcher {
    /// How far the raise has to fall, once the window switcher is open, to close it. Below 1,
    /// so that jitter at the top does not switch back and forth.
    public static let switcherExitRaise = 0.9

    public var settings: Settings {
        didSet {
            if oldValue.isEnabled && !settings.isEnabled {
                recognizers.removeAll()
                seekers.removeAll()
                switchers.removeAll()
                carry = nil
                onIndicatorUpdate?(.hide)
            }
        }
    }

    /// The workspaces the overlay chooses between, in the order they are displayed. Whoever
    /// shows them keeps this up to date.
    public var workspaces: [Workspace] = []

    public var onIndicatorUpdate: ((IndicatorUpdate) -> Void)?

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

    /// The window switcher, open on the workspace named `workspace`.
    private struct Switcher {
        var workspace: String
        var start: Int?
        var seeker: RowSeeker
    }

    private let runner: any CommandRunning
    private var recognizers: [Int: GestureRecognizer] = [:]
    private var seekers: [Int: WorkspaceSeeker] = [:]
    private var switchers: [Int: Switcher] = [:]
    /// Each trackpad's latest frame, as it came.
    private var lastFrames: [Int: TouchFrame] = [:]
    /// The touches that were down on each trackpad when the click began, left out of its frames
    /// until they lift.
    private var anchors: [Int: Set<Int>] = [:]
    private var click: Click?
    private var carry: Carry?

    public init(settings: Settings, runner: any CommandRunning) {
        self.settings = settings
        self.runner = runner
    }

    public func handle(_ frame: TouchFrame, device: Int = 0) {
        guard settings.isEnabled else { return }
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
            // A carried window goes to a workspace, not a window.
            let raise = carry == nil ? raise : 0
            let offset = settings.naturalScroll ? -offset : offset
            let carrying = carry?.device == device ? carry?.window : nil
            if let switched = seekInSwitcher(device: device, offset: offset, timestamp: frame.timestamp, raise: raise) {
                onIndicatorUpdate?(.showWorkspaces(
                    progress: fraction, selected: switched.workspace, raise: raise, selectedWindow: switched.window
                ))
                return
            }
            var seeker = seekers[device] ?? WorkspaceSeeker(acceleration: settings.workspaceAcceleration)
            _ = seeker.select(offset: offset, timestamp: frame.timestamp, in: workspaces)
            seekers[device] = seeker
            let selected = seeker.selection(in: workspaces)
            // An empty workspace has no windows to switch between: it stays a workspace to seek past.
            if raise >= 1, let selected, !selected.windows.isEmpty {
                switchers[device] = Switcher(
                    workspace: selected.name,
                    start: selected.startingWindow,
                    seeker: RowSeeker(acceleration: settings.workspaceAcceleration, startingAt: offset, timestamp: frame.timestamp)
                )
                let window = selected.startingWindow.map { selected.windows[$0].id }
                onIndicatorUpdate?(.showWorkspaces(progress: fraction, selected: selected.name, raise: raise, selectedWindow: window))
                return
            }
            onIndicatorUpdate?(.showWorkspaces(progress: fraction, selected: selected?.name, carrying: carrying, raise: raise))
        case .peekReleased:
            if carry?.device == device {
                // The overlay stays up until the click is released.
                carry?.fingersLifted = true
                seekers[device]?.resume()
                recognizers[device]?.startsSeeking = true
                return
            }
            onIndicatorUpdate?(.hide)
            if let switcher = switchers.removeValue(forKey: device),
               let workspace = workspaces.first(where: { $0.name == switcher.workspace }),
               let index = switcher.seeker.selection(count: workspace.windows.count, start: switcher.start)
            {
                focus(workspace.windows[index])
            } else if let selected = seekers[device]?.selection(in: workspaces), !selected.isFocused {
                // The selection as last shown, from the workspaces as they are now.
                runner.run(WorkspaceOverview.switchCommand(to: selected.name))
            }
            seekers[device] = nil
        case .cancelled:
            if carry?.device == device { carry = nil }
            seekers[device] = nil
            switchers[device] = nil
            onIndicatorUpdate?(.hide)
        case nil:
            break
        }
    }

    /// While the window switcher is open on `device` and stays open at `raise`, selects a
    /// window for `offset` and returns the raised workspace and the selected window, if any.
    /// Otherwise closes it and returns nil.
    private func seekInSwitcher(
        device: Int, offset: Double, timestamp: Double, raise: Double
    ) -> (workspace: String, window: Int?)? {
        guard var switcher = switchers[device], raise >= Self.switcherExitRaise,
              let workspace = workspaces.first(where: { $0.name == switcher.workspace })
        else {
            if switchers.removeValue(forKey: device) != nil {
                // Seek on from the raised workspace, not by the travel spent among its windows.
                seekers[device]?.resume()
            }
            return nil
        }
        let index = switcher.seeker.select(
            offset: offset, timestamp: timestamp, count: workspace.windows.count, start: switcher.start
        )
        switchers[device] = switcher
        return (workspace.name, index.map { workspace.windows[$0].id })
    }

    /// Brings `window` to the front, through AeroSpace if it manages it. Runs even for the
    /// focused window, since an untracked one may be in front of it.
    private func focus(_ window: WorkspaceWindow) {
        if window.isTracked {
            runner.run(WorkspaceOverview.focusWindowCommand(window.id))
        } else {
            focusUntrackedWindow?(window)
        }
    }

    /// The left button went down. The touches down at the time are the clicking finger.
    public func clickBegan() {
        guard settings.isEnabled else { return }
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
            if let selected = seekers[carry.device]?.selection(in: workspaces),
               !selected.windows.contains(where: { $0.id == carry.window })
            {
                runner.run(WorkspaceOverview.moveWindowCommand(carry.window, to: selected.name))
            }
        } else {
            recognizers[carry.device]?.end()
        }
        seekers[carry.device] = nil
        onIndicatorUpdate?(.hide)
    }
}
