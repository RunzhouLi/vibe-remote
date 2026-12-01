import Foundation

/// Decides which system input to use, given the voice device (the selected
/// voice output, whose loopback input carries the remote's speech).
enum SystemInputPolicy {
    /// The toggle target: the voice device when anything else is the default,
    /// otherwise the remembered fallback, or the built-in microphone when the
    /// fallback is gone. `nil` when there is nothing to switch to.
    static func toggleTarget(
        current: String?,
        voiceUID: String,
        fallbackUID: String,
        availableUIDs: Set<String>,
        builtInUID: String?
    ) -> String? {
        guard current == voiceUID else {
            return availableUIDs.contains(voiceUID) ? voiceUID : nil
        }
        return nonVoiceInput(
            voiceUID: voiceUID,
            fallbackUID: fallbackUID,
            availableUIDs: availableUIDs,
            builtInUID: builtInUID
        )
    }

    /// What the local Fn microphone captures when it follows the system default.
    /// Capturing the voice device would feed its own output back into it.
    static func localMicInput(
        defaultUID: String?,
        voiceUID: String,
        fallbackUID: String,
        availableUIDs: Set<String>,
        builtInUID: String?
    ) -> String? {
        guard defaultUID == voiceUID else { return defaultUID }
        return nonVoiceInput(
            voiceUID: voiceUID,
            fallbackUID: fallbackUID,
            availableUIDs: availableUIDs,
            builtInUID: builtInUID
        )
    }

    private static func nonVoiceInput(
        voiceUID: String,
        fallbackUID: String,
        availableUIDs: Set<String>,
        builtInUID: String?
    ) -> String? {
        if fallbackUID != voiceUID, availableUIDs.contains(fallbackUID) { return fallbackUID }
        return builtInUID == voiceUID ? nil : builtInUID
    }
}
