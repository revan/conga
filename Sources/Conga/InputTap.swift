import AppKit
import CongaCore
import os

/// Event taps for what MultitouchSupport cannot do, since it only observes touches.
///
/// The scroll tap keeps scroll and trackpad gesture events from reaching other apps while the
/// workspace overlay is open, because the same fingers also scroll whatever is under the pointer.
///
/// The click watch reports the left button going down and up, so that a swipe made while a
/// click is held can carry the clicked window. It is listen-only: the window server never
/// waits for it. The click filter neutralises a carried window's click: its drags are dropped
/// and its mouse-up is delivered outside the window, so the app under it neither follows the
/// seeking fingers nor sees a completed click.
///
/// A tap that can drop events stands in the way of every event it covers: the window server
/// holds each one until the tap answers, and later events, keyboard included, queue behind it.
/// So the scroll tap and the click filter are enabled only while they have something to do,
/// the scroll tap while there is something to drop and the click filter while a click is
/// neutralised, and all taps run on a thread of their own, never waiting on the main thread,
/// which is busy drawing the overlay at the same time.
///
/// Such a tap needs Accessibility permission. Without it the taps cannot be created and
/// nothing is blocked or carried; they are created as soon as the permission is granted, or
/// the next time the overlay opens. If the permission is taken away while they exist, the
/// window server keeps sending them events but no longer accepts what they send back, so input
/// stops for as long as one is enabled. The taps are therefore removed as soon as the
/// permission is found missing: when the system announces a change, on a mouse-down, at most
/// every `trustCheckInterval` while a filtering tap sees events, and when one is disabled.
final class InputTap: Sendable {
    private struct State {
        var scrolls = ScrollFilter()
        var clicks = ClickFilter()
        var taps: Taps?
        var scrollSwitch = TapSwitch()
        var clickWatchSwitch = TapSwitch()
        var clickFilterSwitch = TapSwitch()
        var watchesClicks = false
        /// Where a neutralised click's mouse-up is delivered.
        var dropPoint = CGPoint.zero
        var onClick: (@Sendable (Click) -> Void)?
        /// When a filtering tap last checked that the permission is still granted.
        var lastTrustCheck = -Double.infinity
        var isWaitingForTrust = false
    }

    private struct Taps {
        var scroll: CFMachPort
        var clickWatch: CFMachPort
        var clickFilter: CFMachPort
        /// The taps' thread's run loop, once it is running.
        var runLoop: CFRunLoop?

        var all: [CFMachPort] { [scroll, clickWatch, clickFilter] }
    }

    enum Click {
        case down(CGPoint)
        /// `moved` says the mouse-up was delivered elsewhere than `location`, where it happened.
        case up(CGPoint, moved: Bool)
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// `NSEvent.EventType` raw values for the trackpad's gesture events, which `CGEventType`
    /// has no cases for: rotate, begin and end gesture, gesture, magnify, swipe, smart magnify.
    private static let gestureTypes: [UInt32] = [18, 19, 20, 29, 30, 31, 32]

    /// How often, at most, a filtering tap asks whether the permission is still granted.
    private static let trustCheckInterval = 0.25

    /// Asks for Accessibility permission, with the system's prompt, and creates the taps if it
    /// is already granted. `onClick` is called on the main actor as the left button goes down
    /// and up, while `watchesClicks` is set.
    @MainActor func start(onClick: @escaping @MainActor (Click) -> Void) {
        state.withLockUnchecked { state in
            state.onClick = { click in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { onClick(click) }
                }
            }
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        NSLog("Conga: Accessibility permission %@", trusted ? "granted" : "not granted")
        // Posted when any app's Accessibility permission changes, possibly before the change
        // is visible to AXIsProcessTrusted, so look again a moment later.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                MainActor.assumeIsolated { accessibilityChanged() }
            }
        }
        if trusted {
            installTapsIfNeeded()
        } else {
            // A carry needs the click watch before any overlay opens, so do not wait for one.
            waitForTrust()
        }
    }

    /// Removes the taps, so that nothing is left in the way of input as the app quits.
    func stop() {
        removeTaps()
    }

    var isBlocking: Bool {
        get { state.withLockUnchecked { $0.scrolls.isBlocking } }
        set {
            if newValue { installTapsIfNeeded() }
            state.withLockUnchecked { state in
                state.scrolls.isBlocking = newValue
                Self.updateTapsEnabled(&state)
            }
        }
    }

    var watchesClicks: Bool {
        get { state.withLockUnchecked { $0.watchesClicks } }
        set {
            state.withLockUnchecked { state in
                state.watchesClicks = newValue
                Self.updateTapsEnabled(&state)
            }
        }
    }

    /// Neutralises the click being held, delivering its mouse-up at `dropPoint`, unless it has
    /// already become a drag. Returns whether it did.
    func neutraliseClick(dropPoint: CGPoint) -> Bool {
        guard AXIsProcessTrusted() else {
            removeTapsForLostTrust()
            return false
        }
        return state.withLockUnchecked { state in
            guard state.taps != nil, state.clicks.neutralise() else { return false }
            state.dropPoint = dropPoint
            Self.updateTapsEnabled(&state)
            return true
        }
    }

    @MainActor private func accessibilityChanged() {
        if AXIsProcessTrusted() {
            installTapsIfNeeded()
        } else {
            removeTapsForLostTrust()
        }
    }

    /// Checks every 2 s until the permission is granted, then creates the taps.
    @MainActor private func waitForTrust() {
        let alreadyWaiting = state.withLockUnchecked { state in
            defer { state.isWaitingForTrust = true }
            return state.isWaitingForTrust
        }
        guard !alreadyWaiting else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            state.withLockUnchecked { $0.isWaitingForTrust = false }
            NSLog("Conga: Accessibility permission granted")
            installTapsIfNeeded()
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    private func installTapsIfNeeded() {
        guard state.withLockUnchecked({ $0.taps == nil }) else { return }
        var scrollMask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        for type in Self.gestureTypes { scrollMask |= CGEventMask(1) << type }
        let clickMask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            .reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        let clickFilterMask = [CGEventType.leftMouseDragged, .leftMouseUp]
            .reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }

        let scrollCallback: CGEventTapCallBack = { _, type, event, userInfo in
            let tap = Unmanaged<InputTap>.fromOpaque(userInfo!).takeUnretainedValue()
            return tap.handleScroll(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        let clickWatchCallback: CGEventTapCallBack = { _, type, event, userInfo in
            let tap = Unmanaged<InputTap>.fromOpaque(userInfo!).takeUnretainedValue()
            tap.watchClick(type, event)
            return Unmanaged.passUnretained(event)
        }
        let clickFilterCallback: CGEventTapCallBack = { _, type, event, userInfo in
            let tap = Unmanaged<InputTap>.fromOpaque(userInfo!).takeUnretainedValue()
            return tap.filterClick(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        func create(_ options: CGEventTapOptions, _ mask: CGEventMask, _ callback: CGEventTapCallBack) -> CFMachPort? {
            CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
                eventsOfInterest: mask, callback: callback, userInfo: userInfo
            )
        }
        let created = [
            create(.defaultTap, scrollMask, scrollCallback),
            create(.listenOnly, clickMask, clickWatchCallback),
            create(.defaultTap, clickFilterMask, clickFilterCallback),
        ]
        let ports = created.compactMap { $0 }
        guard ports.count == created.count else {
            for port in ports { CFMachPortInvalidate(port) }
            NSLog("Conga: cannot block scrolling or carry windows without Accessibility permission")
            return
        }
        // A tap starts out enabled; switch each off until it is wanted, before anything waits
        // on it.
        for port in ports { CGEvent.tapEnable(tap: port, enable: false) }
        let taps = Taps(scroll: ports[0], clickWatch: ports[1], clickFilter: ports[2])
        let installed = state.withLockUnchecked { state in
            guard state.taps == nil else { return false }
            state.taps = taps
            state.scrolls = ScrollFilter()
            state.clicks = ClickFilter()
            state.scrollSwitch = TapSwitch()
            state.clickWatchSwitch = TapSwitch()
            state.clickFilterSwitch = TapSwitch()
            state.lastTrustCheck = -.infinity
            return true
        }
        guard installed else {
            for port in ports { CFMachPortInvalidate(port) }
            return
        }
        nonisolated(unsafe) let sources = ports.map { CFMachPortCreateRunLoopSource(nil, $0, 0) }
        nonisolated(unsafe) let scrollPort = taps.scroll
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()!
            for source in sources { CFRunLoopAddSource(runLoop, source, .commonModes) }
            let stillInstalled = state.withLockUnchecked { state in
                guard state.taps?.scroll === scrollPort else { return false }
                state.taps?.runLoop = runLoop
                // Enabled only now, so that no tap is in the way before its run loop answers.
                Self.updateTapsEnabled(&state)
                return true
            }
            // Returns when the taps are invalidated, which removes their sources, or stopped.
            if stillInstalled { CFRunLoopRun() }
            NSLog("Conga: event tap thread finished")
        }
        thread.name = "Conga input tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        NSLog("Conga: event taps installed")
    }

    /// Disables and invalidates the taps and stops their thread. Safe from any thread,
    /// including the taps' own.
    private func removeTaps() {
        guard
            let taps = state.withLockUnchecked({ state -> Taps? in
                defer { state.taps = nil }
                return state.taps
            })
        else { return }
        for port in taps.all {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoop = taps.runLoop { CFRunLoopStop(runLoop) }
        NSLog("Conga: event taps removed")
    }

    private func removeTapsForLostTrust() {
        // A click still down will never be seen to end once the taps are gone, which would leave
        // a carried window, and the overlay with it, waiting for good. End it here instead.
        let (hadTaps, onClick): (Bool, (@Sendable (Click) -> Void)?) = state.withLockUnchecked { state in
            guard state.taps != nil else { return (false, nil) }
            guard state.clicks.isDown else { return (true, nil) }
            state.clicks = ClickFilter()
            return (true, state.onClick)
        }
        guard hadTaps else { return }
        NSLog("Conga: Accessibility permission was taken away; removing the event taps")
        removeTaps()
        if let onClick {
            let location = CGEvent(source: nil)?.location ?? .zero
            onClick(.up(location, moved: false))
        }
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { waitForTrust() }
        }
    }

    /// Called on the taps' thread by a filtering tap. Returns false, having removed the taps,
    /// if the permission has gone; checks at most every `trustCheckInterval` unless `now`.
    private func stillTrusted(now: Bool = false) -> Bool {
        let time = ProcessInfo.processInfo.systemUptime
        let due =
            now
            || state.withLockUnchecked { state in
                guard time - state.lastTrustCheck >= Self.trustCheckInterval else { return false }
                state.lastTrustCheck = time
                return true
            }
        guard due, !AXIsProcessTrusted() else { return true }
        removeTapsForLostTrust()
        return false
    }

    /// Called on the taps' thread when the system disabled a tap, or it was switched off.
    /// Re-enables it only if it is wanted and the permission is still there.
    private func tapDisabled(
        _ type: CGEventType, port: KeyPath<Taps, CFMachPort>, switch tapSwitch: WritableKeyPath<State, TapSwitch>,
        wanted: (State) -> Bool
    ) {
        let trusted = AXIsProcessTrusted()
        if !trusted {
            removeTapsForLostTrust()
            return
        }
        state.withLockUnchecked { state in
            let isWanted = wanted(state)
            guard let tap = state.taps?[keyPath: port],
                let enable = state[keyPath: tapSwitch].disabled(wanted: isWanted)
            else { return }
            NSLog("Conga: an event tap was disabled by the system (%d); enabling it again", type.rawValue)
            CGEvent.tapEnable(tap: tap, enable: enable)
        }
    }

    /// Called on the taps' thread. Returns true if the event should be dropped.
    private func handleScroll(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapDisabled(type, port: \.scroll, switch: \.scrollSwitch) { $0.scrolls.isActive }
            return false
        }
        guard stillTrusted() else { return false }
        let time = ProcessInfo.processInfo.systemUptime
        return state.withLockUnchecked { state in
            let drops =
                if type == .scrollWheel {
                    state.scrolls.dropsScroll(
                        phase: Int(event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                        momentumPhase: Int(event.getIntegerValueField(.scrollWheelEventMomentumPhase)),
                        at: time
                    )
                } else {
                    state.scrolls.dropsGesture(at: time)
                }
            Self.updateTapsEnabled(&state)
            return drops
        }
    }

    /// Called on the taps' thread for every left-button event, by a tap that cannot change them.
    private func watchClick(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapDisabled(type, port: \.clickWatch, switch: \.clickWatchSwitch) { $0.watchesClicks }
            return
        }
        // A mouse-down is rare enough to check every time, so the permission is found missing
        // before a carry would need the click filter.
        if type == .leftMouseDown, !stillTrusted(now: true) { return }
        let location = event.location
        let (click, onClick): (Click?, (@Sendable (Click) -> Void)?) = state.withLockUnchecked { state in
            switch type {
            case .leftMouseDown:
                state.clicks.mouseDown(at: location)
                return (.down(location), state.onClick)
            case .leftMouseDragged:
                _ = state.clicks.mouseDragged(to: location)
                return (nil, nil)
            case .leftMouseUp:
                guard state.clicks.observeMouseUp() else { return (nil, nil) }
                return (.up(location, moved: false), state.onClick)
            default:
                return (nil, nil)
            }
        }
        if let click { onClick?(click) }
    }

    /// Called on the taps' thread for a neutralised click's drags and mouse-up. Returns true if
    /// the event should be dropped; moves the mouse-up elsewhere.
    private func filterClick(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tapDisabled(type, port: \.clickFilter, switch: \.clickFilterSwitch) { $0.clicks.isNeutralising }
            return false
        }
        guard stillTrusted() else { return false }
        let (click, drops, onClick): (Click?, Bool, (@Sendable (Click) -> Void)?) = state.withLockUnchecked { state in
            guard state.clicks.isNeutralising else { return (nil, false, nil) }
            switch type {
            case .leftMouseDragged:
                return (nil, true, nil)
            case .leftMouseUp:
                let location = event.location
                let moves = state.clicks.mouseUp()
                if moves { event.location = state.dropPoint }
                Self.updateTapsEnabled(&state)
                return (.up(location, moved: moves), false, state.onClick)
            default:
                return (nil, false, nil)
            }
        }
        if let click { onClick?(click) }
        return drops
    }

    /// Switches each tap to match what it is wanted for, if it does not already. Taps whose
    /// thread has not started yet stay off.
    private static func updateTapsEnabled(_ state: inout State) {
        guard let taps = state.taps, taps.runLoop != nil else { return }
        if let enable = state.scrollSwitch.set(state.scrolls.isActive) {
            CGEvent.tapEnable(tap: taps.scroll, enable: enable)
        }
        if let enable = state.clickWatchSwitch.set(state.watchesClicks) {
            CGEvent.tapEnable(tap: taps.clickWatch, enable: enable)
        }
        if let enable = state.clickFilterSwitch.set(state.clicks.isNeutralising) {
            CGEvent.tapEnable(tap: taps.clickFilter, enable: enable)
        }
    }
}
