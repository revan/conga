import Foundation
import os
import Testing

@testable import CongaCore

private final class RecordingRunner: CommandRunning {
    var commands: [String] = []
    func run(_ command: String) { commands.append(command) }
}

@Suite struct GestureDispatcherTests {
    private func makeDispatcher(
        _ settings: Settings = Settings()
    ) -> (GestureDispatcher, RecordingRunner, () -> [IndicatorUpdate]) {
        let runner = RecordingRunner()
        let dispatcher = GestureDispatcher(settings: settings, runner: runner)
        let updates = Updates()
        dispatcher.onIndicatorUpdate = { updates.values.append($0) }
        return (dispatcher, runner, { updates.values })
    }

    private final class Updates {
        var values: [IndicatorUpdate] = []
    }

    private static let workspaces = ["1", "2", "3", "4"].map {
        Workspace(name: $0, isFocused: $0 == "2", windows: [])
    }

    @Test func sidewaysSwipeOpensTheOverlayAndSeeksAlongIt() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, x: 0.6), frame(4, x: 0.7), frame(4, x: 0.81), frame(0)] { dispatcher.handle(f) }
        #expect(updates().map { if case .showWorkspaces(_, let selected, _, _, _) = $0 { selected } else { nil } } == [
            "2", "3", "4", nil,
        ])
        #expect(updates().last == .hide)
        #expect(runner.commands == ["aerospace workspace '4'"])
    }

    @Test func sidewaysSwipeReleasedBeforeTheOverlayIsFullyShownRunsNothing() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, x: 0.43), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands.isEmpty)
        #expect(updates().count == 2 && updates().last == .hide)
    }

    @Test func naturalScrollReversesSeeking() {
        var settings = Settings()
        settings.naturalScroll = true
        let (dispatcher, runner, _) = makeDispatcher(settings)
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, x: 0.29), frame(0)] { dispatcher.handle(f) }
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.61, y: 0.72), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands == ["aerospace workspace '3'", "aerospace workspace '1'"])
    }

    @Test func swipeUpSelectsFocusedWorkspaceAndReleasingRunsNothing() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, y: 0.52), frame(4, y: 0.72), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands.isEmpty)
        #expect(updates() == [
            .showWorkspaces(progress: 1, selected: "2"), .hide,
        ])
    }

    @Test func movingSidewaysSeeksAndReleasingSwitches() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.61, y: 0.72), frame(4, x: 0.71, y: 0.72), frame(0)] {
            dispatcher.handle(f)
        }
        #expect(updates() == [
            .showWorkspaces(progress: 1, selected: "2"), .showWorkspaces(progress: 1, selected: "3"),
            .showWorkspaces(progress: 1, selected: "4"), .hide,
        ])
        #expect(runner.commands == ["aerospace workspace '4'"])
    }

    @Test func fastSeekingIsAcceleratedByTheSetting() {
        func switched(acceleration: Double) -> [String] {
            var settings = Settings()
            settings.workspaceAcceleration = acceleration
            let (dispatcher, runner, _) = makeDispatcher(settings)
            dispatcher.workspaces = ["1", "2", "3", "4", "5", "6"].map {
                Workspace(name: $0, isFocused: $0 == "1", windows: [])
            }
            let frames = [frame(4), frame(4, y: 0.72)] + (1...6).map { frame(4, x: 0.5 + 0.02 * Double($0), y: 0.72) }
            for (index, f) in frames.enumerated() {
                var f = f
                f.timestamp = 0.01 * Double(index)
                dispatcher.handle(f)
            }
            dispatcher.handle(frame(0))
            return runner.commands
        }
        #expect(switched(acceleration: 0) == ["aerospace workspace '2'"])
        #expect(switched(acceleration: 3) != ["aerospace workspace '2'"])
    }

    @Test func swipingBackDownAfterSeekingSwitchesNothing() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.61, y: 0.72), frame(4, x: 0.61, y: 0.52), frame(0)] {
            dispatcher.handle(f)
        }
        #expect(runner.commands.isEmpty)
        #expect(updates().last == .hide)
    }

    @Test func releaseUsesWorkspacesAsTheyAreNow() {
        let (dispatcher, runner, _) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.61, y: 0.72)] { dispatcher.handle(f) }
        // A refresh arrives mid-gesture: workspace 3 turns out to be the focused one.
        dispatcher.workspaces = ["1", "3", "5"].map { Workspace(name: $0, isFocused: $0 == "3", windows: []) }
        dispatcher.handle(frame(0))
        #expect(runner.commands == ["aerospace workspace '5'"])
    }

    @Test func eachSwipeUpStartsFromTheFocusedWorkspace() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.61, y: 0.72), frame(0)] { dispatcher.handle(f) }
        for f in [frame(4), frame(4, y: 0.72), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands == ["aerospace workspace '3'"])
        #expect(updates().suffix(2) == [.showWorkspaces(progress: 1, selected: "2"), .hide])
    }

    @Test func swipeUpWithNoWorkspacesSelectsNothing() {
        let (dispatcher, runner, updates) = makeDispatcher()
        for f in [frame(4), frame(4, y: 0.72), frame(4, x: 0.8, y: 0.72), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands.isEmpty)
        #expect(updates().first == .showWorkspaces(progress: 1, selected: nil))
    }

    @Test func disabledIgnoresGestures() {
        var settings = Settings()
        settings.isEnabled = false
        let (dispatcher, runner, updates) = makeDispatcher(settings)
        for f in [frame(4), frame(4, x: 0.8), frame(0)] { dispatcher.handle(f) }
        #expect(runner.commands.isEmpty)
        #expect(updates().isEmpty)
    }

    @Test func disablingMidGestureHidesIndicatorAndDropsGesture() {
        let (dispatcher, runner, updates) = makeDispatcher()
        dispatcher.handle(frame(4))
        dispatcher.handle(frame(4, x: 0.8))
        dispatcher.settings.isEnabled = false
        dispatcher.handle(frame(0))
        #expect(runner.commands.isEmpty)
        #expect(updates().last == .hide)
    }

    @Test func trackpadsAreTrackedIndependently() {
        let (dispatcher, runner, _) = makeDispatcher()
        dispatcher.workspaces = Self.workspaces
        dispatcher.handle(frame(4), device: 1)
        dispatcher.handle(frame(2), device: 2)
        dispatcher.handle(frame(4, x: 0.8), device: 1)
        dispatcher.handle(frame(0), device: 2)
        dispatcher.handle(frame(0), device: 1)
        #expect(runner.commands == ["aerospace workspace '4'"])
    }
}

@Suite struct ShellCommandRunnerTests {
    private func status(of command: String, environment: [String: String] = [:]) async -> Int32 {
        await withCheckedContinuation { continuation in
            ShellCommandRunner(environment: environment).run(command) { continuation.resume(returning: $0) }
        }
    }

    @Test func reportsExitStatus() async {
        #expect(await status(of: "exit 0") == 0)
        #expect(await status(of: "exit 3") == 3)
    }

    @Test func stdinIsATerminal() async {
        #expect(await status(of: "test -t 0") == 0)
    }

    @Test func passesEnvironment() async {
        #expect(await status(of: "test \"$CONGA_TEST\" = yes", environment: ["CONGA_TEST": "yes"]) == 0)
    }

    @Test func runsShellSyntax() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("conga-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await status(of: "echo one > '\(file.path)' && echo two >> '\(file.path)'") == 0)
        #expect(try! String(contentsOf: file, encoding: .utf8) == "one\ntwo\n")
    }

    @Test func outputIsWhatTheCommandPrinted() async {
        let output = await ShellCommandRunner(environment: [:]).output(of: "echo one; echo two")
        #expect(output == Data("one\ntwo\n".utf8))
    }

    @Test func outputLargerThanAPipeBufferIsReadWhole() async {
        let output = await ShellCommandRunner(environment: [:]).output(of: "/usr/bin/head -c 300000 /dev/zero")
        #expect(output?.count == 300_000)
    }

    @Test func outputIsNilWhenTheCommandFails() async {
        #expect(await ShellCommandRunner(environment: [:]).output(of: "echo partial; exit 2") == nil)
    }

    @Test func outputCommandHasATerminalForStdin() async {
        let output = await ShellCommandRunner(environment: [:]).output(of: "test -t 0 && echo yes")
        #expect(output == Data("yes\n".utf8))
    }

    @Test func linesArriveOneByOne() async {
        let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        let status = await withCheckedContinuation { continuation in
            ShellCommandRunner(environment: [:]).lines(of: "echo one; printf 'two\\nthree'") { line in
                lines.withLock { $0.append(line) }
            } completion: { continuation.resume(returning: $0) }
        }
        #expect(status == 0)
        // The last line has no newline; it is complete when the output ends, which may be
        // after the command exits.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(lines.withLock { $0 } == ["one", "two", "three"])
    }

    @Test func linesArriveWhileTheCommandRunsAndItCanBeStopped() async {
        let (lines, linesContinuation) = AsyncStream.makeStream(of: String.self)
        let (exit, exitContinuation) = AsyncStream.makeStream(of: Int32.self)
        let command = ShellCommandRunner(environment: [:]).lines(of: "echo ready; exec sleep 10") {
            linesContinuation.yield($0)
        } completion: {
            exitContinuation.yield($0)
        }
        var iterator = lines.makeAsyncIterator()
        #expect(await iterator.next() == "ready")
        command?.terminate()
        var exits = exit.makeAsyncIterator()
        let status = await exits.next()
        #expect(status != nil && status != 0)
    }

    @Test func lineSplitterWaitsForTheNewline() {
        var splitter = LineSplitter()
        #expect(splitter.append(Data("{\"a\":".utf8)) == [])
        #expect(splitter.append(Data("1}\r\n{\"b\"".utf8)) == ["{\"a\":1}"])
        #expect(splitter.append(Data(":2}\n\n".utf8)) == ["{\"b\":2}", ""])
        #expect(splitter.append(Data("tail".utf8)) == [])
        #expect(splitter.append(Data()) == ["tail"])
        #expect(splitter.append(Data()) == [])
    }

    @Test func loginShellEnvironmentHasUsablePath() {
        let environment = ShellCommandRunner.loginShellEnvironment(base: ["SHELL": "/bin/sh", "KEEP": "1"])
        #expect(environment["KEEP"] == "1")
        #expect(environment["PATH"]?.contains("/usr/bin") == true)
    }

    @Test func loginShellEnvironmentFallsBackWhenShellIsMissing() {
        let environment = ShellCommandRunner.loginShellEnvironment(base: ["SHELL": "/nonexistent/shell", "PATH": "/usr/bin"])
        #expect(environment["PATH"] == "/opt/homebrew/bin:/usr/local/bin:/usr/bin")
    }

    @Test func loginShellPathGivesUpOnAShellThatDoesNotExit() throws {
        // Ignores its arguments, as a login shell stuck in a startup file would.
        let shell = FileManager.default.temporaryDirectory.appendingPathComponent("conga-stuck-shell-\(UUID())")
        try "#!/bin/sh\nsleep 30\n".write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        defer { try? FileManager.default.removeItem(at: shell) }

        let start = Date()
        #expect(ShellCommandRunner.loginShellPath(shell: shell.path, timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
