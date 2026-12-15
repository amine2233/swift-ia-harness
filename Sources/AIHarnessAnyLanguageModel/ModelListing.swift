import AIHarness
import AnyLanguageModel
#if AsyncHTTPClient
import AsyncHTTPClient
import NIOCore
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
        let (status, text) = try await fetch(url, headers: headers)
        guard (200 ..< 300).contains(status) else { throw AIProviderError.http(status: status, body: text) }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw AIProviderError.badResponse("\(url) did not return a JSON object")
        }
        return object
    }

    private func fetch(_ url: String, headers: [String: String]) async throws -> (Int, String) {
#if AsyncHTTPClient
        var request = HTTPClientRequest(url: url)
        request.method = .GET
        for (name, value) in headers { request.headers.add(name: name, value: value) }
        do {
            let response = try await httpClient.execute(request, timeout: .seconds(15))
            let body = try await response.body.collect(upTo: 8 * 1_024 * 1_024)
            return (Int(response.status.code), String(buffer: body))
        } catch {
            throw AIProviderError.classify(error)
        }
#else
        guard let endpoint = URL(string: url) else { throw AIProviderError.notConfigured("invalid URL \(url)") }
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            let (data, response) = try await httpClient.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        } catch {
            throw AIProviderError.classify(error)
        }
#endif
    }
}
