import AppKit
import ApplicationServices
import ScreenCaptureKit

/// The pilot's hands on the real screen. Blocks while an app answers, so it stays
/// off the main thread.
final class LiveHands: LiveDriver, PilotHands {
    var appName: String { AppIdentity(bundleID: app).name }

    private var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.processIdentifier
    }

    func tap(_ index: Int) -> Bool {
        switch AXUIElementPerformAction(elements[index], kAXPressAction as CFString) {
        // Opening a menu or a sheet can keep the app from answering in time.
        case .success, .cannotComplete: return true
        default:
            guard isInFront(), let frame = AXTree.frame(of: elements[index]), let top = NSScreen.screens.first?.frame.maxY else { return false }
            // Scrolled out of view, the same place shows something else.
            return click(at: CGPoint(x: frame.midX, y: top - frame.midY)) { hit in
                Self.ancestry(of: hit).contains { CFEqual($0, self.elements[index]) }
            }
        }
    }

    /// Asks the system to open it even when it runs, which brings back a window an
    /// app without any would not show when merely activated.
    override func activate(_ bundleID: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    func insert(_ text: String) -> Bool {
        KeyboardInjector.insert(text)
    }

    func value(of index: Int) -> String? {
        AXTree.string(elements[index], kAXValueAttribute)
    }

    func outline(_ index: Int) {
        guard let frame = AXTree.frame(of: elements[index]) else { return }
        DispatchQueue.main.async { ElementHighlight.show([frame], seconds: 0.9) }
    }

    func isInFront() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == app
    }

    func find(appNamed name: String) -> (id: String, name: String)? {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let match = running.first { $0.localizedName?.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? running.first { $0.localizedName?.localizedCaseInsensitiveContains(name) == true }
        if let match, let id = match.bundleIdentifier { return (id, match.localizedName ?? name) }
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        let installed = folders.map { URL(fileURLWithPath: $0).appendingPathComponent(name + ".app") }
            .first { !name.contains("/") && FileManager.default.fileExists(atPath: $0.path) }
        return installed.flatMap(Bundle.init(url:))?.bundleIdentifier.map { ($0, name) }
    }

    func click(x: Int, y: Int, in picture: PilotPicture) -> Bool {
        guard isInFront(), (0..<picture.width).contains(x), (0..<picture.height).contains(y) else { return false }
        return click(at: Self.place(x: x, y: y, in: picture)) { _ in true }
    }

    func names(x: Int, y: Int, in picture: PilotPicture) -> [String] {
        guard let hit = hit(at: Self.place(x: x, y: y, in: picture)) else { return [] }
        // The place may be the label or the icon of the control that takes the click.
        let line = Self.ancestry(of: hit)
        guard let control = line.firstIndex(where: { AXNode.actionableRoles.contains(AXTree.string($0, kAXRoleAttribute) ?? "") }) else { return [] }
        return line[...control].reversed().flatMap { element in
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute].compactMap { AXTree.string(element, $0) }
                + (AXTree.string(element, kAXRoleAttribute) == kAXStaticTextRole ? [AXTree.string(element, kAXValueAttribute)].compactMap { $0 } : [])
        }
        .filter { !$0.isEmpty && !$0.hasPrefix("_NS:") }
    }

    private static func place(x: Int, y: Int, in picture: PilotPicture) -> CGPoint {
        CGPoint(
            x: picture.area.minX + CGFloat(x) / CGFloat(picture.width) * picture.area.width,
            y: picture.area.minY + CGFloat(y) / CGFloat(picture.height) * picture.area.height
        )
    }

    /// Only where the app itself is on top, not a window that covers it.
    private func click(at point: CGPoint, where isMeant: (AXUIElement) -> Bool) -> Bool {
        guard let hit = hit(at: point), isMeant(hit) else { return false }
        return KeyboardInjector.click(at: point)
    }

    private func hit(at point: CGPoint) -> AXUIElement? {
        // The outline drawn around the target would be what is on top there.
        DispatchQueue.main.sync { ElementHighlight.show([]) }
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid
        else { return nil }
        return hit
    }

    /// An element and what it sits in, nearest first.
    private static func ancestry(of element: AXUIElement) -> [AXUIElement] {
        Array(sequence(first: element) { AXTree.element($0, kAXParentAttribute) }.prefix(12))
    }

    /// One picture of the app's front window and its open menus. Never written to
    /// disk. After OsmoDive's `Look` (MIT); see THIRD_PARTY_NOTICES.md.
    func picture() async throws -> PilotPicture {
        struct Refused: LocalizedError {
            let errorDescription: String?
        }
        guard app.range(of: Self.secretApps, options: [.regularExpression, .caseInsensitive]) == nil else { throw Refused(errorDescription: "不截密码类应用的图") }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw Refused(errorDescription: "没有「屏幕录制」权限，要在系统设置里打开后重启 Vibe Remote")
        }
        guard let pid, let window = AXTree.root(app).flatMap({ AXTree.element($0, kAXFocusedWindowAttribute) ?? AXTree.element($0, kAXMainWindowAttribute) }),
              let frame = AXTree.frame(of: window), let top = await MainActor.run(body: { NSScreen.screens.first?.frame.maxY })
        else { throw Refused(errorDescription: "没有可以截图的窗口") }
        let main = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let shared = { (display: SCDisplay) -> CGFloat in
            let overlap = display.frame.intersection(main)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        let windows = content.windows.filter { $0.owningApplication?.processID == pid }
        guard let display = content.displays.max(by: { shared($0) < shared($1) }), !windows.isEmpty else { throw Refused(errorDescription: "没有可以截图的窗口") }
        let menus = windows.filter { $0.windowLayer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
        let area = menus.reduce(main) { $0.union($1.frame) }.intersection(display.frame)
        guard !area.isNull, area.width > 8, area.height > 8 else { throw Refused(errorDescription: "窗口不在屏幕上") }
        let scale = min(1, 1280 / max(area.width, area.height))
        let setup = SCStreamConfiguration()
        setup.width = Int(area.width * scale)
        setup.height = Int(area.height * scale)
        setup.showsCursor = false
        setup.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: windows), configuration: setup)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
            throw Refused(errorDescription: "截图失败")
        }
        return PilotPicture(jpeg: jpeg, width: image.width, height: image.height, area: area)
    }

    private static let secretApps = "1password|agilebits|bitwarden|keychain|com\\.apple\\.passwords|dashlane|lastpass|keepass|enpass|nordpass|proton\\.pass|strongbox"
}
