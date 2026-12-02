import Foundation

/// An OpenAI-compatible server: the local Magpie gateway or one the user entered.
struct ModelEndpoint: Equatable {
    let baseURL: URL
    var apiKey: String?
    let isMagpie: Bool

    /// Accepts a base with or without the trailing `/v1`.
    init?(base: String, apiKey: String?, isMagpie: Bool = false) {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"/v1$"#, with: "", options: .regularExpression)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else { return nil }
        baseURL = url
        self.apiKey = apiKey.flatMap { $0.isEmpty ? nil : $0 }
        self.isMagpie = isMagpie
    }
}

struct ModelInfo: Decodable, Equatable, Identifiable {
    let id: String
    var displayName: String?
    var toolCall: Bool?
    var supportedParameters: [String]?

    var name: String { displayName ?? id }

    /// Magpie says which models take tools; a server that does not say is trusted.
    var canCallTools: Bool { toolCall ?? supportedParameters.map { $0.contains("tools") } ?? true }
}

struct ChatMessage: Codable, Equatable {
    let role: String
    var content: String?
    var toolCalls: [ToolCall]?
    var toolCallId: String?
}

struct ToolCall: Codable, Equatable {
    let id: String
    var type = "function"
    let function: Function

    struct Function: Codable, Equatable {
        let name: String
        let arguments: String
    }
}

/// What one turn produced: the tool call, or text when the model chose to talk.
/// Providers that think first may drop a forced `tool_choice`, so text is normal.
enum ModelReply: Equatable {
    case call(ToolCall)
    case text(String)
}

enum ModelError: LocalizedError, Equatable {
    case unreachable(String)
    case unauthorized
    case http(Int, String)
    case noToolCall(String)

    var errorDescription: String? {
        switch self {
        case let .unreachable(reason): return "连不上模型服务：\(reason)"
        case .unauthorized: return "模型服务要求密钥（401），在模型设置里填写后再试"
        case let .http(code, body): return "模型服务返回 \(code)：\(body.prefix(200))"
        case let .noToolCall(body): return "模型没有返回内容：\(body.prefix(200))"
        }
    }
}

enum ModelProvider {
    /// The local Magpie gateway, from the address Magpie records while serving.
    static func magpie(configDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie")) -> ModelEndpoint? {
        struct Gateway: Decodable { let addr: String }
        guard let data = try? Data(contentsOf: configDirectory.appendingPathComponent("gateway.json")),
              let gateway = try? JSONDecoder().decode(Gateway.self, from: data)
        else { return nil }
        return ModelEndpoint(base: "http://\(gateway.addr)", apiKey: nil, isMagpie: true)
    }

    static func models(_ endpoint: ModelEndpoint) async throws -> [ModelInfo] {
        struct List: Decodable { let data: [ModelInfo] }
        let data = try await send(request(endpoint, path: "v1/models", timeout: 10))
        guard let list = try? decoder.decode(List.self, from: data) else {
            throw ModelError.http(200, String(decoding: data, as: UTF8.self))
        }
        return list.data.filter(\.canCallTools)
    }

    /// One chat completion asked to call `tool`; returns that call or the text answer.
    static func callTool(
        _ endpoint: ModelEndpoint,
        model: String,
        messages: [ChatMessage],
        tool: [String: Any]
    ) async throws -> ModelReply {
        struct Response: Decodable {
            struct Choice: Decodable { let message: ChatMessage }
            let choices: [Choice]
        }
        let name = ((tool["function"] as? [String: Any])?["name"] as? String) ?? ""
        let body: [String: Any] = [
            "model": model,
            "messages": try JSONSerialization.jsonObject(with: encoder.encode(messages)),
            "tools": [tool],
            "tool_choice": ["type": "function", "function": ["name": name]],
            // Reasoning models spend most of the budget thinking; 2000 left some with no answer.
            "max_tokens": 8000,
        ]
        var urlRequest = request(endpoint, path: "v1/chat/completions", timeout: 120)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(urlRequest)
        let message = (try? decoder.decode(Response.self, from: data))?.choices.first?.message
        if let call = message?.toolCalls?.first(where: { $0.function.name == name }) { return .call(call) }
        let text = (message?.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ModelError.noToolCall(String(decoding: data, as: UTF8.self)) }
        return .text(text)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static func request(_ endpoint: ModelEndpoint, path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        endpoint.apiKey.map { request.setValue("Bearer \($0)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// `URLSession`'s async methods need macOS 12; the app supports 11.
    private static func send(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error { return continuation.resume(throwing: ModelError.unreachable(error.localizedDescription)) }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let data = data ?? Data()
                switch code {
                case 200..<300: continuation.resume(returning: data)
                case 401, 403: continuation.resume(throwing: ModelError.unauthorized)
                default: continuation.resume(throwing: ModelError.http(code, String(decoding: data, as: UTF8.self)))
                }
            }.resume()
        }
    }
}
