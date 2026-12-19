import Foundation

/// The sideways and up a gesture is read along: the trackpad's own, turned counter-clockwise
/// by `tilt` radians, so that a hand coming at the trackpad from an angle seeks along its own
/// sideways. Vectors are in trackpad heights on both axes (x scaled by `TouchFrame.aspect`),
/// so that angles are the ones on the trackpad.
public struct GestureAxes: Equatable, Sendable {
    /// The most the axes turn either way, so that an odd start cannot swap sideways and up.
    public static let maximumTilt = 35.0 * .pi / 180

    /// Counter-clockwise, in radians, within `maximumTilt`.
    public let tilt: Double

    public init(tilt: Double) {
        self.tilt = min(max(tilt, -Self.maximumTilt), Self.maximumTilt)
    }

    /// Axes whose up points along (`x`, `y`).
    public init(up x: Double, _ y: Double) {
        self.init(tilt: atan2(-x, y))
    }

    /// Axes whose right points along (`x`, `y`).
    public init(sideways x: Double, _ y: Double) {
        self.init(tilt: atan2(y, x))
    }

    /// (`x`, `y`) as movement along these axes: rightwards and upwards.
    public func split(_ x: Double, _ y: Double) -> (along: Double, across: Double) {
        let c = cos(tilt)
        let s = sin(tilt)
        return (x * c + y * s, y * c - x * s)
    }
}
