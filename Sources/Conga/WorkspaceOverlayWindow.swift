import AppKit
import CongaCore

/// The overlay shown while swiping: previews of one workspace's windows along the bottom,
/// and above them a row of workspace squares. Its opacity follows gesture progress directly,
/// and it fades out on release.
///
/// The row fades in, sliding up a little, as fast as the caller's `rowOpacity` says. Once the
/// row is open the previews show the outlined workspace's windows, crossfading as the outline
/// moves. The panel spans the screen's width
/// and is tall enough for both from the start, so nothing moves as the row appears.
@MainActor
final class WorkspaceOverlayWindow {
    private static let spacing: CGFloat = 16
    /// Space kept clear at each side of the screen.
    private static let sideMargin: CGFloat = 40
    /// Padding around the window tiles in a square of the full size, and the gap between them.
    private static let tileInset: CGFloat = 14
    private static let tileSpacing: CGFloat = 6
    private static let outlineWidth: CGFloat = 5
    private static let outlineMoveDuration = 0.12
    /// A carried window's preview fits in this fraction of a square, this far above the row.
    private static let liftedScale: CGFloat = 0.8
    private static let liftedGap: CGFloat = 12
    /// The window previews: their height when there is room, the gap between them, and how
    /// far they slide up as they fade in.
    private static let previewHeight: CGFloat = 300
    private static let previewSpacing: CGFloat = 24
    private static let previewSlide: CGFloat = 16
    private static let previewCornerRadius: CGFloat = 10
    /// The gap between the previews and the row above them, and how far the row slides up as
    /// it fades in.
    private static let rowGap: CGFloat = 32
    private static let rowSlide: CGFloat = 16
    /// How much of the blur behind a preview's caption shows; the rest lets the preview through.
    private static let captionBlurOpacity: CGFloat = 0.55
    /// Space between a selected preview and its outline.
    private static let previewOutlineInset: CGFloat = 6

    /// What the outline is around.
    private enum Outlined: Equatable {
        case workspace(String)
        case window(Int)
    }

    private let panel = HUDStyle.makePanel(size: NSSize(width: HUDStyle.size, height: HUDStyle.size))
    private let outline = NSView()
    private var workspaces: [Workspace] = []
    /// Where each workspace's square is, fully shown, by name.
    private var squareFrames: [String: NSRect] = [:]
    private var squareSize: CGFloat = 0
    /// The workspace whose windows are previewed, which is outlined once the row is open.
    private var workspace: String?
    private var level = OverlayLevel.windows(selected: nil)
    private var rowOpacity = 0.0
    private var outlined: Outlined?
    /// Where the outline was last sent, so that a frame that changes nothing leaves a slide
    /// under way alone.
    private var outlineTarget = NSRect.zero
    /// The row of squares, which slides as it fades in.
    private var row: NSView?
    /// The previews band, slid as a whole, and inside it the previews of the
    /// workspace named `previewsWorkspace`, with where each window's sits in the band.
    private var previewsBand: NSView?
    private var previewsContent: NSView?
    private var previewsWorkspace: String?
    private var windowFrames: [Int: NSRect] = [:]
    /// The bottom of the previews and the room they have.
    private var previewsBottom: CGFloat = 0
    private var previewsRoom: CGFloat = 0
    private var previews: [Int: CGImage] = [:]
    /// Each window's size, which the previews are laid out by.
    private var sizes: [Int: CGSize] = [:]
    /// The window being carried to another workspace, shown above the outline instead of
    /// in its square or among the previews.
    private var carrying: Int?
    /// The carried window's preview, and the size it is fitted to, while there is one.
    private var lifted: NSView?
    private var liftedSize = CGSize.zero
    /// The progress last asked for; 0 once hidden.
    private var progress = 0.0
    private var needsRebuild = true
    /// Bumped on every show so a stale fade-out completion does not hide a newer gesture.
    private var generation = 0

    init() {
        outline.wantsLayer = true
        outline.layer?.borderWidth = Self.outlineWidth
        outline.layer?.cornerCurve = .continuous
    }

    /// `workspace` names the workspace whose windows are previewed, outlined at `level`;
    /// `rowOpacity` is how shown the row is. `carrying` is the window being carried, if any.
    func show(
        progress: Double,
        workspace: String?,
        level: OverlayLevel,
        rowOpacity: Double = 0,
        carrying: Int? = nil
    ) {
        // Changes animate only once the overlay is up; it appears in place.
        let wasShown = self.progress > 0 && panel.isVisible
        self.progress = min(max(progress, 0), 1)
        self.rowOpacity = min(max(rowOpacity, 0), 1)
        self.level = level
        if carrying != self.carrying {
            self.carrying = carrying
            needsRebuild = true
        }
        let reselected = workspace != self.workspace
        self.workspace = workspace
        generation += 1
        refresh()
        layOut(animated: wasShown, crossfade: wasShown && reselected)
    }

    /// Replaces what the overlay shows, including while it is on screen.
    /// `sizes` gives each window's size, so its preview's place does not depend on whether
    /// it has been captured yet.
    func update(workspaces: [Workspace], previews: [Int: CGImage], sizes: [Int: CGSize]) {
        self.workspaces = workspaces
        self.previews = previews
        self.sizes = sizes
        needsRebuild = true
        refresh()
        layOut(animated: false, crossfade: false)
    }

    func hide() {
        progress = 0
        // The squares stay where they were while the overlay fades out.
        if carrying != nil {
            carrying = nil
            needsRebuild = true
        }
        // Forget it, so the next gesture does not briefly outline where this one ended.
        workspace = nil
        outlined = nil
        level = .windows(selected: nil)
        rowOpacity = 0
        guard panel.isVisible else { return }
        generation += 1
        let generation = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = HUDStyle.fadeOutDuration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func refresh() {
        guard progress > 0, !workspaces.isEmpty else {
            // Nothing to show yet, or not asked to. A fade-out in progress is left alone.
            if progress > 0 || !panel.isVisible { panel.orderOut(nil) }
            return
        }
        if needsRebuild || !panel.isVisible {
            rebuild()
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        panel.alphaValue = progress
    }

    /// Places the row and the previews for the current progress and row opacity, rebuilds
    /// the previews if the workspace has changed, crossfading if `crossfade`, and puts the
    /// outline in place, sliding it if `animated`.
    private func layOut(animated: Bool, crossfade: Bool) {
        guard progress > 0, panel.isVisible, let row, let previewsBand else { return }
        row.alphaValue = rowOpacity
        row.setFrameOrigin(NSPoint(x: 0, y: -(1 - rowOpacity) * Self.rowSlide))
        previewsBand.setFrameOrigin(NSPoint(x: 0, y: -(1 - progress) * Self.previewSlide))
        if workspace != previewsWorkspace {
            buildPreviews(for: workspace, animated: crossfade)
        }
        placeOutline(animated: animated)
    }

    /// Puts the outline around the selected window, or the outlined workspace's square once
    /// the row is open, sliding it there if it was around something else, or fading it in
    /// there if it was around nothing. Between moves it follows the row and the previews as
    /// they slide.
    private func placeOutline(animated: Bool) {
        let target: Outlined? =
            switch level {
            case .windows(let selected?) where windowFrames[selected] != nil: .window(selected)
            case .windows: nil
            case .workspaces: workspace.flatMap { squareFrames[$0] == nil ? nil : .workspace($0) }
            }
        let wasHidden = outline.isHidden
        let changed = outlined != target
        outlined = target
        outline.isHidden = target == nil
        lifted?.isHidden = target == nil
        guard let target, let frame = outlineFrame(for: target), changed || frame != outlineTarget else { return }
        outlineTarget = frame
        let liftedOrigin = workspace.flatMap { squareFrames[$0] }.map { square in
            WorkspaceOverviewLayout.liftedFrame(
                liftedSize, over: slid(square), scale: Self.liftedScale, gap: Self.liftedGap
            ).origin
        }

        // Resolved here rather than once, so it follows the accent colour and appearance.
        outline.layer?.borderColor = NSColor.controlAccentColor.cgColor
        outline.layer?.cornerRadius = outlineCornerRadius(for: target)
        // Only a move from one thing to another slides; following the row or previews as
        // they slide in does not.
        guard animated && changed && panel.isVisible else {
            outline.frame = frame
            outline.alphaValue = 1
            if let liftedOrigin { lifted?.setFrameOrigin(liftedOrigin) }
            return
        }
        if wasHidden {
            outline.frame = frame
            outline.alphaValue = 0
            if let liftedOrigin { lifted?.setFrameOrigin(liftedOrigin) }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.outlineMoveDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            outline.animator().frame = frame
            outline.animator().alphaValue = 1
            if let liftedOrigin { lifted?.animator().setFrameOrigin(liftedOrigin) }
        }
    }

    /// `square`, where the row's slide has it now.
    private func slid(_ square: NSRect) -> NSRect {
        square.offsetBy(dx: 0, dy: row?.frame.minY ?? 0)
    }

    private func outlineFrame(for outlined: Outlined) -> NSRect? {
        switch outlined {
        case .workspace(let name):
            squareFrames[name].map(slid)
        case .window(let id):
            windowFrames[id].map {
                $0.offsetBy(dx: 0, dy: previewsBand?.frame.minY ?? 0)
                    .insetBy(dx: -Self.previewOutlineInset, dy: -Self.previewOutlineInset)
            }
        }
    }

    private func outlineCornerRadius(for outlined: Outlined) -> CGFloat {
        switch outlined {
        case .workspace: HUDStyle.cornerRadius * squareSize / HUDStyle.size
        case .window: Self.previewCornerRadius + Self.previewOutlineInset
        }
    }

    /// The previews of the windows of the workspace named `name`, in a row along the bottom,
    /// or nothing if it has none, replacing any for another workspace. `animated`
    /// crossfades from the old to the new.
    private func buildPreviews(for name: String?, animated: Bool) {
        guard let previewsBand else { return }
        let old = previewsContent
        previewsContent = nil
        windowFrames = [:]
        previewsWorkspace = name
        if let old {
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.outlineMoveDuration
                    old.animator().alphaValue = 0
                } completionHandler: {
                    MainActor.assumeIsolated { old.removeFromSuperview() }
                }
            } else {
                old.removeFromSuperview()
            }
        }
        guard let name, let workspace = workspaces.first(where: { $0.name == name }) else { return }

        let view = NSView(frame: previewsBand.bounds)
        // The carried window is shown above the outline instead.
        let windows = workspace.windows.filter { $0.id != carrying }
        let frames = WorkspaceOverviewLayout.previewFrames(
            sizes: windows.map(layoutSize),
            centerX: view.bounds.midX,
            bottom: previewsBottom,
            height: previewsRoom,
            minX: Self.sideMargin,
            width: view.bounds.width - 2 * Self.sideMargin,
            spacing: Self.previewSpacing
        )
        for (window, frame) in zip(windows, frames) {
            let container = NSView(frame: frame)
            container.wantsLayer = true
            container.layer?.shadowColor = NSColor.black.cgColor
            container.layer?.shadowOpacity = 0.45
            container.layer?.shadowRadius = 16
            container.layer?.shadowOffset = CGSize(width: 0, height: -6)
            let tile = makeTile(
                for: window, in: container.bounds, cornerRadius: Self.previewCornerRadius, fontSize: 13
            )
            if previews[window.id] == nil {
                // A name alone, floating over whatever is behind, is hard to read: give it the
                // glass the squares have, as it has in them.
                tile.frame = container.bounds
                container.addSubview(
                    HUDStyle.makeBackground(
                        containing: tile, size: frame.size, cornerRadius: Self.previewCornerRadius
                    ))
            } else {
                container.addSubview(tile)
            }
            view.addSubview(container)
            windowFrames[window.id] = frame
        }
        previewsBand.addSubview(view)
        previewsContent = view
        if animated {
            view.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.outlineMoveDuration
                view.animator().alphaValue = 1
            }
        }
    }

    /// Lays the previews band out along the bottom of the screen under the pointer, and the
    /// row of squares above it.
    private func rebuild() {
        guard let screen = HUDStyle.activeScreen()?.frame else { return }
        needsRebuild = false

        // Each monitor's workspaces are a group of their own, set apart by half a square.
        let breaks = WorkspaceOverviewLayout.monitorBreaks(in: workspaces)
        let size = WorkspaceOverviewLayout.squareSize(
            count: workspaces.count,
            breaks: breaks.count,
            available: screen.width - 2 * Self.sideMargin,
            preferred: HUDStyle.size,
            spacing: Self.spacing
        )
        let (offsets, width) = WorkspaceOverviewLayout.squareOffsets(
            count: workspaces.count, breaks: breaks, size: size, spacing: Self.spacing
        )

        // The full width of the screen. The outline needs a little room around the previews;
        // a carried window's preview needs room above the row. The previews give way first.
        let carried = carrying.flatMap { id in workspaces.lazy.flatMap(\.windows).first { $0.id == id } }
        let base = Self.outlineWidth + Self.previewOutlineInset
        let liftRoom = carried == nil ? 0 : Self.liftedGap + size * Self.liftedScale
        let available =
            screen.height - HUDStyle.bottomMargin - base - Self.rowGap - size - Self.outlineWidth - liftRoom
            - Self.sideMargin
        previewsRoom = max(min(Self.previewHeight, available), 0)
        previewsBottom = base
        let rowBottom = base + previewsRoom + Self.rowGap
        let height = rowBottom + size + Self.outlineWidth + liftRoom
        let bounds = NSRect(x: 0, y: 0, width: screen.width, height: height)
        let content = NSView(frame: bounds)

        let band = NSView(frame: bounds)
        content.addSubview(band)
        previewsBand = band
        previewsContent = nil
        previewsWorkspace = nil
        windowFrames = [:]

        let row = NSView(frame: bounds)
        let left = (screen.width - width) / 2
        squareSize = size
        squareFrames = [:]
        for (workspace, offset) in zip(workspaces, offsets) {
            let square = HUDStyle.makeBackground(containing: makeContent(for: workspace, size: size), size: size)
            square.setFrameOrigin(NSPoint(x: left + offset, y: rowBottom))
            row.addSubview(square)
            squareFrames[workspace.name] = square.frame
        }
        content.addSubview(row)
        self.row = row
        content.addSubview(outline)
        outlined = nil
        lifted = carried.map { window in
            let view = makeLifted(window, squareSize: size)
            content.addSubview(view)
            return view
        }
        panel.contentView = content
        panel.setFrame(
            NSRect(x: screen.minX, y: screen.minY + HUDStyle.bottomMargin - base, width: screen.width, height: height),
            display: true
        )
    }

    /// The workspace's windows tiled, with its number drawn over them.
    private func makeContent(for workspace: Workspace, size: CGFloat) -> NSView {
        let bounds = NSRect(x: 0, y: 0, width: size, height: size)
        let scale = size / HUDStyle.size
        let content = NSView(frame: bounds)

        // The carried window is shown above the outline instead.
        let windows = workspace.windows.filter { $0.id != carrying }
        let cells = WorkspaceOverviewLayout.thumbnailFrames(
            count: windows.count,
            in: bounds.insetBy(dx: Self.tileInset * scale, dy: Self.tileInset * scale),
            spacing: Self.tileSpacing * scale
        )
        for (window, cell) in zip(windows, cells) {
            content.addSubview(makeTile(for: window, in: cell))
        }

        let number = NSTextField(labelWithString: workspace.name)
        number.font = .systemFont(ofSize: 84 * scale, weight: .medium)
        number.sizeToFit()
        number.setFrameOrigin(
            NSPoint(x: bounds.midX - number.frame.width / 2, y: bounds.midY - number.frame.height / 2))
        if windows.isEmpty {
            number.textColor = workspace.isFocused ? .labelColor : .secondaryLabelColor
        } else {
            // White with a shadow stays readable over light and dark previews alike.
            number.textColor = .white.withAlphaComponent(workspace.isFocused ? 1 : 0.75)
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = 6 * scale
            number.shadow = shadow
        }
        content.addSubview(number)
        return content
    }

    /// The carried window's preview, or its name in a tile, with a shadow to lift it off the
    /// row. `select` puts it in place.
    private func makeLifted(_ window: WorkspaceWindow, squareSize: CGFloat) -> NSView {
        let frame = WorkspaceOverviewLayout.liftedFrame(
            layoutSize(of: window), over: CGRect(x: 0, y: 0, width: squareSize, height: squareSize),
            scale: Self.liftedScale, gap: 0
        )
        liftedSize = frame.size
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        container.layer?.shadowColor = NSColor.black.cgColor
        container.layer?.shadowOpacity = 0.5
        container.layer?.shadowRadius = 12
        container.layer?.shadowOffset = CGSize(width: 0, height: -4)
        container.addSubview(makeTile(for: window, in: container.bounds))
        return container
    }

    /// The proportions the window's preview is laid out by.
    private func layoutSize(of window: WorkspaceWindow) -> CGSize {
        WorkspaceOverviewLayout.previewSize(
            window: sizes[window.id],
            image: previews[window.id].map { CGSize(width: $0.width, height: $0.height) }
        )
    }

    /// A preview of the window fitted into `cell`, with its name over the bottom edge, or its
    /// name alone if there is no preview.
    private func makeTile(
        for window: WorkspaceWindow, in cell: CGRect, cornerRadius: CGFloat = 4, fontSize: CGFloat = 11
    ) -> NSView {
        if let preview = previews[window.id] {
            let size = NSSize(width: preview.width, height: preview.height)
            let tile = NSView(frame: WorkspaceOverviewLayout.aspectFit(size, in: cell))
            tile.wantsLayer = true
            tile.layer?.cornerRadius = cornerRadius
            tile.layer?.masksToBounds = true
            // Behind a window that is partly transparent, so the row does not show through it.
            tile.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
            let view = NSImageView(frame: tile.bounds)
            view.image = NSImage(cgImage: preview, size: size)
            view.imageScaling = .scaleAxesIndependently
            tile.addSubview(view)
            if let caption = makeCaption(window.displayName, width: tile.bounds.width, fontSize: fontSize),
                caption.frame.height <= tile.bounds.height / 2
            {
                tile.addSubview(caption)
            }
            return tile
        }

        let tile = NSView(frame: cell)
        tile.wantsLayer = true
        tile.layer?.cornerRadius = cornerRadius + 2
        tile.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor

        let name = makeNameLabel(window.displayName, fontSize: fontSize, lines: 2)
        let padding: CGFloat = 4
        let fitting = name.sizeThatFits(NSSize(width: cell.width - 2 * padding, height: cell.height))
        let height = min(fitting.height, cell.height)
        name.frame = NSRect(x: padding, y: (cell.height - height) / 2, width: cell.width - 2 * padding, height: height)
        tile.addSubview(name)
        return tile
    }

    /// The window's name on one line, in a band of blur across the bottom of a preview `width`
    /// wide, so it reads over light and dark previews alike. Nil for an empty name.
    private func makeCaption(_ text: String, width: CGFloat, fontSize: CGFloat) -> NSView? {
        guard !text.isEmpty else { return nil }
        let name = makeNameLabel(text, fontSize: fontSize, lines: 1)
        let padding = (fontSize * 0.4).rounded()
        let labelHeight = name.sizeThatFits(NSSize(width: width - 2 * padding, height: .greatestFiniteMagnitude)).height
        let frame = NSRect(x: 0, y: 0, width: width, height: (labelHeight + 2 * padding * 0.6).rounded(.up))
        let caption = NSView(frame: frame)
        // Blurs the preview behind it, within the panel, rather than the screen behind the panel.
        // Partly transparent, so the preview still shows through; the text's shadow keeps it
        // readable where the blur alone would not.
        let blur = NSVisualEffectView(frame: caption.bounds)
        blur.blendingMode = .withinWindow
        blur.material = .hudWindow
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.state = .active
        blur.alphaValue = Self.captionBlurOpacity
        caption.addSubview(blur)
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = .zero
        name.shadow = shadow
        name.frame = NSRect(
            x: padding, y: (frame.height - labelHeight) / 2, width: width - 2 * padding, height: labelHeight)
        caption.addSubview(name)
        return caption
    }

    private func makeNameLabel(_ text: String, fontSize: CGFloat, lines: Int) -> NSTextField {
        let name = NSTextField(wrappingLabelWithString: text)
        name.font = .systemFont(ofSize: fontSize, weight: .medium)
        name.textColor = .white
        name.alignment = .center
        name.maximumNumberOfLines = lines
        name.cell?.truncatesLastVisibleLine = true
        name.cell?.lineBreakMode = .byTruncatingTail
        return name
    }
}
