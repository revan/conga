import AppKit
import CMultitouch

/// `--haptic-test [ids]` fires the trackpad actuator's waveforms in turn, printing each, for
/// comparing by touch how they feel. Rest a finger on the trackpad. `NSHapticFeedbackManager`
/// is not tried: measured, it does nothing while another app is frontmost.
@MainActor
enum HapticTest {
    /// Actuation IDs tried when none are given.
    static let defaultIDs: [Int32] = [1, 2, 3, 4, 5, 6, 15, 16]

    static func run(ids: [Int32]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            say("Rest a finger on the trackpad and keep another app frontmost. Starting in 2 s.")
            try? await Task.sleep(for: .seconds(2))

            for actuator in openActuators() {
                say("MTActuator, device \(actuator.deviceID) (frontmost app: \(frontmostName()))")
                for id in ids {
                    for _ in 0..<3 {
                        let status = MTActuatorActuate(actuator.ref, id, 0, 0, 0)
                        say("  actuation \(id)" + (status == 0 ? "" : " failed: \(status)"))
                        try? await Task.sleep(for: .seconds(0.6))
                    }
                    try? await Task.sleep(for: .seconds(0.8))
                }
                MTActuatorClose(actuator.ref)
            }
            say("Done.")
            exit(0)
        }
        app.run()
    }

    private struct Actuator {
        var deviceID: UInt64
        var ref: MTActuator
    }

    private static func openActuators() -> [Actuator] {
        guard let list = MTDeviceCreateList()?.takeRetainedValue() else {
            say("No multitouch devices.")
            return []
        }
        var result: [Actuator] = []
        for index in 0..<CFArrayGetCount(list) {
            let device = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, index))
            var deviceID: UInt64 = 0
            let status = MTDeviceGetDeviceID(device, &deviceID)
            guard status == 0 else {
                say("Device \(index): no device ID (\(status)).")
                continue
            }
            guard let ref = MTActuatorCreateFromDeviceID(deviceID)?.takeRetainedValue() else {
                say("Device \(deviceID): no actuator.")
                continue
            }
            let opened = MTActuatorOpen(ref)
            guard opened == 0, MTActuatorIsOpen(ref) else {
                say("Device \(deviceID): actuator did not open (\(opened)).")
                continue
            }
            result.append(Actuator(deviceID: deviceID, ref: ref))
        }
        return result
    }

    private static func frontmostName() -> String {
        NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
    }

    private static func say(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
