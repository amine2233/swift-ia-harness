import AIHarness
import AsyncHTTPClient
import Foundation
import NIOCore

extension AnyLanguageModelModule {
    /// Lists models from the vendor: `GET {base}/models` (OpenAI protocol: OpenAI, LM Studio, vLLM,
    /// LiteLLM, OpenRouter, Hugging Face…), `GET /api/tags` (Ollama), `GET /v1/models` (Anthropic),
    /// `GET /v1beta/models` (Gemini, generation models only), the system model (Apple).
    public func listModels(for config: AIProviderConfig, context: AIProviderContext) async throws -> [AIModelInfo] {
        let base = (config.baseURL ?? AIProviderDescriptor.builtIn(config.kind)?.defaultBaseURL ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch config.kind {
        case .apple:
            return [AIModelInfo(id: config.model, displayName: "Apple on-device model")]
        case .ollama:
            let json = try await get("\(base)/api/tags", headers: [:])
            return (json["models"] as? [[String: Any]] ?? []).compactMap { model in
                (model["name"] as? String).map { AIModelInfo(id: $0) }
            }
        case .anthropic:
            guard let key = config.apiKey else { throw AIProviderError.unauthorized("\(config.name) has no API key") }
            let json = try await get("\(base)/models?limit=100", headers: ["x-api-key": key, "anthropic-version": "2023-06-01"])
            return (json["data"] as? [[String: Any]] ?? []).compactMap { model in
                (model["id"] as? String).map { AIModelInfo(id: $0, displayName: model["display_name"] as? String) }
            }
        case .gemini:
            guard let key = config.apiKey else { throw AIProviderError.unauthorized("\(config.name) has no API key") }
            let json = try await get("\(base)/models?pageSize=200", headers: ["x-goog-api-key": key])
            return (json["models"] as? [[String: Any]] ?? []).compactMap { model in
                guard let name = model["name"] as? String,
                      (model["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") else { return nil }
                return AIModelInfo(
                    id: name.hasPrefix("models/") ? String(name.dropFirst(7)) : name,
                    displayName: model["displayName"] as? String,
                    contextWindow: model["inputTokenLimit"] as? Int
                )
            }
        default:
            var headers: [String: String] = [:]
            if let key = config.apiKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
            let json = try await get("\(base)/models", headers: headers)
            // api.openai.com lists every model (speech, images, embeddings…): keep text generation ones
            let official = config.kind == .openai && base.contains("api.openai.com")
            return (json["data"] as? [[String: Any]] ?? []).compactMap { model in
                guard let id = model["id"] as? String else { return nil }
                if official, Self.nonChatMarkers.contains(where: id.contains) { return nil }
                return AIModelInfo(
                    id: id,
                    displayName: model["name"] as? String,
                    contextWindow: (model["context_length"] ?? model["context_window"]) as? Int
                )
            }
        }
    }

    static let nonChatMarkers = [
        "tts", "whisper", "transcribe", "embedding", "moderation", "dall-e", "image", "realtime", "audio", "search",
        "babbage", "davinci", "computer-use", "sora"
    ]

    /// GET returning a JSON object; HTTP errors are classified like generation errors.
    func get(_ url: String, headers: [String: String]) async throws -> [String: Any] {
        var request = HTTPClientRequest(url: url)
        request.method = .GET
        for (name, value) in headers { request.headers.add(name: name, value: value) }
        let response: HTTPClientResponse
        do {
            response = try await httpClient.execute(request, timeout: .seconds(15))
        } catch {
            throw AIProviderError.classify(error)
        }
        let body = try await response.body.collect(upTo: 8 * 1_024 * 1_024)
        let text = String(buffer: body)
        guard (200 ..< 300).contains(response.status.code) else {
            throw AIProviderError.http(status: Int(response.status.code), body: text)
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw AIProviderError.badResponse("\(url) did not return a JSON object")
        }
        return object
    }
}
