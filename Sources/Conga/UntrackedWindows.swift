import AppKit
import ApplicationServices
import CongaCore

/// The window server's ID for an accessibility window element. Private, but long stable, and
/// the only way to match the two.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Windows AeroSpace does not manage, such as some popups and dialogs. AeroSpace never moves
/// them, so they stay on screen whichever workspace is shown, and can end up behind the windows
/// it does manage with nothing but Mission Control to bring them back.
@MainActor
enum UntrackedWindows {
    /// Smaller windows are taken for helpers that are not meant to be seen, not popups.
    private static let minimumSide: CGFloat = 40
    /// The longest an Accessibility request to another app may wait; the default is about 6 s.
    nonisolated private static let messagingTimeout: Float = 0.25

    /// Ordinary windows of other apps that are on screen, front to back, other than `tracked`,
    /// each with the index in `NSScreen.screens`, counting from 1, of the screen its centre is on.
    /// With Accessibility permission, only windows their app lists as windows, other than those
    /// it calls `AXUnknown`: that leaves out parts of a window drawn in windows of their own, such
    /// as Chrome's find bar, which could not be focused anyway.
    ///
    /// The Accessibility queries run off the main actor: each can wait on a busy app, and the
    /// main actor is handling the gesture meanwhile.
    static func onScreen(excluding tracked: Set<Int>) async -> [(window: WorkspaceWindow, screen: Int?)] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = Int(getpid())
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let candidates: [(window: WorkspaceWindow, screen: Int?, pid: pid_t)] = list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int, !tracked.contains(id),
                info[kCGWindowLayer as String] as? Int == 0,
                info[kCGWindowAlpha as String] as? Double != 0,
                info[kCGWindowOwnerPID as String] as? Int != ownPID,
                let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: dictionary),
                bounds.width >= minimumSide, bounds.height >= minimumSide,
                let pid = (info[kCGWindowOwnerPID as String] as? Int).map({ pid_t($0) })
            else { return nil }
            // The window server's coordinates have their origin at the top left of the primary
            // screen; AppKit's at its bottom left.
            let center = CGPoint(x: bounds.midX, y: primaryTop - bounds.midY)
            let screen = NSScreen.screens.firstIndex { $0.frame.contains(center) }.map { $0 + 1 }
            let window = WorkspaceWindow(
                id: id,
                appName: info[kCGWindowOwnerName as String] as? String ?? "",
                title: info[kCGWindowName as String] as? String ?? "",
                isTracked: false
            )
            return (window, screen, pid)
        }
        guard !candidates.isEmpty, AXIsProcessTrusted() else {
            return candidates.map { ($0.window, $0.screen) }
        }
        let pids = Set(candidates.map(\.pid))
        let focusable = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: pids.map { ($0, focusableWindows(of: $0)) })
        }.value
        return candidates.compactMap { candidate in
            focusable[candidate.pid]?.contains(candidate.window.id) == true ? (candidate.window, candidate.screen) : nil
        }
    }

    /// Brings the window with the window server's ID `id` to the front and activates its app.
    /// Needs Accessibility permission, which Conga asks for at launch.
    static func focus(_ id: Int) {
        guard let pid = owner(of: id) else {
            NSLog("Conga: window %d is gone; nothing to focus", id)
            return
        }
        let app = AXUIElementCreateApplication(pid)
        // Runs on the main actor: a busy app must not freeze the overlay and gestures for long.
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let windows = value as? [AXUIElement],
            let window = windows.first(where: { element in
                var windowID = CGWindowID(0)
                return _AXUIElementGetWindow(element, &windowID) == .success && Int(windowID) == id
            })
        else {
            NSLog("Conga: could not find window %d through Accessibility; activating its app", id)
            NSRunningApplication(processIdentifier: pid)?.activate()
            return
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    /// The window server's IDs of the windows the app with `pid` lists through Accessibility,
    /// other than those whose subrole is `AXUnknown`.
    nonisolated private static func focusableWindows(of pid: pid_t) -> Set<Int> {
        let app = AXUIElementCreateApplication(pid)
        // An app that is busy should not hold up the overlay.
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let windows = value as? [AXUIElement]
        else { return [] }
        return Set(
            windows.compactMap { element in
                var subrole: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
                var windowID = CGWindowID(0)
                guard subrole as? String != kAXUnknownSubrole,
                    _AXUIElementGetWindow(element, &windowID) == .success
                else { return nil }
                return Int(windowID)
            })
    }

    private static func owner(of id: Int) -> pid_t? {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]]
        return (info?.first?[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) }
    }
}
