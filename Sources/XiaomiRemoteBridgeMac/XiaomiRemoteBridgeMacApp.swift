import AppKit
import Combine
import Darwin
import SwiftUI

@main
enum XiaomiRemoteBridgeMacApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = XiaomiRemoteBridgeAppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
private final class XiaomiRemoteBridgeAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = BridgeAppModel()
    private var statusItem: NSStatusItem?
    private var mainWindowController: NSWindowController?
    private var setupWindowController: NSWindowController?
    private var aboutWindowController: NSWindowController?
    private var subscriptions = Set<AnyCancellable>()
    private var terminationSignalSources: [DispatchSourceSignal] = []
    private var shownIcon = ""

    private let batteryItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let batterySeparator = NSMenuItem.separator()
    /// The single next action when something is wrong; hidden otherwise.
    private let nextActionItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let nextActionSeparator = NSMenuItem.separator()
    private let remoteMicItem = NSMenuItem(title: "麦克风：遥控器", action: nil, keyEquivalent: "")
    private let computerMicItem = NSMenuItem(title: "麦克风：电脑", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "暂停遥控器", action: nil, keyEquivalent: "")
    private let hud = TransientHUD()
    private let updates = AppUpdateController()
    private lazy var inputToggleHotKey = GlobalHotKey { [weak self] in
        self?.toggleSystemInput()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installTerminationSignalHandlers()
        model.onToggleMicrophone = { [weak self] in self?.toggleSystemInput() }
        model.onVoiceContinuation = { [weak self] event in
            switch event {
            case .waiting:
                guard let self else { return }
                self.hud.show("松开，再按一下语音键接着说", seconds: self.model.settings.voiceContinuationGrace)
            case .resumed: self?.hud.show("接着说吧")
            case .ended: self?.hud.hide()
            }
        }
        NotificationCenter.default.publisher(for: .voiceShortcutFailed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in (note.object as? String).map { self?.hud.show($0, seconds: 3) } }
            .store(in: &subscriptions)
        configureStatusItem()
        installMainMenu()
        updates.start()
        observeModel()
        model.reconcileLaunchAtLogin()
        model.startIfNeeded()
        refreshMenuStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
        terminationSignalSources.forEach { $0.cancel() }
        terminationSignalSources.removeAll()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshLaunchAtLoginStatus()
        model.refreshPermissionGrants()
    }

    private func installTerminationSignalHandlers() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(
                signal: signalNumber,
                queue: .main
            )
            source.setEventHandler {
                NSApp.terminate(nil)
            }
            source.resume()
            terminationSignalSources.append(source)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        model.refreshPermissionGrants()
        refreshMenuStatus()
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showMain()
        return true
    }

    private func configureStatusItem() {
        // squareLength keeps the menu-bar footprint as small as macOS allows.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.toolTip = "Vibe Remote"
        // Enabled (opens the main window) so the low-battery red is not greyed out.
        batteryItem.target = self
        batteryItem.action = #selector(showMain)
        nextActionItem.target = self
        nextActionItem.action = #selector(performNextAction)
        remoteMicItem.target = self
        remoteMicItem.action = #selector(useRemoteMicrophone)
        computerMicItem.target = self
        computerMicItem.action = #selector(useComputerMicrophone)
        pauseItem.target = self
        pauseItem.action = #selector(toggleBridge)
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(batteryItem)
        menu.addItem(batterySeparator)
        menu.addItem(nextActionItem)
        menu.addItem(nextActionSeparator)
        menu.addItem(remoteMicItem)
        menu.addItem(computerMicItem)
        menu.addItem(.separator())
        menu.addItem(pauseItem)
        menu.addItem(menuItem("打开 Vibe Remote…", action: #selector(showMain)))
        menu.addItem(updates.makeCheckForUpdatesMenuItem())
        menu.addItem(.separator())
        menu.addItem(menuItem("退出", action: #selector(quit)))
        item.menu = menu
        statusItem = item
    }

    /// The menu bar while a Vibe Remote window is in front. The Edit menu is what
    /// makes ⌘C, ⌘V and ⌘A work in text fields such as the shortcut composer's.
    private func installMainMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(menuItem("关于 Vibe Remote", action: #selector(showAbout)))
        appMenu.addItem(updates.makeCheckForUpdatesMenuItem())
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Vibe Remote", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Vibe Remote", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let main = NSMenu()
        for submenu in [appMenu, editMenu, windowMenu] {
            main.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    @objc private func showAbout() {
        if aboutWindowController == nil {
            aboutWindowController = makeWindowController(AboutView(), size: NSSize(width: 400, height: 560), resizable: false)
        }
        aboutWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        aboutWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func observeModel() {
        model.objectWillChange
            .merge(with: model.settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshMenuStatus() }
            .store(in: &subscriptions)

        // Every pause or resume, whatever caused it, is announced: a silent
        // pause looks exactly like a broken remote.
        model.$bridgeEnabled
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in self?.announceBridge(enabled: enabled) }
            .store(in: &subscriptions)

        model.settings.$inputToggleHotKey
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] chord in
                guard let self, !self.inputToggleHotKey.register(chord) else { return }
                AppLogger.shared.write("INPUT HOTKEY register_failed")
            }
            .store(in: &subscriptions)

        // Reopen the guided setup whenever it becomes needed: at launch until
        // the voice test passed, and later whenever an essential step breaks.
        model.objectWillChange
            .merge(with: model.settings.objectWillChange)
            .map { _ in () }
            .prepend(())
            .receive(on: RunLoop.main)
            .compactMap { [weak self] in
                guard let self else { return nil }
                return SetupStep.shouldOpenSetup(for: self.model.snapshot)
            }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.showSetup() }
            .store(in: &subscriptions)
    }

    private func refreshBatteryItem() {
        batteryItem.isHidden = model.batteryLevel == nil
        batterySeparator.isHidden = model.batteryLevel == nil
        guard let percent = model.batteryLevel else { return }
        let low = percent <= 20
        batteryItem.attributedTitle = NSAttributedString(
            string: "遥控器电量 \(percent)%",
            attributes: [.foregroundColor: low ? NSColor.systemRed : NSColor.labelColor]
        )
        let symbol = ["battery.0", "battery.25", "battery.50", "battery.75", "battery.100"][min(4, (percent + 12) / 25)]
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = !low
        batteryItem.image = image
    }

    private func refreshMenuStatus() {
        let snapshot = model.snapshot
        let health = BridgeHealth(snapshot)
        switch health {
        case .ready:
            nextActionItem.title = ""
        case .paused:
            nextActionItem.title = "恢复遥控器"
        case .attention(let step), .broken(let step):
            nextActionItem.title = "\(step.problemTitle(voiceChannel: snapshot.voiceChannel)) · " +
                step.fixTitle(voiceChannel: snapshot.voiceChannel)
        }
        nextActionItem.isHidden = health == .ready
        nextActionSeparator.isHidden = health == .ready
        let canSwitchMicrophone = snapshot.voiceChannel == .inUse
        remoteMicItem.isHidden = !canSwitchMicrophone
        computerMicItem.isHidden = !canSwitchMicrophone
        remoteMicItem.state = model.systemInputIsVoice ? .on : .off
        computerMicItem.state = model.systemInputIsVoice ? .off : .on
        refreshBatteryItem()
        pauseItem.title = model.bridgeEnabled ? "暂停遥控器" : "恢复遥控器"
        setIcon(health)
    }

    /// Ready and talking use the native monochrome glyph; the other states
    /// change both shape and color so they read apart at a glance.
    private func setIcon(_ health: BridgeHealth) {
        let (symbol, color): (String, Color?) = {
            switch health {
            case .ready: return (model.isStreaming ? "mic.fill" : Self.appGlyph, nil)
            case .paused: return ("pause.circle", Palette.paused)
            case .attention: return ("exclamationmark.circle.fill", Palette.attention)
            case .broken: return ("xmark.circle.fill", Palette.broken)
            }
        }()
        guard shownIcon != symbol else { return }
        shownIcon = symbol
        let image = symbol == Self.appGlyph
            ? Self.appGlyphImage
            : NSImage(systemSymbolName: symbol, accessibilityDescription: "Vibe Remote")
        guard let color, #available(macOS 12.0, *) else {
            image?.isTemplate = true
            statusItem?.button?.image = image
            return
        }
        let colored = image?.withSymbolConfiguration(.init(paletteColors: [NSColor(color)]))
        colored?.isTemplate = false
        statusItem?.button?.image = colored
    }

    private static let appGlyph = "vibe-remote.prompt-wave"

    /// The app icon's prompt-and-wave mark as a menu-bar template image, so it
    /// follows the menu bar's light or dark tint like a system symbol.
    private static let appGlyphImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: 2, y: 5))
            chevron.line(to: NSPoint(x: 6, y: 9))
            chevron.line(to: NSPoint(x: 2, y: 13))
            chevron.lineWidth = 1.8
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.stroke()
            for (x, height) in [(8.5, 4.0), (11.5, 10.0), (14.5, 6.0), (17.0, 2.6)] {
                let bar = NSBezierPath()
                bar.move(to: NSPoint(x: x, y: 9 - height / 2))
                bar.line(to: NSPoint(x: x, y: 9 + height / 2))
                bar.lineWidth = 1.8
                bar.lineCapStyle = .round
                bar.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Vibe Remote"
        return image
    }()

    @objc private func performNextAction() {
        switch BridgeHealth(model.snapshot) {
        case .ready:
            break
        case .paused:
            model.setBridgeEnabled(true, source: "menu")
        case .attention(.tryIt):
            showSetup()
        case .attention(let step), .broken(let step):
            model.fix(step)
        }
    }

    private func announceBridge(enabled: Bool) {
        guard !enabled else {
            model.play(.success)
            hud.show("遥控器已恢复", seconds: 1.5)
            return
        }
        model.play(.error)
        hud.show(
            model.settings.doubleClickToggleEnabled ? "遥控器已暂停 · 再按两下恢复" : "遥控器已暂停",
            seconds: 2.5
        )
    }

    @objc private func useRemoteMicrophone() {
        model.setMicrophoneIsRemote(true)
    }

    @objc private func useComputerMicrophone() {
        model.setMicrophoneIsRemote(false)
    }

    @objc private func toggleSystemInput() {
        guard let name = model.toggleSystemInput() else {
            model.play(.error)
            hud.show("没有可切换的麦克风")
            return
        }
        model.play(.ready)
        hud.show(model.systemInputIsVoice ? "麦克风：遥控器" : "麦克风：电脑（\(name)）")
    }

    @objc private func toggleBridge() {
        model.toggleBridgeEnabled(source: "menu")
    }

    @objc private func showMain() {
        if mainWindowController == nil {
            let controller = makeWindowController(
                MainView(model: model, updates: updates) { [weak self] in self?.showSetup() },
                size: NSSize(width: 1180, height: 800),
                resizable: true
            )
            controller.window?.minSize = NSSize(width: 720, height: 640)
            controller.window?.setFrameAutosaveName("VibeRemoteMain")
            mainWindowController = controller
        }
        mainWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        mainWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func showSetup() {
        if setupWindowController == nil {
            setupWindowController = makeWindowController(
                SetupView(model: model) { [weak self] in
                    self?.setupWindowController?.close()
                },
                size: NSSize(width: 560, height: 700),
                resizable: false
            )
        }
        setupWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        setupWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindowController<Content: View>(
        _ rootView: Content,
        size: NSSize,
        resizable: Bool
    ) -> NSWindowController {
        Palette.desktopHue = DesktopTint.currentHue()
        let hostingController = NSHostingController(rootView: rootView)
        // The window owns its size. Letting NSHostingController also push the
        // SwiftUI tree's preferred/intrinsic size back into a resizable AppKit
        // window creates a two-way sizing loop on newer macOS releases:
        // window layout -> SwiftUI measurement -> preferredContentSize -> window
        // layout. In the failure mode this never settles and the main thread stays
        // in `layoutIfNeeded` even when the user is not interacting with the app.
        if #available(macOS 13.0, *) {
            hostingController.sizingOptions = []
        }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: resizable
                ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                : [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Vibe Remote"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // No appearance is pinned: the window and Palette follow the system. The
        // window is clear so WindowBackdrop can show the desktop through it.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentViewController = hostingController
        // Taking the controller's view resizes the window to it, and with sizing
        // options off that view starts at zero: a window with no saved frame
        // would open 0×0. Saved frames (the main window's) still win later.
        window.setContentSize(size)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        return NSWindowController(window: window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }

        // Closing a window must also destroy its SwiftUI observation tree. Keeping
        // a hidden NSHostingController forever means every later model publication
        // can still schedule an off-screen layout pass; once AppKit enters a bad
        // sizing cycle, merely hiding the window does not stop the CPU spin.
        closingWindow.contentViewController = nil
        if closingWindow === mainWindowController?.window { mainWindowController = nil }
        if closingWindow === setupWindowController?.window { setupWindowController = nil }
        if closingWindow === aboutWindowController?.window { aboutWindowController = nil }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
