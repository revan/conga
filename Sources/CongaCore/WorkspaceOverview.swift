import CoreGraphics
import Foundation

public struct WorkspaceWindow: Equatable, Sendable {
    /// The window server's ID for the window, which is also AeroSpace's.
    public var id: Int
    public var appName: String
    public var title: String
    /// False for a window AeroSpace does not manage, such as some popups, found on screen
    /// instead. AeroSpace cannot focus it.
    public var isTracked: Bool

    public init(id: Int, appName: String, title: String, isTracked: Bool = true) {
        self.id = id
        self.appName = appName
        self.title = title
        self.isTracked = isTracked
    }

    /// What to show in place of a preview: the title, or the app's name for an untitled window.
    public var displayName: String {
        title.allSatisfy(\.isWhitespace) ? appName : title
    }
}

public struct Workspace: Equatable, Sendable {
    public var name: String
    public var isFocused: Bool
    public var windows: [WorkspaceWindow]
    /// AeroSpace's ID for the monitor the workspace is on, if known.
    public var monitor: Int?
    /// The ID of the focused window, if it is one of `windows`.
    public var focusedWindow: Int?

    public init(
        name: String, isFocused: Bool, windows: [WorkspaceWindow], monitor: Int? = nil, focusedWindow: Int? = nil
    ) {
        self.name = name
        self.isFocused = isFocused
        self.windows = windows
        self.monitor = monitor
        self.focusedWindow = focusedWindow
    }

    /// Where the outline starts among its windows: the focused window, if this workspace has it, or
    /// the first.
    public var startingWindow: Int? {
        guard !windows.isEmpty else { return nil }
        return windows.firstIndex { $0.id == focusedWindow } ?? 0
    }
}

/// Which windows are on which workspace, according to the `aerospace` CLI.
public enum WorkspaceOverview {
    public static let listWindowsCommand =
        "aerospace list-windows --all --json --format '%{window-id}%{app-name}%{window-title}%{workspace}'"
    public static let focusedWorkspaceCommand = "aerospace list-workspaces --focused"
    /// Every workspace with the monitor it is on, for `monitors(inJSON:)`.
    public static let monitorsCommand = "aerospace list-workspaces --all --json --format '%{workspace}%{monitor-id}'"
    /// Prints a line of JSON when it starts and again every time the focused workspace changes.
    /// AeroSpace has had `subscribe` since 0.21; older versions fail it.
    public static let subscribeToFocusCommand = "aerospace subscribe focused-workspace-changed"
    /// The focused window's ID; fails when no window has focus.
    public static let focusedWindowCommand = "aerospace list-windows --focused --format '%{window-id}'"
    /// The workspace shown on each monitor, one name per line.
    public static let visibleWorkspacesCommand = "aerospace list-workspaces --monitor all --visible"
    /// Each monitor's ID with its index in `NSScreen.screens`, counting from 1, for `screens(inJSON:)`.
    public static let screensCommand =
        "aerospace list-monitors --json --format '%{monitor-id}%{monitor-appkit-nsscreen-screens-id}'"

    public static func switchCommand(to workspace: String) -> String {
        "aerospace workspace \(shellQuoted(workspace))"
    }

    /// Focuses the window with AeroSpace's ID `window`, switching to its workspace.
    public static func focusWindowCommand(_ window: Int) -> String {
        "aerospace focus --window-id \(window)"
    }

    /// Moves the window with AeroSpace's ID `window` to `workspace`, and focus with it.
    public static func moveWindowCommand(_ window: Int, to workspace: String) -> String {
        "aerospace move-node-to-workspace --window-id \(window) --focus-follows-window \(shellQuoted(workspace))"
    }

    /// `text` as one shell word: wrapped in single quotes, each `'` in it written as `'\''`.
    /// Commands run through `/bin/sh -c`, and workspace names come from the user's AeroSpace
    /// config. Today only numeric names reach a command (`row` drops the rest), but quoting
    /// keeps that filter from being the only thing between a name and the shell.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private struct Entry: Decodable {
        var id: Int
        var appName: String?
        var title: String?
        var workspace: String

        enum CodingKeys: String, CodingKey {
            case id = "window-id"
            case appName = "app-name"
            case title = "window-title"
            case workspace
        }
    }

    private struct MonitorEntry: Decodable {
        var workspace: String
        var monitor: Int

        enum CodingKeys: String, CodingKey {
            case workspace
            case monitor = "monitor-id"
        }
    }

    private struct ScreenEntry: Decodable {
        var monitor: Int
        var screen: Int

        enum CodingKeys: String, CodingKey {
            case monitor = "monitor-id"
            case screen = "monitor-appkit-nsscreen-screens-id"
        }
    }

    /// Each monitor's index in `NSScreen.screens`, counting from 1, by AeroSpace's monitor ID,
    /// from `screensCommand`'s output. Output that is not the expected JSON gives none.
    public static func screens(inJSON data: Data) -> [Int: Int] {
        guard let entries = try? JSONDecoder().decode([ScreenEntry].self, from: data) else { return [:] }
        return Dictionary(entries.map { ($0.monitor, $0.screen) }) { first, _ in first }
    }

    /// The workspace shown on each screen, by its index in `NSScreen.screens` counting from 1,
    /// from `visibleWorkspacesCommand`'s output, the monitor each workspace is on and each
    /// monitor's screen.
    public static func visibleWorkspaces(_ output: String, monitors: [String: Int], screens: [Int: Int]) -> [Int:
        String]
    {
        var visible: [Int: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let name = line.trimmingCharacters(in: .whitespaces)
            if let monitor = monitors[name], let screen = screens[monitor] { visible[screen] = name }
        }
        return visible
    }

    /// The ID of the focused window, from `focusedWindowCommand`'s output.
    public static func focusedWindow(in output: String) -> Int? {
        Int(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `workspaces` with `focusedWindow` set on the one that has the window.
    public static func markFocusedWindow(_ window: Int?, in workspaces: [Workspace]) -> [Workspace] {
        workspaces.map { workspace in
            var workspace = workspace
            workspace.focusedWindow = workspace.windows.contains { $0.id == window } ? window : nil
            return workspace
        }
    }

    /// `workspaces` with each of `untracked`, windows AeroSpace does not manage, added after
    /// the others on the workspace shown on its screen: they are never hidden, so that is where
    /// they are. A window on no known screen, or whose screen shows a workspace that is not in
    /// the row, is left out, and so is one AeroSpace does list.
    public static func adding(
        untracked: [(window: WorkspaceWindow, screen: Int?)],
        to workspaces: [Workspace],
        visible: [Int: String]
    ) -> [Workspace] {
        var workspaces = workspaces
        let tracked = Set(workspaces.flatMap(\.windows).map(\.id))
        for (window, screen) in untracked where !tracked.contains(window.id) {
            guard let screen, let name = visible[screen],
                let index = workspaces.firstIndex(where: { $0.name == name })
            else { continue }
            var window = window
            window.isTracked = false
            workspaces[index].windows.append(window)
        }
        return workspaces
    }

    /// The monitor each workspace is on, by workspace name, from `monitorsCommand`'s output.
    /// Output that is not the expected JSON gives none.
    public static func monitors(inJSON data: Data) -> [String: Int] {
        guard let entries = try? JSONDecoder().decode([MonitorEntry].self, from: data) else { return [:] }
        return Dictionary(entries.map { ($0.workspace, $0.monitor) }) { first, _ in first }
    }

    /// The numbered workspaces that have windows, the focused one if it is numbered, and the
    /// empty numbered ones in `monitors`, grouped by monitor in the order of their IDs, and in
    /// numeric order within a monitor. Workspaces on no monitor in `monitors` come last.
    /// Workspaces with other names are left out. With `hidingDuplicateEmpty`, only the
    /// lowest-numbered empty workspace on each monitor is kept (besides the focused one).
    /// Output that is not the expected JSON, or that lists no windows, gives an empty list.
    public static func parse(
        windowsJSON: Data,
        focusedWorkspace: String,
        monitors: [String: Int] = [:],
        hidingDuplicateEmpty: Bool = false
    ) -> [Workspace] {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: windowsJSON),
            !entries.isEmpty
        else { return [] }

        var windows: [String: [WorkspaceWindow]] = [:]
        for entry in entries where Int(entry.workspace) != nil {
            windows[entry.workspace, default: []].append(
                WorkspaceWindow(id: entry.id, appName: entry.appName ?? "", title: entry.title ?? "")
            )
        }
        return row(
            windows: windows,
            focused: focusedWorkspace.trimmingCharacters(in: .whitespacesAndNewlines),
            monitors: monitors,
            hidingDuplicateEmpty: hidingDuplicateEmpty
        )
    }

    /// The overlay's row for numbered workspaces with `windows`, by name, as `parse` describes.
    private static func row(
        windows: [String: [WorkspaceWindow]],
        focused: String,
        monitors: [String: Int],
        hidingDuplicateEmpty: Bool
    ) -> [Workspace] {
        var names = Set(windows.keys)
        if Int(focused) != nil { names.insert(focused) }
        // `list-windows` never mentions empty workspaces, but `monitors` lists them all.
        let empty = monitors.keys.filter { Int($0) != nil && windows[$0] == nil }
        if hidingDuplicateEmpty {
            for onMonitor in Dictionary(grouping: empty, by: { monitors[$0] }).values {
                if let first = onMonitor.min(by: { Int($0)! < Int($1)! }) { names.insert(first) }
            }
        } else {
            names.formUnion(empty)
        }
        return
            names
            .map { Workspace(name: $0, isFocused: $0 == focused, windows: windows[$0] ?? [], monitor: monitors[$0]) }
            .sorted { rowOrder($0) < rowOrder($1) }
    }

    /// Sorts numbered workspaces into the overlay's row.
    private static func rowOrder(_ workspace: Workspace) -> (Int, Int) {
        (workspace.monitor ?? .max, Int(workspace.name) ?? .max)
    }
}

extension WorkspaceOverview {
    private struct FocusEvent: Decodable {
        var workspace: String
    }

    /// The workspace that a line from `subscribeToFocusCommand` says is now focused.
    public static func focusedWorkspace(inEvent line: String) -> String? {
        try? JSONDecoder().decode(FocusEvent.self, from: Data(line.utf8)).workspace
    }

    /// The IDs of the windows to capture previews of, in batches: the focused workspace's
    /// windows, which the overlay opens on, then all the others. Empty batches are left out.
    public static func captureOrder(_ workspaces: [Workspace]) -> [[Int]] {
        let focused = workspaces.filter(\.isFocused).flatMap(\.windows).map(\.id)
        let others = workspaces.filter { !$0.isFocused }.flatMap(\.windows).map(\.id)
        return [focused, others].filter { !$0.isEmpty }
    }

    /// The previews to keep after a capture: `captured` for the windows it got, and `kept` for
    /// those it did not, so a window that fails to capture, or captures blank, shows its last
    /// preview rather than its name. Only `windows`, the ones listed now, are kept.
    public static func mergedPreviews<Image>(
        _ kept: [Int: Image], _ captured: [Int: Image], windows: some Sequence<Int>
    ) -> [Int: Image] {
        var merged: [Int: Image] = [:]
        for id in windows {
            merged[id] = captured[id] ?? kept[id]
        }
        return merged
    }

    /// `workspaces` as `parse` would have given them had `focused` been the focused workspace:
    /// with `hidingDuplicateEmpty`, an empty workspace that is not the first on its monitor is
    /// there only while it is focused. `monitors` and `hidingDuplicateEmpty` must be what
    /// `parse` was given.
    public static func refocus(
        _ workspaces: [Workspace],
        on focused: String,
        monitors: [String: Int] = [:],
        hidingDuplicateEmpty: Bool = false
    ) -> [Workspace] {
        guard !workspaces.isEmpty else { return [] }
        var windows: [String: [WorkspaceWindow]] = [:]
        for workspace in workspaces where !workspace.windows.isEmpty {
            windows[workspace.name] = workspace.windows
        }
        let focusedWindow = workspaces.lazy.compactMap(\.focusedWindow).first
        return markFocusedWindow(
            focusedWindow,
            in: row(
                windows: windows, focused: focused, monitors: monitors, hidingDuplicateEmpty: hidingDuplicateEmpty
            ))
    }
}

/// Picks an item in a row from how far the fingers have moved sideways during one swipe: the
/// starting item to begin with, and one further along the row for every `step`.
///
/// With acceleration, sideways movement counts for more the faster the fingers go, like the
/// pointer: a slow movement moves the selection one item at a time, a quick one jumps
/// several. Each frame's movement is multiplied by `1 + acceleration × speed`, the speed in
/// trackpad widths per second above `speedThreshold`, smoothed over a few frames.
///
/// The row does not wrap. Moving past either end drags the starting point along, so that
/// turning back takes effect at once, as it does for a swipe.
public struct RowSeeker: Sendable {
    /// Sideways travel, as a fraction of trackpad width, that moves the selection by one.
    public static let step = 0.10
    /// Speeds below this, in trackpad widths per second, are not accelerated, so that slow,
    /// deliberate seeking stays one item per step.
    public static let speedThreshold = 0.2
    /// The most a frame's movement is multiplied by, however fast the fingers go.
    public static let maximumGain = 8.0
    /// How long, in seconds, the speed takes to follow the fingers. Single frames are noisy.
    public static let smoothing = 0.04

    public let acceleration: Double

    private var origin = 0.0
    /// The sideways travel so far, accelerated.
    private var position = 0.0
    private var last: (offset: Double, timestamp: Double)?
    private var speed = 0.0
    /// The next offset is where a new touch starts, not movement.
    private var isResuming = false

    public init(acceleration: Double = 0) {
        self.acceleration = max(acceleration, 0)
    }

    /// A seeker whose fingers are at `offset` now, so that only movement from here selects.
    public init(acceleration: Double = 0, startingAt offset: Double, timestamp: Double = 0) {
        self.init(acceleration: acceleration)
        origin = offset
        position = offset
        last = (offset, timestamp)
    }

    /// Selects one of `count` items for fingers `offset` from where the swipe started, at
    /// `timestamp` seconds, counting from the item at `start`. With no `start`, nothing is
    /// selected until the fingers move, and then the row is entered from the end they left.
    public mutating func select(offset: Double, timestamp: Double = 0, count: Int, start: Int?) -> Int? {
        advance(to: offset, at: timestamp)
        guard let limits = Self.limits(count: count, start: start) else { return nil }
        let steps = rawSteps
        if steps < limits.lowerBound {
            origin = position - Double(limits.lowerBound) * Self.step
        } else if steps > limits.upperBound {
            origin = position - Double(limits.upperBound) * Self.step
        }
        return selection(count: count, start: start)
    }

    /// Keeps the selection where it is and measures the next offset from wherever it is, so
    /// that fingers put down again continue from here rather than jumping by their new offset.
    public mutating func resume() {
        isResuming = true
    }

    private mutating func advance(to offset: Double, at timestamp: Double) {
        defer { last = (offset, timestamp) }
        if isResuming {
            isResuming = false
            speed = 0
            if last != nil { return }
        }
        guard let last else {
            position = offset
            return
        }
        let delta = offset - last.offset
        let elapsed = timestamp - last.timestamp
        if elapsed > 0 {
            let weight = min(elapsed / Self.smoothing, 1)
            speed += (abs(delta) / elapsed - speed) * weight
        }
        let gain = min(1 + acceleration * max(speed - Self.speedThreshold, 0), Self.maximumGain)
        position += delta * gain
    }

    /// The index that the last offset selects among `count` items, counting from `start`.
    public func selection(count: Int, start: Int?) -> Int? {
        guard let steps = steps(count: count, start: start) else { return nil }
        if let start {
            return min(start, count - 1) + steps
        }
        // Nothing to start from: come in from the end the fingers left.
        if steps == 0 { return nil }
        return steps > 0 ? steps - 1 : count + steps
    }

    /// How many items along the row the last offset has moved the selection, held within the
    /// row; nil when it is empty. Only the fingers change it, not the row changing under them.
    public func steps(count: Int, start: Int?) -> Int? {
        guard let limits = Self.limits(count: count, start: start) else { return nil }
        return min(max(rawSteps, limits.lowerBound), limits.upperBound)
    }

    private var rawSteps: Int {
        Int(((position - origin) / Self.step).rounded())
    }

    /// How many steps there are to each end of the row. A `start` past the end, as when the
    /// row shrinks under the fingers, counts as the last item.
    private static func limits(count: Int, start: Int?) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        if let start {
            let start = min(max(start, 0), count - 1)
            return -start...(count - 1 - start)
        }
        return -count...count
    }
}

/// Picks a workspace from how far the fingers have moved sideways: the focused workspace to
/// begin with, or the one named `from` while it is in the row, and one further along the row
/// for every `step`, as `RowSeeker` describes. If the focused workspace is not in the row
/// either, nothing is selected until the fingers move.
public struct WorkspaceSeeker: Sendable {
    public static let step = RowSeeker.step
    public static let speedThreshold = RowSeeker.speedThreshold
    public static let maximumGain = RowSeeker.maximumGain
    public static let smoothing = RowSeeker.smoothing

    private var row: RowSeeker
    /// The workspace to start from, if not the focused one.
    private var origin: String?

    public var acceleration: Double { row.acceleration }

    public init(acceleration: Double = 0) {
        row = RowSeeker(acceleration: acceleration)
    }

    /// A seeker that starts from the workspace named `from`, with the fingers at `offset` now,
    /// so that only movement from here selects.
    public init(acceleration: Double = 0, from name: String?, startingAt offset: Double, timestamp: Double = 0) {
        row = RowSeeker(acceleration: acceleration, startingAt: offset, timestamp: timestamp)
        origin = name
    }

    /// Selects a workspace for fingers `offset` from where the swipe started, at `timestamp`
    /// seconds.
    public mutating func select(offset: Double, timestamp: Double = 0, in workspaces: [Workspace]) -> Workspace? {
        row.select(offset: offset, timestamp: timestamp, count: workspaces.count, start: start(in: workspaces))
            .map { workspaces[$0] }
    }

    /// Keeps the selection where it is and measures the next offset from wherever it is.
    public mutating func resume() {
        row.resume()
    }

    /// The workspace that the last offset selects among `workspaces`.
    public func selection(in workspaces: [Workspace]) -> Workspace? {
        row.selection(count: workspaces.count, start: start(in: workspaces)).map { workspaces[$0] }
    }

    /// How many workspaces along the row the last offset has moved the selection.
    public func steps(in workspaces: [Workspace]) -> Int? {
        row.steps(count: workspaces.count, start: start(in: workspaces))
    }

    private func start(in workspaces: [Workspace]) -> Int? {
        // A workspace that has gone since counts from the focused one, as if never named.
        if let origin, let index = workspaces.firstIndex(where: { $0.name == origin }) { return index }
        return workspaces.firstIndex(where: \.isFocused)
    }
}

/// Geometry of the overlay: a row of squares, each with its windows tiled in a grid. The
/// windows' real positions are no use, because AeroSpace parks the windows of hidden
/// workspaces off-screen.
public enum WorkspaceOverviewLayout {
    /// The indices of the workspaces that start a new monitor's group in the row, where the
    /// row leaves a gap. A workspace whose monitor is unknown starts no group.
    public static func monitorBreaks(in workspaces: [Workspace]) -> Set<Int> {
        Set(
            workspaces.indices.dropFirst().filter { index in
                guard let monitor = workspaces[index].monitor, let previous = workspaces[index - 1].monitor else {
                    return false
                }
                return monitor != previous
            })
    }

    /// The side of each square: `preferred`, or less if `count` squares `spacing` apart, with
    /// `breaks` of them half a square further from the one before, would not fit in `available`.
    public static func squareSize(
        count: Int,
        breaks: Int = 0,
        available: Double,
        preferred: Double,
        spacing: Double
    ) -> Double {
        guard count > 0 else { return 0 }
        let fitting = (available - spacing * Double(count - 1)) / (Double(count) + Double(breaks) / 2)
        return max(min(preferred, fitting), 0)
    }

    /// Where each of `count` squares of side `size` starts along the row, and the row's width:
    /// `spacing` apart, plus half a square before each index in `breaks`.
    public static func squareOffsets(
        count: Int,
        breaks: Set<Int>,
        size: Double,
        spacing: Double
    ) -> (offsets: [Double], width: Double) {
        var offsets: [Double] = []
        var x = 0.0
        for index in 0..<count {
            if index > 0 { x += spacing }
            if breaks.contains(index) { x += size / 2 }
            offsets.append(x)
            x += size
        }
        return (offsets, x)
    }

    /// Cells for `count` windows inside `bounds`, in rows from the top (y points up, as in
    /// AppKit). A last row that is not full is centred.
    public static func thumbnailFrames(count: Int, in bounds: CGRect, spacing: Double) -> [CGRect] {
        guard count > 0 else { return [] }
        let columns = Int(Double(count).squareRoot().rounded(.up))
        let rows = (count + columns - 1) / columns
        let width = (bounds.width - spacing * Double(columns - 1)) / Double(columns)
        let height = (bounds.height - spacing * Double(rows - 1)) / Double(rows)

        return (0..<count).map { index in
            let row = index / columns
            let column = index % columns
            let inRow = row == rows - 1 ? count - row * columns : columns
            let rowWidth = Double(inRow) * width + Double(inRow - 1) * spacing
            return CGRect(
                x: bounds.midX - rowWidth / 2 + Double(column) * (width + spacing),
                y: bounds.maxY - Double(row + 1) * height - Double(row) * spacing,
                width: width,
                height: height
            )
        }
    }

    /// Where the window previews of `sizes` go: in one row, `spacing` apart, centred
    /// on `centerX`, with their bottoms at `bottom`. Each is as tall as `height` allows, or all
    /// are scaled down together until the row fits in `width` around `centerX`'s screen,
    /// from `minX` to `minX + width`. A row that would run off an edge is moved in from it.
    public static func previewFrames(
        sizes: [CGSize],
        centerX: Double,
        bottom: Double,
        height: Double,
        minX: Double,
        width: Double,
        spacing: Double
    ) -> [CGRect] {
        guard !sizes.isEmpty else { return [] }
        let widths = sizes.map { $0.height > 0 && $0.width > 0 ? $0.width / $0.height * height : height * 1.6 }
        let gaps = spacing * Double(sizes.count - 1)
        let natural = widths.reduce(0, +)
        let scale = natural + gaps > width ? max(width - gaps, 0) / natural : 1
        let rowWidth = natural * scale + gaps
        let left = min(max(centerX - rowWidth / 2, minX), minX + width - rowWidth)
        var x = left
        return widths.map { w in
            let frame = CGRect(x: x, y: bottom, width: w * scale, height: height * scale)
            x += w * scale + spacing
            return frame
        }
    }

    /// The proportions to lay a window's preview out by: the window's own size, from the window
    /// server, so the layout does not change when a capture arrives; else the captured image's;
    /// else 16 by 10, for a window known by neither.
    public static func previewSize(window: CGSize?, image: CGSize?) -> CGSize {
        for size in [window, image] {
            if let size, size.width > 0, size.height > 0 { return size }
        }
        return CGSize(width: 16, height: 10)
    }

    /// Where a carried window's preview of `size` floats: fitted into a box of `scale` times the
    /// square's side, centred over `square`, with its bottom `gap` above the square's top.
    public static func liftedFrame(_ size: CGSize, over square: CGRect, scale: Double, gap: Double) -> CGRect {
        let side = square.width * scale
        let fitted = aspectFit(size, in: CGRect(x: 0, y: 0, width: side, height: side))
        return CGRect(
            x: square.midX - fitted.width / 2, y: square.maxY + gap, width: fitted.width, height: fitted.height)
    }

    /// The largest rect with the proportions of `size` that fits in `cell`, centred in it.
    public static func aspectFit(_ size: CGSize, in cell: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return cell }
        let scale = min(cell.width / size.width, cell.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: cell.midX - width / 2, y: cell.midY - height / 2, width: width, height: height)
    }
}
