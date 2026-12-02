import Foundation

/// One row of 「检查一下」, read from the model's real state.
enum DiagnosticCheck: CaseIterable {
    case remote
    case keyPermissions
    case voiceOutput
    case systemInput

    /// The rows to show. 遥控器是电脑麦克风 only matters when that setting is on.
    static func checks(remoteIsSystemInputWanted: Bool) -> [DiagnosticCheck] {
        allCases.filter { $0 != .systemInput || remoteIsSystemInputWanted }
    }

    var title: String {
        switch self {
        case .remote: return "遥控器连上了"
        case .keyPermissions: return "按键权限"
        case .voiceOutput: return "语音输出"
        case .systemInput: return "遥控器是电脑麦克风"
        }
    }

    func passed(_ snapshot: BridgeSnapshot, systemInputIsVoice: Bool) -> Bool {
        switch self {
        case .remote: return snapshot.remoteReady
        case .keyPermissions: return snapshot.inputMonitoringGranted && snapshot.accessibilityGranted
        case .voiceOutput: return snapshot.voiceChannel == .inUse
        case .systemInput: return systemInputIsVoice
        }
    }

    func fixTitle(_ snapshot: BridgeSnapshot) -> String {
        switch self {
        case .remote: return "立即重新连接"
        case .keyPermissions: return "打开系统设置"
        case .voiceOutput: return snapshot.voiceChannel == .missing ? "下载声音通道" : "使用声音通道"
        case .systemInput: return "设为电脑麦克风"
        }
    }
}

/// The text file 「导出诊断信息」 writes. Callers pass only non-secret values.
enum DiagnosticsReport {
    static let logLineLimit = 300

    static func text(
        facts: [(String, String)],
        checks: [(DiagnosticCheck, Bool)],
        log: String
    ) -> String {
        let factLines = facts.map { "\($0.0)：\($0.1)" }
        let checkLines = checks.map { "\($0.1 ? "✓" : "✗") \($0.0.title)" }
        return (["Vibe Remote 诊断信息", ""] + factLines + ["", "检查结果"] + checkLines
            + ["", "最近 \(logLineLimit) 行日志", tail(log)])
            .joined(separator: "\n") + "\n"
    }

    static func tail(_ log: String, lines: Int = logLineLimit) -> String {
        log.split(separator: "\n", omittingEmptySubsequences: false)
            .reversed()
            .drop { $0.isEmpty }
            .prefix(lines)
            .reversed()
            .joined(separator: "\n")
    }
}
