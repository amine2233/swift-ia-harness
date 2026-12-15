import AIHarness
import AnyLanguageModel
import Foundation

/// Tools for one generation (e.g. the tools of some MCP servers), opened before the call and closed after.
public protocol AIToolSession: Sendable {
    var tools: [any Tool] { get }
    func close() async
}

/// Opens tool sessions for providers that list `mcp_servers`. Implemented by `AIHarnessMCP`
/// (kept out of this module so apps without MCP do not pull the MCP SDK).
public protocol AIToolSessionFactory: Sendable {
    func open(servers: [String: MCPServerSpec], context: AIProviderContext) async throws -> any AIToolSession
}

/// Bounds and logs the model's tool calls (names and status only, never arguments or outputs).
final class ToolCallGuard: ToolExecutionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let maxCalls: Int
    let log: ScopedAILogger

    init(maxCalls: Int, log: ScopedAILogger) {
        self.maxCalls = maxCalls
        self.log = log
    }

    func toolCallDecision(for toolCall: Transcript.ToolCall, in session: LanguageModelSession) async -> ToolExecutionDecision {
        let count = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        guard count <= maxCalls else {
            log.warning("tool call limit reached", ["tool": toolCall.toolName, "max": String(maxCalls)])
            return .provideOutput([.text(.init(content: "Tool call limit reached: answer now with what you have."))])
        }
        return .execute
    }

    func didExecuteToolCall(_ toolCall: Transcript.ToolCall, output: Transcript.ToolOutput, in session: LanguageModelSession) async {
        log.info("tool call", ["tool": toolCall.toolName, "status": "completed"])
    }

    func didFailToolCall(_ toolCall: Transcript.ToolCall, error: any Error, in session: LanguageModelSession) async {
        log.warning("tool call", ["tool": toolCall.toolName, "status": "failed", "error": String(describing: error).prefix(300).description])
    }
}
