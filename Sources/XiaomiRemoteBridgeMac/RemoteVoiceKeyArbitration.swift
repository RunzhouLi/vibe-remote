import Foundation

// MARK: - RC003 microphone (F5) key edge detection

/// Converts successive RC003 HID usage sets into microphone-key press/release
/// edges. Repeated reports with the same held/not-held state are idempotent.
struct RemoteVoiceKeyTracker {
    private(set) var isDown = false

    mutating func update(usages: Set<UInt16>) -> RemoteEventEdge? {
        let present = usages.contains(RemoteVoiceFunctionMappingPolicy.remoteVoiceKeyUsage)
        if present {
            guard !isDown else { return nil }
            isDown = true
            return .down
        }
        guard isDown else { return nil }
        isDown = false
        return .up
    }

    /// Returns a balancing `.up` edge (and clears the held state) when the key is
    /// currently down, so a reader `stop()`, a device removal, or a reader switch
    /// mid-press can never strand a consumer with the key stuck down. Returns
    /// `nil` when the key is not held.
    mutating func release() -> RemoteEventEdge? {
        guard isDown else { return nil }
        isDown = false
        return .up
    }

    mutating func reset() {
        isDown = false
    }
}

// MARK: - RC003 HID device lifecycle / presence / generation

/// The outcome of an IOHID device-matched callback, so the impure monitor knows
/// whether to adopt the device, fail the pipeline, or ignore a stale match.
enum RemoteDeviceMatchOutcome: Equatable {
    /// The match arrived while the pipeline was closed, or a device is already
    /// owned under a live generation — ignore it.
    case ignored
    /// The device matched but could not be opened/read. The present target device
    /// is not readable, so the monitor must NOT keep claiming to be a healthy F5
    /// reader: the caller fails the pipeline closed (which flips reader health and
    /// lets the coordinator fall back to the other reader or fail closed).
    case unreadable
    /// The device is now present and readable under a fresh generation. Only input
    /// reports tagged with this generation are trusted.
    case present(generation: UInt64)
}

/// Pure lifecycle model shared by `HIDRemoteMonitor` and `RemoteVoiceKeyMonitor`.
///
/// It separates two facts that earlier rounds conflated:
/// - `pipelineReady`: the IOHIDManager is open. Per Apple's `IOHIDManagerOpen`
///   semantics an open manager watches the current AND all future matching
///   devices, so an open pipeline with *no device present* is still a healthy
///   watcher — a missing RC003 must NOT disable the physical-Fn path. Reader
///   health therefore tracks pipeline open/close (and a match open-failure, which
///   the impure monitor turns into a pipeline close), never mere device presence.
/// - `devicePresent` / `activeGeneration`: a matched device that opened
///   successfully is present and its input reports are trusted under a monotonic
///   generation. Removal invalidates the generation *before* any balancing
///   release, so a late report tagged with the old generation is dropped and can
///   never re-open the key after the balanced `.up`. A reconnect mints a new
///   generation, and reports tagged with a superseded generation stay rejected.
///
/// The type is deliberately pure and side-effect free so the presence/generation
/// rules can be proven with synchronous tests exercising the *same* type both
/// monitors run, rather than hand-fed booleans.
struct RemoteDeviceLifecycle {
    private(set) var pipelineOpen = false
    private(set) var activeGeneration: UInt64?
    private var counter: UInt64 = 0

    /// A matched device is currently present and readable.
    var devicePresent: Bool { activeGeneration != nil }

    /// The pipeline is open, i.e. a healthy watcher for the current and all future
    /// matching devices. True even with no device present (Apple watcher
    /// semantics); false only when the manager is closed (mapping off, permission
    /// gate, open failure, or revocation).
    var pipelineReady: Bool { pipelineOpen }

    /// The IOHIDManager opened successfully: begin watching. Clears any stale
    /// device generation from a prior session.
    mutating func openPipeline() {
        pipelineOpen = true
        activeGeneration = nil
    }

    /// The IOHIDManager was closed (stop, mapping switch, revocation, or a match
    /// open-failure fail-close): no watcher and no present device.
    mutating func closePipeline() {
        pipelineOpen = false
        activeGeneration = nil
    }

    /// A device-matched callback fired. `openSucceeded` is whether the device
    /// could actually be opened/read. Adopts a fresh generation on success;
    /// reports `.unreadable` on failure (state unchanged — the caller fails the
    /// pipeline); ignores a stale match after close or while a device is owned.
    mutating func matched(openSucceeded: Bool) -> RemoteDeviceMatchOutcome {
        guard pipelineOpen, activeGeneration == nil else { return .ignored }
        guard openSucceeded else { return .unreadable }
        counter &+= 1
        activeGeneration = counter
        return .present(generation: counter)
    }

    /// A device-removal callback fired for the present device. Invalidates the
    /// generation *first* (returns it so the caller can drop per-device state and
    /// then emit a balancing release); returns `nil` when no device was present.
    mutating func removed() -> UInt64? {
        guard let generation = activeGeneration else { return nil }
        activeGeneration = nil
        return generation
    }

    /// Whether an input report captured under `generation` is still from the
    /// present device. Reports from a removed or superseded generation are dropped
    /// so a late report can never re-open the key after a balancing release.
    func accepts(generation: UInt64) -> Bool {
        activeGeneration == generation
    }
}

// MARK: - Standalone RC003 F5 reader health

/// Pure health/lifecycle model for the *standalone* RC003 microphone-key (F5)
/// observer (`RemoteVoiceKeyMonitor`). It separates two facts round 4 conflated:
///
/// - `isObserving`: the IOHIDManager is open and watching (a healthy *watcher*
///   for the current and all future RC003 devices, per Apple `IOHIDManagerOpen`
///   semantics). Observing alone does NOT mean the reader is safe to trust as an
///   F5 pre-marker: a matched device may be unreadable, or Input Monitoring may
///   have been revoked at runtime.
/// - `isHealthy`: the reader is currently safe — it is observing AND Input
///   Monitoring is still granted AND no matched device is stuck unreadable. Its
///   edges are trusted only while this is true.
///
/// The presence/generation facts come from an embedded `RemoteDeviceLifecycle`
/// (the same type `HIDRemoteMonitor` runs), so a removed/superseded report is
/// dropped exactly as in the HID path. The type is deliberately pure and
/// side-effect free so the health rules can be proven with synchronous tests
/// exercising the *same* type the real monitor runs, not hand-fed booleans.
///
/// Recovery is intentionally structural, not a bare flag flip:
/// - Permission health can become true ONLY via `opened()` (a genuine reopen).
///   After `revokePermission()` there is no path back to healthy that skips
///   reopening/verifying the manager — a stale manager is never re-blessed.
/// - A matched-but-unreadable device blocks health until its removal clears it
///   (`clearUnreadable()`), so recovery waits for the device to leave/return
///   rather than spinning on re-open attempts. A later successful match also
///   clears the block (a readable device supersedes the unreadable one).
struct StandaloneReaderHealth {
    private var lifecycle = RemoteDeviceLifecycle()
    private(set) var permissionHealthy = false
    /// A matched device failed to open and is still present, blocking health.
    private(set) var deviceUnreadable = false

    /// The manager is open and watching (regardless of whether it is currently
    /// safe). The coordinator restarts the observer only when this is false, so a
    /// match-failure/revoke unhealthy state cannot make it restart in a loop.
    var isObserving: Bool { lifecycle.pipelineReady }

    /// The reader is currently safe to trust as the F5 pre-marker source.
    var isHealthy: Bool { isObserving && permissionHealthy && !deviceUnreadable }

    /// The present-device generation, or `nil` when no device is present.
    var activeGeneration: UInt64? { lifecycle.activeGeneration }

    /// A matched, readable device is present.
    var devicePresent: Bool { lifecycle.devicePresent }

    /// The IOHIDManager opened with Input Monitoring granted: begin observing,
    /// healthy, and clear any stale unreadable block. This is the ONLY way the
    /// reader becomes permission-healthy again after a revoke — the caller must
    /// genuinely reopen/verify the pipeline, never flip the flag on a stale
    /// manager.
    mutating func opened() {
        lifecycle.openPipeline()
        permissionHealthy = true
        deviceUnreadable = false
    }

    /// The IOHIDManager was closed (stop, feature off, or a reopen's first half):
    /// no watcher, not permission-healthy, no present device, no unreadable block.
    mutating func closed() {
        lifecycle.closePipeline()
        permissionHealthy = false
        deviceUnreadable = false
    }

    /// Input Monitoring was observed revoked at runtime by the liveness tick. The
    /// reader is no longer healthy; recovery requires `opened()` (a reopen), never
    /// a direct flip back to healthy.
    mutating func revokePermission() {
        permissionHealthy = false
    }

    /// A device-matched callback fired. On `.unreadable` the device is present but
    /// could not be opened, so the reader is blocked (health false) while the
    /// watcher stays open; on `.present` a readable device supersedes any prior
    /// unreadable block and mints a fresh generation.
    mutating func matched(openSucceeded: Bool) -> RemoteDeviceMatchOutcome {
        let outcome = lifecycle.matched(openSucceeded: openSucceeded)
        switch outcome {
        case .unreadable:
            deviceUnreadable = true
        case .present:
            deviceUnreadable = false
        case .ignored:
            break
        }
        return outcome
    }

    /// The matched-but-unreadable device was removed: clear the block so health
    /// can recover (a watcher with no present device is healthy again). Only the
    /// caller — which holds the device identity — should call this, and only for
    /// that exact device, so an unrelated removal cannot clear the failure.
    mutating func clearUnreadable() {
        deviceUnreadable = false
    }

    /// The present device was removed: invalidate the generation first (returns it
    /// so the caller can drop per-device state before emitting a balancing
    /// release); returns `nil` when no device was present.
    mutating func removed() -> UInt64? {
        lifecycle.removed()
    }

    /// Whether an input report captured under `generation` is still from the
    /// present device (dropped after a removal or supersession).
    func accepts(generation: UInt64) -> Bool {
        lifecycle.accepts(generation: generation)
    }
}

// MARK: - RC003 voice-key double-click bridge toggle

/// Centralised, frozen timing constants for the RC003 voice-key double-click
/// that toggles the bridge runtime on/off. Kept in one place so the state machine
/// and any UI copy stay in sync, and so tests pin the exact frozen values.
enum RemoteBridgeToggleGesture {
    /// A double-click only counts when the two presses *start* within this window
    /// (second key-down minus first key-down), matching the standard
    /// down-to-down double-click interval. A slower pair is treated as two
    /// independent taps and never toggles.
    static let doubleClickWindowMs: UInt64 = 350
    /// Each tap's own press duration (up minus down) must not exceed this, so a
    /// hold-to-talk long press is never mistaken for a tap.
    static let singleTapMaxMs: UInt64 = 250
}

/// Pure state machine that recognises exactly one bridge-toggle gesture: two
/// complete short taps (`down -> up`, each within `singleTapMaxMs`) whose two
/// key-downs fall within `doubleClickWindowMs`. It only *observes* the existing
/// single RC003 voice-key edge stream and returns `true` on the second tap's
/// release; it never delays or consumes an edge, so the existing hold-to-talk
/// voice path keeps its original latency.
///
/// Invariants (proved by synchronous tests):
/// - Two valid short taps in the window toggle exactly once, then reset to idle.
/// - A long press (tap longer than `singleTapMaxMs`), a lone tap, a repeated
///   `down` with no intervening `up`, or a second tap that starts after the
///   window all fail to toggle.
/// - A third quick tap after a completed toggle does not toggle again on its own
///   (it starts a fresh first tap).
/// - Time is compared with a caller-supplied monotonic millisecond stamp;
///   `reset()` drops any in-flight gesture so a stale edge (reader unhealthy,
///   device generation change, app stop, permission loss) can never complete an
///   old double-click.
struct RemoteBridgeToggleGestureDetector {
    let doubleClickWindowMs: UInt64
    let singleTapMaxMs: UInt64

    private enum Phase: Equatable {
        case idle
        /// First key is down; `downMs` starts the double-click window.
        case firstDown(downMs: UInt64)
        /// First short tap completed; awaiting a second key-down within the window.
        case firstReleased(firstDownMs: UInt64)
        /// Second key is down after a valid first tap and an in-window second down.
        case secondDown(secondDownMs: UInt64)
    }

    private var phase: Phase = .idle

    init(
        doubleClickWindowMs: UInt64 = RemoteBridgeToggleGesture.doubleClickWindowMs,
        singleTapMaxMs: UInt64 = RemoteBridgeToggleGesture.singleTapMaxMs
    ) {
        self.doubleClickWindowMs = doubleClickWindowMs
        self.singleTapMaxMs = singleTapMaxMs
    }

    /// Feeds one voice-key edge with its monotonic timestamp. Returns `true` when
    /// a valid double-click just completed (the caller toggles the bridge once).
    mutating func handle(_ edge: RemoteEventEdge, nowMs: UInt64) -> Bool {
        switch edge {
        case .down:
            switch phase {
            case .firstReleased(let firstDownMs)
                where Self.elapsed(from: firstDownMs, to: nowMs) <= doubleClickWindowMs:
                phase = .secondDown(secondDownMs: nowMs)
            default:
                // Idle, an out-of-window second down, or a repeated down with no
                // intervening up: (re)start a fresh first tap. None of these can
                // toggle on their own.
                phase = .firstDown(downMs: nowMs)
            }
            return false
        case .up:
            switch phase {
            case .firstDown(let downMs):
                if Self.elapsed(from: downMs, to: nowMs) <= singleTapMaxMs {
                    phase = .firstReleased(firstDownMs: downMs)
                } else {
                    // Long press (hold-to-talk), not a tap.
                    phase = .idle
                }
                return false
            case .secondDown(let secondDownMs):
                phase = .idle
                // The window was already checked at the second down; a valid short
                // second tap completes the double-click.
                return Self.elapsed(from: secondDownMs, to: nowMs) <= singleTapMaxMs
            case .idle, .firstReleased:
                // An up with no matching pending down: ignore.
                return false
            }
        }
    }

    /// Drops any in-flight gesture. Called when the reader becomes unhealthy, the
    /// device generation changes, the app stops, or permission is lost, so a late
    /// edge cannot finish an old double-click.
    mutating func reset() {
        phase = .idle
    }

    /// Saturating elapsed time so a non-monotonic sample can never underflow.
    private static func elapsed(from start: UInt64, to now: UInt64) -> UInt64 {
        now >= start ? now - start : 0
    }
}

/// Independent physical-signal sources that can describe the same RC003 voice
/// button gesture. HID is the primary low-latency source. ATVV control messages
/// are a fallback for the real-world case where macOS drops a very short raw HID
/// F5 report even though the remote still opens/closes its voice session.
enum RemoteBridgeToggleSource: String, Equatable {
    case hid
    case atvv

    var opposite: Self { self == .hid ? .atvv : .hid }
}

/// Runs one double-click detector per source rather than merging their edges.
/// This is important: HID and ATVV can report the same physical tap a few
/// milliseconds apart, and combining those edges would manufacture false taps.
/// When either source recognises a complete double-click, both detectors reset,
/// so the mirrored completion from the other source cannot toggle a second time.
struct RemoteBridgeToggleCoordinator {
    /// A mirrored completion from the other transport must not seed a new tap.
    /// Use the same frozen interval as the gesture window: after this interval a
    /// genuinely new gesture may use whichever source is healthy.
    static let mirrorIsolationMs = RemoteBridgeToggleGesture.doubleClickWindowMs

    private var hidDetector = RemoteBridgeToggleGestureDetector()
    private var atvvDetector = RemoteBridgeToggleGestureDetector()
    private var isolatedSource: RemoteBridgeToggleSource?
    private var isolationExpiresAtMs: UInt64?

    mutating func handle(
        _ edge: RemoteEventEdge,
        source: RemoteBridgeToggleSource,
        nowMs: UInt64
    ) -> Bool {
        if source == isolatedSource, let isolationExpiresAtMs {
            if nowMs <= isolationExpiresAtMs {
                // Consume the delayed mirrored second tap. Its release proves the
                // mirror has drained, so the source may participate in a later
                // gesture without waiting for the full timeout.
                if edge == .up { clearIsolation() }
                return false
            }
            clearIsolation()
        }

        let toggled: Bool
        switch source {
        case .hid:
            toggled = hidDetector.handle(edge, nowMs: nowMs)
        case .atvv:
            toggled = atvvDetector.handle(edge, nowMs: nowMs)
        }
        if toggled {
            resetDetectors()
            isolatedSource = source.opposite
            isolationExpiresAtMs = nowMs &+ Self.mirrorIsolationMs
        }
        return toggled
    }

    mutating func reset() {
        resetDetectors()
        clearIsolation()
    }

    private mutating func resetDetectors() {
        hidDetector.reset()
        atvvDetector.reset()
    }

    private mutating func clearIsolation() {
        isolatedSource = nil
        isolationExpiresAtMs = nil
    }
}

/// Debounces ATVV MIC_OPEN/STREAM_START/STREAM_STOP controls into one physical
/// down/up edge pair. Some firmware sends both MIC_OPEN and STREAM_START for one
/// press, so forwarding opcodes directly would create duplicate downs.
struct RemoteVoiceControlEdgeTracker {
    private enum Phase {
        case idle
        case down
        case draining
    }

    private var phase: Phase = .idle
    var isDown: Bool { phase == .down }

    mutating func update(active: Bool) -> RemoteEventEdge? {
        switch (phase, active) {
        case (.idle, true):
            phase = .down
            return .down
        case (.down, false):
            phase = .idle
            return .up
        case (.draining, false):
            // A pause cancelled this physical press. Consume its final STOP and
            // only then admit a fresh press; never synthesize an orphan release.
            phase = .idle
            return nil
        case (.idle, false), (.down, true), (.draining, true):
            return nil
        }
    }

    /// Cancels a press that is already active while preserving enough state to
    /// drain a duplicate STREAM_START and its eventual STOP. A clean idle tracker
    /// remains immediately usable so ATVV can still recognise a later restore
    /// double-click while the bridge is paused.
    mutating func cancelCurrentPress() {
        if phase == .down { phase = .draining }
    }

    /// A transport/session reset starts a new generation and therefore does not
    /// need to drain controls from the old one.
    mutating func reset() {
        phase = .idle
    }
}

// MARK: - Forced voice-key release ordering

/// One ordered effect a reader emits when it *force*-releases the RC003 voice key
/// — i.e. not from a genuine input report but from a stop, device removal,
/// permission revoke, fail-close, or an adopted-device generation change.
enum RemoteVoiceKeyReleaseEffect: Equatable {
    /// Reset the double-click gesture detector. Emitted FIRST and unconditionally,
    /// so a synthetic balancing `.up` (or an imminent generation change) can never
    /// complete an in-flight double-click and falsely toggle the bridge.
    case invalidateGesture
    /// Emit a balancing `.up` edge — only when the key is currently held — so no
    /// consumer keeps the key stuck down. It also reaches the detector, but the detector is already idle from `invalidateGesture`, so it
    /// cannot toggle.
    case balancingUp
}

/// Pure ordering contract for a reader's forced voice-key release. The gesture
/// invalidation ALWAYS precedes any balancing `.up`. This is the fix for the
/// double-click false-toggle race: a forced/synthetic `.up` arriving while the
/// detector is mid-gesture (e.g. in `secondDown`) must not toggle, yet the balancing
/// release must still happen. Both `HIDRemoteMonitor` and
/// `RemoteVoiceKeyMonitor` drive their forced release through this exact order, so
/// the invariant is provable with synchronous tests over the same list they run.
///
/// Note this is only for *forced* releases: a genuine key-up parsed from an input
/// report is never routed through here, so a real second tap still toggles.
enum RemoteVoiceKeyForcedRelease {
    static func effects(keyHeld: Bool) -> [RemoteVoiceKeyReleaseEffect] {
        keyHeld ? [.invalidateGesture, .balancingUp] : [.invalidateGesture]
    }
}

// MARK: - Bridge runtime status

/// Pure computation of the runtime-bridge status text. The disabled-state text
/// carries the native-key warning only when the reader does not hold the RC003
/// exclusively (seized): only a seized device lets the app drop every key. That
/// flips with the reader's seize state on reconnect, a change that does NOT flip
/// reader health, so the coordinator recomputes this on every device match or
/// removal, not only on a reader-health flip.
enum BridgeRuntimeStatusText {
    static let enabled = "桥接已启用"
    static let disabled = "桥接已停用"
    static let mappingRestoreFailed = "桥接已停用（F5→Fn 映射恢复失败，请再次切换或重启应用）"
    static let nativeKeysMayRemain = "桥接已停用（应用桥接已关闭，但 macOS 原生按键行为可能仍存在）"

    static func text(
        enabled: Bool,
        mappingRestoreFailed: Bool,
        exclusivelyReading: Bool
    ) -> String {
        if enabled { return Self.enabled }
        if mappingRestoreFailed { return Self.mappingRestoreFailed }
        if !exclusivelyReading { return Self.nativeKeysMayRemain }
        return Self.disabled
    }
}

// MARK: - ATVV voice bridging gate

/// Pure gate for the RC003 ATVV voice path while the bridge runtime is toggled
/// off. The BLE link and its state observation stay live (so a later re-enable is
/// instant), but the remote must not open the microphone, start/continue a voice
/// stream, or push audio. Kept pure so the "disabled rejects MIC_OPEN / stream /
/// audio" rule is provable without a real peripheral.
enum ATVVVoiceBridgeGate {
    static func allowsVoice(bridgingEnabled: Bool) -> Bool {
        bridgingEnabled
    }
}

// MARK: - RC003 source-reader selection policy

/// Which reader supplies the RC003 microphone (F5) edge for the double-click.
///
/// Exactly one of these is ever selected, so the standalone observer and
/// `HIDRemoteMonitor` can never both hold the device (no double-open, no seize
/// contention).
enum RemoteSourceReader: Equatable {
    /// No reader: the double-click toggle is off, so no edge is needed.
    case none
    /// `HIDRemoteMonitor` is already open and reading the RC003 device; it
    /// supplies the edge.
    case hidMonitor
    /// The standalone non-seize observer reads the edge because the HID monitor
    /// is not actually reading (first install without Accessibility, runtime
    /// revocation, or an HID open failure).
    case standalone
}

/// Pure policy that picks the single RC003 F5 reader from the HID monitor's
/// *actual* reading state, so the standalone fallback fills every window where
/// the HID monitor is not reading.
enum RemoteSourceReaderPolicy {
    static func targetReader(
        doubleClickEnabled: Bool,
        hidMonitorReading: Bool
    ) -> RemoteSourceReader {
        guard doubleClickEnabled else { return .none }
        return hidMonitorReading ? .hidMonitor : .standalone
    }
}
