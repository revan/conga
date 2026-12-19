import AppKit
import CMultitouch
import CongaCore
import os

/// Set before any device is started and only read from the framework's callback thread.
nonisolated(unsafe) private var frameHandler: (@Sendable (Int, TouchFrame) -> Void)?

/// `--log-touches` prints every frame's raw touches to stdout, for measuring how a palm differs
/// from a finger, and clicks among them.
let logsTouches = CommandLine.arguments.contains("--log-touches")

/// Each trackpad's width over its height, by the identifier its frames are reported with,
/// written as devices start and read from the framework's callback thread.
private let aspects = OSAllocatedUnfairLock<[Int: Double]>(initialState: [:])

/// Used for a trackpad that does not report its size: about a built-in one's.
private let fallbackAspect = 1.5

private let contactCallback: MTContactCallbackFunction = { device, touches, count, timestamp, _ in
    var result: [Touch] = []
    if let touches {
        if logsTouches { log(UnsafeBufferPointer(start: touches, count: Int(count)), timestamp: timestamp) }
        for touch in UnsafeBufferPointer(start: touches, count: Int(count)) {
            // BreakTouch is included so the final frame of a lifting finger still counts as down.
            guard (MTTouchStateMakeTouch...MTTouchStateBreakTouch).contains(Int(touch.state)) else { continue }
            let position = touch.normalized.position
            result.append(
                Touch(
                    id: Int(touch.identifier), x: Double(position.x), y: Double(position.y), part: Int(touch.fingerID)
                ))
        }
    }
    let id = Int(bitPattern: device)
    let aspect = aspects.withLock { $0[id] } ?? fallbackAspect
    frameHandler?(id, TouchFrame(timestamp: timestamp, touches: result, aspect: aspect))
    return 0
}

private func log(_ touches: UnsafeBufferPointer<MTTouch>, timestamp: Double) {
    var line = String(format: "%.3f n=%d", timestamp, touches.count)
    for t in touches {
        line += String(
            format: " | id=%d st=%d fg=%d hd=%d x=%.3f y=%.3f sz=%.3f maj=%.2f min=%.2f ang=%.2f den=%.3f",
            t.identifier, t.state, t.fingerID, t.handID, t.normalized.position.x, t.normalized.position.y,
            t.size, t.majorAxis, t.minorAxis, t.angle, t.density
        )
    }
    print(line)
    fflush(stdout)
}

/// Streams raw touch frames from every trackpad via the private MultitouchSupport framework,
/// and taps them with their haptic actuators.
@MainActor
final class MultitouchMonitor {
    /// The actuation that `tap` plays: the lightest, measured with `--haptic-test`.
    static let tapActuation: Int32 = 1

    private var deviceList: CFArray?
    private var devices: [MTDeviceRef] = []
    /// Each trackpad's open actuator, by the identifier its frames are reported with.
    private var actuators: [Int: MTActuator] = [:]
    private var wakeObserver: NSObjectProtocol?

    /// Calls `handler` on the main actor with a device identifier and each frame, in order.
    /// Returns false if no trackpad was found.
    @discardableResult
    func start(handler: @escaping @MainActor (Int, TouchFrame) -> Void) -> Bool {
        frameHandler = { device, frame in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { handler(device, frame) }
            }
        }
        // Devices stop reporting after sleep until they are restarted.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopDevices()
                self?.startDevices()
            }
        }
        return startDevices()
    }

    @discardableResult
    private func startDevices() -> Bool {
        guard let list = MTDeviceCreateList()?.takeRetainedValue() else { return false }
        deviceList = list
        devices = (0..<CFArrayGetCount(list)).compactMap { index in
            UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, index))
        }
        for device in devices {
            let aspect = Self.aspect(of: device)
            let id = Int(bitPattern: device)
            aspects.withLock { $0[id] = aspect }
            MTRegisterContactFrameCallback(device, contactCallback)
            MTDeviceStart(device, 0)
            if let actuator = Self.openActuator(for: device) {
                actuators[Int(bitPattern: device)] = actuator
            }
        }
        NSLog(
            "Conga: listening to %d multitouch device(s), %d with haptics", devices.count, actuators.count)
        return !devices.isEmpty
    }

    /// Taps the trackpad that reports frames as `device`, if it has an actuator.
    func tap(device: Int) {
        guard let actuator = actuators[device] else { return }
        MTActuatorActuate(actuator, Self.tapActuation, 0, 0, 0)
    }

    /// The trackpad's width over its height, or `fallbackAspect` if it does not say.
    private static func aspect(of device: MTDeviceRef) -> Double {
        var width: Int32 = 0
        var height: Int32 = 0
        guard MTDeviceGetSensorSurfaceDimensions(device, &width, &height) == 0, width > 0, height > 0 else {
            NSLog("Conga: a trackpad did not report its size; taking it as %.2f:1", fallbackAspect)
            return fallbackAspect
        }
        NSLog("Conga: trackpad of %.1f by %.1f mm", Double(width) / 100, Double(height) / 100)
        return Double(width) / Double(height)
    }

    private static func openActuator(for device: MTDeviceRef) -> MTActuator? {
        var deviceID: UInt64 = 0
        guard MTDeviceGetDeviceID(device, &deviceID) == 0,
            let actuator = MTActuatorCreateFromDeviceID(deviceID)?.takeRetainedValue(),
            MTActuatorOpen(actuator) == 0
        else { return nil }
        return actuator
    }

    private func stopDevices() {
        for actuator in actuators.values { MTActuatorClose(actuator) }
        actuators = [:]
        for device in devices {
            MTUnregisterContactFrameCallback(device, contactCallback)
            MTDeviceStop(device)
        }
        devices = []
        deviceList = nil
    }
}
