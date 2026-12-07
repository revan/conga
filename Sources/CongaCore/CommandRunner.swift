import Foundation
import os

public protocol CommandRunning {
    func run(_ command: String)
}

/// Runs commands with `/bin/sh -c`, without waiting for them to finish.
public struct ShellCommandRunner: CommandRunning, Sendable {
    public var environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func run(_ command: String) {
        run(command, completion: nil)
    }

    /// `completion` receives the exit status, or -1 if the shell could not be launched.
    ///
    /// Stdin is a pseudo-terminal, as it would be for a command typed into a terminal. Some
    /// tools (AeroSpace 0.20+ among them) refuse to run when stdin is a file or pipe.
    public func run(_ command: String, completion: (@Sendable (Int32) -> Void)?) {
        if start(command, standardOutput: FileHandle.nullDevice, completion: completion) == nil {
            completion?(-1)
        }
    }

    /// Runs `command` and passes what it wrote to stdout to `completion`, or nil if it could
    /// not be launched or exited with a non-zero status.
    public func output(of command: String, completion: @escaping @Sendable (Data?) -> Void) {
        let pipe = Pipe()
        let result = OSAllocatedUnfairLock<(data: Data?, status: Int32)>(initialState: (nil, -1))
        let group = DispatchGroup()
        group.enter()
        let started = start(command, standardOutput: pipe) { status in
            result.withLock { $0.status = status }
            group.leave()
        }
        guard started != nil else {
            completion(nil)
            return
        }
        // Read while the command runs, so one that fills the pipe's buffer is not left blocked.
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let data = reader.readDataToEndOfFile()
            result.withLock { $0.data = data }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            let (data, status) = result.withLock { $0 }
            completion(status == 0 ? data : nil)
        }
    }

    public func output(of command: String) async -> Data? {
        await withCheckedContinuation { continuation in
            output(of: command) { continuation.resume(returning: $0) }
        }
    }

    /// Runs `command` and passes each line it writes to stdout to `onLine` as soon as the line
    /// is complete, on a background queue. `completion` receives the exit status, or -1 if
    /// the shell could not be launched, in which case nil is returned.
    @discardableResult
    public func lines(
        of command: String,
        onLine: @escaping @Sendable (String) -> Void,
        completion: @escaping @Sendable (Int32) -> Void
    ) -> RunningCommand? {
        let pipe = Pipe()
        let splitter = OSAllocatedUnfairLock(initialState: LineSplitter())
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            }
            for line in splitter.withLock({ $0.append(data) }) {
                onLine(line)
            }
        }
        guard let process = start(command, standardOutput: pipe, completion: completion) else {
            pipe.fileHandleForReading.readabilityHandler = nil
            completion(-1)
            return nil
        }
        return RunningCommand(process: process)
    }

    /// Launches the shell and returns its process, or nil if it did not start. `completion`
    /// receives the exit status, and is not called if the launch failed.
    private func start(_ command: String, standardOutput: Any, completion: (@Sendable (Int32) -> Void)?) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment
        process.standardOutput = standardOutput
        process.standardError = FileHandle.nullDevice

        var primary: Int32 = -1
        var replica: Int32 = -1
        let terminal: FileHandle?
        if openpty(&primary, &replica, nil, nil, nil) == 0 {
            terminal = FileHandle(fileDescriptor: primary, closeOnDealloc: true)
            process.standardInput = FileHandle(fileDescriptor: replica, closeOnDealloc: true)
        } else {
            terminal = nil
            process.standardInput = FileHandle.nullDevice
        }

        process.terminationHandler = { process in
            // Keep our end of the terminal open until the command is done.
            try? terminal?.close()
            completion?(process.terminationStatus)
        }
        do {
            try process.run()
            return process
        } catch {
            try? terminal?.close()
            return nil
        }
    }

    /// The current environment with `PATH` taken from the user's login shell.
    ///
    /// Apps launched from Finder get a minimal `PATH` that lacks Homebrew and friends. Asking
    /// the login shell once at startup is much cheaper than starting one per command.
    public static func loginShellEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = base
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
            .joined(separator: ":")
        environment["PATH"] = loginShellPath(shell: base["SHELL"] ?? "/bin/zsh") ?? fallback
        return environment
    }

    /// How long the login shell gets to print its `PATH` before the fallback is used. It runs
    /// at launch, before the app can do anything else.
    static let loginShellTimeout = 3.0

    static func loginShellPath(shell: String, timeout: Double = loginShellTimeout) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        // printenv rather than `echo $PATH`: fish prints list variables space-separated.
        process.arguments = ["-l", "-c", "printenv PATH"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read while it runs, so a shell that prints a lot is not left blocked on the pipe.
        let output = OSAllocatedUnfairLock<Data?>(initialState: nil)
        let read = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            let data = reader.readDataToEndOfFile()
            output.withLock { $0 = data }
            read.signal()
        }
        // A slow or stuck startup file must not hold up the app: give up after `timeout`, also
        // if something the shell started in the background keeps the pipe open.
        let deadline = DispatchTime.now() + timeout
        guard exited.wait(timeout: deadline) == .success else {
            process.terminate()
            return nil
        }
        guard read.wait(timeout: deadline) == .success,
              process.terminationStatus == 0,
              let data = output.withLock({ $0 })
        else { return nil }
        // Shell startup files may print their own output first; PATH is the last line.
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let path = lines.last, path.contains("/") else { return nil }
        return String(path)
    }
}

/// A command started by `ShellCommandRunner.lines(of:onLine:completion:)`.
public final class RunningCommand: @unchecked Sendable {
    private let process: Process

    init(process: Process) {
        self.process = process
    }

    public func terminate() {
        process.terminate()
    }
}

/// Cuts a byte stream into lines. A line is not complete until its newline arrives; an empty
/// chunk marks the end of the stream and completes whatever is left.
struct LineSplitter {
    private var pending = Data()

    mutating func append(_ data: Data) -> [String] {
        if data.isEmpty {
            defer { pending = Data() }
            return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
        }
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<newline]
            lines.append(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            pending = Data(pending[pending.index(after: newline)...])
        }
        return lines
    }
}
