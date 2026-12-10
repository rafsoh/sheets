import Foundation

enum CloudAIError: LocalizedError {
    case missingKey(AIEngine)
    case invalidKey(AIEngine)
    case rateLimited(AIEngine)
    case modelNotFound(AIEngine, String)
    case declined(AIEngine)
    case provider(AIEngine, String)
    case offline
    case unreadable(AIEngine)

    var errorDescription: String? {
        switch self {
        case .missingKey(let engine):
            "Add your \(engine.title) API key in Settings to describe sheets with AI."
        case .invalidKey(let engine):
            "\(engine.title) didn’t accept your API key. Check it in Settings."
        case .rateLimited(let engine):
            "\(engine.title) says you’ve hit a rate or spending limit. Try again later, or check your account."
        case .modelNotFound(let engine, let model):
            "\(engine.title) couldn’t find the model “\(model)”. Check the model name in Settings."
        case .declined(let engine):
            "\(engine.title) declined this prompt. Try describing the sheet differently."
        case .provider(let engine, let message):
            "\(engine.title): \(message)"
        case .offline:
            "You’re offline. Connect to the internet, or switch to On-device in Settings."
        case .unreadable(let engine):
            "\(engine.title) sent back a sheet that Sheets couldn’t read. Try again."
        }
    }
}

/// Generates a sheet with a cloud provider, calling its HTTPS API directly from the device with the person's own key.
enum CloudSheetGenerator {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    static func generate(prompt: String, instructions: String, engine: AIEngine, apiKey: String) async throws -> SheetDraft {
        let request = try makeRequest(prompt: prompt, instructions: instructions, engine: engine, apiKey: apiKey)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code) {
            throw CloudAIError.offline
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw httpError(status: status, data: data, engine: engine)
        }

        let text = try responseText(from: data, engine: engine)
        guard let json = text.data(using: .utf8),
              let sheet = try? JSONDecoder().decode(CloudSheet.self, from: json)
        else { throw CloudAIError.unreadable(engine) }
        return SheetDraft(
            title: sheet.title,
            headers: sheet.headers,
            formats: sheet.formats,
            rows: sheet.rows
        )
    }

    /// Makes one small real request, so a wrong key or model name shows up in Settings instead of on a blank sheet.
    static func test(engine: AIEngine, apiKey: String) async throws {
        _ = try await generate(
            prompt: "A grocery list with item and price",
            instructions: SheetGenerator.instructions,
            engine: engine,
            apiKey: apiKey
        )
    }

    // MARK: - Requests

    private static func makeRequest(prompt: String, instructions: String, engine: AIEngine, apiKey: String) throws -> URLRequest {
        let model = engine.model
        var request: URLRequest
        var body: [String: Any]

        switch engine {
        case .onDevice:
            preconditionFailure("The on-device engine doesn't make network requests")

        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": model,
                "max_tokens": 4096,
                "system": instructions,
                "messages": [["role": "user", "content": prompt]],
                "output_config": [
                    "effort": "low",
                    "format": ["type": "json_schema", "schema": schema(strict: true)],
                ],
            ]

        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body = [
                "model": model,
                "messages": [
                    ["role": "developer", "content": instructions],
                    ["role": "user", "content": prompt],
                ],
                "response_format": [
                    "type": "json_schema",
                    "json_schema": ["name": "sheet", "strict": true, "schema": schema(strict: true)],
                ],
            ]
            // Older or non-reasoning models reject this, so only send it to the default model.
            if engine.usesDefaultModel {
                body["reasoning_effort"] = "low"
            }

        case .gemini:
            let path = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
            request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(path):generateContent")!)
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            body = [
                "systemInstruction": ["parts": [["text": instructions]]],
                "contents": [["role": "user", "parts": [["text": prompt]]]],
                "generationConfig": [
                    "responseMimeType": "application/json",
                    "responseJsonSchema": schema(strict: false),
                ],
            ]
        }

        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The same shape the on-device model fills in. Counts are left to the instructions and clamped when read,
    /// because not every provider's strict mode accepts length limits.
    private static func schema(strict: Bool) -> [String: Any] {
        var object: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string", "description": "Short 2–4 word sheet title, or empty if the prompt is too vague"],
                "headers": ["type": "array", "items": ["type": "string"], "description": "2 to 5 concise column headers"],
                "formats": [
                    "type": "array",
                    "items": ["type": "string", "enum": ["text", "number", "currency", "percent", "date"]],
                    "description": "Format for each column in order",
                ],
                "rows": [
                    "type": "array",
                    "items": ["type": "array", "items": ["type": "string"]],
                    "description": "3 to 12 rows; each row lists brief cell values matching the headers in order",
                ],
            ],
            "required": ["title", "headers", "formats", "rows"],
        ]
        if strict {
            object["additionalProperties"] = false
        }
        return object
    }

    // MARK: - Responses

    private static func responseText(from data: Data, engine: AIEngine) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudAIError.unreadable(engine)
        }
        switch engine {
        case .onDevice:
            break

        case .anthropic:
            if root["stop_reason"] as? String == "refusal" { throw CloudAIError.declined(engine) }
            let blocks = root["content"] as? [[String: Any]] ?? []
            let text = blocks
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            if !text.isEmpty { return text }

        case .openAI:
            let message = (root["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
            if let refusal = message?["refusal"] as? String, !refusal.isEmpty { throw CloudAIError.declined(engine) }
            if let text = message?["content"] as? String, !text.isEmpty { return text }

        case .gemini:
            let candidate = (root["candidates"] as? [[String: Any]])?.first
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
            if candidate == nil || candidate?["finishReason"] as? String == "SAFETY" { throw CloudAIError.declined(engine) }
        }
        throw CloudAIError.unreadable(engine)
    }

    private static func httpError(status: Int, data: Data, engine: AIEngine) -> CloudAIError {
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = (root?["error"] as? [String: Any])?["message"] as? String
        switch status {
        case 401, 403:
            return .invalidKey(engine)
        case 404:
            return .modelNotFound(engine, engine.model)
        case 429:
            return .rateLimited(engine)
        case 400 where message?.localizedCaseInsensitiveContains("API key") == true:
            // Gemini answers a bad key with 400 rather than 401.
            return .invalidKey(engine)
        default:
            return .provider(engine, message ?? "The request failed (HTTP \(status)).")
        }
    }
}

private struct CloudSheet: Decodable {
    var title: String
    var headers: [String]
    var formats: [String]
    var rows: [[String]]
}
