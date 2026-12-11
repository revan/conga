import CongaCore
import CoreGraphics
import ScreenCaptureKit

enum WindowPreviews {
    /// Images of the given windows, at most `maxPixelSize` pixels on the longer side. A window
    /// that cannot be captured, or captures blank (see `PreviewCheck`), is left out; without
    /// Screen Recording permission that is all of them.
    static func capture(windowIDs: [Int], maxPixelSize: Int) async -> [Int: CGImage] {
        guard CGPreflightScreenCaptureAccess(),
            // Not only on-screen windows: AeroSpace keeps hidden workspaces' windows off-screen.
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return [:] }

        let wanted = Set(windowIDs)
        var images: [Int: CGImage] = [:]
        for window in content.windows where wanted.contains(Int(window.windowID)) {
            let longer = max(window.frame.width, window.frame.height)
            guard longer > 0 else { continue }
            let scale = min(CGFloat(maxPixelSize) / longer, 2)
            let configuration = SCStreamConfiguration()
            configuration.width = max(Int(window.frame.width * scale), 1)
            configuration.height = max(Int(window.frame.height * scale), 1)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true

            let filter = SCContentFilter(desktopIndependentWindow: window)
            if let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: configuration)
            {
                if isBlank(image) {
                    NSLog("Conga: window %d captured blank; showing its name instead", window.windowID)
                } else {
                    images[Int(window.windowID)] = image
                }
            }
        }
        return images
    }

    /// Side of the grid of pixels `isBlank` samples.
    private static let sampleSide = 32

    /// Whether `image` is blank, judged from its alpha scaled down to a small grid.
    private static func isBlank(_ image: CGImage) -> Bool {
        var pixels = [UInt8](repeating: 0, count: sampleSide * sampleSide * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: sampleSide, height: sampleSide, bitsPerComponent: 8,
                    bytesPerRow: sampleSide * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))
            return true
        }
        let alphas = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        return drawn && PreviewCheck.isBlank(alphas: alphas)
    }
}
