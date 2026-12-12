import CongaCore
import CoreGraphics
import Foundation
import ScreenCaptureKit

enum WindowPreviews {
    /// The size of every window the window server knows of, by ID, hidden ones included:
    /// AeroSpace parks a hidden workspace's windows off-screen but keeps their sizes.
    static func sizes() -> [Int: CGSize] {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var sizes: [Int: CGSize] = [:]
        for info in list {
            guard let id = info[kCGWindowNumber as String] as? Int,
                let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: dictionary)
            else { continue }
            sizes[id] = bounds.size
        }
        return sizes
    }

    /// Images of the windows in `batches`, at most `maxPixelSize` pixels on the longer side.
    /// The windows of a batch are captured together, and each batch's images go to `deliver`
    /// as soon as they are all in, which says whether to go on to the next. A window that
    /// cannot be captured, or captures blank (see `PreviewCheck`), is left out. Without Screen
    /// Recording permission nothing is delivered.
    static func capture(
        batches: [[Int]], maxPixelSize: Int, deliver: @MainActor ([Int: CGImage]) -> Bool
    ) async {
        guard CGPreflightScreenCaptureAccess(),
            // Not only on-screen windows: AeroSpace keeps hidden workspaces' windows off-screen.
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return }
        let windows = Dictionary(content.windows.map { (Int($0.windowID), $0) }) { first, _ in first }

        for batch in batches {
            let images = await withTaskGroup(of: (Int, CGImage?).self) { group in
                for id in batch {
                    // SCWindow is not Sendable, but each goes to one task alone, which only reads it.
                    guard let found = windows[id] else { continue }
                    nonisolated(unsafe) let window = found
                    group.addTask { (id, await capture(window, maxPixelSize: maxPixelSize)) }
                }
                var images: [Int: CGImage] = [:]
                for await (id, image) in group {
                    images[id] = image
                }
                return images
            }
            guard await deliver(images) else { return }
        }
    }

    /// An image of `window`, or nil if it cannot be captured or captures blank.
    private static func capture(_ window: SCWindow, maxPixelSize: Int) async -> CGImage? {
        let longer = max(window.frame.width, window.frame.height)
        guard longer > 0 else { return nil }
        let scale = min(CGFloat(maxPixelSize) / longer, 2)
        let configuration = SCStreamConfiguration()
        configuration.width = max(Int(window.frame.width * scale), 1)
        configuration.height = max(Int(window.frame.height * scale), 1)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true

        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard
            let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        else { return nil }
        if isBlank(image) {
            NSLog("Conga: window %d captured blank; showing its name instead", window.windowID)
            return nil
        }
        return image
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
