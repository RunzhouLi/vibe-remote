import AppKit
import ApplicationServices

/// Claude's new-session folder menu (recent folders, arrow keys, Return) has no
/// shortcut, so it is opened through accessibility.
enum ClaudeFolderPicker {
    /// Only the new-session composer has this button. It reads "Folder: <path>", or
    /// "<name> +2, folder: <paths>" with several folders; Claude localizes only the word.
    /// An open session labels its folder differently ("<name> ~/<parent>").
    private static let titleMarkers = ["folder:", "文件夹：", "文件夹:"]

    /// Presses the folder button when the front Claude window is a new session.
    /// Returns false when there is none, so the caller can start a session instead.
    static func pressIfNewSession() -> Bool {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: ButtonBindingLayers.claudeDesktopBundleID
        ).first else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        // Electron builds its accessibility tree only for clients that ask for it.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        guard let window = element(root, kAXFocusedWindowAttribute),
              let button = folderButton(in: window, depth: 0)
        else { return false }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        AppLogger.shared.write("CLAUDE FOLDER PICKER pressed result=\(result.rawValue)")
        return result == .success
    }

    private static func folderButton(in node: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > 60 { return nil }
        if string(node, kAXRoleAttribute) == kAXPopUpButtonRole,
           let title = string(node, kAXTitleAttribute),
           titleMarkers.contains(where: title.lowercased().contains) {
            return node
        }
        var children: CFTypeRef?
        AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &children)
        // A plain loop on purpose: `lazy.compactMap(...).first` runs the closure twice
        // and force-unwraps the second run, which traps when Claude redraws in between.
        for child in (children as? [AXUIElement]) ?? [] {
            if let found = folderButton(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func string(_ node: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(node, attribute as CFString, &value)
        return value as? String
    }

    private static func element(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }
}
