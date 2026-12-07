import Foundation

/// The hold wheel's state: which wheel is open and what each key does to it.
/// Like `KeyGestureEngine` it owns no timers: the caller feeds key edges and
/// deadline ticks with timestamps, schedules a tick at `nextDeadline`, and acts
/// on the returned effect. See docs/HOLD_WHEEL.md.
struct HoldWheel {
    static let showDelay: TimeInterval = 0.25
    static let idleClose: TimeInterval = 4

    enum CloseReason: String, Equatable {
        case back
        case opener
        case idle
        case otherKey = "other_key"
        case voice
        case appChanged = "app_changed"
        case deviceGone = "device_gone"
        case permission
        case stopped
    }

    enum Effect: Equatable {
        case show(Wheel)
        /// The wheel closed on this slot; the caller runs its binding.
        case pick(WheelSlot, WheelEntry)
        /// The wheel closed without running anything.
        case close(CloseReason)
    }

    struct KeyDown: Equatable {
        /// `false`: the key does its usual job after `effect`.
        let consumed: Bool
        let effect: Effect?
    }

    struct Open: Equatable {
        let wheel: Wheel
        let opener: RemoteButton
        /// The frontmost app when it opened; the wheel belongs to that app's layer.
        let app: String?
        /// When it opened or last took a key; both deadlines count from here.
        var lastActivity: TimeInterval
        var shown: Bool
    }

    enum State: Equatable {
        case closed
        case open(Open)
    }

    private(set) var state = State.closed
    /// Keys pressed into the wheel, whose release must not reach the gesture
    /// engine. Kept apart from `state` because a release can come after the
    /// wheel closed: the press that picked or cancelled it is still down.
    /// The opener's own release is not here: its hold already fired, so the
    /// gesture engine is waiting for that release to settle the key.
    private var swallowing = Set<RemoteButton>()

    var nextDeadline: TimeInterval? {
        guard case let .open(open) = state else { return nil }
        return open.lastActivity + (open.shown ? Self.idleClose : Self.showDelay)
    }

    mutating func open(_ wheel: Wheel, opener: RemoteButton, app: String?, at time: TimeInterval) {
        state = .open(Open(wheel: wheel, opener: opener, app: app, lastActivity: time, shown: false))
    }

    mutating func keyDown(_ button: RemoteButton, at time: TimeInterval) -> KeyDown {
        guard case var .open(open) = state else {
            // A fresh press means its earlier release was lost, say to a reconnect.
            swallowing.remove(button)
            return KeyDown(consumed: false, effect: nil)
        }
        if button == .microphone { return KeyDown(consumed: false, effect: cancel(.voice)) }
        if button == .back { return consume(button, cancel(.back)) }
        if button == open.opener, button != .ok { return consume(button, cancel(.opener)) }
        guard let slot = WheelSlot(button) else { return KeyDown(consumed: false, effect: cancel(.otherKey)) }
        guard let entry = open.wheel.slots[slot] else {
            open.lastActivity = time
            state = .open(open)
            return consume(button, nil)
        }
        state = .closed
        return consume(button, .pick(slot, entry))
    }

    /// Whether the release belongs to a key the wheel took.
    mutating func keyUp(_ button: RemoteButton) -> Bool {
        swallowing.remove(button) != nil
    }

    mutating func tick(at time: TimeInterval) -> Effect? {
        guard case var .open(open) = state else { return nil }
        if time >= open.lastActivity + Self.idleClose { return cancel(.idle) }
        guard !open.shown, time >= open.lastActivity + Self.showDelay else { return nil }
        open.shown = true
        state = .open(open)
        return .show(open.wheel)
    }

    /// Closes the wheel without running anything; `nil` when it was not open.
    mutating func cancel(_ reason: CloseReason) -> Effect? {
        guard case .open = state else { return nil }
        state = .closed
        return .close(reason)
    }

    mutating func frontmostAppChanged(to app: String?) -> Effect? {
        guard case let .open(open) = state, open.app != app else { return nil }
        return cancel(.appChanged)
    }

    private mutating func consume(_ button: RemoteButton, _ effect: Effect?) -> KeyDown {
        swallowing.insert(button)
        return KeyDown(consumed: true, effect: effect)
    }
}
