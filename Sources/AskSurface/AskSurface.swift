import A2UICore
import A2UIJSON
import BasicCatalog
import Foundation
import JSONSchema

/// What the user is asked: one question and the elements to pick from.
public struct AskPanel: Equatable, Sendable {
    public let question: String
    public let options: [Option]

    /// An element named the way a recipe step names it.
    public struct Option: Equatable, Sendable {
        public let label: String
        public let role: String
        public let identifier: String?
        public let titleContains: [String]?
    }
}

/// The `ask_user` tool's panel: an A2UI 1.0 surface checked against a catalog of
/// three components. Only A2UI's core runs here; the app draws the panel itself.
public enum AskSurface {
    public static let catalogID = "https://vibe-remote.local/catalogs/ask/v1"
    static let maxComponents = 8
    static let maxText = 80

    /// Parses the tool call's arguments, `{"messages": [...]}`. `question` is the
    /// panel's text even when the panel is invalid, so the app can still ask it.
    @MainActor
    public static func parse(arguments: Data) -> (panel: AskPanel?, question: String?, problems: [String]) {
        let messages = ((try? JSONSerialization.jsonObject(with: arguments)) as? [String: Any])?["messages"] as? [Any]
        let components = (messages?.lazy.compactMap { ($0 as? [String: Any])?["updateComponents"] }.first as? [String: Any])?["components"] as? [[String: Any]] ?? []
        let byID = Dictionary(components.compactMap { component in (component["id"] as? String).map { ($0, component) } }) { first, _ in first }
        let rootChildren = (byID["root"]?["children"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap { byID[$0] } }
        let texts = rootChildren.filter { $0["component"] as? String == "Text" }.compactMap { $0["text"] as? String }
        let question = texts.isEmpty ? nil : texts.joined(separator: "\n")

        guard let messages else { return (nil, question, ["INVALID_SURFACE PARSE /messages：参数必须是 {\"messages\": [...]}"]) }
        let kinds = messages.map { (($0 as? [String: Any])?.keys).map { Set($0).subtracting(["version"]) } ?? [] }
        guard kinds == [["createSurface"], ["updateComponents"]] else {
            return (nil, question, ["INVALID_SURFACE UNSUPPORTED_MESSAGE /messages：只接受依次一条 createSurface 和一条 updateComponents"])
        }

        // Layout is only checked on a surface A2UI accepted, so one mistake is reported once.
        let a2ui = a2uiProblems(messages)
        let problems = (components.count > maxComponents ? ["INVALID_SURFACE TOO_MANY_COMPONENTS /components：最多 \(maxComponents) 个组件，现在 \(components.count) 个"] : [])
            + (a2ui.isEmpty ? layoutProblems(components) : a2ui)
        guard problems.isEmpty, let choice = rootChildren.first(where: { $0["component"] as? String == "ElementChoice" }) else {
            return (nil, question, problems)
        }
        // A2UI's strict check has already held these fields to the catalog's schema.
        let options = (choice["options"] as? [[String: Any]] ?? []).compactMap { option -> AskPanel.Option? in
            guard let label = option["label"] as? String, let match = option["match"] as? [String: Any], let role = match["role"] as? String else { return nil }
            return AskPanel.Option(label: label, role: role, identifier: match["identifier"] as? String, titleContains: match["titleContains"] as? [String])
        }
        return (AskPanel(question: question ?? "", options: options), question, [])
    }

    /// Runs the messages through A2UI's strict check. Errors reach the handler
    /// synchronously from `processMessages`, before it throws.
    @MainActor
    private static func a2uiProblems(_ messages: [Any]) -> [String] {
        let collector = ErrorCollector()
        let processor = MessageProcessor(catalogs: [catalog], actionHandler: collector, validationConfig: .strict)
        guard let data = try? JSONSerialization.data(withJSONObject: messages),
              let payload = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return ["INVALID_SURFACE PARSE /messages：不是有效的 JSON"] }
        let accepted = (try? processor.processMessages(payload)) != nil
        return accepted || !collector.problems.isEmpty ? collector.problems : ["INVALID_SURFACE PARSE /messages：A2UI 拒绝了这些消息"]
    }

    /// The root is a Column of Texts and exactly one ElementChoice, the shape the
    /// app draws. A2UI's catalog check cannot say where a component may sit.
    private static func layoutProblems(_ components: [[String: Any]]) -> [String] {
        guard let rootIndex = components.firstIndex(where: { $0["id"] as? String == "root" }),
              components[rootIndex]["component"] as? String == "Column"
        else { return ["INVALID_SURFACE BAD_LAYOUT /components：根组件（id 为 root）必须是 Column"] }
        var problems: [String] = []
        let kinds = (components[rootIndex]["children"] as? [Any] ?? []).map { child in
            components.first { $0["id"] as? String == child as? String }?["component"] as? String
        }
        if kinds.contains(where: { $0 != "Text" && $0 != "ElementChoice" }) {
            problems.append("INVALID_SURFACE BAD_LAYOUT /components/\(rootIndex)/children：Column 里只能放 Text 和 ElementChoice")
        }
        if kinds.filter({ $0 == "ElementChoice" }).count != 1 {
            problems.append("INVALID_SURFACE BAD_LAYOUT /components/\(rootIndex)/children：Column 里要有且只有一个 ElementChoice")
        }
        for (index, component) in components.enumerated() {
            if let text = component["text"] as? String, component["component"] as? String == "Text", text.count > maxText {
                problems.append("INVALID_SURFACE BAD_LAYOUT /components/\(index)/text：问题最多 \(maxText) 字")
            }
        }
        return problems
    }

    private final class ErrorCollector: ActionHandling, @unchecked Sendable {
        var problems: [String] = []

        func handle(action: ResolvedAction, from surfaceID: String) {}

        func handle(error: RendererError, from surfaceID: String) {
            switch error {
            case let .validationFailed(failure): problems.append("INVALID_SURFACE \(failure.code.rawValue) \(failure.path)：\(failure.message.trimmingCharacters(in: .whitespaces))")
            case let .generic(failure): problems.append("INVALID_SURFACE \(failure.code)：\(failure.message)")
            }
        }
    }

    /// Text and Column from the basic catalog, plus `ElementChoice`: elements on
    /// screen, named like recipe steps name them, for the remote's arrows to pick.
    static let catalog: Catalog<AnyComponentAPI> = {
        let basic: Set = ["Text", "Column"]
        let elementChoice = AnyComponentAPI(
            name: "ElementChoice",
            // `$ref`s go through A2UI's registry: the engine reads the referenced type's
            // name (Action, DataBinding) to decide how to resolve the property, and
            // silently ignores an `action` declared as a plain object.
            schema: try! Schema(rawSchema: JSONDecoder().decode(JSONValue.self, from: Data("""
            {
              "type": "object",
              "required": ["id", "options", "value", "action"],
              "properties": {
                "options": {
                  "type": "array", "minItems": 2, "maxItems": 6,
                  "items": {
                    "type": "object", "required": ["label", "match"], "additionalProperties": false,
                    "properties": {
                      "label": {"type": "string", "maxLength": \(maxText)},
                      "match": {
                        "type": "object", "required": ["role"], "additionalProperties": false,
                        "properties": {
                          "role": {"type": "string"},
                          "identifier": {"type": "string"},
                          "titleContains": {"type": "array", "items": {"type": "string"}, "minItems": 1}
                        }
                      }
                    }
                  }
                },
                "value": {"$ref": "\(A2UICommonSchema.v10URI(for: "DataBinding"))"},
                "action": {"$ref": "\(A2UICommonSchema.v10URI(for: "Action"))"}
              }
            }
            """.utf8)), context: A2UISchemaRegistry.makeContext())
        )
        return Catalog(
            id: catalogID,
            protocolVersion: .v10,
            components: V10BasicCatalog.components.filter { basic.contains($0.name) } + [elementChoice],
            // No functions: the panel needs none, and the basic catalog's pluralize
            // reads a resource bundle the app does not ship.
            functions: []
        )
    }()
}
