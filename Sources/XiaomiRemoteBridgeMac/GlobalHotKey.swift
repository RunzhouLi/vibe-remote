import AppKit
import Carbon.HIToolbox

/// One system-wide hotkey registered through Carbon, which needs no
/// Accessibility or Input Monitoring grant.
final class GlobalHotKey {
    private let onPress: () -> Void
    private var handlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue().onPress()
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// `nil` unregisters. Returns false when macOS refuses the chord, typically
    /// because another app already owns it.
    @discardableResult
    func register(_ chord: KeyChord?) -> Bool {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        guard let chord else { return true }
        let modifiers = [
            (KeyChord.Modifiers.command, cmdKey),
            (.control, controlKey),
            (.option, optionKey),
            (.shift, shiftKey),
        ].reduce(UInt32(0)) { mask, pair in
            chord.modifiers.contains(pair.0) ? mask | UInt32(pair.1) : mask
        }
        return RegisterEventHotKey(
            UInt32(chord.keyCode),
            modifiers,
            EventHotKeyID(signature: OSType(0x5652_4D54), id: 1),
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        ) == noErr
    }
}

/// A non-activating panel that names something for about a second.
final class TransientHUD {
    private let panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: true
    )
    private let label = NSTextField(labelWithString: "")
    /// Fills the panel behind the label only in the prominent style.
    private let tint = NSView()
    private var hideWork: DispatchWorkItem?

    init() {
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.systemOrange.cgColor
        tint.autoresizingMask = [.width, .height]
        label.maximumNumberOfLines = 0
        background.addSubview(tint)
        background.addSubview(label)
        panel.contentView = background
    }

    func show(_ text: String, seconds: TimeInterval = 1) {
        present(
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.labelColor]),
            seconds: seconds,
            prominent: false
        )
    }

    /// Large, orange and centred on screen, for a prompt the user has to act on now.
    func showProminent(_ title: String, detail: String, seconds: TimeInterval) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        let text = NSMutableAttributedString(
            string: title + "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 56, weight: .heavy), .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        )
        text.append(NSAttributedString(
            string: detail,
            attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        ))
        present(text, seconds: seconds, prominent: true)
    }

    private func present(_ text: NSAttributedString, seconds: TimeInterval, prominent: Bool) {
        guard let screen = NSScreen.main else { return }
        label.attributedStringValue = text
        label.sizeToFit()
        let padding = prominent ? NSSize(width: 48, height: 28) : NSSize(width: 20, height: 12)
        label.setFrameOrigin(NSPoint(x: padding.width, y: padding.height))
        tint.isHidden = !prominent
        panel.contentView?.layer?.cornerRadius = prominent ? 24 : 12
        let size = NSSize(width: label.frame.width + padding.width * 2, height: label.frame.height + padding.height * 2)
        let frame = screen.visibleFrame
        panel.setFrame(
            NSRect(
                x: frame.midX - size.width / 2,
                y: prominent ? frame.midY - size.height / 2 : frame.minY + frame.height * 0.18,
                width: size.width,
                height: size.height
            ),
            display: true
        )
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        panel.orderOut(nil)
    }
}
