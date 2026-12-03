import Foundation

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

/// Pure lifecycle model for `HIDRemoteMonitor`.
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

