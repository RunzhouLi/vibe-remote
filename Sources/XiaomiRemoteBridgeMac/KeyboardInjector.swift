import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum KeyboardInjector {
    static let syntheticEventMarker: Int64 = 0x5849_414F

    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// A held switcher stays open only while its modifier is really down: any
    /// event without that flag reads as a release and commits. So a remote
    /// session presses the modifier for real, moves with flagged keys, and
    /// commits by letting go.
    static func switcher(_ command: SwitcherCommand, in switcher: HeldSwitcher) {
        let flag = switcher.flag
        let key = CGKeyCode(switcher.key.keyCode)
        switch command {
        case .next: postKey(code: key, flags: flag)
        case .previous where switcher.layout == .row: postKey(code: 123, flags: flag)
        case .previous: postKey(code: key, flags: flag.union(.maskShift))
        case .cancel: postKey(code: 53, flags: flag)
        case .commit, .ignore: break
        }
    }

    static func setModifierHeld(_ held: Bool, for switcher: HeldSwitcher) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: switcher.modifierKey, keyDown: held)
        else { return }
        event.type = .flagsChanged
        event.flags = held ? switcher.flag : []
        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        event.post(tap: .cghidEventTap)
    }

    @discardableResult
    static func requestAccessibilityAccess() -> Bool {
        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    static func send(_ action: ButtonAction) -> Bool {
        guard action != .disabled else { return true }
        guard isAccessibilityTrusted else { return false }

        switch action {
        // HIDRemoteMonitor hands the microphone switch to the app; it is never a keystroke.
        case .disabled, .toggleMicrophone, .composeShortcut:
            return true
        case .escape:
            postKey(code: 53)
        case .returnKey:
            postKey(code: 36)
        case .arrowUp:
            postKey(code: 126)
        case .arrowDown:
            postKey(code: 125)
        case .arrowLeft:
            postKey(code: 123)
        case .arrowRight:
            postKey(code: 124)
        case .deleteBackward:
            postKey(code: 51)
        case .scrollUp:
            return postScroll(pixels: scrollStep)
        case .scrollDown:
            return postScroll(pixels: -scrollStep)
        case .showDesktop:
            postKey(code: 103, flags: .maskSecondaryFn)
        case .contextMenu:
            postKey(code: 109, flags: .maskShift)
        case .appSwitcher:
            postKey(code: 48, flags: .maskCommand)
        case .mouseRightClick:
            return postRightClick()
        case .volumeUp:
            postSystemKey(type: 0)
        case .volumeDown:
            postSystemKey(type: 1)
        case .volumeMute:
            postSystemKey(type: 7)
        case .playPause:
            postSystemKey(type: 16)
        }
        return true
    }

    @discardableResult
    static func send(_ binding: ButtonBinding) -> Bool {
        switch binding {
        case let .preset(action): return send(action)
        case let .shortcut(chord): return send(chord, edge: nil)
        // The HID monitor opens a wheel itself; there is nothing to send.
        case .hardwareFn, .wheel: return true
        case .recipe, .builtinRecipe:
            guard let recipe = binding.recipe else { return true }
            run(recipe, shipped: binding.isShipped, then: nil)
            return true
        }
    }

    /// Runs a recipe off the caller's thread (steps wait for the app to redraw),
    /// then hands any switcher it ends in to `then` on the main thread.
    static func run(_ recipe: Recipe, shipped: Bool, then: ((HeldSwitcher) -> Void)?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AXTree.run(recipe, shipped: shipped)
            DispatchQueue.main.async {
                if let stop = result.stop {
                    NotificationCenter.default.post(name: .voiceShortcutFailed, object: "捷径「\(recipe.name)」\(stop)")
                } else if let switcher = result.handOff {
                    then?(switcher)
                }
            }
        }
    }

    /// Sends either one edge (for a hold-style binding such as the microphone
    /// key) or an atomic tap. Every event is constructed before anything is
    /// posted, so construction failure cannot leave a half-delivered chord.
    @discardableResult
    static func send(_ chord: KeyChord, edge: RemoteEventEdge?) -> Bool {
        guard chord.isValid,
              isAccessibilityTrusted,
              let source = CGEventSource(stateID: .hidSystemState)
        else { return false }
        let flags = cgFlags(for: chord.modifiers)

        func makeEvent(isDown: Bool) -> CGEvent? {
            guard let event = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(chord.keyCode),
                keyDown: isDown
            ) else { return nil }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
            return event
        }

        switch edge {
        case .down:
            guard let event = makeEvent(isDown: true) else { return false }
            event.post(tap: .cghidEventTap)
        case .up:
            guard let event = makeEvent(isDown: false) else { return false }
            event.post(tap: .cghidEventTap)
        case nil:
            guard let down = makeEvent(isDown: true),
                  let up = makeEvent(isDown: false)
            else { return false }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return true
    }

    /// Types text with no key behind it, so it can trigger no shortcut. An event is
    /// said to deliver only its first 20 UTF-16 units, so longer text goes in parts.
    static func insert(_ text: String) -> Bool {
        guard isAccessibilityTrusted, let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let parts = text.reduce(into: [""]) { parts, character in
            if parts[parts.count - 1].utf16.count + character.utf16.count > 20 { parts.append("") }
            parts[parts.count - 1].append(character)
        }
        let events = parts.flatMap { part in
            [true, false].compactMap { isDown -> CGEvent? in
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                let units = Array(part.utf16)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.flags = []
                event?.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
                return event
            }
        }
        guard events.count == parts.count * 2 else { return false }
        events.forEach { $0.post(tap: .cghidEventTap) }
        return true
    }

    /// A left click at a point in top-left screen coordinates; the pointer goes back
    /// to where it was.
    static func click(at point: CGPoint) -> Bool {
        guard isAccessibilityTrusted,
              let source = CGEventSource(stateID: .hidSystemState),
              let home = CGEvent(source: source)?.location
        else { return false }
        let events = [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp].compactMap {
            CGEvent(mouseEventSource: source, mouseType: $0, mouseCursorPosition: point, mouseButton: .left)
        }
        guard events.count == 3 else { return false }
        events.forEach { event in
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
            event.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.02)
        }
        CGWarpMouseCursorPosition(home)
        return true
    }

    private static func cgFlags(for modifiers: KeyChord.Modifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }

    private static func postKey(code: CGKeyCode, flags: CGEventFlags = []) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// One press, or one autorepeat tick while held, scrolls this far: a few
    /// lines, so holding the key glides instead of jumping a page per tick.
    private static let scrollStep: Int32 = 60

    /// Scrolls whatever is under the pointer, like a wheel; positive is up.
    private static func postScroll(pixels: Int32) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(
                  scrollWheelEvent2Source: source,
                  units: .pixel,
                  wheelCount: 1,
                  wheel1: pixels,
                  wheel2: 0,
                  wheel3: 0
              )
        else { return false }
        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        event.post(tap: .cghidEventTap)
        return true
    }

    /// Posts a single real right-click (down + up) at the current mouse cursor
    /// position. The cursor location is read from a null `CGEvent(source:)` — the
    /// CoreGraphics event coordinate space — instead of `NSEvent.mouseLocation`,
    /// whose bottom-left AppKit coordinates would land the click in the wrong place.
    /// Any failure to build the event source, the location probe, or either mouse
    /// event returns `false` so the HID path fails closed rather than faking success.
    private static func postRightClick() -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let locationProbe = CGEvent(source: source)
        else { return false }
        let location = locationProbe.location
        guard let down = CGEvent(
                  mouseEventSource: source,
                  mouseType: .rightMouseDown,
                  mouseCursorPosition: location,
                  mouseButton: .right
              ),
              let up = CGEvent(
                  mouseEventSource: source,
                  mouseType: .rightMouseUp,
                  mouseCursorPosition: location,
                  mouseButton: .right
              )
        else { return false }
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func postSystemKey(type: Int32) {
        postSystemKey(type: type, isDown: true)
        postSystemKey(type: type, isDown: false)
    }

    private static func postSystemKey(type: Int32, isDown: Bool) {
        let keyState = isDown ? 0xA : 0xB
        let data1 = Int((type << 16) | Int32(keyState << 8))
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        ) else { return }
        guard let cgEvent = event.cgEvent else { return }
        cgEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        cgEvent.post(tap: CGEventTapLocation.cghidEventTap)
    }
}

private extension HeldSwitcher {
    var flag: CGEventFlags {
        switch hold {
        case .command: return .maskCommand
        case .control: return .maskControl
        case .option: return .maskAlternate
        default: return .maskShift
        }
    }

    /// The left-hand key of the held modifier.
    var modifierKey: CGKeyCode {
        switch hold {
        case .command: return 55
        case .control: return 59
        case .option: return 58
        default: return 56
        }
    }
}
