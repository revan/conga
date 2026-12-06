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

    /// Ordinary windows of other apps that are on screen, front to back, other than `tracked`,
    /// each with the index in `NSScreen.screens`, counting from 1, of the screen its centre is on.
    static func onScreen(excluding tracked: Set<Int>) -> [(window: WorkspaceWindow, screen: Int?)] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = Int(getpid())
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int, !tracked.contains(id),
                  info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowAlpha as String] as? Double != 0,
                  info[kCGWindowOwnerPID as String] as? Int != ownPID,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width >= minimumSide, bounds.height >= minimumSide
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
            return (window, screen)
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

    private static func owner(of id: Int) -> pid_t? {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]]
        return (info?.first?[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) }
    }
}
