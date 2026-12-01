import Foundation

/// Turns remote key edges into gesture firings. It owns no timers: the caller
/// feeds key edges and deadline ticks with timestamps and schedules a tick at
/// `nextDeadline`.
///
/// A key whose only binding is a tap fires at key-down, exactly as before
/// gestures existed. A key with a hold, a double tap, or a chord waits for
/// enough of the gesture to tell them apart.
struct KeyGestureEngine {
    static let holdThreshold: TimeInterval = 0.45
    static let doubleTapWindow: TimeInterval = 0.3

    struct Firing: Equatable {
        let trigger: KeyTrigger
        let binding: ButtonBinding
        /// Fired at key-down of a tap-only key, so the caller may autorepeat it
        /// until key-up.
        let canRepeat: Bool
    }

    private enum KeyState: Equatable {
        /// The tap fired at key-down.
        case immediate
        /// Down, own gesture not decided yet.
        case pending(since: TimeInterval)
        /// Released once; a second press before `until` is a double tap.
        case awaitingSecondTap(until: TimeInterval)
        /// Its gesture already fired; ignored until key-up.
        case spent
    }

    /// Resolved at the first key-down of a gesture and kept until every key is
    /// settled, so switching apps mid-gesture cannot split it across layers.
    private var layer: [KeyTrigger: ButtonBinding] = [:]
    private var keys: [RemoteButton: KeyState] = [:]

    var nextDeadline: TimeInterval? {
        keys.compactMap { button, state -> TimeInterval? in
            switch state {
            case let .pending(since) where layer[.hold(button)] != nil:
                return since + Self.holdThreshold
            case let .awaitingSecondTap(until):
                return until
            default:
                return nil
            }
        }.min()
    }

    mutating func keyDown(
        _ button: RemoteButton,
        at time: TimeInterval,
        layer resolveLayer: () -> [KeyTrigger: ButtonBinding]
    ) -> [Firing] {
        if keys.isEmpty { layer = resolveLayer() }
        for (other, state) in keys {
            guard case .pending = state, let pair = ButtonPair(button, other), layer[.chord(pair)] != nil else { continue }
            keys[button] = .spent
            keys[other] = .spent
            return fire(.chord(pair))
        }
        switch keys[button] {
        case .awaitingSecondTap?:
            keys[button] = .spent
            return fire(.doubleTap(button))
        case nil where isDeferred(button):
            keys[button] = .pending(since: time)
            return []
        case nil:
            keys[button] = .immediate
            return fire(.tap(button), canRepeat: true)
        default:
            return []
        }
    }

    mutating func keyUp(_ button: RemoteButton, at time: TimeInterval) -> [Firing] {
        switch keys[button] {
        case .pending?:
            guard layer[.doubleTap(button)] == nil else {
                keys[button] = .awaitingSecondTap(until: time + Self.doubleTapWindow)
                return []
            }
            keys[button] = nil
            return fire(.tap(button))
        case .awaitingSecondTap?:
            return []
        default:
            keys[button] = nil
            return []
        }
    }

    mutating func tick(at time: TimeInterval) -> [Firing] {
        RemoteButton.allCases.flatMap { button -> [Firing] in
            switch keys[button] {
            case let .pending(since)? where layer[.hold(button)] != nil && time >= since + Self.holdThreshold:
                keys[button] = .spent
                return fire(.hold(button))
            case let .awaitingSecondTap(until)? where time >= until:
                keys[button] = nil
                return fire(.tap(button))
            default:
                return []
            }
        }
    }

    /// Drops every gesture in flight without firing it.
    mutating func reset() {
        keys.removeAll()
    }

    private func isDeferred(_ button: RemoteButton) -> Bool {
        layer[.hold(button)] != nil || layer[.doubleTap(button)] != nil || layer.keys.contains {
            guard case let .chord(pair) = $0 else { return false }
            return pair.contains(button)
        }
    }

    private func fire(_ trigger: KeyTrigger, canRepeat: Bool = false) -> [Firing] {
        layer[trigger].map { [Firing(trigger: trigger, binding: $0, canRepeat: canRepeat)] } ?? []
    }
}
