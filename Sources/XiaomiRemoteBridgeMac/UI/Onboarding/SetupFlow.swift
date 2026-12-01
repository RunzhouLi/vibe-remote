import Foundation

/// Everything the guided setup and the status surfaces need to know, read
/// from the model's real state in one place.
struct BridgeSnapshot: Equatable {
    var remoteReady: Bool
    var keyMappingEnabled: Bool
    var inputMonitoringGranted: Bool
    var accessibilityGranted: Bool
    var voiceChannel: VoiceChannelState
    var voiceTestPassed: Bool
    var bridgePaused: Bool
}

enum VoiceChannelState: Equatable {
    case missing
    case available
    case inUse

    /// The virtual audio device the remote's speech is written to.
    static func isVoiceChannel(name: String) -> Bool {
        name.localizedCaseInsensitiveContains("BlackHole 2ch")
    }

    init(selectedDeviceName: String?, deviceNames: [String]) {
        if let selectedDeviceName, Self.isVoiceChannel(name: selectedDeviceName) {
            self = .inUse
            return
        }
        self = deviceNames.contains(where: Self.isVoiceChannel) ? .available : .missing
    }
}

/// The guided setup in walking order. The setup window, the home card and the
/// menu bar all read `pending(from:)`, so there is one answer to "what next".
enum SetupStep: Int, CaseIterable, Comparable {
    case remote
    case listen
    case inject
    case voiceChannel
    case tryIt
    case done

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Without these the remote cannot work at all, so losing one reopens
    /// setup even after it was finished once. A remote that is merely asleep
    /// or out of range is not one of them.
    var isEssential: Bool {
        self == .listen || self == .inject || self == .voiceChannel
    }

    static func pending(from snapshot: BridgeSnapshot) -> [SetupStep] {
        allCases.filter { !$0.isSatisfied(by: snapshot) }
    }

    /// `nil` once everything is in place.
    static func next(from snapshot: BridgeSnapshot) -> SetupStep? {
        pending(from: snapshot).first
    }

    static func shouldOpenSetup(for snapshot: BridgeSnapshot) -> Bool {
        let pending = pending(from: snapshot)
        return pending.contains(where: \.isEssential) || pending.contains(.tryIt)
    }

    /// Speech, not just an open stream: a recent decoded remote buffer louder
    /// than the idle noise floor.
    static func heardSpeech(_ level: AudioLevelSnapshot) -> Bool {
        guard level.isRecent, let rms = level.rmsDBFS else { return false }
        return rms > -45
    }

    func isSatisfied(by snapshot: BridgeSnapshot) -> Bool {
        switch self {
        case .remote: return snapshot.remoteReady
        // Both grants serve only the key mapping; with it off nothing needs them.
        case .listen: return !snapshot.keyMappingEnabled || snapshot.inputMonitoringGranted
        case .inject: return !snapshot.keyMappingEnabled || snapshot.accessibilityGranted
        case .voiceChannel: return snapshot.voiceChannel == .inUse
        case .tryIt: return snapshot.voiceTestPassed
        case .done: return true
        }
    }
}

/// One state for the menu-bar icon and the home card.
enum BridgeHealth: Equatable {
    case ready
    case paused
    case attention(SetupStep)
    case broken(SetupStep)

    init(_ snapshot: BridgeSnapshot) {
        let pending = SetupStep.pending(from: snapshot)
        if let essential = pending.first(where: \.isEssential) {
            self = .broken(essential)
            return
        }
        if snapshot.bridgePaused {
            self = .paused
            return
        }
        if let next = pending.first {
            self = .attention(next)
            return
        }
        self = .ready
    }
}
