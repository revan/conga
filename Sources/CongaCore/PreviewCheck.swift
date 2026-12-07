/// Whether a captured window preview shows anything. Some apps stop drawing a window that is
/// hidden (AeroSpace parks the windows of hidden workspaces off-screen), and ScreenCaptureKit
/// then returns an image that is all or mostly transparent: a title bar's strip, perhaps, over
/// nothing. Those are better shown as a missing preview, with the window's name on a tile.
public enum PreviewCheck {
    /// An alpha at or above this counts a pixel as drawn.
    public static let drawnAlpha: UInt8 = 128
    /// A preview with fewer drawn pixels than this fraction of the whole is blank.
    public static let minimumDrawn = 0.5

    /// Whether a preview whose pixels have the alpha values `alphas` is blank. An empty one is.
    public static func isBlank(alphas: some Collection<UInt8>) -> Bool {
        guard !alphas.isEmpty else { return true }
        let drawn = alphas.lazy.filter { $0 >= drawnAlpha }.count
        return Double(drawn) < minimumDrawn * Double(alphas.count)
    }
}
