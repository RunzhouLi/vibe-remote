import Foundation

/// One element of an app's accessibility tree, as read for matching and for the model.
/// Only structure is kept: never `AXValue`, so documents and chats stay out.
struct AXNode: Codable, Equatable {
    let role: String
    var subrole: String?
    var title = ""
    var description = ""
    var identifier: String?
    var enabled = true
    /// Child indexes from the window, such as "0.3.1".
    let path: String

    /// Roles a recipe can act on; the model only sees these.
    static let actionableRoles: Set<String> = [
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXCheckBox",
        "AXRadioButton", "AXTab", "AXLink", "AXTextField", "AXTextArea", "AXComboBox",
    ]

    var isActionable: Bool { Self.actionableRoles.contains(role) }

    /// The copy sent to the model: short names, with paths, mail addresses and
    /// long numbers replaced, since titles can carry file and account names.
    var forModel: AXNode {
        var node = self
        node.title = Self.mask(title)
        node.description = Self.mask(description)
        return node
    }

    private static let masks: [(NSRegularExpression, String)] = [
        (#"[\w.+-]+@[\w-]+\.[\w.]+"#, "<email>"),
        (#"(/Users/[^/\s]+|~)(/[^\s,，）)]*)?"#, "~/<path>"),
        (#"\d{6,}"#, "<number>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static func mask(_ text: String) -> String {
        let masked = masks.reduce(text) { text, mask in
            mask.0.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: mask.1
            )
        }
        return masked.count > 80 ? String(masked.prefix(80)) + "…" : masked
    }

    /// How the node is named in prompts and results.
    var label: String {
        let name = [title, description].first { !$0.isEmpty } ?? ""
        return name.isEmpty ? role : "\(role)「\(name)」"
    }
}

struct ElementMatch: Codable, Equatable {
    let role: String
    var subrole: String?
    var identifier: String?
    /// Any one is enough, so one match covers several UI languages.
    var titleContains: [String]?
    var descriptionContains: [String]?

    func matches(_ node: AXNode) -> Bool {
        node.role == role
            && (subrole.map { $0 == node.subrole } ?? true)
            && (identifier.map { $0 == node.identifier } ?? true)
            && Self.contains(node.title, anyOf: titleContains)
            && Self.contains(node.description, anyOf: descriptionContains)
    }

    private static func contains(_ text: String, anyOf parts: [String]?) -> Bool {
        let parts = (parts ?? []).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return true }
        return parts.contains { text.localizedCaseInsensitiveContains($0) }
    }
}

enum RecipeStep: Codable, Equatable {
    case press(ElementMatch)
    case keys(KeyChord)
    case waitFor(ElementMatch, timeoutMs: Int)

    var summary: String {
        switch self {
        case let .press(match): return "点击 \(Self.describe(match))"
        case let .keys(chord): return "按 \(chord.displayName)"
        case let .waitFor(match, timeout): return "等待 \(Self.describe(match)) 出现（最多 \(timeout) 毫秒）"
        }
    }

    var match: ElementMatch? {
        switch self {
        case let .press(match), let .waitFor(match, _): return match
        case .keys: return nil
        }
    }

    private static func describe(_ match: ElementMatch) -> String {
        let name = (match.titleContains ?? match.descriptionContains ?? []).first
        return name.map { "\(match.role)「\($0)…」" } ?? match.identifier.map { "\(match.role)#\($0)" } ?? match.role
    }
}

/// A shortcut the model wrote and the user saved. It is stored inside the
/// binding that runs it, so removing the binding removes the recipe too.
struct Recipe: Codable, Equatable, Identifiable {
    var id = UUID()
    let app: String
    var name: String
    var steps: [RecipeStep]
    /// What the user asked for, kept so a broken recipe can be debugged again.
    var request: String
    var model: String

    static let maxSteps = 8
    static let maxWaitMs = 3000

    /// Turns the model's `save_recipe` arguments into a recipe, or the reasons it
    /// cannot be one. `snapshot` is the tree the model saw: a step that points at
    /// several elements there is rejected, and the first step must point at one.
    static func parse(
        arguments: Data,
        app: String,
        request: String,
        model: String,
        snapshot: [AXNode]
    ) -> Result<Recipe, RecipeErrors> {
        guard let draft = try? JSONDecoder().decode(Draft.self, from: arguments) else {
            return .failure(RecipeErrors(["参数不是有效的 JSON，或缺少 name、steps"]))
        }
        var errors: [String] = []
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { errors.append("name 不能为空") }
        if draft.steps.isEmpty || draft.steps.count > maxSteps { errors.append("steps 需要 1 到 \(maxSteps) 步") }
        let steps = draft.steps.enumerated().compactMap { index, raw -> RecipeStep? in
            let step = raw.step(at: index + 1, errors: &errors)
            if let match = step?.match {
                let hits = snapshot.filter(match.matches)
                if hits.count > 1 {
                    // Naming the hits lets the model tell them apart in one more turn.
                    let named = hits.prefix(5).map { "\($0.label) @\($0.path)" }.joined(separator: "、")
                    errors.append("第 \(index + 1) 步的条件命中 \(hits.count) 个元素（\(named)），需要更具体")
                }
                if hits.isEmpty && index == 0 { errors.append("第 1 步的条件在界面里找不到元素") }
            }
            return step
        }
        guard errors.isEmpty else { return .failure(RecipeErrors(errors)) }
        return .success(Recipe(app: app, name: draft.name, steps: steps, request: request, model: model))
    }

    private struct Draft: Decodable {
        let name: String
        let steps: [RawStep]
    }

    private struct RawStep: Decodable {
        let type: String
        var match: ElementMatch?
        var chord: String?
        var timeoutMs: Int?

        func step(at number: Int, errors: inout [String]) -> RecipeStep? {
            switch type {
            case "press", "waitFor":
                guard let match else {
                    errors.append("第 \(number) 步缺少 match")
                    return nil
                }
                guard type == "waitFor" else { return .press(match) }
                return .waitFor(match, timeoutMs: min(max(timeoutMs ?? 1500, 100), Recipe.maxWaitMs))
            case "keys":
                guard let chord = chord.flatMap(KeyNames.chord) else {
                    errors.append("第 \(number) 步的 chord 无法识别，应写成 cmd+shift+i 这样")
                    return nil
                }
                guard !KeyNames.isForbidden(chord) else {
                    errors.append("第 \(number) 步的 \(chord.displayName) 会退出、关闭或删除，不允许")
                    return nil
                }
                return .keys(chord)
            default:
                errors.append("第 \(number) 步的类型 \(type) 不支持，只能是 press、keys、waitFor")
                return nil
            }
        }
    }
}

struct RecipeErrors: Error, Equatable {
    let messages: [String]

    init(_ messages: [String]) {
        self.messages = messages
    }
}

/// What one step found or did, in a pre-check or a run.
enum StepOutcome: Equatable {
    case found(AXNode)
    case ambiguous([AXNode])
    /// Not on screen now; an earlier step may still reveal it.
    case notYet
    case missing
    /// A key chord in a pre-check: only sent when the recipe runs.
    case willSend
    case sent
    case failed(String)

    var isOK: Bool {
        switch self {
        case .found, .sent, .willSend, .notYet: return true
        default: return false
        }
    }

    /// For the model and for the user: one line per step.
    static func report(_ steps: [RecipeStep], _ outcomes: [StepOutcome], ran: Bool) -> String {
        let lines = zip(steps.indices, outcomes).map { index, outcome -> String in
            let head = "第 \(index + 1) 步 \(steps[index].summary)："
            switch outcome {
            case let .found(node): return head + (ran ? "已执行，作用于 " : "找到 ") + node.label
            case let .ambiguous(nodes):
                return head + "找到 \(nodes.count) 个匹配（" + nodes.prefix(4).map(\.label).joined(separator: "、") + "），需要更具体的条件"
            case .notYet: return head + "当前界面里没有，前面的步骤执行后可能出现"
            case .missing: return head + (ran ? "找不到元素，已停止" : "找不到元素")
            case .willSend: return head + "执行时发送"
            case .sent: return head + "已发送"
            case let .failed(reason): return head + reason
            }
        }
        return ([ran ? "试运行结果：" : "预检结果（未执行）："] + lines).joined(separator: "\n")
    }
}

/// Key names the model writes in `keys` steps, mapped to ANSI virtual key codes.
enum KeyNames {
    static func chord(_ text: String) -> KeyChord? {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = codes[key] else { return nil }
        let modifiers = parts.dropLast().reduce(into: KeyChord.Modifiers()) { result, name in
            switch name {
            case "cmd", "command", "⌘": result.insert(.command)
            case "shift", "⇧": result.insert(.shift)
            case "opt", "option", "alt", "⌥": result.insert(.option)
            case "ctrl", "control", "⌃": result.insert(.control)
            default: result.insert(.unknown)
            }
        }
        guard !modifiers.contains(.unknown) else { return nil }
        return KeyChord(keyCode: code, keyLabel: labels[key] ?? key.uppercased(), modifiers: modifiers.subtracting(.unknown))
    }

    /// Quits, closes, force-quits or deletes.
    static func isForbidden(_ chord: KeyChord) -> Bool {
        let command = chord.modifiers.contains(.command)
        switch chord.keyCode {
        case 12, 13, 51, 117: return command // Q, W, Delete, Forward Delete
        case 53: return command && chord.modifiers.contains(.option) // Esc: Force Quit
        default: return false
        }
    }

    private static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "`": 50, "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "esc": 53, "escape": 53, "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    private static let labels: [String: String] = [
        "return": "Return", "enter": "Return", "tab": "Tab", "space": "Space", "delete": "Delete",
        "backspace": "Delete", "esc": "Esc", "escape": "Esc", "forwarddelete": "⌦", "home": "Home", "end": "End",
        "pageup": "Page Up", "pagedown": "Page Down", "left": "←", "right": "→", "down": "↓", "up": "↑",
    ]
}

private extension KeyChord.Modifiers {
    /// Marks a modifier name the parser does not know; never stored.
    static let unknown = Self(rawValue: 1 << 7)
}
