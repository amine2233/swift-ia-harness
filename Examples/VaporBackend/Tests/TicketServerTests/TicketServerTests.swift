import AIHarness
import AIHarnessSkills
import AIHarnessWire
import Foundation
import Testing
import TicketDraftKit
import VaporTesting
@testable import TicketServer

@Suite
struct TicketServerTests {
    static let exampleSkills = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".agents/skills")

    func withApp(_ body: (Application) async throws -> Void) async throws {
        let app = try await Application.make(.testing)
        do {
            // only the demo provider; skills from the example's own .agents/skills
            try configure(app, environment: [
                "DOTENV_PATH": "/nonexistent/.env",
                "SKILLS_DISCOVER": "0",
                "SKILLS_DIRS": Self.exampleSkills.path,
                "SKILLS_REQUESTABLE": "given-when-then"
            ])
            try await body(app)
        } catch {
            try await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }

    @Test
    func listsProvidersWithoutSecrets() async throws {
        try await withApp { app in
            try await app.testing().test(.GET, "api/ai/providers") { res in
                #expect(res.status == .ok)
                #expect(res.body.string.contains(#""id":"demo""#))
                #expect(!res.body.string.contains("api_key"))
            }
        }
    }

    @Test
    func draftsAsJSON() async throws {
        try await withApp { app in
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "add dark mode"), as: .json)
            }) { res in
                #expect(res.status == .ok)
                let dto = try res.content.decode(GeneratedDTO<TicketDraft>.self)
                #expect(dto.output.title == "Add dark mode")
                #expect(dto.provider == "demo")
            }
        }
    }

    @Test
    func streamsFramesOverSSE() async throws {
        try await withApp { app in
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                req.headers.replaceOrAdd(name: .accept, value: "text/event-stream")
                try req.content.encode(DraftTicketRequest(idea: "add dark mode"), as: .json)
            }) { res in
                #expect(res.headers.contentType?.subType == "event-stream")
                let messages = SSE.Parser.messages(in: res.body.string)
                let frames = try messages.compactMap(GenerationFrame<TicketDraft, PartialTicketDraft>.decode)
                #expect(frames.contains { if case .partial = $0 { true } else { false } })
                guard case let .result(dto) = frames.last else { Issue.record("no result: \(frames.last as Any)"); return }
                #expect(dto.output.title == "Add dark mode")
            }
        }
    }

    @Test
    func reportsErrorsWithStableCodes() async throws {
        try await withApp { app in
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "x", provider: "missing"), as: .json)
            }) { res in
                #expect(res.status == .notFound)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.code == "AI_PROVIDER_NOT_FOUND")
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                req.headers.replaceOrAdd(name: .accept, value: "text/event-stream")
                try req.content.encode(DraftTicketRequest(idea: "  "), as: .json)
            }) { res in
                #expect(res.status == .unprocessableEntity) // validated before streaming starts
                #expect(res.body.string.contains("AI_INVALID_INPUT"))
            }
        }
    }

    @Test
    func validationAndMalformedBodiesGetErrorDTOs() async throws {
        try await withApp { app in
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "  "), as: .json)
            }) { res in
                #expect(res.status == .unprocessableEntity)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.code == "AI_INVALID_INPUT")
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                req.headers.contentType = .json
                req.body = ByteBuffer(string: #"{"existing_titles": 3}"#)
            }) { res in
                #expect(res.status == .badRequest)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.code == "INVALID_REQUEST")
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                req.headers.contentType = .json
                req.body = ByteBuffer(string: #"{"idea":""# + String(repeating: "a", count: 70_000) + #""}"#)
            }) { res in
                #expect(res.status == .payloadTooLarge)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.code == "PAYLOAD_TOO_LARGE")
            }
            try await app.testing().test(.GET, "api/nothing") { res in
                #expect(res.status == .notFound)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.code == "NOT_FOUND")
            }
        }
    }

    @Test
    func wildcardAcceptGetsJSONNotAStream() async throws {
        try await withApp { app in
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                req.headers.replaceOrAdd(name: .accept, value: "*/*")
                try req.content.encode(DraftTicketRequest(idea: "add dark mode"), as: .json)
            }) { res in
                #expect(res.headers.contentType?.subType == "json")
                let dto = try res.content.decode(GeneratedDTO<TicketDraft>.self)
                #expect(dto.output.title == "Add dark mode")
            }
        }
    }

    @Test
    func providerErrorsMapToStatusesAndRetryAfter() throws {
        let (status, dto) = ApiErrorMiddleware.classify(GenerationError.rateLimited(retryAfter: 7, "quota"))
        #expect(status == .tooManyRequests)
        #expect(dto.retryAfter == 7)
        #expect(ApiErrorMiddleware.classify(GenerationError.unauthorized("bad key")).0 == .badGateway)
        #expect(ApiErrorMiddleware.classify(GenerationError.timeout("slow")).0 == .gatewayTimeout)
        struct Boom: Error {}
        let (internalStatus, internalDTO) = ApiErrorMiddleware.classify(Boom())
        #expect(internalStatus == .internalServerError)
        #expect(internalDTO.message == "internal server error")
    }

    @Test
    func quietStreamsGetKeepAlives() async throws {
        try await withApp { app in
            // the demo provider streams slowly enough for a 10ms keep-alive to fire
            let routes = AIRoutes(generator: StructuredGenerator(
                config: try AISetup.configSource(environment: ["DOTENV_PATH": "/nonexistent/.env"]),
                registry: AISetup.registry(environment: [:])
            ), keepAlive: .milliseconds(10))
            app.post("keepalive") { req in
                try await routes.respond(to: req, task: DraftTicketTask(idea: "add dark mode"), providerId: nil)
            }
            try await app.testing().test(.POST, "keepalive", beforeRequest: { req in
                req.headers.replaceOrAdd(name: .accept, value: "text/event-stream")
            }) { res in
                #expect(res.body.string.contains(": keep-alive"))
                let frames = try SSE.Parser.messages(in: res.body.string)
                    .compactMap(GenerationFrame<TicketDraft, PartialTicketDraft>.decode)
                guard case let .result(dto) = frames.last else { Issue.record("no result"); return }
                #expect(dto.output.title == "Add dark mode")
            }
        }
    }

    @Test
    func skillsAreListedAndSelectedByName() async throws {
        try await withApp { app in
            try await app.testing().test(.GET, "api/ai/skills") { res in
                let skills = try res.content.decode([AIRoutes.SkillDTO].self)
                #expect(skills.map(\.name) == ["ticket-writing", "given-when-then"])
                #expect(skills.first?.isDefault == true)
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "export csv", skills: ["given-when-then"]), as: .json)
            }) { res in
                #expect(res.status == .ok)
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "export csv", skills: ["does-not-exist"]), as: .json)
            }) { res in
                #expect(res.status == .unprocessableEntity)
                let error = try res.content.decode(ErrorDTO.self)
                #expect(error.message.contains("does-not-exist"))
            }
        }
    }

    @Test
    func catalogParametersComeFromTheEnvironment() throws {
        let catalog = SkillsSetup.catalog(environment: [
            "SKILLS_DISCOVER": "0", "SKILLS_DIRS": Self.exampleSkills.path, "SKILLS_DEFAULTS": "", "SKILLS_REQUESTABLE": ""
        ])
        #expect(catalog.all().count == 2)
        #expect(catalog.policy.defaults.isEmpty)
        #expect(catalog.requestable().isEmpty)
        #expect(throws: SkillError.notAllowed("given-when-then")) { try catalog.select(["given-when-then"]) }
    }

    @Test
    func modelsAreListedAndSelectable() async throws {
        try await withApp { app in
            try await app.testing().test(.GET, "api/ai/providers/demo/models") { res in
                #expect(res.status == .ok)
                let models = try res.content.decode([AIModelInfo].self)
                #expect(models.first?.id == "demo")
                #expect(models.first?.isDefault == true)
            }
            try await app.testing().test(.GET, "api/ai/providers/nope/models") { res in
                #expect(res.status == .notFound)
            }
            try await app.testing().test(.POST, "api/tickets/draft", beforeRequest: { req in
                try req.content.encode(DraftTicketRequest(idea: "export csv", model: "demo-2"), as: .json)
            }) { res in
                // demo provider has no allowlist: any model id is accepted and echoed back
                #expect(res.status == .ok)
                let dto = try res.content.decode(GeneratedDTO<TicketDraft>.self)
                #expect(dto.model == "demo-2")
            }
        }
    }
}
