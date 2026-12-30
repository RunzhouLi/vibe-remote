import Foundation

/// The bar the TV key opens: speak, watch, correct. Like `ComposeFlow` it owns no
/// timers and does no work; the caller feeds it keys, words and deadline ticks and
/// acts on the returned effect. See 第八阶段 in docs/VOICE_SHORTCUTS.md.
struct PilotFlow: Equatable {
    /// Dictation tools write the text a while after the key is let go, some in
    /// several pieces. Quiet for this long means it is all there.
    static let quiet: TimeInterval = 0.8
    static let idleClose: TimeInterval = 60
    static let doneClose: TimeInterval = 6
    static let offerClose: TimeInterval = 20

    enum Stage: Equatable {
        case listening
        case working
        case asking
        /// `offersSave`: OK puts what was done on a key.
        case finished(succeeded: Bool, offersSave: Bool)
        case closed
    }

    enum Effect: Equatable {
        case submit
        /// Stop what is running and take the user's words instead.
        case interrupt
        case stop
        case answer(Bool)
        case save
        case close
    }

    private(set) var stage = Stage.listening
    private var isTalking = false
    /// The words came from the voice key, so they go out without another press.
    private var hasSpoken = false
    private var hasText = false
    /// Text came in since the voice key went down; what was there before is no reason to send.
    private var hasNewText = false
    private var lastActivity: TimeInterval

    init(at time: TimeInterval) {
        lastActivity = time
    }

    var isOpen: Bool { stage != .closed }

    var nextDeadline: TimeInterval? {
        switch stage {
        case .listening where isTalking: return nil
        case .listening where hasSpoken && hasNewText: return lastActivity + Self.quiet
        case .listening, .asking: return lastActivity + Self.idleClose
        case let .finished(succeeded, offersSave): return lastActivity + (succeeded && !offersSave ? Self.doneClose : Self.offerClose)
        case .working, .closed: return nil
        }
    }

    mutating func tick(at time: TimeInterval) -> Effect? {
        guard let deadline = nextDeadline, time >= deadline else { return nil }
        if stage == .listening, hasSpoken, hasNewText { return submit(at: time) }
        if stage == .asking { return answer(false, at: time) }
        return close()
    }

    mutating func wordsChanged(isEmpty: Bool, at time: TimeInterval) {
        hasText = !isEmpty
        hasNewText = !isEmpty
        lastActivity = time
    }

    /// `isTaken` false lets the key do what it does without the bar: the voice key
    /// still has to start dictation, and a bar that is done is in nobody's way.
    mutating func keyDown(_ button: RemoteButton, at time: TimeInterval) -> (effect: Effect?, isTaken: Bool) {
        guard isOpen else { return (nil, false) }
        lastActivity = time
        if button == .microphone {
            let wasBusy = stage == .working || stage == .asking
            stage = .listening
            isTalking = true
            hasSpoken = true
            hasNewText = false
            return (wasBusy ? .interrupt : nil, false)
        }
        switch (stage, button) {
        case (.listening, .ok): return (hasText ? submit(at: time) : nil, true)
        case (.listening, .back), (.listening, .tv): return (close(), true)
        case (.asking, .ok): return (answer(true, at: time), true)
        case (.asking, .back): return (answer(false, at: time), true)
        case (.working, .back):
            stage = .finished(succeeded: false, offersSave: false)
            return (.stop, true)
        case (.finished(_, offersSave: true), .ok):
            stage = .closed
            return (.save, true)
        case (.finished, .back): return (close(), true)
        case (.finished, .tv):
            listen()
            return (nil, true)
        case (.finished, _): return (close(), false)
        default: return (nil, true)
        }
    }

    mutating func voiceKeyUp(at time: TimeInterval) {
        guard isTalking else { return }
        isTalking = false
        lastActivity = time
    }

    mutating func ask(at time: TimeInterval) {
        guard stage == .working else { return }
        stage = .asking
        lastActivity = time
    }

    mutating func finish(succeeded: Bool, offersSave: Bool, at time: TimeInterval) {
        guard stage == .working || stage == .asking else { return }
        stage = .finished(succeeded: succeeded, offersSave: offersSave)
        lastActivity = time
    }

    mutating func close() -> Effect? {
        guard isOpen else { return nil }
        stage = .closed
        return .close
    }

    private mutating func listen() {
        stage = .listening
        hasSpoken = false
    }

    private mutating func submit(at time: TimeInterval) -> Effect {
        stage = .working
        hasSpoken = false
        hasText = false
        hasNewText = false
        lastActivity = time
        return .submit
    }

    private mutating func answer(_ agrees: Bool, at time: TimeInterval) -> Effect {
        stage = .working
        lastActivity = time
        return .answer(agrees)
    }
}
