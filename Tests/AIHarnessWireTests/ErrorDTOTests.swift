import AIHarness
import Foundation
import Testing
@testable import AIHarnessWire

@Suite
struct ErrorDTOTests {
    @Test
    func generationErrorsCarryRetryAndSuggestion() throws {
        let dto = ErrorDTO(GenerationError.rateLimited(retryAfter: 4, "quota"))
        #expect(dto.code == "AI_RATE_LIMITED")
        #expect(dto.retryable)
        #expect(dto.retryAfter == 4)
        #expect(dto.suggestion != nil)
        let json = try JSONEncoder().encode(dto)
        #expect(try JSONDecoder().decode(ErrorDTO.self, from: json) == dto)
    }

    @Test
    func olderOrForeignErrorBodiesStillDecode() throws {
        let old = try JSONDecoder().decode(ErrorDTO.self, from: Data(#"{"code":"AI_PROVIDER","message":"down"}"#.utf8))
        #expect(old == ErrorDTO(code: "AI_PROVIDER", message: "down"))
        let foreign = try JSONDecoder().decode(ErrorDTO.self, from: Data(#"{"error":true,"reason":"Not Found"}"#.utf8))
        #expect(foreign.code == "UNKNOWN")
    }

    @Test
    func providerAndDecodingErrorsMap() {
        #expect(ErrorDTO(AIProviderError.unauthorized("x")).code == "AI_UNAUTHORIZED")
        struct Thing: Decodable { let a: Int }
        do {
            _ = try JSONDecoder().decode(Thing.self, from: Data("{}".utf8))
        } catch {
            let dto = ErrorDTO(error)
            #expect(dto.code == "PROTOCOL_ERROR")
            #expect(dto.message.contains("missing 'a'"))
        }
    }
}
