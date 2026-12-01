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
    private var settingsWindowController: NSWindowController?
    private var setupWindowController: NSWindowController?
    private var subscriptions = Set<AnyCancellable>()
    private var terminationSignalSources: [DispatchSourceSignal] = []

    private let connectionItem = NSMenuItem(title: "正在初始化蓝牙", action: nil, keyEquivalent: "")
    private let audioItem = NSMenuItem(title: "未选择语音输出设备", action: nil, keyEquivalent: "")
    private let hidItem = NSMenuItem(title: "按键映射未启用", action: nil, keyEquivalent: "")
    private let bridgeStatusItem = NSMenuItem(title: "桥接已启用", action: nil, keyEquivalent: "")
    private let bridgeToggleItem = NSMenuItem(title: "停用桥接", action: nil, keyEquivalent: "")
    private let reconnectItem = NSMenuItem(title: "立即重新连接", action: nil, keyEquivalent: "")
    private let systemInputItem = NSMenuItem(title: "切换默认输入", action: nil, keyEquivalent: "")
    private let inputSwitchHUD = TransientHUD()
    private lazy var inputToggleHotKey = GlobalHotKey { [weak self] in
        self?.toggleSystemInput()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installTerminationSignalHandlers()
        configureStatusItem()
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
        model.refreshPrivacyPermissionState()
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
        refreshMenuStatus()
        systemInputItem.title = "切换默认输入（当前：\(model.currentSystemInputName ?? "无")）"
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showSettings()
        return true
    }

    private func configureStatusItem() {
        // squareLength keeps the menu-bar footprint as small as macOS allows.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.toolTip = "Vibe Remote"
            if let image = NSImage(
                systemSymbolName: "dot.radiowaves.left.and.right",
                accessibilityDescription: "小米遥控器"
            ) {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "小米遥控器"
            }
        }

        connectionItem.isEnabled = false
        audioItem.isEnabled = false
        hidItem.isEnabled = false
        bridgeStatusItem.isEnabled = false

        bridgeToggleItem.target = self
        bridgeToggleItem.action = #selector(toggleBridge)
        reconnectItem.target = self
        reconnectItem.action = #selector(reconnect)
        systemInputItem.target = self
        systemInputItem.action = #selector(toggleSystemInput)
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(connectionItem)
        menu.addItem(audioItem)
        menu.addItem(hidItem)
        menu.addItem(bridgeStatusItem)
        menu.addItem(.separator())
        menu.addItem(bridgeToggleItem)
        menu.addItem(reconnectItem)
        menu.addItem(systemInputItem)
        menu.addItem(menuItem("打开设置…", action: #selector(showSettings)))
        menu.addItem(menuItem("显示日志", action: #selector(showLog)))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出", action: #selector(quit)))
        item.menu = menu
        statusItem = item
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func observeModel() {
        Publishers.CombineLatest4(
            model.$connectionStatus,
            model.$audioStatus,
            model.$hidStatus,
            model.$isStreaming
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            self?.refreshMenuStatus()
        }
        .store(in: &subscriptions)

        model.$bridgeRuntimeStatus
            .combineLatest(model.$bridgeEnabled)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshMenuStatus()
            }
        .store(in: &subscriptions)

        model.settings.$selectedDeviceProfile
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshMenuStatus()
            }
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
                return self.model.settings.selectedDeviceProfile == .xiaomiRC003 &&
                    SetupStep.shouldOpenSetup(for: self.model.snapshot)
            }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.showSetup() }
            .store(in: &subscriptions)
    }

    private func refreshMenuStatus() {
        let isRC003 = model.settings.selectedDeviceProfile == .xiaomiRC003
        connectionItem.title = model.connectionStatus
        audioItem.title = isRC003
            ? (model.isStreaming ? "语音中" : model.audioStatus)
            : "音频由 macOS 系统输入管理"
        hidItem.title = isRC003 ? model.hidStatus : "DJI Mic 2 无应用按键映射"
        bridgeStatusItem.title = isRC003 ? model.bridgeRuntimeStatus : "RC003 桥接未运行"
        bridgeToggleItem.title = model.bridgeEnabled ? "停用桥接" : "启用桥接"
        bridgeToggleItem.isHidden = !isRC003
        reconnectItem.isHidden = !isRC003
        let symbol: String
        if !isRC003 {
            symbol = "mic"
        } else if !model.bridgeEnabled {
            symbol = "pause.circle"
        } else if model.isStreaming {
            symbol = "mic.fill"
        } else {
            symbol = "dot.radiowaves.left.and.right"
        }
        statusItem?.button?.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: isRC003
                ? (model.bridgeEnabled
                    ? (model.isStreaming ? "小米遥控器语音中" : "小米遥控器")
                    : "小米遥控器桥接已停用")
                : "DJI Mic 2 系统输入"
        )
    }

    @objc private func reconnect() {
        model.reconnect()
    }

    @objc private func toggleSystemInput() {
        inputSwitchHUD.show(model.toggleSystemInput() ?? "没有可切换的输入设备")
    }

    @objc private func toggleBridge() {
        model.toggleBridgeEnabled(source: "menu")
    }

    @objc private func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = makeSettingsWindowController()
        }
        guard let windowController = settingsWindowController,
              let window = windowController.window else { return }
        windowController.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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

    private func makeSettingsWindowController() -> NSWindowController {
        let controller = makeWindowController(
            SettingsView(model: model),
            size: NSSize(width: 800, height: 650),
            resizable: true
        )
        controller.window?.minSize = NSSize(width: 800, height: 650)
        controller.window?.setFrameAutosaveName("XiaomiRemoteBridgeSettings")
        controller.window?.center()
        return controller
    }

    private func makeWindowController<Content: View>(
        _ rootView: Content,
        size: NSSize,
        resizable: Bool
    ) -> NSWindowController {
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
                ? [.titled, .closable, .miniaturizable, .resizable]
                : [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Vibe Remote"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // The design is light-only; pin it so dark mode cannot invert the text.
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = NSColor(Palette.background)
        window.contentViewController = hostingController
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
        if closingWindow === settingsWindowController?.window { settingsWindowController = nil }
        if closingWindow === setupWindowController?.window { setupWindowController = nil }
    }

    @objc private func showLog() {
        model.openLogFolder()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
