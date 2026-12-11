import AppKit
import CongaCore

/// The row of workspace squares shown while swiping up or sideways. Its opacity follows
/// gesture progress directly, and it fades out on release.
///
/// Raising the selected workspace lifts its square by `raisedLift` of its side and fades in
/// larger previews of its windows above the row, the window switcher, as fast as the caller's
/// `switcherOpacity` says. The panel spans the
/// screen's width and is tall enough for them from the start, so nothing moves as it opens.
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
    /// How far a fully raised square rises, as a fraction of its side.
    private static let raisedLift: CGFloat = 0.2
    /// The window switcher's previews: their height when there is room, the gap between them
    /// and above the raised square, and how far they slide up as they fade in.
    private static let switcherHeight: CGFloat = 300
    private static let switcherSpacing: CGFloat = 24
    private static let switcherGap: CGFloat = 32
    private static let switcherSlide: CGFloat = 16
    private static let switcherCornerRadius: CGFloat = 10
    /// How much of the blur behind a preview's caption shows; the rest lets the preview through.
    private static let captionBlurOpacity: CGFloat = 0.55
    /// Space between a selected preview and its outline.
    private static let switcherOutlineInset: CGFloat = 6

    /// What the outline is around.
    private enum Outlined: Equatable {
        case workspace(String)
        case window(Int)
    }

    private let panel = HUDStyle.makePanel(size: NSSize(width: HUDStyle.size, height: HUDStyle.size))
    private let outline = NSView()
    private var workspaces: [Workspace] = []
    /// Where each workspace's square is in the row, by name.
    private var squareFrames: [String: NSRect] = [:]
    private var squareViews: [String: NSView] = [:]
    private var squareSize: CGFloat = 0
    private var selected: String?
    /// How far the selected workspace is raised, and the window outlined in the switcher.
    private var raise = 0.0
    /// How shown the switcher's previews are, which can run ahead of the raise.
    private var switcherOpacity = 0.0
    private var selectedWindow: Int?
    private var outlined: Outlined?
    /// Where the outline was last sent, so that a frame that changes nothing leaves a slide
    /// under way alone.
    private var outlineTarget = NSRect.zero
    /// The row's view, which the switcher's previews are added to.
    private var row: NSView?
    /// The switcher's previews, for the workspace named `switcherWorkspace`, and where each
    /// window's sits when fully shown.
    private var switcherView: NSView?
    private var switcherWorkspace: String?
    private var windowFrames: [Int: NSRect] = [:]
    /// The bottom of the switcher's previews when fully raised, and the room they have.
    private var switcherBottom: CGFloat = 0
    private var switcherRoom: CGFloat = 0
    private var previews: [Int: CGImage] = [:]
    /// The window being carried to another workspace, shown above the outline instead of
    /// in its square.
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

    /// `selected` names the workspace to outline, if any; `carrying` is the window being
    /// carried, if any. `raise` lifts the selected workspace into the window switcher, whose
    /// previews are shown as far as `switcherOpacity` says, and where `selectedWindow`, if
    /// any, is outlined instead.
    func show(
        progress: Double,
        selected: String?,
        carrying: Int? = nil,
        raise: Double = 0,
        switcherOpacity: Double = 0,
        selectedWindow: Int? = nil
    ) {
        // Changes to the outline animate only once the overlay is up; it appears in place.
        let wasShown = self.progress > 0 && panel.isVisible
        self.progress = min(max(progress, 0), 1)
        self.raise = min(max(raise, 0), 1)
        self.switcherOpacity = min(max(switcherOpacity, 0), 1)
        self.selectedWindow = selectedWindow
        if carrying != self.carrying {
            self.carrying = carrying
            needsRebuild = true
        }
        generation += 1
        refresh()
        select(selected, animated: wasShown)
    }

    /// Replaces what the overlay shows, including while it is on screen.
    func update(workspaces: [Workspace], previews: [Int: CGImage]) {
        self.workspaces = workspaces
        self.previews = previews
        needsRebuild = true
        refresh()
    }

    func hide() {
        progress = 0
        // The squares stay where they were while the overlay fades out.
        if carrying != nil {
            carrying = nil
            needsRebuild = true
        }
        // Forget it, so the next gesture does not briefly outline where this one ended.
        selected = nil
        outlined = nil
        selectedWindow = nil
        raise = 0
        switcherOpacity = 0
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
            select(selected, animated: false)
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        panel.alphaValue = progress
    }

    /// Puts the outline around the selected window in the switcher, or else the selected
    /// workspace's square, sliding it there if it was around something else, or fading it in
    /// there if it was around nothing. Between moves it follows the raise as it changes.
    private func select(_ name: String?, animated: Bool) {
        // Seeking while raised lowers one square and lifts the next: slide them as the
        // outline slides.
        let reselected = name != selected
        selected = name
        layOutRaise(animated: animated && reselected && panel.isVisible)
        let target: Outlined? =
            if let selectedWindow, windowFrames[selectedWindow] != nil {
                .window(selectedWindow)
            } else {
                name.flatMap { squareFrames[$0] == nil ? nil : .workspace($0) }
            }
        let wasHidden = outline.isHidden
        let changed = outlined != target
        outlined = target
        outline.isHidden = target == nil
        lifted?.isHidden = target == nil
        guard let target, let frame = outlineFrame(for: target), changed || frame != outlineTarget || !animated else {
            return
        }
        outlineTarget = frame
        let liftedOrigin = name.flatMap { squareFrames[$0] }.map { square in
            WorkspaceOverviewLayout.liftedFrame(liftedSize, over: square, scale: Self.liftedScale, gap: Self.liftedGap)
                .origin
        }

        // Resolved here rather than once, so it follows the accent colour and appearance.
        outline.layer?.borderColor = NSColor.controlAccentColor.cgColor
        outline.layer?.cornerRadius = outlineCornerRadius(for: target)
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

    private func outlineFrame(for outlined: Outlined) -> NSRect? {
        switch outlined {
        case .workspace(let name):
            squareFrames[name].map { raisedFrame(of: $0, name: name) }
        case .window(let id):
            windowFrames[id].map { $0.insetBy(dx: -Self.switcherOutlineInset, dy: -Self.switcherOutlineInset) }
        }
    }

    private func outlineCornerRadius(for outlined: Outlined) -> CGFloat {
        switch outlined {
        case .workspace: HUDStyle.cornerRadius * squareSize / HUDStyle.size
        case .window: Self.switcherCornerRadius + Self.switcherOutlineInset
        }
    }

    /// `frame`, the square of the workspace named `name`, lifted as far as it is raised.
    private func raisedFrame(of frame: NSRect, name: String) -> NSRect {
        guard name == selected else { return frame }
        return frame.offsetBy(dx: 0, dy: raise * Self.raisedLift * squareSize)
    }

    /// Lifts the selected square as far as it is raised, lowers the rest, and fades the
    /// switcher's previews in with it, building them if the raised workspace has changed.
    /// `animated` slides the squares that move, as the outline moves.
    private func layOutRaise(animated: Bool = false) {
        let moves = squareViews.compactMap { name, view -> (NSView, NSPoint)? in
            guard let frame = squareFrames[name] else { return nil }
            let origin = raisedFrame(of: frame, name: name).origin
            return view.frame.origin == origin ? nil : (view, origin)
        }
        if animated && !moves.isEmpty {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.outlineMoveDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for (view, origin) in moves { view.animator().setFrameOrigin(origin) }
            }
        } else {
            for (view, origin) in moves { view.setFrameOrigin(origin) }
        }
        let raised = raise > 0 ? selected : nil
        if raised != switcherWorkspace {
            buildSwitcher(for: raised)
        }
        guard let switcherView else { return }
        switcherView.alphaValue = switcherOpacity
        switcherView.setFrameOrigin(NSPoint(x: 0, y: -(1 - switcherOpacity) * Self.switcherSlide))
    }

    /// The previews of the windows of the workspace named `name`, in a row above the squares,
    /// replacing any for another workspace.
    private func buildSwitcher(for name: String?) {
        switcherView?.removeFromSuperview()
        switcherView = nil
        windowFrames = [:]
        switcherWorkspace = name
        guard let row, let name, let workspace = workspaces.first(where: { $0.name == name }),
            !workspace.windows.isEmpty
        else { return }

        let sizes = workspace.windows.map { window in
            previews[window.id].map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 16, height: 10)
        }
        let center = squareFrames[name]?.midX ?? row.bounds.midX
        let frames = WorkspaceOverviewLayout.switcherFrames(
            sizes: sizes,
            centerX: center,
            bottom: switcherBottom,
            height: switcherRoom,
            minX: Self.sideMargin,
            width: row.bounds.width - 2 * Self.sideMargin,
            spacing: Self.switcherSpacing
        )
        let view = NSView(frame: row.bounds)
        for (window, frame) in zip(workspace.windows, frames) {
            let container = NSView(frame: frame)
            container.wantsLayer = true
            container.layer?.shadowColor = NSColor.black.cgColor
            container.layer?.shadowOpacity = 0.45
            container.layer?.shadowRadius = 16
            container.layer?.shadowOffset = CGSize(width: 0, height: -6)
            let tile = makeTile(
                for: window, in: container.bounds, cornerRadius: Self.switcherCornerRadius, fontSize: 13
            )
            if previews[window.id] == nil {
                // A name alone, floating over whatever is behind, is hard to read: give it the
                // glass the squares have, as it has in them.
                tile.frame = container.bounds
                container.addSubview(
                    HUDStyle.makeBackground(
                        containing: tile, size: frame.size, cornerRadius: Self.switcherCornerRadius
                    ))
            } else {
                container.addSubview(tile)
            }
            view.addSubview(container)
            windowFrames[window.id] = frame
        }
        row.addSubview(view, positioned: .below, relativeTo: outline)
        switcherView = view
    }

    /// Lays the squares out in a row, centred near the bottom of the screen under the pointer.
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

        // The full width of the screen, for the switcher's previews, and room above the row for
        // them or a carried window's preview. The outline needs a little room around the squares.
        let carried = carrying.flatMap { id in workspaces.lazy.flatMap(\.windows).first { $0.id == id } }
        let base = Self.outlineWidth
        let raisedTop = base + size * (1 + Self.raisedLift)
        let available = screen.height - HUDStyle.bottomMargin - raisedTop - Self.switcherGap - Self.sideMargin
        switcherRoom = max(min(Self.switcherHeight, available), 0)
        switcherBottom = raisedTop + Self.switcherGap
        let liftedTop = base + size + Self.liftedGap + size * Self.liftedScale
        let height = max(
            switcherBottom + switcherRoom + Self.switcherOutlineInset + Self.outlineWidth,
            carried == nil ? 0 : liftedTop)
        let row = NSView(frame: NSRect(x: 0, y: 0, width: screen.width, height: height))
        let left = (screen.width - width) / 2
        squareSize = size
        squareFrames = [:]
        squareViews = [:]
        for (workspace, offset) in zip(workspaces, offsets) {
            let square = HUDStyle.makeBackground(containing: makeContent(for: workspace, size: size), size: size)
            square.setFrameOrigin(NSPoint(x: left + offset, y: base))
            row.addSubview(square)
            squareFrames[workspace.name] = square.frame
            squareViews[workspace.name] = square
        }
        row.addSubview(outline)
        self.row = row
        // Built again for the new squares and previews when next raised.
        switcherView = nil
        switcherWorkspace = nil
        windowFrames = [:]
        lifted = carried.map { window in
            let view = makeLifted(window, squareSize: size)
            row.addSubview(view)
            return view
        }
        panel.contentView = row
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
        let source =
            previews[window.id].map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 16, height: 10)
        let frame = WorkspaceOverviewLayout.liftedFrame(
            source, over: CGRect(x: 0, y: 0, width: squareSize, height: squareSize),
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
