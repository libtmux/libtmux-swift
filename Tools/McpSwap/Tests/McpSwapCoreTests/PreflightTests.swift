import Foundation
import Testing

@testable import McpSwapCore

#if os(Linux)
    import Glibc
#else
    import Darwin
#endif

var swapTestChild: URL {
    #if os(macOS)
        final class TestBundle {}
        let directory = Bundle(for: TestBundle.self).bundleURL.deletingLastPathComponent()
    #else
        let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    #endif
    return directory.appending(path: "SwapTestChild")
}

private func server(_ mode: String, _ args: String..., environment: [String: String] = [:])
    -> ServerSpec
{
    ServerSpec(command: swapTestChild.path, arguments: [mode] + args, environment: environment)
}

@Test func preflightCompletesInitializeAndPassesTheFinalEnvironment() throws {
    try preflight(server("environment", environment: ["MCP_SWAP_PROBE": "expected"]), timeout: 3)
}

@Test func preflightResolvesAnInstalledCommandFromTheFinalEnvironmentPath() throws {
    try withPreflightFixture { root in
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "fixture-mcp"), withDestinationURL: swapTestChild)
        try preflight(
            ServerSpec(command: "fixture-mcp", arguments: ["initialize"], environment: [:]),
            timeout: 3,
            baseEnvironment: ["PATH": root.path])
    }
}

@Test func preflightAcceptsALiveServerThenTerminatesAndReapsItsProcessGroup() throws {
    try withPreflightFixture { root in
        let parentPID = root.appending(path: "parent.pid")
        let childPID = root.appending(path: "child.pid")
        let start = Date()
        try preflight(server("live", parentPID.path, childPID.path), timeout: 3)

        #expect(Date().timeIntervalSince(start) < 2)
        #expect(waitUntilGone(try fixturePID(parentPID)))
        #expect(waitUntilGone(try fixturePID(childPID)))
    }
}

@Test func preflightReportsStderrWhenTheServerDoesNotAnswer() throws {
    do {
        try preflight(server("error"), timeout: 3)
        Issue.record("preflight accepted a server without initialize")
    } catch let error as SwapError {
        #expect(error.description.contains("could not initialize"))
    }
}

@Test func preflightRequiresJSONRPCAndANonemptyProtocolVersion() throws {
    let invalidResponses = [
        #"{"id":1,"result":{"protocolVersion":"2025-06-18"}}"#,
        #"{"jsonrpc":"1.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#,
        #"{"jsonrpc":"2.0","id":1,"result":{}}"#,
        #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":""}}"#,
        #"{"jsonrpc":"2.0","id":1,"result":[]}"#,
        #"{"jsonrpc":"2.0","id":9,"id":1,"result":{"protocolVersion":"2025-06-18"}}"#,
    ]
    for response in invalidResponses {
        let spec = server("reply", response)
        #expect(throws: SwapError.self) { try preflight(spec, timeout: 3) }
    }
}

@Test func preflightRejectsMissingCommandsAndTimeouts() throws {
    #expect(throws: SwapError.self) {
        try preflight(
            ServerSpec(command: "/no/such/mcp-swap-server", arguments: [], environment: [:]),
            timeout: 1
        )
    }
    let start = Date()
    do {
        try preflight(server("sleep"), timeout: 0.1)
        Issue.record("preflight accepted a silent server")
    } catch let error as SwapError {
        #expect(error.description.contains("no MCP response"))
    }
    #expect(Date().timeIntervalSince(start) < 2)
}

@Test func preflightBoundsOutputAndKillsTheProducingProcessTree() throws {
    try withPreflightFixture { root in
        for stream in ["stdout", "stderr"] {
            let childPID = root.appending(path: "\(stream)-child.pid")
            let spec = server(stream, childPID.path)
            do {
                try preflight(spec, timeout: 3, maximumOutputBytes: 1024)
                Issue.record("preflight accepted unbounded \(stream)")
            } catch let error as SwapError {
                #expect(error.description.contains("output exceeded 1024 bytes"))
            }
            #expect(waitUntilGone(try fixturePID(childPID)))
        }
    }
}

@Test func preflightAppliesOneCombinedOutputLimit() throws {
    do {
        try preflight(server("combined"), timeout: 1, maximumOutputBytes: 1024)
        Issue.record("preflight accepted combined output over the limit")
    } catch let error as SwapError {
        #expect(error.description.contains("output exceeded 1024 bytes"))
    }
}

private func withPreflightFixture(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(
        path: "mcp-swap-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

private func fixturePID(_ url: URL) throws -> Int32 {
    let text = try String(contentsOf: url, encoding: .utf8)
    return try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
}

private func waitUntilGone(_ pid: Int32) -> Bool {
    for _ in 0..<100 {
        if kill(pid, 0) != 0 { return true }
        usleep(10_000)
    }
    return kill(pid, 0) != 0
}
