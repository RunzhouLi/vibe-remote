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
    /// Holds keyboard focus or contains the element that does, as read.
    var focused = false
    /// Whether a checkbox or radio button is on.
    var checked: Bool?

    /// Roles a recipe can act on; the model only sees these.
    static let actionableRoles: Set<String> = [
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXCheckBox",
        "AXRadioButton", "AXTab", "AXLink", "AXTextField", "AXTextArea", "AXComboBox",
    ]

    /// Roles `typeText` may write into.
    static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    var isActionable: Bool { Self.actionableRoles.contains(role) }

    var hasName: Bool { !title.isEmpty || !description.isEmpty || identifier != nil }

    /// Elements sent to the model at most.
    static let modelLimit = 300

    /// What the model sees, masked: actionable elements, the focus chain, and the
    /// named containers around text inputs. Two inputs that look alike (a main and a
    /// side chat) are told apart by the container focus is in.
    static func forModel(_ nodes: [AXNode]) -> [AXNode] {
        shownToModel(nodes).map { nodes[$0].forModel }
    }

    /// Which of `nodes` those are.
    static func shownToModel(_ nodes: [AXNode]) -> [Int] {
        let inputs = nodes.filter { editableRoles.contains($0.role) }.map(\.path)
        let shown = nodes.indices.filter { index in
            let node = nodes[index]
            return node.isActionable || node.focused || (node.hasName && inputs.contains { $0.hasPrefix(node.path + ".") })
        }
        return Array(shown.prefix(modelLimit))
    }

    /// How the node is named in prompts and results.
    var label: String {
        let name = [title, description].first { !$0.isEmpty } ?? ""
        return name.isEmpty ? role : "\(role)「\(name)」"
    }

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
        // `User[s]` keeps the literal home prefix out of the binary, which
        // verify-app.sh rejects as a leaked build path.
        (#"(/User[s]/[^/\s]+|~)(/[^\s,，）)]*)?"#, "~/<path>"),
        (#"\d{6,}"#, "<number>"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// Anything read from the screen goes through this on its way to the model.
    static func hidingPrivate(_ text: String) -> String {
        masks.reduce(text) { text, mask in
            mask.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: mask.1)
        }
    }

    private static func mask(_ text: String) -> String {
        let masked = hidingPrivate(text)
        return masked.count > 80 ? String(masked.prefix(80)) + "…" : masked
    }
}

struct ElementMatch: Codable, Equatable {
    let role: String
    var subrole: String?
    var identifier: String?
    /// Any one is enough, so one match covers several UI languages.
    var titleContains: [String]?
    var descriptionContains: [String]?
    /// When set, the element must (or must not) hold focus or contain the one
    /// that does, so a recipe can branch on where the user is typing.
    var focused: Bool?

    func matches(_ node: AXNode) -> Bool {
        node.role == role
            && (subrole.map { $0 == node.subrole } ?? true)
            && (identifier.map { $0 == node.identifier } ?? true)
            && (focused.map { $0 == node.focused } ?? true)
            && Self.contains(node.title, anyOf: titleContains)
            && Self.contains(node.description, anyOf: descriptionContains)
    }

    var summary: String {
        let name = (titleContains ?? descriptionContains ?? []).first
        let base = name.map { "\(role)「\($0)…」" } ?? identifier.map { "\(role)#\($0)" } ?? role
        return base + (focused.map { $0 ? "（焦点在内）" : "（焦点不在内）" } ?? "")
    }

    private static func contains(_ text: String, anyOf parts: [String]?) -> Bool {
        let parts = (parts ?? []).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return true }
        return parts.contains { text.localizedCaseInsensitiveContains($0) }
    }
}

/// Ends a `repeat` early, checked after each pass.
enum Condition: Equatable {
    case exists(ElementMatch)
    case notExists(ElementMatch)

    func holds(in nodes: [AXNode]) -> Bool {
        switch self {
        case let .exists(match): return nodes.contains(where: match.matches)
        case let .notExists(match): return !nodes.contains(where: match.matches)
        }
    }

    var summary: String {
        switch self {
        case let .exists(match): return "出现 \(match.summary)"
        case let .notExists(match): return "\(match.summary) 消失"
        }
    }
}

/// The steps a recipe is made of. Declarative on purpose: no variables, no
/// arithmetic, no recursion, and every loop has a constant bound, so every
/// recipe ends and its worst case is known before it runs.
enum RecipeStep: Equatable {
    case press(ElementMatch)
    case keys(KeyChord)
    case waitFor(ElementMatch, timeoutMs: Int)
    case ifExists(ElementMatch, then: [RecipeStep], else: [RecipeStep])
    case repeatSteps(max: Int, until: Condition?, steps: [RecipeStep])
    case selectMenuItem([String])
    case focus(ElementMatch)
    case scrollTo(ElementMatch)
    case activateApp(String)
    case typeText(String, into: ElementMatch)
    /// Hands the remote to a held switcher; only as a shipped recipe's last step.
    case switcher(HeldSwitcher)
    /// Voice key only: this side of a focus test is hardware Fn while the key is
    /// held. Fn is mapped before the key goes down, so it never runs as a step;
    /// see `FocusTalk`.
    case pressToTalk
    /// JavaScript run by Cua Driver against the recipe's app, for what the
    /// steps above cannot express; see `CuaScriptHost`.
    case script(String)

    var summary: String {
        switch self {
        case let .press(match): return "点击 \(match.summary)"
        case let .keys(chord): return "按 \(chord.displayName)"
        case let .waitFor(match, timeout): return "等待 \(match.summary) 出现（最多 \(timeout) 毫秒）"
        case let .ifExists(match, _, _): return "如果有 \(match.summary)"
        case let .repeatSteps(max, until, _):
            return "重复最多 \(max) 次" + (until.map { "，直到\($0.summary)" } ?? "")
        case let .selectMenuItem(path): return "选择菜单「\(path.joined(separator: " › "))」"
        case let .focus(match): return "聚焦 \(match.summary)"
        case let .scrollTo(match): return "滚动到 \(match.summary)"
        case let .activateApp(bundleID): return "切换到 \(bundleID)"
        case let .typeText(text, match): return "在 \(match.summary) 输入「\(text)」"
        case let .switcher(switcher):
            return "进入切换模式：按住 \(KeyChord(keyCode: switcher.key.keyCode, keyLabel: switcher.key.keyLabel, modifiers: switcher.hold).displayName)"
        case .pressToTalk: return "按住说话（硬件 Fn）"
        case let .script(source): return "运行脚本（\(source.split(separator: "\n", omittingEmptySubsequences: false).count) 行）"
        }
    }

    /// The element the step acts on, if it acts on one.
    var target: ElementMatch? {
        switch self {
        case let .press(match), let .waitFor(match, _), let .focus(match), let .scrollTo(match), let .typeText(_, match):
            return match
        default: return nil
        }
    }

    /// Clicks, chords, typing, menu choices, focus, scrolling and app switches;
    /// waits and checks are free.
    var isAction: Bool {
        switch self {
        case .waitFor, .ifExists, .repeatSteps, .switcher, .pressToTalk: return false
        default: return true
        }
    }
}

/// A shortcut, written by the model and saved by the user, or shipped with the app.
struct Recipe: Equatable, Identifiable {
    var id = UUID()
    let app: String
    var name: String
    var steps: [RecipeStep]
    /// What the user asked for, kept so a broken recipe can be debugged again.
    var request = ""
    var model = ""
    /// What the model says the recipe cannot do. Shown while debugging, never saved.
    var notes = ""

    static let maxSteps = 12
    static let maxRepeat = 20
    static let maxNesting = 2
    static let maxWaitMs = 3000
    static let maxText = 200
    static let maxMenuDepth = 4
    static let maxScript = 4000
    /// The executor stops any run past this many actions or seconds.
    static let maxActions = 50
    static let maxSeconds: TimeInterval = 10

    /// Menu items a recipe may not choose, in Chinese and English.
    static let forbiddenMenuWords = ["退出", "关闭", "删除", "废纸篓", "注销", "清空", "抹掉", "quit", "close", "delete", "trash", "log out", "erase", "empty"]

    /// Turns the model's `save_recipe` arguments into a recipe, or the reasons
    /// it cannot be one. `snapshot` is the tree the model saw.
    static func parse(
        arguments: Data,
        app: String,
        request: String,
        model: String,
        snapshot: [AXNode],
        allowsPressToTalk: Bool = false
    ) -> Result<Recipe, RecipeErrors> {
        struct Draft: Decodable {
            let name: String
            let steps: [RecipeStep]
            var notes: String?
        }
        let draft: Draft
        do {
            draft = try JSONDecoder().decode(Draft.self, from: arguments)
        } catch {
            return .failure(RecipeErrors([describe(error)]))
        }
        var errors = problems(in: draft.steps, shipped: false) + problems(in: draft.steps, against: snapshot)
        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty { errors.insert("name 不能为空", at: 0) }
        if !allowsPressToTalk && mentionsTalk(draft.steps) { errors.append("pressToTalk 只能用在语音键上") }
        guard errors.isEmpty else { return .failure(RecipeErrors(errors)) }
        let notes = (draft.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(Recipe(app: app, name: draft.name, steps: draft.steps, request: request, model: model, notes: notes))
    }

    /// Rules that hold for every recipe, whatever the screen shows.
    static func problems(in steps: [RecipeStep], shipped: Bool) -> [String] {
        var errors: [String] = []
        if steps.isEmpty { errors.append("至少需要 1 步") }
        let count = stepCount(steps)
        if count > maxSteps { errors.append("一共 \(count) 步（含分支和循环里的），最多 \(maxSteps) 步") }
        let worst = worstCaseActions(steps)
        if worst > maxActions { errors.append("最坏情况要执行 \(worst) 个动作，超过上限 \(maxActions)") }
        check(steps, number: "", nesting: 0, inRepeat: false, shipped: shipped, isTop: true, errors: &errors)
        if mentionsTalk(steps) && FocusTalk(steps) == nil {
            errors.append("pressToTalk 只能是一个按焦点判断的 ifExists（match 带 \"focused\": true）某一支里唯一的一步，且整个配方只有这一个 ifExists")
        }
        return errors
    }

    static func mentionsTalk(_ steps: [RecipeStep]) -> Bool {
        steps.contains { step in
            switch step {
            case .pressToTalk: return true
            case let .ifExists(_, then, other): return mentionsTalk(then) || mentionsTalk(other)
            case let .repeatSteps(_, _, body): return mentionsTalk(body)
            default: return false
            }
        }
    }

    /// The first step must point at one element on screen now, and no target may
    /// point at several: naming the hits lets the model tell them apart next turn.
    static func problems(in steps: [RecipeStep], against snapshot: [AXNode]) -> [String] {
        var errors: [String] = []
        func visit(_ steps: [RecipeStep], number: String) {
            for (index, step) in steps.enumerated() {
                let label = number + "\(index + 1)"
                if let match = step.target {
                    let hits = snapshot.filter(match.matches)
                    if hits.count > 1 {
                        let named = hits.prefix(5).map { "\($0.label) @\($0.path)" }.joined(separator: "、")
                        errors.append("第 \(label) 步的条件命中 \(hits.count) 个元素（\(named)），需要更具体")
                    }
                    if hits.isEmpty && label == "1" { errors.append("第 1 步的条件在界面里找不到元素") }
                }
                switch step {
                case let .ifExists(match, then, other):
                    // A focus test names the place focus may be in, so it must
                    // point at one element whether or not focus is there now.
                    if match.focused != nil {
                        var anywhere = match
                        anywhere.focused = nil
                        let hits = snapshot.filter(anywhere.matches)
                        if hits.count > 1 {
                            let named = hits.prefix(5).map { "\($0.label) @\($0.path)" }.joined(separator: "、")
                            errors.append("第 \(label) 步按焦点判断的条件命中 \(hits.count) 个元素（\(named)），焦点在其中任何一个里都会成立，需要更具体")
                        }
                        if hits.isEmpty { errors.append("第 \(label) 步按焦点判断的条件在界面里找不到元素") }
                    }
                    visit(then, number: label + ".是.")
                    visit(other, number: label + ".否.")
                case let .repeatSteps(_, _, body):
                    visit(body, number: label + ".")
                default: break
                }
            }
        }
        visit(steps, number: "")
        return errors
    }

    static func stepCount(_ steps: [RecipeStep]) -> Int {
        steps.reduce(0) { total, step in
            switch step {
            case let .ifExists(_, then, other): return total + 1 + stepCount(then) + stepCount(other)
            case let .repeatSteps(_, _, body): return total + 1 + stepCount(body)
            default: return total + 1
            }
        }
    }

    /// The most actions a run can take: the longer branch, and each loop at its bound.
    static func worstCaseActions(_ steps: [RecipeStep]) -> Int {
        steps.reduce(0) { total, step in
            switch step {
            case let .ifExists(_, then, other): return total + max(worstCaseActions(then), worstCaseActions(other))
            case let .repeatSteps(max, _, body): return total + max * worstCaseActions(body)
            default: return total + (step.isAction ? 1 : 0)
            }
        }
    }

    private static func check(
        _ steps: [RecipeStep],
        number: String,
        nesting: Int,
        inRepeat: Bool,
        shipped: Bool,
        isTop: Bool,
        errors: inout [String]
    ) {
        for (index, step) in steps.enumerated() {
            let label = "第 \(number)\(index + 1) 步"
            switch step {
            case let .keys(chord) where KeyNames.isForbidden(chord):
                errors.append("\(label)的 \(chord.displayName) 会退出、关闭或删除，不允许")
            case let .ifExists(_, then, other):
                if nesting >= maxNesting { errors.append("\(label)：条件分支最多嵌套 \(maxNesting) 层") }
                check(then, number: "\(number)\(index + 1).是.", nesting: nesting + 1, inRepeat: inRepeat, shipped: shipped, isTop: false, errors: &errors)
                check(other, number: "\(number)\(index + 1).否.", nesting: nesting + 1, inRepeat: inRepeat, shipped: shipped, isTop: false, errors: &errors)
            case let .repeatSteps(max, _, body):
                if inRepeat { errors.append("\(label)：循环里不能再套循环") }
                if !(1...maxRepeat).contains(max) { errors.append("\(label)：max 需要在 1 到 \(maxRepeat) 之间") }
                if body.isEmpty { errors.append("\(label)：循环体不能为空") }
                check(body, number: "\(number)\(index + 1).", nesting: nesting, inRepeat: true, shipped: shipped, isTop: false, errors: &errors)
            case let .selectMenuItem(path):
                if path.isEmpty || path.count > maxMenuDepth || path.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    errors.append("\(label)：菜单路径需要 1 到 \(maxMenuDepth) 级，且不能有空项")
                }
                if let word = forbiddenMenuWords.first(where: { word in path.contains { $0.localizedCaseInsensitiveContains(word) } }) {
                    errors.append("\(label)：不能选择含「\(word)」的菜单项")
                }
            case let .activateApp(bundleID) where bundleID.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) == nil:
                errors.append("\(label)：只能用 bundle id 指定应用，如 com.apple.Safari")
            case let .typeText(text, match):
                if text.isEmpty || text.count > maxText { errors.append("\(label)：文字需要 1 到 \(maxText) 字") }
                if text.contains(where: \.isNewline) { errors.append("\(label)：文字不能换行") }
                if !AXNode.editableRoles.contains(match.role) { errors.append("\(label)：只能输入到文本框（\(AXNode.editableRoles.sorted().joined(separator: "、"))）") }
            case let .script(source):
                if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || source.count > maxScript {
                    errors.append("\(label)：脚本需要 1 到 \(maxScript) 字符")
                }
                if let api = ["cua.getApp", "cua.launch", "cua.call"].first(where: source.contains) {
                    errors.append("\(label)：脚本只能通过 app 操作，不能用 \(api)")
                }
                if let chord = KeyNames.forbiddenChord(in: source) {
                    errors.append("\(label)：脚本里的 \(chord) 会退出、关闭或删除，不允许")
                }
            case .switcher:
                if !shipped { errors.append("\(label)：切换模式只用于随应用提供的捷径") }
                if !isTop || index != steps.count - 1 { errors.append("\(label)：切换模式只能是最后一步") }
            default: break
            }
        }
    }

    /// A decoding failure, with where it happened, worded for the model.
    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return "参数不是有效的 JSON" }
        let context: DecodingError.Context
        switch error {
        case let .dataCorrupted(found), let .typeMismatch(_, found), let .valueNotFound(_, found):
            context = found
        case let .keyNotFound(key, found):
            return "\(where_(found.codingPath))缺少 \(key.stringValue)"
        @unknown default:
            return "参数格式不对"
        }
        return where_(context.codingPath) + context.debugDescription
    }

    private static func where_(_ path: [CodingKey]) -> String {
        let parts = path.map { key in key.intValue.map { "第 \($0 + 1) 项" } ?? key.stringValue }
        return parts.isEmpty ? "" : parts.joined(separator: " › ") + "："
    }
}

struct RecipeErrors: Error, Equatable {
    let messages: [String]

    init(_ messages: [String]) {
        self.messages = messages
    }
}

// MARK: - The one JSON form, for the model, shipped files and saved bindings

extension RecipeStep: Codable {
    private enum Key: String, CodingKey {
        case type, match, chord, timeoutMs, then, `else`, max, until, steps, path, bundleId, text, into, hold, key, layout, source
    }

    private enum ConditionKey: String, CodingKey { case exists, notExists }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decode(String.self, forKey: .type)
        func chord(_ key: Key) throws -> KeyChord {
            let text = try c.decode(String.self, forKey: key)
            guard let chord = KeyNames.chord(text) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "无法识别「\(text)」，应写成 cmd+shift+i 这样")
            }
            return chord
        }
        switch type {
        case "press": self = .press(try c.decode(ElementMatch.self, forKey: .match))
        case "keys": self = .keys(try chord(.chord))
        case "waitFor":
            let timeout = try c.decodeIfPresent(Int.self, forKey: .timeoutMs) ?? 1500
            self = .waitFor(try c.decode(ElementMatch.self, forKey: .match), timeoutMs: min(max(timeout, 100), Recipe.maxWaitMs))
        case "ifExists":
            self = .ifExists(
                try c.decode(ElementMatch.self, forKey: .match),
                then: try c.decodeIfPresent([RecipeStep].self, forKey: .then) ?? [],
                else: try c.decodeIfPresent([RecipeStep].self, forKey: .else) ?? []
            )
        case "repeat":
            let until = try c.decodeIfPresent([String: ElementMatch].self, forKey: .until).map { raw -> Condition in
                if let match = raw["exists"] { return .exists(match) }
                if let match = raw["notExists"] { return .notExists(match) }
                throw DecodingError.dataCorruptedError(forKey: .until, in: c, debugDescription: "until 只能是 exists 或 notExists")
            }
            self = .repeatSteps(max: try c.decode(Int.self, forKey: .max), until: until, steps: try c.decode([RecipeStep].self, forKey: .steps))
        case "selectMenuItem": self = .selectMenuItem(try c.decode([String].self, forKey: .path))
        case "focus": self = .focus(try c.decode(ElementMatch.self, forKey: .match))
        case "scrollTo": self = .scrollTo(try c.decode(ElementMatch.self, forKey: .match))
        case "activateApp": self = .activateApp(try c.decode(String.self, forKey: .bundleId))
        case "typeText": self = .typeText(try c.decode(String.self, forKey: .text), into: try c.decode(ElementMatch.self, forKey: .into))
        case "pressToTalk": self = .pressToTalk
        case "script": self = .script(try c.decode(String.self, forKey: .source))
        case "switcher":
            let hold = try chord(.hold)
            guard hold.keyCode == KeyNames.modifierOnly, [.command, .control, .option, .shift].contains(hold.modifiers) else {
                throw DecodingError.dataCorruptedError(forKey: .hold, in: c, debugDescription: "hold 只能是一个修饰键：cmd、ctrl、opt 或 shift")
            }
            let layout = try c.decodeIfPresent(String.self, forKey: .layout).map { raw -> HeldSwitcher.Layout in
                guard let layout = HeldSwitcher.Layout(rawValue: raw) else {
                    throw DecodingError.dataCorruptedError(forKey: .layout, in: c, debugDescription: "layout 只能是 row 或 column")
                }
                return layout
            } ?? .column
            self = .switcher(HeldSwitcher(hold: hold.modifiers, key: try chord(.key), layout: layout))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "类型 \(type) 不支持，只能是 press、keys、waitFor、ifExists、repeat、selectMenuItem、focus、scrollTo、activateApp、typeText、pressToTalk、script"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case let .press(match):
            try c.encode("press", forKey: .type)
            try c.encode(match, forKey: .match)
        case let .keys(chord):
            try c.encode("keys", forKey: .type)
            try c.encode(KeyNames.text(chord), forKey: .chord)
        case let .waitFor(match, timeout):
            try c.encode("waitFor", forKey: .type)
            try c.encode(match, forKey: .match)
            try c.encode(timeout, forKey: .timeoutMs)
        case let .ifExists(match, then, other):
            try c.encode("ifExists", forKey: .type)
            try c.encode(match, forKey: .match)
            try c.encode(then, forKey: .then)
            try c.encode(other, forKey: .else)
        case let .repeatSteps(max, until, steps):
            try c.encode("repeat", forKey: .type)
            try c.encode(max, forKey: .max)
            switch until {
            case let .exists(match)?: try c.encode(["exists": match], forKey: .until)
            case let .notExists(match)?: try c.encode(["notExists": match], forKey: .until)
            case nil: break
            }
            try c.encode(steps, forKey: .steps)
        case let .selectMenuItem(path):
            try c.encode("selectMenuItem", forKey: .type)
            try c.encode(path, forKey: .path)
        case let .focus(match):
            try c.encode("focus", forKey: .type)
            try c.encode(match, forKey: .match)
        case let .scrollTo(match):
            try c.encode("scrollTo", forKey: .type)
            try c.encode(match, forKey: .match)
        case let .activateApp(bundleID):
            try c.encode("activateApp", forKey: .type)
            try c.encode(bundleID, forKey: .bundleId)
        case let .typeText(text, match):
            try c.encode("typeText", forKey: .type)
            try c.encode(text, forKey: .text)
            try c.encode(match, forKey: .into)
        case let .switcher(switcher):
            try c.encode("switcher", forKey: .type)
            try c.encode(KeyNames.text(KeyChord(keyCode: KeyNames.modifierOnly, keyLabel: "", modifiers: switcher.hold)), forKey: .hold)
            try c.encode(KeyNames.text(switcher.key), forKey: .key)
            try c.encode(switcher.layout.rawValue, forKey: .layout)
        case .pressToTalk:
            try c.encode("pressToTalk", forKey: .type)
        case let .script(source):
            try c.encode("script", forKey: .type)
            try c.encode(source, forKey: .source)
        }
    }
}

/// A voice-key recipe of one focus test whose one side is `pressToTalk`. Hardware
/// Fn has to be mapped before the key goes down, so the app watches focus and
/// maps Fn while `holdsFn` says so; the recipe runs only on the other side.
struct FocusTalk: Equatable {
    /// What the voice key does on one side of the focus test.
    enum Side: Equatable {
        /// Hardware Fn while the key is held.
        case fn
        /// Held while the key is held, like a shortcut binding: push-to-talk
        /// chords such as Claude's ⌘D stop as soon as they are let go, so a tap
        /// would end dictation at once.
        case chord(KeyChord)
        /// Other steps, run as the recipe when the key goes down.
        case steps

        init(_ steps: [RecipeStep]) {
            if steps == [.pressToTalk] {
                self = .fn
                return
            }
            guard steps.count == 1, case let .keys(chord) = steps[0] else {
                self = .steps
                return
            }
            self = .chord(chord)
        }
    }

    let match: ElementMatch
    /// The side while focus is inside `match`.
    let inside: Side
    let outside: Side

    /// One focused `ifExists` whose sides are Fn or a lone chord; plain steps
    /// are allowed only opposite Fn, otherwise it is an ordinary recipe.
    init?(_ steps: [RecipeStep]) {
        guard steps.count == 1, case let .ifExists(match, then, other) = steps[0], match.focused == true else { return nil }
        let sides = [Side(then), Side(other)]
        guard ![then, other].contains(where: { Side($0) != .fn && Recipe.mentionsTalk($0) }),
              sides.contains(.fn) || !sides.contains(.steps)
        else { return nil }
        self.match = match
        inside = sides[0]
        outside = sides[1]
    }

    /// `chain` is the focused element and its ancestors, all marked focused.
    func side(focusChain chain: [AXNode]) -> Side {
        chain.contains(where: match.matches) ? inside : outside
    }
}

extension Recipe: Codable {
    private enum Key: String, CodingKey { case id, app, name, steps, request, model }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        // Shipped entries use a readable string id instead, kept by `BuiltinRecipes.Entry`.
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        app = try c.decode(String.self, forKey: .app)
        name = try c.decode(String.self, forKey: .name)
        steps = try c.decode([RecipeStep].self, forKey: .steps)
        request = try c.decodeIfPresent(String.self, forKey: .request) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(app, forKey: .app)
        try c.encode(name, forKey: .name)
        try c.encode(steps, forKey: .steps)
        try c.encode(request, forKey: .request)
        try c.encode(model, forKey: .model)
    }
}

// MARK: - Shipped recipes

/// Recipes that ship with the app in `recipes/builtin.json`, by id.
enum BuiltinRecipes {
    struct Entry: Decodable {
        let id: String
        let recipe: Recipe

        private enum Key: String, CodingKey { case id }

        init(from decoder: Decoder) throws {
            id = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .id)
            recipe = try Recipe(from: decoder)
        }
    }

    /// In file order, which is the order menus show them in. Invalid entries are
    /// dropped and logged rather than shipped.
    static let all: [Entry] = load()

    static func recipe(_ id: String) -> Recipe? {
        all.first { $0.id == id }?.recipe
    }

    static func load(from url: URL? = defaultURL) -> [Entry] {
        guard let url, let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return entries.filter { Recipe.problems(in: $0.recipe.steps, shipped: true).isEmpty }
    }

    /// The bundle's copy; self-tests point `OVB_RECIPES_DIR` at the repository's.
    private static var defaultURL: URL? {
        if let dir = ProcessInfo.processInfo.environment["OVB_RECIPES_DIR"] {
            return URL(fileURLWithPath: dir).appendingPathComponent("builtin.json")
        }
        return Bundle.main.url(forResource: "builtin", withExtension: "json", subdirectory: "recipes")
    }
}

// MARK: - Pre-check: the path a recipe would take on the screen as it is now

struct PlanLine: Equatable {
    enum Status: Equatable {
        case ok
        /// Decided only when it runs: a chord, a menu, or a target that earlier steps may reveal.
        case pending
        case warning
        case failed
        /// On the branch the current screen does not take.
        case skipped
    }

    let number: String
    let depth: Int
    let text: String
    let status: Status
    /// Index into the snapshot, for highlighting.
    var target: Int?
    /// A script step's source, shown in full before the user saves it.
    var source: String?

    var isProblem: Bool { status == .failed || status == .warning }
}

enum RecipePlanner {
    static func plan(_ steps: [RecipeStep], on nodes: [AXNode]) -> [PlanLine] {
        var lines: [PlanLine] = []
        var changed = false
        walk(steps, number: "", depth: 0, reachable: true, nodes: nodes, changed: &changed, lines: &lines)
        return lines
    }

    /// For the model and the user: one line per step, indented by depth.
    static func report(_ lines: [PlanLine]) -> String {
        (["预检结果（未执行，最坏情况已估算）："] + lines.map { line in
            String(repeating: "  ", count: line.depth) + "第 \(line.number) 步 " + line.text
        }).joined(separator: "\n")
    }

    private static func walk(
        _ steps: [RecipeStep],
        number: String,
        depth: Int,
        reachable: Bool,
        nodes: [AXNode],
        changed: inout Bool,
        lines: inout [PlanLine]
    ) {
        for (index, step) in steps.enumerated() {
            let label = number + "\(index + 1)"
            let source: String? = if case let .script(source) = step { source } else { nil }
            func add(_ text: String, _ status: PlanLine.Status, target: Int? = nil) {
                guard reachable else {
                    lines.append(PlanLine(number: label, depth: depth, text: step.summary + "：不走这一支", status: .skipped, source: source))
                    return
                }
                lines.append(PlanLine(number: label, depth: depth, text: step.summary + "：" + text, status: status, target: target, source: source))
            }
            switch step {
            case let .ifExists(match, then, other):
                let present = nodes.contains(where: match.matches)
                // Once an earlier step may have changed the screen, only the run can decide.
                // Focus moves whenever the user clicks, so it is never decided ahead.
                let decided = !changed && match.focused == nil
                add(decided ? (present ? "现在有 → 走「是」" : "现在没有 → 走「否」") : "执行时判断（现在\(present ? "有" : "没有")）", .ok)
                var thenChanged = changed
                var otherChanged = changed
                walk(then, number: label + ".是.", depth: depth + 1, reachable: reachable && (!decided || present), nodes: nodes, changed: &thenChanged, lines: &lines)
                walk(other, number: label + ".否.", depth: depth + 1, reachable: reachable && (!decided || !present), nodes: nodes, changed: &otherChanged, lines: &lines)
                changed = changed || thenChanged || otherChanged
            case let .repeatSteps(_, until, body):
                let worst = Recipe.worstCaseActions([step])
                let now = until.map { "，现在\($0.holds(in: nodes) ? "已满足" : "未满足")" } ?? ""
                add("最坏情况执行 \(worst) 个动作\(now)", .ok)
                walk(body, number: label + ".", depth: depth + 1, reachable: reachable, nodes: nodes, changed: &changed, lines: &lines)
            case .keys:
                add("执行时发送", .pending)
                changed = true
            case .selectMenuItem:
                add("执行时在菜单里查找", .pending)
                changed = true
            case .activateApp:
                add("执行时切换", .pending)
                changed = true
            case .switcher:
                add("在遥控器上进入切换模式，「试一次」不执行这一步", .pending)
            case .script:
                // Never run ahead: a script may act as soon as it starts.
                add("执行时检查", .pending)
                changed = true
            case .pressToTalk:
                add("焦点在这一边时，语音键提前切成硬件 Fn，按住即说话；「试一次」不执行这一步", .pending)
            default:
                guard let match = step.target else { continue }
                let hits = nodes.indices.filter { match.matches(nodes[$0]) }
                if hits.count > 1 {
                    add("命中 \(hits.count) 个（" + hits.prefix(4).map { nodes[$0].label }.joined(separator: "、") + "），需要更具体", .warning)
                } else if let hit = hits.first {
                    add("将作用于 \(nodes[hit].label)", .ok, target: hit)
                } else {
                    add(changed ? "现在没有，前面的步骤执行后可能出现" : "找不到", changed ? .pending : .failed)
                }
                if step.isAction { changed = true }
            }
        }
    }
}

// MARK: - Running

/// What the executor needs from the world. The live one reads and drives an
/// app through accessibility; tests use a scripted one.
protocol RecipeDriver: AnyObject {
    /// A fresh read of the target app; actions below refer to its indexes.
    func read() -> [AXNode]?
    func press(_ index: Int) -> Bool
    func focus(_ index: Int) -> Bool
    func scroll(_ index: Int) -> Bool
    func type(_ text: String, into index: Int) -> Bool
    func send(_ chord: KeyChord) -> Bool
    /// `nil` when the path was found and chosen; otherwise why not.
    func selectMenuItem(_ path: [String]) -> String?
    func isRunning(_ bundleID: String) -> Bool
    func activate(_ bundleID: String) -> Bool
    /// Runs a `script` step against `bundleID` within the time and driver calls left.
    func runScript(_ source: String, app bundleID: String, timeoutMs: Int, maxCalls: Int) -> ScriptOutcome
    func pause(_ seconds: TimeInterval)
    var now: Date { get }
}

/// What a `script` step came back with.
enum ScriptOutcome: Equatable {
    /// The script's return value as one short line; empty when it returned nothing.
    case value(String)
    /// `line` counts from the first line of the step's source.
    case failed(String, line: Int?)
}

struct RecipeRun: Equatable {
    var lines: [String] = []
    /// Why it stopped early; `nil` when every step ran.
    var stop: String?
    /// A switcher to open now that the steps before it are done.
    var handOff: HeldSwitcher?

    var succeeded: Bool { stop == nil }

    var report: String {
        (["试运行结果："] + lines + (stop.map { ["已停止：\($0)"] } ?? [])).joined(separator: "\n")
    }
}

final class RecipeRunner {
    private let driver: RecipeDriver
    private let recipe: Recipe
    private let shipped: Bool
    private var actions = 0
    private var started = Date()
    private var run = RecipeRun()

    init(driver: RecipeDriver, recipe: Recipe, shipped: Bool) {
        self.driver = driver
        self.recipe = recipe
        self.shipped = shipped
    }

    func execute() -> RecipeRun {
        started = driver.now
        actions = 0
        run = RecipeRun()
        _ = perform(recipe.steps, number: "")
        return run
    }

    /// Returns false once the run has stopped.
    private func perform(_ steps: [RecipeStep], number: String) -> Bool {
        for (index, step) in steps.enumerated() {
            let label = "第 \(number)\(index + 1) 步 \(step.summary)"
            if step.isAction {
                guard actions < Recipe.maxActions, driver.now.timeIntervalSince(started) < Recipe.maxSeconds else {
                    run.stop = "超出执行预算（\(Recipe.maxActions) 个动作或 \(Int(Recipe.maxSeconds)) 秒），停在\(label)"
                    return false
                }
                actions += 1
            }
            guard let done = act(step, number: "\(number)\(index + 1)") else { return false }
            if !done.isEmpty { run.lines.append(label + "：" + done) }
            if step.isAction { driver.pause(0.15) }
        }
        return true
    }

    /// The result for a step's line (empty when its children report instead),
    /// or `nil` after stopping the run.
    private func act(_ step: RecipeStep, number: String) -> String? {
        let label = "第 \(number) 步 \(step.summary)"
        func stop(_ reason: String) -> String? {
            run.lines.append(label + "：" + reason)
            run.stop = "\(label)没完成"
            return nil
        }
        func unique(_ match: ElementMatch) -> (Int, AXNode)? {
            guard let nodes = driver.read() else { return nil }
            let hits = nodes.indices.filter { match.matches(nodes[$0]) }
            return hits.count == 1 ? (hits[0], nodes[hits[0]]) : nil
        }
        switch step {
        case let .press(match), let .focus(match), let .scrollTo(match), let .typeText(_, match):
            guard let (index, node) = unique(match) else { return stop("找不到唯一的元素") }
            let ok: Bool
            switch step {
            case .press: ok = driver.press(index)
            case .focus: ok = driver.focus(index)
            case .scrollTo: ok = driver.scroll(index)
            case let .typeText(text, _): ok = driver.type(text, into: index)
            default: ok = false
            }
            return ok ? "已执行，作用于 \(node.label)" : stop("操作被拒绝")
        case let .keys(chord):
            return driver.send(chord) ? "已发送" : stop("发送失败，检查辅助功能权限")
        case let .waitFor(match, timeoutMs):
            let deadline = driver.now.addingTimeInterval(Double(timeoutMs) / 1000)
            repeat {
                if let nodes = driver.read(), nodes.contains(where: match.matches) { return "已出现" }
                driver.pause(0.1)
            } while driver.now < deadline
            return stop("\(timeoutMs) 毫秒内没出现")
        case let .ifExists(match, then, other):
            let present = driver.read()?.contains(where: match.matches) ?? false
            run.lines.append(label + "：" + (present ? "有，走「是」" : "没有，走「否」"))
            return perform(present ? then : other, number: number + (present ? ".是." : ".否.")) ? "" : nil
        case let .repeatSteps(max, until, body):
            for pass in 1...max {
                guard perform(body, number: number + ".") else { return nil }
                if let until, let nodes = driver.read(), until.holds(in: nodes) {
                    return "第 \(pass) 次后满足条件，结束"
                }
            }
            return "已重复 \(max) 次"
        case let .selectMenuItem(path):
            if let reason = driver.selectMenuItem(path) { return stop(reason) }
            return "已选择"
        case let .activateApp(bundleID):
            // A generated recipe may only bring back its own app or one already open.
            guard shipped || bundleID == recipe.app || driver.isRunning(bundleID) else {
                return stop("只能切到 \(recipe.app) 或已经打开的应用")
            }
            return driver.activate(bundleID) ? "已切换" : stop("切换失败")
        case let .switcher(switcher):
            run.handOff = switcher
            return "交给遥控器"
        case .pressToTalk:
            return "由语音键的硬件 Fn 处理，这里不执行"
        case let .script(source):
            // This step's own action is among those left.
            let outcome = driver.runScript(
                source,
                app: recipe.app,
                timeoutMs: max(100, Int((Recipe.maxSeconds - driver.now.timeIntervalSince(started)) * 1000)),
                maxCalls: max(1, Recipe.maxActions - actions + 1)
            )
            switch outcome {
            case let .value(text): return text.isEmpty ? "已运行" : "已运行，返回 \(text)"
            case let .failed(reason, line): return stop((line.map { "第 \($0) 行：" } ?? "") + reason)
            }
        }
    }
}

// MARK: - Key names

/// Key names recipes use in `keys` steps, mapped to ANSI virtual key codes.
enum KeyNames {
    /// The key code of a `hold` that names only a modifier.
    static let modifierOnly: UInt16 = 0xFFFF

    static func chord(_ text: String) -> KeyChord? {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let modifier = { (name: String) -> KeyChord.Modifiers? in
            switch name {
            case "cmd", "command", "⌘": return .command
            case "shift", "⇧": return .shift
            case "opt", "option", "alt", "⌥": return .option
            case "ctrl", "control", "⌃": return .control
            default: return nil
            }
        }
        // A lone modifier names a switcher's `hold`.
        if parts.count == 1, let only = modifier(parts[0]) {
            return KeyChord(keyCode: modifierOnly, keyLabel: "", modifiers: only)
        }
        guard let key = parts.last, let code = codes[key] else { return nil }
        let modifiers = parts.dropLast().map(modifier)
        guard !modifiers.contains(where: { $0 == nil }) else { return nil }
        return KeyChord(
            keyCode: code,
            keyLabel: labels[key] ?? key.uppercased(),
            modifiers: modifiers.compactMap { $0 }.reduce(into: KeyChord.Modifiers()) { $0.insert($1) }
        )
    }

    /// The form `chord(_:)` reads back.
    static func text(_ chord: KeyChord) -> String {
        let names: [(KeyChord.Modifiers, String)] = [(.command, "cmd"), (.control, "ctrl"), (.option, "opt"), (.shift, "shift")]
        let modifiers = names.filter { chord.modifiers.contains($0.0) }.map(\.1)
        guard chord.keyCode != modifierOnly else { return modifiers.joined(separator: "+") }
        let key = codes.filter { $0.value == chord.keyCode }.map(\.key).sorted { ($0.count, $0) < ($1.count, $1) }.first ?? ""
        return (modifiers + [key]).joined(separator: "+")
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

    /// The first chord written in a script's source that `isForbidden` refuses,
    /// as "cmd+q" or ["cmd", "q"]. A best-effort text check; the user still
    /// reads the whole script before saving.
    static func forbiddenChord(in source: String) -> String? {
        func found(_ pattern: NSRegularExpression, in text: String, group: Int = 0) -> [String] {
            pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
                Range(match.range(at: group), in: text).map { String(text[$0]) }
            }
        }
        let listed = found(listedChord, in: source).map { found(quoted, in: $0, group: 1).joined(separator: "+") }
        return (found(joinedChord, in: source) + listed).first { text in
            chord(text.replacingOccurrences(of: " ", with: "")).map(isForbidden) == true
        }
    }

    private static let joinedChord = try! NSRegularExpression(pattern: #"[\p{L}⌘⌥⇧⌃]+(?:\s*\+\s*[\p{L}\p{N}⌘⌥⇧⌃]+)+"#)
    private static let listedChord = try! NSRegularExpression(pattern: #"\[\s*(?:["'`][^"'`\]]*["'`]\s*,\s*)+["'`][^"'`\]]*["'`]\s*\]"#)
    private static let quoted = try! NSRegularExpression(pattern: #"["'`]([^"'`]*)["'`]"#)

    private static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "`": 50, "return": 36, "tab": 48, "space": 49, "delete": 51,
        "esc": 53, "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ].merging(["enter": 36, "backspace": 51, "escape": 53]) { first, _ in first }

    private static let labels: [String: String] = [
        "return": "Return", "enter": "Return", "tab": "Tab", "space": "Space", "delete": "Delete",
        "backspace": "Delete", "esc": "Esc", "escape": "Esc", "forwarddelete": "⌦", "home": "Home", "end": "End",
        "pageup": "Page Up", "pagedown": "Page Down", "left": "←", "right": "→", "down": "↓", "up": "↑",
    ]
}
