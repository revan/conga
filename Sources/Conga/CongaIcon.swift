import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Conga's icon: four standing figures in a line receding to the right, each smaller and
/// fainter than the one in front and cut out around it. Drawn in code so the menu bar's
/// template image and the app icon share one drawing.
enum CongaIcon {
    /// Where each figure stands in the 40 × 40 square the icon is drawn in, front first,
    /// with the opacity it is drawn at. The cut-out around each figure's right arm must pass
    /// beyond the torso of the one behind, not into its armpit gap, or a sliver of that
    /// figure's arm is left as a spike.
    private static let figures: [(x: CGFloat, y: CGFloat, scale: CGFloat, opacity: CGFloat)] = [
        (3.15, 4.7, 1.1, 1),
        (14.05, 7.2, 0.9, 0.9),
        (23.05, 9.2, 0.72, 0.8),
        (29.89, 10.7, 0.58, 0.7),
    ]
    private static let side: CGFloat = 40
    /// How wide the gap cut around a figure into the one behind it is, in the square's units.
    private static let cutOut: CGFloat = 0.9

    /// One figure, 12 wide and 27.75 tall, y pointing down: a round head over a body whose
    /// arms hang apart from the torso below the shoulders, and two legs.
    private static func figure() -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: 2.8, y: 0.05, width: 6.4, height: 6.4))
        // Each arc runs from angle 0 to ±π, or around a shoulder; increasing angles turn
        // from +x towards +y, which is down here.
        func arc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ start: CGFloat, _ end: CGFloat) {
            path.addArc(
                center: CGPoint(x: x, y: y), radius: radius, startAngle: start, endAngle: end, clockwise: end < start)
        }
        path.move(to: CGPoint(x: 3, y: 7.3))
        path.addLine(to: CGPoint(x: 9, y: 7.3))
        arc(9, 10.3, 3, -.pi / 2, 0)  // right shoulder
        path.addLine(to: CGPoint(x: 12, y: 16.3))
        arc(10.9, 16.3, 1.1, 0, .pi)  // right hand
        path.addLine(to: CGPoint(x: 9.8, y: 11.8))
        arc(9.3, 11.8, 0.5, 0, -.pi)  // right armpit
        path.addLine(to: CGPoint(x: 8.8, y: 26.525))
        arc(7.575, 26.525, 1.225, 0, .pi)  // right foot
        path.addLine(to: CGPoint(x: 6.35, y: 18.54))
        arc(6, 18.54, 0.35, 0, -.pi)  // crotch
        path.addLine(to: CGPoint(x: 5.65, y: 26.525))
        arc(4.425, 26.525, 1.225, 0, .pi)  // left foot
        path.addLine(to: CGPoint(x: 3.2, y: 11.8))
        arc(2.7, 11.8, 0.5, 0, -.pi)  // left armpit
        path.addLine(to: CGPoint(x: 2.2, y: 16.3))
        arc(1.1, 16.3, 1.1, 0, .pi)  // left hand
        path.addLine(to: CGPoint(x: 0, y: 10.3))
        arc(3, 10.3, 3, .pi, .pi * 3 / 2)  // left shoulder
        path.closeSubpath()
        return path
    }

    /// Draws the figures in `color` into `rect` of a context whose y axis points down.
    static func drawFigures(in context: CGContext, rect: CGRect, color: CGColor) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / side, y: rect.height / side)
        // A layer of their own, so the cut-outs clear only the figures, never what the
        // image is drawn onto (a drawing handler can be handed the menu bar's own context).
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        // Back to front, so each figure clears its outline out of the ones behind it.
        let figure = figure()
        for placed in figures.reversed() {
            var transform = CGAffineTransform(translationX: placed.x, y: placed.y)
                .scaledBy(x: placed.scale, y: placed.scale)
            guard let shape = figure.copy(using: &transform) else { continue }
            context.saveGState()
            context.setBlendMode(.clear)
            context.addPath(shape)
            context.setLineWidth(cutOut * 2)
            context.setLineJoin(.round)
            context.drawPath(using: .fillStroke)
            context.restoreGState()
            context.addPath(shape)
            context.setFillColor(color.copy(alpha: color.alpha * placed.opacity) ?? color)
            context.fillPath()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// The menu bar icon, a template image the system colours to suit the menu bar.
    static func statusBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawFigures(in: context, rect: rect, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Conga"
        return image
    }

    /// The app icon at `pixels` square: white figures on a coral rounded square, laid out
    /// on Apple's macOS icon grid (an 824 square inset 100 on a 1024 canvas).
    static func appIcon(pixels: Int) -> CGImage? {
        guard
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        let unit = CGFloat(pixels) / 1024
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: 1, y: -1)
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824).applying(CGAffineTransform(scaleX: unit, y: unit))
        context.addPath(CGPath(roundedRect: tile, cornerWidth: 185 * unit, cornerHeight: 185 * unit, transform: nil))
        context.setFillColor(CGColor(srgbRed: 0xE8 / 255, green: 0x60 / 255, blue: 0x3C / 255, alpha: 1))
        context.fillPath()
        let glyph = 600 * unit
        drawFigures(
            in: context,
            rect: CGRect(
                x: (CGFloat(pixels) - glyph) / 2, y: (CGFloat(pixels) - glyph) / 2, width: glyph, height: glyph),
            color: CGColor(gray: 1, alpha: 1)
        )
        return context.makeImage()
    }

    /// Writes the PNGs `iconutil` turns into an .icns into `directory` (an `.iconset`).
    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                guard let image = appIcon(pixels: points * scale),
                    let destination = CGImageDestinationCreateWithURL(
                        directory.appending(path: name) as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}
