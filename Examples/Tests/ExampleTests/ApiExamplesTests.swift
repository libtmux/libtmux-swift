import Foundation
import Testing
import TmuxFixture

private struct ApiExampleManifest: Decodable {
    let schemaVersion: Int
    let packageFile: String
    let examples: [ApiExample]
}

private struct ApiExample: Decodable {
    let name: String
    let file: String
    let symbols: [String]
    let expectedOutput: [String]
    let requiresControlMode: Bool?
}

@Suite("complete API programs", .timeLimit(.minutes(5)))
struct ApiExamplesTests {
    @Test("the complete entry points print their documented results")
    func completePrograms() async throws {
        let examples = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let repository = examples.deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(
            ApiExampleManifest.self,
            from: Data(contentsOf: examples.appendingPathComponent("api-examples.json"))
        )
        #expect(manifest.schemaVersion == 1)
        try #require(!manifest.examples.isEmpty)
        #expect(Set(manifest.examples.map(\.name)).count == manifest.examples.count)
        #expect(
            FileManager.default.fileExists(
                atPath:
                    repository
                    .appendingPathComponent(manifest.packageFile).path))

        for example in manifest.examples {
            try #require(!example.symbols.isEmpty)
            try #require(!example.expectedOutput.isEmpty)
            let source = repository.appendingPathComponent(example.file)
            try #require(FileManager.default.fileExists(atPath: source.path))
            let process = Process()
            process.executableURL = examples.appendingPathComponent(".build/debug/\(example.name)")
            process.environment = ProcessInfo.processInfo.environment.filter {
                $0.key != "TMUX" && $0.key != "TMUX_PANE" && !$0.key.hasPrefix("LIBTMUX_SOCKET")
            }
            let output = Pipe()
            process.standardOutput = output
            let refusal = example.requiresControlMode == true && !laneSupportsControl ? Pipe() : nil
            if let refusal { process.standardError = refusal }
            try process.run()
            defer {
                if process.isRunning {
                    process.terminate()
                    process.waitUntilExit()
                }
            }

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(30))
            while process.isRunning && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(!process.isRunning, "\(example.name) exceeded 30 seconds")
            let printed = String(
                decoding: output.fileHandleForReading.readDataToEndOfFile(),
                as: UTF8.self
            )
            if let refusal {
                let message = String(
                    decoding: refusal.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                #expect(process.terminationStatus == EXIT_FAILURE)
                #expect(message.contains("requires tmux 3.7"))
                #expect(printed.isEmpty)
                continue
            }
            #expect(process.terminationStatus == 0, "\(example.name) failed")
            #expect(
                printed == example.expectedOutput.joined(separator: "\n") + "\n",
                "\(example.name) printed a different result")
        }
    }
}
