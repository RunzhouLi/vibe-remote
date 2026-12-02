import AppKit
import ApplicationServices

/// Reads an app's front window and acts on it for recipes. Generalizes what
/// ClaudeFolderPicker does by hand for one button.
enum AXTree {
    /// Nodes with the elements they were read from, index for index.
    struct Live {
        let nodes: [AXNode]
        let elements: [AXUIElement]

        func hits(_ match: ElementMatch) -> [Int] {
            nodes.indices.filter { match.matches(nodes[$0]) }
        }
    }

    static let maxDepth = 60
    /// Bounds a walk through a runaway tree; Claude's window measured 824 nodes.
    static let maxNodes = 5000
    /// Actionable elements sent to the model at most.
    static let modelLimit = 300

    static func read(app bundleID: String) -> Live? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        // Electron builds its accessibility tree only for clients that ask for it,
        // and the first read after asking can come back nearly empty.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let first = walk(root)
        guard let first, first.nodes.count < 5 else { return first }
        Thread.sleep(forTimeInterval: 0.5)
        return walk(root)
    }

    /// The actionable part of `live`, masked, as the model sees it.
    static func forModel(_ live: Live) -> [AXNode] {
        Array(live.nodes.filter(\.isActionable).prefix(modelLimit).map(\.forModel))
    }

    /// Where each step points now, without doing anything. Frames are for the
    /// elements found, to highlight them.
    static func precheck(_ recipe: Recipe) -> (outcomes: [StepOutcome], frames: [CGRect]) {
        guard let live = read(app: recipe.app) else {
            return (recipe.steps.map { _ in .failed("读不到这个应用的窗口") }, [])
        }
        var frames: [CGRect] = []
        let outcomes = recipe.steps.enumerated().map { index, step -> StepOutcome in
            guard let match = step.match else { return .willSend }
            let hits = live.hits(match)
            if hits.count > 1 { return .ambiguous(hits.map { live.nodes[$0] }) }
            guard let hit = hits.first else { return index == 0 ? .missing : .notYet }
            frame(of: live.elements[hit]).map { frames.append($0) }
            return .found(live.nodes[hit])
        }
        return (outcomes, frames)
    }

    /// Runs the steps in order and stops at the first that fails. Call off the
    /// main thread: steps wait for the app to redraw.
    static func run(_ recipe: Recipe) -> [StepOutcome] {
        var outcomes: [StepOutcome] = []
        for step in recipe.steps {
            let outcome = perform(step, app: recipe.app)
            outcomes.append(outcome)
            guard outcome.isOK else { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        AppLogger.shared.write("VOICE SHORTCUT \(recipe.name) steps=\(outcomes.count)/\(recipe.steps.count) ok=\(outcomes.allSatisfy(\.isOK))")
        return outcomes
    }

    private static func perform(_ step: RecipeStep, app: String) -> StepOutcome {
        switch step {
        case let .keys(chord):
            return KeyboardInjector.send(chord, edge: nil) ? .sent : .failed("发送按键失败，检查辅助功能权限")
        case let .press(match):
            guard let live = read(app: app) else { return .failed("读不到这个应用的窗口") }
            let hits = live.hits(match)
            if hits.count > 1 { return .ambiguous(hits.map { live.nodes[$0] }) }
            guard let hit = hits.first else { return .missing }
            let result = AXUIElementPerformAction(live.elements[hit], kAXPressAction as CFString)
            return result == .success ? .found(live.nodes[hit]) : .failed("点击失败（\(result.rawValue)）")
        case let .waitFor(match, timeoutMs):
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
            repeat {
                if let live = read(app: app), let hit = live.hits(match).first { return .found(live.nodes[hit]) }
                Thread.sleep(forTimeInterval: 0.1)
            } while Date() < deadline
            return .missing
        }
    }

    private static func walk(_ root: AXUIElement) -> Live? {
        guard let window = element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute) else { return nil }
        var nodes: [AXNode] = []
        var elements: [AXUIElement] = []
        func visit(_ element: AXUIElement, path: String, depth: Int) {
            guard depth <= maxDepth, nodes.count < maxNodes else { return }
            nodes.append(AXNode(
                role: string(element, kAXRoleAttribute) ?? "?",
                subrole: string(element, kAXSubroleAttribute),
                title: string(element, kAXTitleAttribute) ?? "",
                description: string(element, kAXDescriptionAttribute) ?? "",
                identifier: string(element, kAXIdentifierAttribute),
                enabled: (value(element, kAXEnabledAttribute) as? Bool) ?? true,
                path: path
            ))
            elements.append(element)
            let children = (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            children.enumerated().forEach { visit($1, path: "\(path).\($0)", depth: depth + 1) }
        }
        visit(window, path: "0", depth: 0)
        return Live(nodes: nodes, elements: elements)
    }

    /// In AppKit's bottom-left screen coordinates.
    private static func frame(of element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = value(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(extent as! AXValue, .cgSize, &size),
              let primary = NSScreen.screens.first
        else { return nil }
        return CGRect(x: point.x, y: primary.frame.maxY - point.y - size.height, width: size.width, height: size.height)
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Outlines elements on screen for a moment, so the user sees what a step will press.
@MainActor
enum ElementHighlight {
    private static var windows: [NSWindow] = []

    static func show(_ frames: [CGRect], seconds: TimeInterval = 2.5) {
        windows.forEach { $0.orderOut(nil) }
        windows = frames.map { frame in
            let window = NSWindow(
                contentRect: frame.insetBy(dx: -4, dy: -4),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .statusBar
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .transient]
            let ring = NSView()
            ring.wantsLayer = true
            ring.layer?.borderWidth = 3
            ring.layer?.cornerRadius = 8
            ring.layer?.borderColor = NSColor(Palette.accent).cgColor
            ring.layer?.backgroundColor = NSColor(Palette.accent).withAlphaComponent(0.15).cgColor
            window.contentView = ring
            window.orderFrontRegardless()
            return window
        }
        let shown = windows
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            shown.forEach { $0.orderOut(nil) }
        }
    }
}

extension Notification.Name {
    /// Posted with a message when a saved voice shortcut cannot finish.
    static let voiceShortcutFailed = Notification.Name("VoiceShortcutFailed")
}
