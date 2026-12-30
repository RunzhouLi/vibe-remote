import AppKit
import ApplicationServices

/// Reads an app's front window through accessibility, for snapshots, pre-checks
/// and runs.
enum AXTree {
    /// Nodes with the elements they were read from, index for index.
    struct Live {
        let nodes: [AXNode]
        let elements: [AXUIElement]
    }

    static let maxDepth = 60
    /// Bounds a walk through a runaway tree; Claude's window measured 824 nodes.
    static let maxNodes = 5000

    static func read(app bundleID: String) -> Live? {
        guard let root = root(bundleID) else { return nil }
        let first = walk(root)
        guard let first, first.nodes.count < 5 else { return first }
        // Electron builds its tree only after being asked, so the first read can be nearly empty.
        Thread.sleep(forTimeInterval: 0.5)
        return walk(root)
    }

    /// What the model sees of `live`; see `AXNode.forModel`.
    static func forModel(_ live: Live) -> [AXNode] {
        AXNode.forModel(live.nodes)
    }

    /// The focused element of `bundleID` and its ancestors, as nodes for
    /// `FocusTalk`. Reads about twenty elements, not the whole window.
    static func focusChain(app bundleID: String) -> [AXNode] {
        guard let root = root(bundleID) else { return [] }
        return focusChain(root).enumerated().map { index, element in
            AXNode(
                role: string(element, kAXRoleAttribute) ?? "?",
                subrole: string(element, kAXSubroleAttribute),
                title: string(element, kAXTitleAttribute) ?? "",
                description: string(element, kAXDescriptionAttribute) ?? "",
                identifier: string(element, kAXIdentifierAttribute),
                path: "focus.\(index)",
                focused: true
            )
        }
    }

    /// The path `recipe` would take on the screen as it is now, without doing
    /// anything, and the frames and full names of the elements it would act on.
    static func precheck(_ recipe: Recipe) -> (lines: [PlanLine], frames: [CGRect], names: [String]) {
        let live = read(app: recipe.app)
        let lines = RecipePlanner.plan(recipe.steps, on: live?.nodes ?? [])
        let frames = live.map { live in lines.compactMap { $0.target.flatMap { frame(of: live.elements[$0]) } } } ?? []
        let names = live.map { live in lines.compactMap(\.target).flatMap { [live.nodes[$0].title, live.nodes[$0].description] } } ?? []
        return (lines, frames, names)
    }

    /// How many elements `match` finds in the front window now, and where they are.
    static func locate(app bundleID: String, match: ElementMatch) -> (hits: Int, frames: [CGRect]) {
        guard let live = read(app: bundleID) else { return (0, []) }
        let hits = live.nodes.indices.filter { match.matches(live.nodes[$0]) }
        return (hits.count, hits.compactMap { frame(of: live.elements[$0]) })
    }

    /// The nearest element in `direction` from the one `match` finds that a match
    /// can single out, looking only at what the window shows.
    static func neighbour(app bundleID: String, of match: ElementMatch, direction: ComposeFlow.Direction) -> (node: AXNode, match: ElementMatch)? {
        guard let live = read(app: bundleID),
              let window = live.elements.first.flatMap(frame),
              let current = live.nodes.firstIndex(where: match.matches),
              let origin = frame(of: live.elements[current])
        else { return nil }
        let frames = live.nodes.indices
            .filter { $0 != current && live.nodes[$0].isActionable && live.nodes[$0].enabled }
            .compactMap { index in frame(of: live.elements[index]).map { (index, $0) } }
            .filter { $0.1.width > 1 && $0.1.height > 1 && window.contains(CGPoint(x: $0.1.midX, y: $0.1.midY)) }
        return Retargeting.neighbours(of: origin, in: Dictionary(uniqueKeysWithValues: frames), direction: direction)
            .lazy
            .compactMap { index in Retargeting.match(for: index, in: live.nodes).map { (live.nodes[index], $0) } }
            .first
    }

    /// Runs a recipe. Call off the main thread: steps wait for the app to redraw.
    static func run(_ recipe: Recipe, shipped: Bool) -> RecipeRun {
        let run = RecipeRunner(driver: LiveDriver(app: recipe.app), recipe: recipe, shipped: shipped).execute()
        AppLogger.shared.write("RECIPE \(recipe.name) ok=\(run.succeeded) lines=\(run.lines.count)")
        return run
    }

    static func root(_ bundleID: String) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        return root
    }

    private static func walk(_ root: AXUIElement) -> Live? {
        guard let window = element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute) else { return nil }
        let focusChain = focusChain(root)
        var nodes: [AXNode] = []
        var elements: [AXUIElement] = []
        func visit(_ element: AXUIElement, path: String, depth: Int) {
            guard depth <= maxDepth, nodes.count < maxNodes else { return }
            let read = values(element, walked)
            let role = read[0] as? String ?? "?"
            nodes.append(AXNode(
                role: role,
                subrole: read[1] as? String,
                title: read[2] as? String ?? "",
                description: read[3] as? String ?? "",
                identifier: read[4] as? String,
                enabled: read[5] as? Bool ?? true,
                path: path,
                focused: focusChain.contains { CFEqual($0, element) },
                checked: [kAXCheckBoxRole, kAXRadioButtonRole].contains(role) ? (value(element, kAXValueAttribute) as? Int).map { $0 != 0 } : nil
            ))
            elements.append(element)
            (read[6] as? [AXUIElement] ?? []).enumerated().forEach { visit($1, path: "\(path).\($0)", depth: depth + 1) }
        }
        visit(window, path: "0", depth: 0)
        return Live(nodes: nodes, elements: elements)
    }

    /// The focused element and its ancestors. The app keeps its focus while
    /// another app is in front, so this also works from the composer.
    private static func focusChain(_ root: AXUIElement) -> [AXUIElement] {
        guard let first = element(root, kAXFocusedUIElementAttribute) else { return [] }
        return Array(sequence(first: first) { element($0, kAXParentAttribute) }.prefix(maxDepth))
    }

    /// In AppKit's bottom-left screen coordinates.
    static func frame(of element: AXUIElement) -> CGRect? {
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

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value
    }

    private static let walked = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXIdentifierAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    ]

    /// Several attributes in one round trip to the app, in order; an attribute the
    /// element lacks comes back as an error value, which no cast accepts.
    private static func values(_ element: AXUIElement, _ attributes: [String]) -> [AnyObject?] {
        var values: CFArray?
        AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
        guard let read = values as? [AnyObject], read.count == attributes.count else { return attributes.map { value(element, $0) } }
        return read
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Drives the real app. Indexes refer to the latest `read()`.
class LiveDriver: RecipeDriver {
    var app: String
    private(set) var elements: [AXUIElement] = []

    init(app: String) {
        self.app = app
    }

    var now: Date { Date() }

    func read() -> [AXNode]? {
        let live = AXTree.read(app: app)
        elements = live?.elements ?? []
        return live?.nodes
    }

    func press(_ index: Int) -> Bool {
        AXUIElementPerformAction(elements[index], kAXPressAction as CFString) == .success
    }

    func focus(_ index: Int) -> Bool {
        AXUIElementSetAttributeValue(elements[index], kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func scroll(_ index: Int) -> Bool {
        AXUIElementPerformAction(elements[index], "AXScrollToVisible" as CFString) == .success
    }

    /// Inserts at the field's selection, so no keystroke (and no shortcut) is sent.
    func type(_ text: String, into index: Int) -> Bool {
        var settable: DarwinBoolean = false
        let field = elements[index]
        guard focus(index),
              AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    func send(_ chord: KeyChord) -> Bool {
        KeyboardInjector.send(chord, edge: nil)
    }

    /// Walks the menu bar by titles, or a menu that is already open.
    func selectMenuItem(_ path: [String]) -> String? {
        guard AXTree.root(app) != nil else { return "读不到这个应用" }
        guard let item = menuItem(path)?.element else { return "找不到菜单「\(path.joined(separator: " › "))」" }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? nil : "选择菜单项被拒绝"
    }

    func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    func activate(_ bundleID: String) -> Bool {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return running.activate(options: [])
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    func runScript(_ source: String, app bundleID: String, timeoutMs: Int, maxCalls: Int) -> ScriptOutcome {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return .failed("应用没有运行", line: nil)
        }
        return CuaScriptHost.shared.run(source, app: bundleID, pid: running.processIdentifier, timeoutMs: timeoutMs, maxCalls: maxCalls)
    }

    func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Each path title picks the matching item among the menu items under the
    /// current level, looking through the menu that holds them.
    /// The full titles of the item `selectMenuItem` would choose.
    func menuPath(_ path: [String]) -> [String]? {
        menuItem(path)?.titles
    }

    private func menuItem(_ path: [String]) -> (element: AXUIElement, titles: [String])? {
        guard let root = AXTree.root(app) else { return nil }
        let bar = AXTree.element(root, kAXMenuBarAttribute).map { [$0] } ?? []
        let open = AXTree.children(root).filter { AXTree.string($0, kAXRoleAttribute) == kAXMenuRole }
        return [bar, open].lazy.filter { !$0.isEmpty }.compactMap { self.descend(from: $0, path: path) }.first
    }

    private func descend(from level: [AXUIElement], path: [String]) -> (element: AXUIElement, titles: [String])? {
        guard let title = path.first else { return nil }
        let items = level.flatMap { element -> [AXUIElement] in
            AXTree.children(element).flatMap { child in
                AXTree.string(child, kAXRoleAttribute) == kAXMenuRole ? AXTree.children(child) : [child]
            }
        }
        // An exact title wins, so "显示" picks the View menu rather than "显示历史记录".
        let titled = items.map { ($0, AXTree.string($0, kAXTitleAttribute) ?? "") }
        guard let item = (titled.first { $0.1.caseInsensitiveCompare(title) == .orderedSame }
            ?? titled.first { $0.1.localizedCaseInsensitiveContains(title) })
        else { return nil }
        guard path.count > 1 else { return (item.0, [item.1]) }
        return descend(from: [item.0], path: Array(path.dropFirst())).map { ($0.element, [item.1] + $0.titles) }
    }
}

/// Outlines elements on screen for a moment, so the user sees what a step will press.
@MainActor
enum ElementHighlight {
    private static var windows: [NSWindow] = []

    static func show(_ frames: [CGRect], seconds: TimeInterval = 2.5) {
        windows.forEach { $0.orderOut(nil) }
        windows = frames.map { frame in
            let window = NSWindow(contentRect: frame.insetBy(dx: -4, dy: -4), styleMask: .borderless, backing: .buffered, defer: false)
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
    /// Posted with a message when a saved shortcut cannot finish.
    static let voiceShortcutFailed = Notification.Name("VoiceShortcutFailed")
}

/// Calls `onChange` when keyboard focus moves inside one app, so the voice key's
/// Fn mapping can follow a `FocusTalk` recipe before the key goes down.
final class FocusWatcher {
    private let onChange: () -> Void
    private var observer: AXObserver?
    private(set) var pid: pid_t = 0

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// Watches `app`, or nothing when `nil`. Watching the same app again is free.
    func watch(_ app: NSRunningApplication?) {
        let next = app?.processIdentifier ?? 0
        guard next != pid else { return }
        stop()
        guard let app else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<FocusWatcher>.fromOpaque(refcon).takeUnretainedValue().onChange()
        }
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Electron posts focus changes only once its accessibility tree is on.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(created, root, kAXFocusedUIElementChangedNotification as CFString, refcon) == .success else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        pid = next
    }

    func stop() {
        observer.map { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource($0), .defaultMode) }
        observer = nil
        pid = 0
    }

    deinit {
        stop()
    }
}
