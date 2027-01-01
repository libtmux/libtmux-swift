import Foundation
import Testing
import TmuxFixture

@testable import LibTmux

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// Whether the lane's tmux is one a program runs on, by the release the
/// capability table gives.
private let laneRunsPrograms =
    tmuxLaneRelease().map { $0 >= TmuxFeature.ownedProgram.minimum } ?? false

/// Runs tmux, and fails to read the clients that run `command`.
private struct LosingTransport: ProcessTransport {
    let command: String

    func run(
        executable: String, arguments: [String], environment: [String: String],
        perStreamOutputLimit: Int
    ) async throws(TmuxError) -> TmuxReply {
        let reply = try await SubprocessTransport().run(
            executable: executable, arguments: arguments, environment: environment,
            perStreamOutputLimit: perStreamOutputLimit)
        guard !arguments.contains(command) else {
            throw .invocationFailed(reason: "the client could not be read")
        }
        return reply
    }
}

/// Writes an executable script.
///
/// A child writes it. Another test that starts a process while this one holds
/// the file open for writing hands the open file to that process, and until
/// it is closed there the script cannot be executed: "Text file busy".
private func writeScript(_ script: String, to path: String) throws {
    let written = try #require(
        spawnCapturing(
            "/bin/sh", ["-c", #"printf %s "$2" > "$1" && chmod 755 "$1""#, "sh", path, script]))
    try #require(written.status == 0, Comment(rawValue: written.error))
}

// MARK: - Rules that need no tmux

@Suite("owned programs: rules")
struct ProgramRuleTests {
    @Test("a signal is read as the number Linux prints and the name macOS and the BSDs print")
    func signalSpellings() {
        #expect(ProgramSignal(reported: "15") == .terminate)
        #expect(ProgramSignal(reported: "term") == .terminate)
        #expect(ProgramSignal(reported: "TERM") == .terminate)
        #expect(ProgramSignal(reported: "SIGTERM") == .terminate)
        #expect(ProgramSignal(reported: "kill") == .kill)
        #expect(ProgramSignal(reported: "hup") == .hangUp)
        #expect(ProgramSignal(reported: "int") == .interrupt)
        #expect(ProgramSignal(reported: "64") == ProgramSignal(number: 64))
        for unreadable in ["", "0", "-1", "nonsense", "15 term"] {
            #expect(ProgramSignal(reported: unreadable) == nil, Comment(rawValue: unreadable))
        }
        #expect("\(ProgramSignal.terminate)" == "SIGTERM")
        #expect("\(ProgramSignal(number: 64))" == "signal 64")
    }

    @Test("an exit is a status or a signal, and neither while tmux has not collected the program")
    func exitFields() {
        #expect(ProgramExit(status: "7", signal: "") == .exited(status: 7))
        #expect(ProgramExit(status: "0", signal: "")?.isSuccess == true)
        #expect(ProgramExit(status: "", signal: "9") == .signalled(.kill))
        #expect(ProgramExit(status: "", signal: "term") == .signalled(.terminate))
        #expect(ProgramExit(status: "", signal: "") == nil)
        #expect(ProgramExit(status: "", signal: "nonsense") == nil)
    }

    @Test("two or more arguments go to tmux as they are, and one goes through env")
    func argumentVector() throws {
        #expect(try Server.programCommand(["printf", "%s", ""]) == ["printf", "%s", ""])
        #expect(try Server.programCommand(["top"]) == ["/usr/bin/env", "--", "top"])
        for invalid in [[], [""], ["", "x"], ["a\0b"], ["a", "b\0"]] {
            #expect(throws: TmuxError.self) { try Server.programCommand(invalid) }
        }
    }

    @Test("a lone name is executed whatever it starts with or holds")
    func oddNames() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("libtmux-program-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // `env` sets the PATH the name is found on, and then runs the same
        // arguments tmux is given.
        let path = "PATH=\(directory.path):/usr/bin:/bin"
        for name in ["-dashed", "a=b", "-a=b", "one $HOME;exit 9"] {
            let program = directory.appendingPathComponent(name)
            try writeScript("#!/bin/sh\necho ran\nexit 5\n", to: program.path)
            for spelling in [name, program.path] {
                let found = try #require(
                    spawnCapturing(
                        "/usr/bin/env", [path] + (try Server.programCommand([spelling]))))
                #expect(found.status == 5, Comment(rawValue: spelling))
                #expect(found.output == "ran\n", Comment(rawValue: spelling))
            }
            let missing = try #require(
                spawnCapturing(
                    "/usr/bin/env", [path] + (try Server.programCommand([name + "-absent"]))))
            #expect(missing.status == 127, Comment(rawValue: name))
        }
    }

    @Test("a signal is sent to a child of the server, and not to a process that got its number")
    func signalScript() async throws {
        // The shell stands for tmux: the process it starts is its child, and
        // no child of this test.
        for shell in ["/bin/sh", "/bin/bash"]
        where FileManager.default.isExecutableFile(atPath: shell) {
            for (isChild, status) in [(true, Int32(128 + 15)), (false, 3)] {
                let parent = isChild ? "$$" : "$PPID"
                let script = Server.signalScript(.terminate, to: 424_242, childOf: 515_151)
                    .replacingOccurrences(of: "424242", with: "$child")
                    .replacingOccurrences(of: "515151", with: parent)
                #expect(!script.contains("'") && !script.contains("#"))
                let result = try #require(
                    spawnCapturing(
                        shell,
                        [
                            "-c",
                            "sh -c 'sleep 1; exit 3' & child=$!; \(script); wait $child; echo $?",
                        ]))
                #expect(result.output == "\(status)\n", "\(shell) \(isChild)")
            }
        }
    }

    @Test("the gates read the releases the capability table gives")
    func gatesReadTheTable() throws {
        let table = Support.Capabilities.self
        #expect(TmuxFeature.programArguments.minimum == table.capability("program-argv").minimum)
        #expect(TmuxFeature.ownedProgram.minimum == table.capability("program-owned").minimum)
        let older = ServerVersion(
            token: "3.2a", version: try #require(TmuxVersion(parsing: "3.2a")))
        for feature in [TmuxFeature.programArguments, .ownedProgram] {
            #expect(
                throws: TmuxError.unsupportedTmuxVersion(
                    reported: "3.2a", required: "\(feature.minimum)", operation: feature.operation)
            ) { try feature.require(older) }
            try feature.require(Support.Versions.requireCore("\(feature.minimum)"))
        }
    }
}

// MARK: - Refusal before anything is created

@Suite("owned programs: refusal")
struct ProgramRefusalTests {
    private func scripted(_ transport: VersionScript) throws -> Server {
        Server(
            endpoint: try Endpoint(
                socketPath:
                    "/tmp/libtmux-swift-test/program-script-\(UUID().uuidString.prefix(8))/socket"),
            tmuxExecutable: "/usr/bin/tmux", transport: transport, checkingVersions: true)
    }

    /// A session of the scripted daemon, which the refusal never gets to read.
    private func session(of server: Server) -> Session {
        Session(
            id: "$0", name: "anchor", windowCount: 1, isAttached: false, createdAt: 0,
            incarnation: ServerIncarnation(
                endpoint: server.endpoint, socketPath: "/tmp/libtmux-swift-test/unused",
                processID: 1, startedAt: 0))
    }

    private func refusal(_ operation: () async throws -> Void) async -> TmuxError? {
        do {
            try await operation()
            return nil
        } catch {
            return error as? TmuxError
        }
    }

    @Test("a daemon below the floor is refused by the version check and gets no pane")
    func belowTheFloor() async throws {
        let transport = VersionScript(daemon: "3.2a", executable: "3.7")
        let server = try scripted(transport)
        let session = session(of: server)
        let expected = TmuxError.unsupportedTmuxVersion(
            reported: "3.2a", required: "3.3a", operation: "any command")

        #expect(
            await refusal { _ = try await server.runProgram(["true"], in: session) } == expected)
        #expect(
            await refusal {
                try await server.withProgram(["sleep", "600"], in: session) { _ in }
            } == expected)

        // Only the question about the daemon's release went out.
        let calls = await transport.calls
        #expect(!calls.isEmpty)
        #expect(calls.allSatisfy { $0.contains("run-shell") && $0.contains("-C") })
        for command in ["new-window", "set-option", "respawn-pane", "kill-pane"] {
            #expect(!(await transport.ran(command)), Comment(rawValue: command))
            #expect(!calls.contains { $0.contains(command) }, Comment(rawValue: command))
        }
    }

    @Test("a supported release below what a program needs is refused before any command")
    func belowTheCapability() async throws {
        for release in ["3.3a", "3.6b", "3.7-rc"] {
            let transport = VersionScript(daemon: release, executable: release)
            let server = try scripted(transport)
            let session = session(of: server)
            // The version check has an answer already, so only the gate is
            // left to refuse the release.
            await server.presumeSupported(
                ServerVersion(
                    token: release, version: try #require(TmuxVersion(parsing: release))))
            let expected = TmuxError.unsupportedTmuxVersion(
                reported: release, required: "\(TmuxFeature.ownedProgram.minimum)",
                operation: TmuxFeature.ownedProgram.operation)

            #expect(
                await refusal { _ = try await server.runProgram(["true"], in: session) }
                    == expected, Comment(rawValue: release))
            #expect(
                await refusal {
                    try await server.withProgram(["sleep", "600"], in: session) { _ in }
                } == expected, Comment(rawValue: release))
            #expect(await transport.calls.isEmpty, Comment(rawValue: release))
        }
    }

    @Test(
        "an older daemon that replaced the one that was checked is refused as well",
        // 3.3a cannot read one of the commands, so it does not reach the fence.
        arguments: ["3.6b", "3.3a"])
    func replacedByAnOlderRelease(_ older: String) async throws {
        let transport = VersionScript(daemon: "3.7", executable: "3.7")
        let server = try scripted(transport)
        #expect(try await server.daemonVersion() == TmuxVersion(parsing: "3.7"))
        await transport.replaceDaemon(with: older)
        // The session is one the older daemon gave to another server value.
        let session = session(of: server)
        for _ in 1...2 {
            #expect(
                await refusal { _ = try await server.runProgram(["true"], in: session) }
                    == TmuxError.unsupportedTmuxVersion(
                        reported: older, required: "\(TmuxFeature.ownedProgram.minimum)",
                        operation: TmuxFeature.ownedProgram.operation))
        }
        for command in ["new-window", "respawn-pane"] {
            #expect(!(await transport.ran(command)), Comment(rawValue: command))
        }
    }
}

// MARK: - Refusal by a real tmux older than a program needs

@Suite(
    "owned programs: an older tmux",
    .enabled(if: !laneRunsPrograms, "this tmux runs programs"),
    .timeLimit(.minutes(5)))
struct ProgramOlderTmuxTests {
    @Test("an older tmux refuses a program and keeps the sessions and panes it had")
    func refusedAndUnchanged() async throws {
        try await withTmuxServer { server in
            let session = try #require(try await server.session(named: "bootstrap"))
            let lane = try #require(tmuxLaneRelease())
            let expected = TmuxError.unsupportedTmuxVersion(
                reported: "\(lane)", required: "\(TmuxFeature.ownedProgram.minimum)",
                operation: TmuxFeature.ownedProgram.operation)
            let sessions = try await server.sessions()
            let windows = try await server.windows().map(\.id)
            let panes = try await server.panes().map(\.id)

            await #expect(throws: expected) {
                try await server.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            }
            await #expect(throws: expected) {
                try await server.withProgram(["sleep", "600"], in: session) { _ in
                    Issue.record("the scope ran its body")
                }
            }

            #expect(try await server.sessions() == sessions)
            #expect(try await server.windows().map(\.id) == windows)
            #expect(try await server.panes().map(\.id) == panes)
            #expect(try await server.session(named: "bootstrap")?.id == session.id)
        }
    }
}

// MARK: - Against a real tmux

@Suite(
    "owned programs",
    .enabled(if: laneRunsPrograms, "a program needs a newer tmux"),
    .timeLimit(.minutes(5)))
struct ProgramTests {
    private func bootstrap(_ server: Server) async throws -> Session {
        try #require(try await server.session(named: "bootstrap"))
    }

    private func scratchDirectory(named name: String = "d") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("libtmux-program-\(UUID().uuidString.prefix(8))")
            .appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func removeScratch(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    /// Writes an executable that exits 5.
    private func writeExecutable(at url: URL) throws {
        try writeScript("#!/bin/sh\nexit 5\n", to: url.path)
    }

    /// What a count of `rows` left out is reported as on the lane's tmux,
    /// which counts the rows it discards itself from 3.8 on.
    ///
    /// - Parameter uncounted: what is left of the count without them.
    private func dropped(_ rows: Int, of uncounted: Int? = nil) -> ProgramOutput.DroppedLines {
        let counts = tmuxLaneRelease().map { $0 >= TmuxVersion(major: 3, minor: 8) } ?? false
        return counts ? .exactly(rows) : .atLeast(uncounted ?? rows)
    }

    private func isRunning(_ processID: Int32) -> Bool {
        kill(processID, 0) == 0
    }

    /// A program that writes its arguments to `file`, each in brackets on a
    /// row of its own.
    ///
    /// tmux can drop what a program writes to its pane right before it exits,
    /// on every release, so a case about arguments reads them from a file.
    private static func recordArguments(to file: URL) -> [String] {
        ["/bin/sh", "-c", #"out=$1; shift; printf '[%s]\n' "$@" > "$out""#, "sh", file.path]
    }

    /// Prints 1 to 300, then stays until the file named by its argument
    /// exists.
    private static let countThenStay =
        "i=0; while [ $i -lt 300 ]; do i=$((i+1)); echo $i; done; "
        + #"while [ ! -e "$1" ]; do sleep 0.05; done"#

    @Test("a program that exits 7 reports 7")
    func exitStatus() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let result = try await server.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(!result.exit.isSuccess)
            #expect(!result.timedOut)
            let succeeded = try await server.runProgram(["/bin/sh", "-c", "exit 0"], in: session)
            #expect(succeeded.exit.isSuccess)
        }
    }

    @Test(
        "a program's exit is reported while a process it left behind holds the terminal",
        // The terminal hangs up on what a shell leaves in the foreground.
        arguments: ["(trap '' HUP; exec sleep 8)", "timeout -s KILL 8 yes bg"])
    func exitBesideAProcessLeftBehind(_ left: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let before = try await server.panes().map(\.id)
            // tmux calls the pane alive while its terminal holds unread bytes,
            // and has the exit status all the same.
            for _ in 1...3 {
                let result = try await server.runProgram(
                    ["/bin/sh", "-c", "\(left) & sleep 0.3; exit 7"], in: session,
                    timeout: .seconds(5))
                #expect(result.exit == .exited(status: 7))
                #expect(!result.timedOut)
                #expect(try await server.panes().map(\.id) == before)
            }
        }
    }

    @Test("a program ended by a signal reports the signal")
    func signal() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // The program signals itself, so nothing here ends it.
            let own = try await server.runProgram(["/bin/sh", "-c", "kill -HUP $$"], in: session)
            #expect(own.exit == .signalled(.hangUp))
            #expect(!own.timedOut)

            let asked = try await server.withProgram(["sleep", "600"], in: session) { program in
                try await program.terminate()
                return try await program.wait(timeout: .seconds(30))
            }
            #expect(asked == .signalled(.terminate))
        }
    }

    @Test("a program that ended before it was first read is still observed")
    func immediateExit() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let exit = try await server.withProgram(["/bin/sh", "-c", "exit 3"], in: session) {
                program in
                // Long past the program's end before anything reads it.
                try await Task.sleep(for: .milliseconds(500))
                let first = try await program.wait()
                // The answer is kept, so asking again does not need the pane.
                #expect(try await program.wait(timeout: .zero) == first)
                return first
            }
            #expect(exit == .exited(status: 3))
        }
    }

    @Test("the pane is removed and the session that was there stays")
    func cleanup() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let before = try await server.panes().map(\.id)

            let held = try await server.withProgram(["sleep", "600"], in: session) { program in
                let listed = try await server.panes().map(\.id)
                #expect(listed.contains(program.pane.id))
                #expect(program.pane.incarnation == session.incarnation)
                return program.pane
            }
            #expect(!before.contains(held.id))
            #expect(try await server.pane(held.id) == nil)

            _ = try await server.runProgram(["/bin/sh", "-c", "exit 1"], in: session)
            struct Stop: Error {}
            await #expect(throws: Stop.self) {
                try await server.withProgram(["sleep", "600"], in: session) { _ in throw Stop() }
            }

            #expect(try await server.panes().map(\.id) == before)
            let after = try #require(try await server.session(session.id))
            #expect(after.name == "bootstrap")
            #expect(after.windowCount == session.windowCount)
            #expect(try await server.sessions().map(\.id) == [session.id])
        }
    }

    @Test("arguments reach the program as they are written")
    func literalArguments() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let arguments = [
                "a b", "$HOME", "", "x;", ";", "%Y", "#{pane_id}", "it's", "-n", "back\\slash",
                "\"quoted\"", "*", "two\nrows",
            ]
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("arguments")
            let result = try await server.runProgram(
                Self.recordArguments(to: record) + arguments, in: session)
            #expect(result.exit == .exited(status: 0))
            #expect(
                try String(contentsOf: record, encoding: .utf8)
                    == arguments.map { "[\($0)]\n" }.joined())
        }
    }

    @Test("a program with no arguments is executed by its name, not read by a shell")
    func soleArgument() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            // A name a shell would read as two commands and an expansion.
            let spaced = directory.appendingPathComponent("one $HOME;exit 9")
            try writeExecutable(at: spaced)

            let byPath = try await server.runProgram([spaced.path], in: session)
            #expect(byPath.exit == .exited(status: 5))

            // Found on PATH with nothing after it.
            let byName = try await server.runProgram(["true"], in: session)
            #expect(byName.exit == .exited(status: 0))

            let missing = try await server.runProgram(
                [directory.appendingPathComponent("absent").path], in: session)
            #expect(missing.exit == .exited(status: 127))
        }
    }

    @Test("nothing but a lone program writes to its output, whatever variables it was given")
    func soleArgumentAddsNothing() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let program = directory.appendingPathComponent("print-variables")
            // awk reads none of these variables for itself. It waits for a line
            // that never comes, so its own is on the screen by then.
            let script = """
                #!/usr/bin/awk -f
                BEGIN {
                    print ENVIRON["LC_ALL"] "|" ENVIRON["SHELLOPTS"] "|" ENVIRON["BASH_ENV"]
                    fflush()
                    getline line < "-"
                }

                """
            try writeScript(script, to: program.path)
            let noise = directory.appendingPathComponent("noise")
            try "echo noise\n".write(to: noise, atomically: true, encoding: .utf8)
            let variables = [
                "LC_ALL": "xx_XX.UTF-8", "SHELLOPTS": "xtrace", "BASH_ENV": noise.path,
                "ENV": noise.path,
            ]
            let expected = "xx_XX.UTF-8|xtrace|\(noise.path)"
            try await server.withProgram(
                [program.path], in: session, environment: variables
            ) { program in
                _ = try await waitUntil {
                    try await program.output().lines.joined().hasSuffix(expected)
                }
                #expect(try await program.output().lines.joined() == expected)
            }
        }
    }

    @Test("the program starts in the directory and with the variables it was given")
    func directoryAndEnvironment() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // tmux expands a format in a start directory, and would here.
            let directory = try scratchDirectory(named: "in #{pane_id} x")
            defer { removeScratch(directory) }
            let marker = directory.appendingPathComponent("marker")

            // The file is named by no directory, so it lands where the program
            // started.
            let result = try await server.runProgram(
                ["/bin/sh", "-c", #"printf '%s|%s\n' "$FIRST" "$SECOND" > marker"#],
                in: session, startDirectory: directory.path,
                environment: ["FIRST": "x y", "SECOND": "#{pane_id};"])
            #expect(result.exit == .exited(status: 0))
            #expect(try String(contentsOf: marker, encoding: .utf8) == "x y|#{pane_id};\n")
        }
    }

    @Test("output is bounded to the newest rows and says how many it left out")
    func boundedOutput() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let gate = directory.appendingPathComponent("gate")
            let count = ["/bin/sh", "-c", Self.countThenStay, "sh", gate.path]
            let newest = (291...300).map(String.init)

            // The scope reads while the program is still there.
            try await server.withProgram(count, in: session) { program in
                #expect(
                    try await waitUntil {
                        try await program.output(maximumLines: 10).lines == newest
                    })
                #expect(try await program.output(maximumLines: 10).droppedLines == dropped(290))
                let whole = try await program.output()
                #expect(whole.lines == (1...300).map(String.init))
                #expect(whole.droppedLines == dropped(0))
                await #expect(throws: TmuxError.self) {
                    try await program.output(maximumLines: 0)
                }
            }

            // The run reads after the program has ended, so the program stays
            // until its last row is on the screen and only then goes.
            let before = try await server.panes().map(\.id)
            async let finished = server.runProgram(count, in: session, maximumOutputLines: 10)
            #expect(
                try await waitUntil {
                    let panes = try await server.panes()
                    guard let pane = panes.first(where: { !before.contains($0.id) }) else {
                        return false
                    }
                    return try await server.capture(pane).contains("300")
                })
            try Data().write(to: gate)
            let result = try await finished
            #expect(result.exit == .exited(status: 0))
            #expect(result.output.lines == newest)
            #expect(result.output.droppedLines == dropped(290))

            await #expect(throws: TmuxError.self) {
                try await server.runProgram(count, in: session, maximumOutputLines: 0)
            }
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount])
        }
    }

    @Test("a program that outlives its timeout is ended and the result says so")
    func timeout() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let result = try await server.runProgram(
                ["sleep", "600"], in: session, timeout: .milliseconds(500))
            #expect(result.timedOut)
            #expect(result.exit == .signalled(.terminate))
        }
    }

    @Test("a program that ignores SIGTERM is ended with SIGKILL")
    func ignoredTermination() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let result = try await server.runProgram(
                ["/bin/sh", "-c", "trap '' TERM; while :; do sleep 1; done"],
                in: session, timeout: .milliseconds(500))
            #expect(result.timedOut)
            #expect(result.exit == .signalled(.kill))
        }
    }

    @Test("cancelling the owning task ends the program and removes the pane")
    func ownerCancellation() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("pid").path
            let (started, announce) = AsyncStream<Pane>.makeStream()

            let owner = Task {
                try await server.withProgram(
                    ["/bin/sh", "-c", #"echo $$ > "$1"; exec sleep 600"#, "sh", record],
                    in: session
                ) { program in
                    announce.yield(program.pane)
                    return try await program.wait()
                }
            }
            var panes = started.makeAsyncIterator()
            let pane = try #require(await panes.next())
            // The record ends in a newline once the whole number is in it.
            #expect(
                try await waitUntil {
                    (try? String(contentsOfFile: record, encoding: .utf8))?.hasSuffix("\n") == true
                })
            let text = try String(contentsOfFile: record, encoding: .utf8)
            let processID = try #require(
                Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(isRunning(processID))

            owner.cancel()
            await #expect(throws: TmuxError.cancelled) { try await owner.value }

            // Settled before the scope returned: nothing is left to wait for.
            #expect(!isRunning(processID))
            #expect(try await server.pane(pane.id) == nil)
            #expect(try await server.sessions().map(\.id) == [session.id])
        }
    }

    @Test(
        "cancelling a start leaves no window, and the scope does not run its body",
        arguments: ["new-window", "respawn-pane"])
    func startCancellation(_ step: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let done = directory.appendingPathComponent("done")
            // tmux has done what this step asks for, and its client stays
            // until it is stopped or a second has passed.
            let slow = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" \(step) "*)
                        "$real" "$@"; status=$?
                        : > '\(done.path)'; sleep 1; exit $status;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            let owner = Task {
                try await slow.withProgram(["sleep", "600"], in: session) { _ in
                    Issue.record("the scope ran its body")
                }
            }
            #expect(try await waitUntil { FileManager.default.fileExists(atPath: done.path) })
            #expect(try await server.panes().count == before.count + 1)
            owner.cancel()
            await #expect(throws: TmuxError.cancelled) { try await owner.value }
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a program is not started for a task that was cancelled before the call")
    func cancelledBeforeTheStart() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let sent = directory.appendingPathComponent("sent")
            let noting = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory, #"case "$*" in *libtmux-program-*) : > '\#(sent.path)';; esac"#))
            _ = try await noting.sessions()
            let owner = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await noting.runProgram(["sleep", "600"], in: session)
            }
            await #expect(throws: TmuxError.cancelled) { try await owner.value }
            #expect(!FileManager.default.fileExists(atPath: sent.path))
            #expect(try await server.panes().count == 1)
        }
    }

    @Test(
        "a program is not started for a task that was cancelled ahead of the launch",
        arguments: ["after-new-window", "after-set-option"])
    func cancelledAheadOfTheLaunch(_ hook: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let reached = directory.appendingPathComponent("reached").path
            let ran = directory.appendingPathComponent("ran").path
            // The hook holds the start back ahead of the program.
            try await server.run(
                TmuxCommand(
                    "set-hook", ["-g", hook, "run-shell \"touch '\(reached)'; sleep 1\""]))
            let owner = Task {
                try await server.runProgram(
                    ["/bin/sh", "-c", #": > "$1"; exec sleep 600"#, "sh", ran], in: session)
            }
            #expect(try await waitUntil { FileManager.default.fileExists(atPath: reached) })
            owner.cancel()
            await #expect(throws: TmuxError.cancelled) { try await owner.value }
            #expect(!FileManager.default.fileExists(atPath: ran))
            #expect(try await server.panes().count == 1)
        }
    }

    @Test("a pane somebody respawned before the program started is left to them")
    func respawnedBeforeTheStart() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            guard case let .socketPath(socket) = server.endpoint else { return }
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let overtaken = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" respawn-pane "*)
                        pane=${*#* respawn-pane -k -t }; pane=${pane%% *}
                        "$real" -S '\(socket)' respawn-pane -k -t "$pane" -- sleep 601;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            await #expect(throws: TmuxError.staleServerValue) {
                try await overtaken.runProgram(["true"], in: session)
            }
            let left = try await server.panes().filter { !before.contains($0.id) }
            #expect(left.map(\.currentCommand) == ["sleep"])
            #expect(left.first?.isDead == false)
        }
    }

    /// Has a hook of the user's pipe every new window to a command.
    private func pipeNewWindows(of server: Server, to command: String) async throws {
        try await server.run(
            TmuxCommand("set-hook", ["-g", "after-new-window", "pipe-pane \"\(command)\""]))
    }

    @Test("the pane stays until a command it is piped to has read everything")
    func slowPipe() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let log = directory.appendingPathComponent("log")
            // More than the system holds for a command that does not read yet.
            try await pipeNewWindows(of: server, to: "sleep 2; cat > '\(log.path)'")
            let result = try await server.runProgram(
                ["/bin/sh", "-c", "seq 1 100000; exit 7"], in: session, timeout: .seconds(60))
            #expect(result.exit == .exited(status: 7))
            #expect(!result.timedOut)
            #expect(try await server.panes().count == 1)
            // The command is there for a moment longer than the pane.
            func rows() -> Int {
                (try? Data(contentsOf: log))?.count { $0 == UInt8(ascii: "\n") } ?? 0
            }
            _ = try await waitUntil { rows() == 100_000 }
            #expect(rows() == 100_000)
        }
    }

    @Test(
        "a command that reads nothing does not hold the pane past a timeout or a cancellation",
        arguments: [true, false])
    func pipeThatNeverEnds(_ isCancelled: Bool) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // The command reads nothing, and the system does not hold it all.
            try await pipeNewWindows(of: server, to: "exec sleep 20")
            let program = ["/bin/sh", "-c", "seq 1 100000; exit 7"]
            let clock = ContinuousClock()
            let start = clock.now
            if isCancelled {
                let ended = AsyncStream.makeStream(of: Void.self)
                let owner = Task {
                    try await server.withProgram(program, in: session) { program in
                        let exit = try await program.wait()
                        ended.continuation.finish()
                        return exit
                    }
                }
                for await _ in ended.stream {}
                try await Task.sleep(for: .milliseconds(500))
                #expect(try await server.panes().count == 2)
                owner.cancel()
                #expect(try await owner.value == .exited(status: 7))
            } else {
                let result = try await server.runProgram(
                    program, in: session, timeout: .seconds(3))
                #expect(result.exit == .exited(status: 7))
                #expect(!result.timedOut)
                #expect(start.duration(to: clock.now) >= .seconds(3))
            }
            #expect(start.duration(to: clock.now) < .seconds(12))
            #expect(try await server.panes().count == 1)
        }
    }

    @Test("cancelling a wait leaves the program running for its owner")
    func waitCancellation() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let exit = try await server.withProgram(["sleep", "600"], in: session) { program in
                let waiter = Task { try await program.wait() }
                try await Task.sleep(for: .milliseconds(300))
                waiter.cancel()
                await #expect(throws: TmuxError.cancelled) { try await waiter.value }

                // The program outlived the wait and still answers its owner.
                #expect(try await program.wait(timeout: .milliseconds(300)) == nil)
                #expect(try await server.pane(program.pane.id)?.isDead == false)
                try await program.terminate()
                return try await program.wait(timeout: .seconds(30))
            }
            #expect(exit == .signalled(.terminate))
        }
    }

    @Test("a session that is gone is refused and nothing is created")
    func staleSession() async throws {
        try await withTmuxServer { server in
            let other = try await server.newSession(named: "other")
            try await server.kill(other)
            let before = try await server.panes().map(\.id)
            await #expect(throws: TmuxError.staleServerValue) {
                try await server.runProgram(["true"], in: other)
            }
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a pane that is gone is refused, and an attached client's pane is left alone")
    func gonePaneWithAClientAttached() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            guard case let .socketPath(socket) = server.endpoint else { return }
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("pid").path
            // tmux reads `if-shell`, `run-shell` and `display-message` aimed
            // at a pane that is gone against the active pane of an attached
            // client. This is that pane, and its process is the one a signal
            // without the pane fence would reach.
            let bystander = try #require(try await server.panes().first)
            try await server.run("echo $$ > '\(record)'; exec sleep 600", in: bystander)
            #expect(
                try await waitUntil {
                    (try? String(contentsOfFile: record, encoding: .utf8))?.hasSuffix("\n") == true
                })
            let processID = try #require(
                Int32(
                    try String(contentsOfFile: record, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines)))
            let client = try StoppedControlClient(socketPath: socket, session: session.name)
            defer { client.release() }
            #expect(try await waitUntil { try await server.clients().count == 1 })

            try await server.withProgram(["sleep", "600"], in: session) { program in
                // Somebody else removes the program's pane.
                try await server.kill(program.pane)
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.wait(timeout: .seconds(1))
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.output(maximumLines: 10)
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.terminate()
                }
            }
            // A signal that went astray has arrived by now.
            try await Task.sleep(for: .milliseconds(500))
            #expect(isRunning(processID))
            #expect(try await server.panes().map(\.id) == [bystander.id])
        }
    }

    @Test("a connected server runs a program the same way")
    func connectedServer() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("arguments")
            let run = Self.recordArguments(to: record) + ["%Y", "a b", "x;", "two\nrows"]
            let result = try await server.connected(attachingTo: "bootstrap") { connected, _ in
                try await connected.runProgram(run, in: session)
            }
            #expect(result.exit == .exited(status: 0))
            #expect(
                try String(contentsOf: record, encoding: .utf8)
                    == "[%Y]\n[a b]\n[x;]\n[two\nrows]\n")
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount])
        }
    }

    /// Writes a `tmux` that runs the lane's tmux, for a case that needs one
    /// invocation held back or answered differently. `body` is `sh` that
    /// finds the lane's tmux in `$real`, and whatever it does not handle goes
    /// to that tmux unchanged.
    private func shim(in directory: URL, _ body: String) throws -> String {
        let url = directory.appendingPathComponent("tmux-shim")
        let script = "#!/bin/sh\nreal='\(tmuxExecutablePath())'\n\(body)\nexec \"$real\" \"$@\"\n"
        try writeScript(script, to: url.path)
        return url.path
    }

    @Test("a window whose description cannot be read is removed again")
    func unreadableWindowIsRemoved() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            // The lane's tmux makes the window, and a field is added to the row
            // it prints about it.
            let garbling = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" new-window "*)
                        "$real" "$@" | sed 's/end[0-9][0-9]*$/more\(FormatProjection.separator)&/'
                        exit 0;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            await #expect {
                try await garbling.runProgram(["true"], in: session)
            } throws: { error in
                guard case .decodingFailed = error as? TmuxError else { return false }
                return true
            }
            #expect(try await server.panes().map(\.id) == before)
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount])
        }
    }

    @Test(
        "a window is found and used when the answer that names it does not arrive whole",
        arguments: [
            // tmux gave the row up at once, after the ID, or the client died.
            #""$real" "$@" > /dev/null; echo; exit 0"#,
            #""$real" "$@" | sed 's/\(%[0-9]*\).*/\1/'; exit 0"#,
            #""$real" "$@" > /dev/null; kill -9 $$"#,
        ])
    func windowWithoutAnAnswer(_ answering: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // tmux lists a window once for each session of a group.
            try await server.run(
                TmuxCommand("new-session", ["-d", "-t", session.id.rawValue, "-s", "twin"]))
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let listed = directory.appendingPathComponent("listed")
            // The first listing that looks for the window is cut short too.
            let losing = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" new-window "*) \(answering);;
                    *" list-panes "*)
                        if mkdir '\(listed.path)' 2>/dev/null; then
                            "$real" "$@" | sed 's/end[0-9][0-9]*$//'
                            exit 0
                        fi;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            let result = try await losing.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test(
        "a pane that holds the window's mark is not taken for the window",
        arguments: [
            (#"'sleep 601; : #{pane_start_command}'"#, true),
            // The very same command, so nothing tells which is the library's.
            (#"#{pane_start_command}"#, false),
        ])
    func paneThatHoldsTheMark(_ command: String, _ isTold: Bool) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            guard case let .socketPath(socket) = server.endpoint else { return }
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let losing = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    #"case " $* " in *" new-window "*) "$real" "$@" > /dev/null; exit 1;; esac"#))
            // tmux lists the hook's pane ahead of the library's.
            let split =
                "'\(tmuxExecutablePath())' -S '\(socket)' split-window -d -b -t #{pane_id} \(command)"
            try await server.run(
                TmuxCommand("set-hook", ["-g", "after-new-window", "run-shell \"\(split)\""]))
            if isTold {
                let result = try await losing.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
                #expect(result.exit == .exited(status: 7))
            } else {
                await #expect(throws: TmuxError.self) {
                    try await losing.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
                }
            }
            let panes = try await server.panes()
            #expect(panes.count == (isTold ? 2 : 3))
            #expect(panes.allSatisfy { !$0.isDead })
        }
    }

    @Test(
        "a program is found and used when the client that asked for it cannot be read",
        arguments: ["new-window", "respawn-pane"])
    func clientThatCannotBeRead(_ step: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let losing = Server(
                endpoint: server.endpoint, tmuxExecutable: tmuxExecutablePath(),
                transport: LosingTransport(command: step), checkingVersions: true)
            let before = try await server.panes().map(\.id)
            let result = try await losing.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a hook of the user's that fails or prints does not fail a run")
    func failingHooks() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let hooks = [
                "after-new-window", "after-set-option", "after-display-message",
                "after-capture-pane", "after-kill-pane",
            ]
            let before = try await server.panes().map(\.id)
            // The first prints a line of its own to the client as well.
            for body in [#"run-shell "exit 1""#, "set-option no-such-option x"] {
                for hook in hooks {
                    _ = try await server.run(TmuxCommand("set-hook", ["-g", hook, body]))
                }
                let result = try await server.runProgram(
                    ["/bin/sh", "-c", "echo hello; exec sleep 600"], in: session,
                    timeout: .milliseconds(500))
                #expect(result.exit == .signalled(.terminate), Comment(rawValue: body))
                #expect(result.output.lines == ["hello"], Comment(rawValue: body))
                #expect(try await server.panes().map(\.id) == before, Comment(rawValue: body))
            }
        }
    }

    @Test(
        "a hook of the user's that splits the new window keeps its pane and not the program's",
        arguments: ["split-window -h 'sleep 601'", "split-window -d 'sleep 601'"])
    func splittingHook(_ body: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let before = try await server.panes().map(\.id)
            _ = try await server.run(TmuxCommand("set-hook", ["-g", "after-new-window", body]))
            let result = try await server.runProgram(
                ["/bin/sh", "-c", "echo hello; sleep 0.5; exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(result.output.lines == ["hello"])
            // What the hook started is not the library's to end.
            let left = try await server.panes().filter { !before.contains($0.id) }
            #expect(left.count == 1)
            #expect(left.first?.isDead == false)
        }
    }

    @Test("a pane somebody respawned is no longer the program's, and what runs there is left alone")
    func respawnedPane() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("pid").path
            let other = directory.appendingPathComponent("other")
            try "#!/bin/sh\necho $$ > '\(record)'\nexec sleep 600\n"
                .write(to: other, atomically: true, encoding: .utf8)

            let pane = try await server.withProgram(["sleep", "600"], in: session) { program in
                // Somebody else puts a program of their own in the pane. tmux
                // keeps the pane's ID, so only the process tells the two apart.
                try await server.respawn(program.pane, running: ["/bin/sh", other.path])
                #expect(try await waitUntil { FileManager.default.fileExists(atPath: record) })
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.wait(timeout: .seconds(1))
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.output(maximumLines: 10)
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.terminate()
                }
                return program.pane
            }
            // A signal or a removal that went astray has arrived by now, and
            // the record holds the whole number.
            try await Task.sleep(for: .milliseconds(500))
            let processID = try #require(
                Int32(
                    try String(contentsOfFile: record, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(isRunning(processID))
            #expect(try await server.pane(pane.id)?.isDead == false)
        }
    }

    @Test(
        "a pane somebody emptied is told from the program's, except on tmux 3.8 itself",
        .enabled(if: laneAtLeast(3, 8), "respawn-pane -E needs tmux 3.8"))
    func emptiedPane() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let isShown = laneAtLeast(3, 8, "a")
            let pane = try await server.withProgram(["sleep", "600"], in: session) { program in
                let emptied = try await server.run(
                    TmuxCommand(
                        "respawn-pane", ["-k", "-E", "-t", program.pane.id.rawValue]))
                #expect(emptied.isSuccess)
                if isShown {
                    await #expect(throws: TmuxError.staleServerValue) {
                        try await program.wait(timeout: .seconds(5))
                    }
                } else {
                    // The end is the program's own, from the respawn.
                    #expect(
                        try await program.wait(timeout: .seconds(5)) == .signalled(.hangUp))
                }
                return program.pane
            }
            #expect((try await server.pane(pane.id) != nil) == isShown)
        }
    }

    @Test("output above the byte bound of a read is cut to its newest rows, and the exit is kept")
    func outputAboveTheByteBound() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // Room for every row the program prints.
            try await server.setOption("history-limit", to: "30000", scope: .globalSession)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let gate = directory.appendingPathComponent("gate")
            // 20,000 rows of 77 bytes each are more than one read may hold.
            let rows = 20_000
            let pad = String(repeating: "x", count: 70)
            let row = { (number: Int) in String(format: "%05d ", number) + pad }
            #expect(rows * (row(1).utf8.count + 1) > Server.captureOutputByteLimit)
            let print =
                #"awk -v pad="$2" 'BEGIN { for (i = 1; i <= 20000; i++) printf "%05d %s\n", i, pad }'; "#
                + #"while [ ! -e "$1" ]; do sleep 0.05; done; exit 7"#

            // The program stays until its last row is on the screen, because
            // tmux can drop what a program writes right before it exits.
            let before = try await server.panes().map(\.id)
            async let finished = server.runProgram(
                ["/bin/sh", "-c", print, "sh", gate.path, pad], in: session,
                maximumOutputLines: rows)
            #expect(
                try await waitUntil(within: .seconds(60)) {
                    let panes = try await server.panes()
                    guard let pane = panes.first(where: { !before.contains($0.id) }) else {
                        return false
                    }
                    return try await server.capture(pane).contains(row(rows))
                })
            try Data().write(to: gate)
            let result = try await finished

            #expect(result.exit == .exited(status: 7))
            let kept = result.output.lines
            try #require(!kept.isEmpty)
            #expect(kept.count < rows)
            #expect(kept == ((rows - kept.count + 1)...rows).map(row))
            #expect(result.output.droppedLines == dropped(rows - kept.count))
            #expect(kept.reduce(0) { $0 + $1.utf8.count + 1 } <= Server.captureOutputByteLimit)
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test(
        "rows tmux discarded are counted, or the count says that they are not",
        arguments: ["100", "0"])
    func rowsTmuxDiscarded(_ limit: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            try await server.setOption("history-limit", to: limit, scope: .globalSession)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let gate = directory.appendingPathComponent("gate")
            let count = ["/bin/sh", "-c", Self.countThenStay, "sh", gate.path]
            let output = try await server.withProgram(count, in: session) { program in
                #expect(
                    try await waitUntil {
                        try await program.output(maximumLines: 1).lines == ["300"]
                    })
                return try await program.output()
            }
            let first = 300 - output.lines.count + 1
            #expect(first > 1)
            #expect(output.lines == (first...300).map(String.init))
            #expect(output.droppedLines == (limit == "0" ? .atLeast(0) : dropped(first - 1, of: 0)))
        }
    }

    @Test(
        "a count of rows is exact only while tmux counts every row that goes",
        arguments: [
            ("seq 1 300", [], true),
            // Taller, tmux moves rows back from the scrollback to the screen.
            ("seq 1 300", ["resize-window", "-x", "80", "-y", "60"], true),
            ("seq 1 300", ["resize-window", "-x", "100", "-y", "24"], false),
            ("seq 1 300", ["clear-history"], false),
            (#"seq 1 300; printf '\033[3J'"#, [], false),
            (#"seq 1 100; printf '\033[?1049h'; seq 101 300"#, [], false),
            (#"seq 1 100; printf '\033[?1049h'; seq 101 300; printf '\033[?1049l'"#, [], false),
        ])
    func rowsTakenAway(_ rows: String, _ step: [String], _ isExact: Bool) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let printed = directory.appendingPathComponent("printed").path
            let output = try await server.withProgram(
                ["/bin/sh", "-c", rows + #"; : > "$1"; exec sleep 600"#, "sh", printed],
                in: session
            ) { program in
                #expect(try await waitUntil { FileManager.default.fileExists(atPath: printed) })
                try await Task.sleep(for: .milliseconds(300))
                if let command = step.first {
                    try await server.run(
                        TmuxCommand(
                            command, ["-t", program.pane.id.rawValue] + step.dropFirst()))
                    try await Task.sleep(for: .milliseconds(300))
                }
                return try await program.output()
            }
            #expect(output.droppedLines == (isExact ? dropped(0) : .atLeast(0)))
            if isExact { #expect(output.lines == (1...300).map(String.init)) }
        }
    }

    @Test("rows are read while the program writes on and a hook of the user's is slow")
    func outputBesideASlowHook() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let count =
                "i=0; while [ $i -lt 20000 ]; do i=$((i+1)); echo $i; "
                + "[ $i -gt 100 ] && sleep 0.01; done; sleep 600"
            try await server.withProgram(["/bin/sh", "-c", count], in: session) { program in
                #expect(try await waitUntil { try await program.output().lines.count > 100 })
                try await server.run(
                    TmuxCommand(
                        "set-hook", ["-g", "after-capture-pane", #"run-shell "sleep 0.3""#]))
                for maximum in [1_000, 20] {
                    let output = try await program.output(maximumLines: maximum)
                    let last = try #require(output.lines.last.flatMap(Int.init))
                    let first = max(1, last - maximum + 1)
                    #expect(output.lines == (first...last).map(String.init))
                    guard case let .atLeast(rows) = output.droppedLines else {
                        Issue.record("\(output.droppedLines) is not a lower bound")
                        continue
                    }
                    #expect(rows <= first - 1)
                    #expect((rows == 0) == (first == 1))
                }
            }
        }
    }

    @Test("a screen above the byte bound of a read returns no rows, a count of them and the exit")
    func screenAboveTheByteBound() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            // A window made while no client is attached takes this size: 300
            // rows of 4,000 columns are more than one read may hold.
            try await server.setOption("default-size", to: "4000x300", scope: .globalSession)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let gate = directory.appendingPathComponent("gate")
            let print =
                #"awk 'BEGIN { for (i = 1; i <= 400; i++) { "#
                + #"for (j = 0; j < 399; j++) printf "%010d", i; printf "%09d\n", i } }'; "#
                + #"while [ ! -e "$1" ]; do sleep 0.05; done; exit 7"#

            let before = try await server.panes().map(\.id)
            async let finished = server.runProgram(
                ["/bin/sh", "-c", print, "sh", gate.path], in: session)
            #expect(
                try await waitUntil(within: .seconds(60)) {
                    let panes = try await server.panes()
                    guard let pane = panes.first(where: { !before.contains($0.id) }) else {
                        return false
                    }
                    // The pane has the size asked for, and 101 of the 401
                    // rows the program filled have left the screen.
                    let sizes = try await server.run(
                        TmuxCommand(
                            "display-message",
                            [
                                "-p", "-t", pane.id.rawValue,
                                "#{pane_width} #{pane_height} #{history_size}",
                            ]))
                    return sizes.text == "4000 300 101\n"
                })
            try Data().write(to: gate)
            let result = try await finished

            #expect(result.exit == .exited(status: 7))
            #expect(result.output == ProgramOutput(lines: [], droppedLines: dropped(401)))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a row count tmux cannot take is refused before anything is created")
    func rowCountRefusedFirst() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let marker = directory.appendingPathComponent("ran")
            let before = try await server.panes().map(\.id)
            await #expect(throws: TmuxError.self) {
                try await server.runProgram(
                    ["/bin/sh", "-c", #": > "$1""#, "sh", marker.path], in: session,
                    maximumOutputLines: Int(Int32.max) + 1)
            }
            #expect(!FileManager.default.fileExists(atPath: marker.path))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a wait that was reading when the pane went away returns the end another wait read")
    func waitInFlightAtRemoval() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let hold = directory.appendingPathComponent("hold")
            let held = directory.appendingPathComponent("held")
            // Holds back the first read of a program's state that starts
            // while `hold` exists, until `hold` is gone.
            let slow = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case "$*" in
                    *pane_dead_status*)
                        if [ -e '\(hold.path)' ] && mkdir '\(held.path)' 2>/dev/null; then
                            while [ -e '\(hold.path)' ]; do sleep 0.02; done
                        fi;;
                    esac
                    """))

            let (reading, early) = try await slow.withProgram(
                ["/bin/sh", "-c", "exit 3"], in: session
            ) { program in
                #expect(
                    try await waitUntil { try await server.pane(program.pane.id)?.isDead == true })
                try Data().write(to: hold)
                let reading = Task { try await program.wait() }
                #expect(try await waitUntil { FileManager.default.fileExists(atPath: held.path) })
                // A second wait reads the end while the first is still reading.
                return (reading, try await program.wait())
            }
            #expect(early == .exited(status: 3))
            // The scope has removed the pane, and only now does the first read
            // reach tmux.
            try FileManager.default.removeItem(at: hold)
            #expect(try await reading.value == .exited(status: 3))
        }
    }

    @Test("a scope whose daemon is gone ends without an error of its own")
    func daemonGoneMidRun() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let answer = try await server.withProgram(["sleep", "600"], in: session) { _ in
                try await server.killServer()
                return 1
            }
            #expect(answer == 1)
        }
    }

    @Test("a scope whose daemon was replaced leaves the new daemon as it is")
    func daemonReplacedMidRun() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            try await server.withProgram(["sleep", "600"], in: session) { _ in
                try await server.killServer()
                _ = try await server.newSession(named: "second")
            }
            #expect(try await server.sessions().map(\.name) == ["second"])
            #expect(try await server.panes().count == 1)
        }
    }

    @Test("output is the rows tmux drew, not the bytes the program wrote")
    func outputRows() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let print =
                #"printf '\033[31mred\033[0m\n'; printf '%0100d\n' 7; printf 'tail   \n'; "#
                + #"printf 'caf\303\251 \346\227\245\346\234\254\n'; printf 'bad\377byte\n'; "#
                + "exec sleep 600"
            try await server.withProgram(["/bin/sh", "-c", print], in: session) { program in
                // A line longer than the pane is wide continues on the next row.
                var long = String(repeating: "0", count: 99) + "7"
                var wrapped: [String] = []
                while !long.isEmpty {
                    wrapped.append(String(long.prefix(program.pane.width)))
                    long.removeFirst(min(program.pane.width, long.count))
                }
                #expect(wrapped.count > 1)
                let expected = ["red"] + wrapped + ["tail", "café 日本", "bad\u{FFFD}byte"]
                _ = try await waitUntil { try await program.output().lines == expected }
                #expect(try await program.output().lines == expected)
            }
        }
    }

    @Test("a program too long for one tmux command is refused and leaves no pane")
    func oversizedArguments() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let before = try await server.panes().map(\.id)
            func run(_ count: Int) async throws -> ProgramExit {
                try await server.runProgram(
                    ["true", String(repeating: "x", count: count)], in: session
                ).exit
            }
            // The longest argument that fits is run, and every longer one is
            // refused with its size.
            var count = 20_000
            var refusals = 0
            while refusals < 5 {
                do {
                    #expect(try await run(count) == .exited(status: 0))
                    break
                } catch let TmuxError.commandTooLarge(actualBytes, maximumBytes) {
                    #expect(try await server.panes().map(\.id) == before)
                    count -= actualBytes - maximumBytes
                    refusals += 1
                }
            }
            #expect((1..<5).contains(refusals))
            await #expect {
                _ = try await run(count + 1)
            } throws: { error in
                guard case .commandTooLarge = error as? TmuxError else { return false }
                return true
            }
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a pane respawned with another command is not the program's once that command has ended")
    func respawnedPaneWhoseCommandEnded() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let pane = try await server.withProgram(["sleep", "600"], in: session) { program in
                // From 3.8 tmux reports no process for a pane whose process has
                // ended, so the command the pane was started with has to tell
                // this pane from the program's own after its end.
                try await server.respawn(program.pane, running: ["/bin/sh", "-c", "exit 9"])
                #expect(
                    try await waitUntil { try await server.pane(program.pane.id)?.isDead == true })
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.wait(timeout: .seconds(1))
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.output(maximumLines: 10)
                }
                return program.pane
            }
            // The scope did not remove a pane that is no longer its program's.
            #expect(try await server.pane(pane.id)?.isDead == true)
        }
    }

    @Test(
        "what tmux gave up on while the program started is asked for again",
        arguments: [
            ("'#{pane_pid} #{pane_start_command} '*", "''"),
            ("'#{pane_pid} #{pane_start_command} '*", "'#{pane_pid}  '"),
            ("'@libtmux-program-start'", "''"),
            ("*'#{=12:@libtmux-program-start}'*", "''"),
        ])
    func startCutShort(_ pattern: String, _ rest: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let once = directory.appendingPathComponent("once")
            // Held up, tmux expands nothing from some point of an argument on.
            // The program has ended when it is asked again.
            let held = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" respawn-pane "*)
                        if mkdir '\(once.path)' 2>/dev/null; then
                            for argument; do
                                shift
                                case "$argument" in \(pattern)) argument=\(rest);; esac
                                set -- "$@" "$argument"
                            done
                            "$real" "$@"; status=$?
                            sleep 0.3; exit $status
                        fi;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            let result = try await held.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(FileManager.default.fileExists(atPath: once.path))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test(
        "a respawn is told from the program when tmux gave up on the record of the start",
        arguments: [
            "'@libtmux-program-start') argument=",
            "'#{pane_pid} #{pane_start_command} '*) argument=",
            "'#{pane_pid} #{pane_start_command} '*) argument='#{pane_pid}  '",
        ], ["exec sleep 617", "echo theirs; exit 42"])
    func respawnBehindACutRecord(_ cut: String, _ theirs: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            guard case let .socketPath(socket) = server.endpoint else { return }
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let once = directory.appendingPathComponent("once").path
            // Another client respawns the pane right behind the launch.
            let overtaken = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" respawn-pane "*)
                        if mkdir '\(once)' 2>/dev/null; then
                            pane=${*#* respawn-pane -k -t }; pane=${pane%% *}
                            for argument; do
                                shift
                                case "$argument" in \(cut);; esac
                                set -- "$@" "$argument"
                            done
                            "$real" "$@"; status=$?
                            "$real" -S '\(socket)' respawn-pane -k -t "$pane" '\(theirs)'
                            sleep 0.3; exit $status
                        fi;;
                    esac
                    """))
            await #expect(throws: TmuxError.staleServerValue) {
                try await overtaken.runProgram(
                    ["sleep", "600"], in: session, timeout: .seconds(1))
            }
            let left = try #require(
                try await server.panes().first { $0.id.rawValue != "%0" })
            #expect(left.isDead == theirs.hasPrefix("echo"))
        }
    }

    @Test(
        "a start that tmux names no process for is left alone beside a hook of the user's",
        arguments: [true, false])
    func unnamedStartBesideAHook(_ isRespawned: Bool) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let held = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" respawn-pane "*)
                        for argument; do
                            shift
                            case "$argument" in '@libtmux-program-start') argument=;; esac
                            set -- "$@" "$argument"
                        done;;
                    esac
                    """))
            // The hook runs once the record should have been made, and the
            // answer behind it names whatever is in the pane by then.
            let hook =
                isRespawned
                ? ##"if-shell -F "#{m:sleep 618,#{pane_start_command}}" "respawn-pane -k 'sleep 619'""##
                : "display-message -p x"
            try await server.run(TmuxCommand("set-hook", ["-g", "after-set-option", hook]))
            await #expect(throws: Support.Versions.heldUp) {
                try await held.runProgram(["sleep", "618"], in: session, timeout: .seconds(1))
            }
            let left = try #require(
                try await server.panes().first { $0.id.rawValue != "%0" })
            let state = try await server.run(
                TmuxCommand(
                    "display-message",
                    ["-p", "-t", left.id.rawValue, "#{pane_start_command}, dead #{pane_dead}"]))
            #expect(state.text == (isRespawned ? "\"sleep 619\"" : "sleep 618") + ", dead 0\n")
        }
    }

    @Test("a program that ends while a hook of the user's holds the start back reports its exit")
    func blockingHook() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let before = try await server.panes().map(\.id)
            try await server.run(
                TmuxCommand("set-hook", ["-g", "after-set-option", #"run-shell "sleep 0.3""#]))
            let result = try await server.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test(
        "a respawn that has ended is told from the program beside a slow hook of the user's",
        arguments: [
            "window-renamed", "window-layout-changed", "pane-died", "after-set-option",
            "after-display-message",
        ])
    func endedRespawnBesideASlowHook(_ hook: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            try await server.run(TmuxCommand("set-hook", ["-g", hook, #"run-shell "sleep 1""#]))
            // Another client respawns the pane as soon as tmux has started the
            // program in it. An `after-` hook still holds the start back then.
            let other = Task {
                let started = TmuxCommand(
                    "list-panes",
                    [
                        "-a", "-F", "#{pane_start_command}", "-f",
                        "#{m:sleep 614,#{pane_start_command}}",
                    ])
                #expect(try await waitUntil { try await !server.run(started).text.isEmpty })
                let pane = try #require(
                    try await server.panes().first { $0.id.rawValue != "%0" })
                try await server.respawn(
                    pane, running: ["/bin/sh", "-c", "echo theirs; exit 42"])
                #expect(try await waitUntil { try await server.pane(pane.id)?.isDead == true })
                return pane.id
            }
            await #expect(throws: TmuxError.staleServerValue) {
                try await server.withProgram(["sleep", "614"], in: session) { program in
                    _ = try await other.value
                    let theirs = try? await program.output(maximumLines: 10)
                    #expect(theirs == nil)
                    return try await program.wait(timeout: .seconds(1))
                }
            }
            let pane = try await other.value
            #expect(try await server.pane(pane)?.isDead == true)
        }
    }

    @Test("a pane somebody respawned before the program started keeps what is in it")
    func respawnAheadOfTheStart() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            // The start sets options ahead of the program, and the hook holds
            // it back after the first.
            let reached = directory.appendingPathComponent("reached").path
            try await server.run(
                TmuxCommand(
                    "set-hook",
                    ["-g", "after-set-option", "run-shell \"touch '\(reached)'; sleep 1\""]))
            let other = Task {
                #expect(try await waitUntil { FileManager.default.fileExists(atPath: reached) })
                let pane = try #require(try await server.panes().last)
                try await server.respawn(pane, running: ["sleep", "615"])
                return pane.id
            }
            await #expect(throws: TmuxError.staleServerValue) {
                try await server.runProgram(["true"], in: session)
            }
            let id = try await other.value
            let state = try await server.run(
                TmuxCommand(
                    "display-message",
                    ["-p", "-t", id.rawValue, "#{pane_start_command}, dead #{pane_dead}"]))
            #expect(state.text == "sleep 615, dead 0\n")
        }
    }

    @Test("rows are not counted in a pane somebody respawned while they were read")
    func respawnWhileRowsAreRead() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let reached = directory.appendingPathComponent("reached").path
            try await server.withProgram(
                ["/bin/sh", "-c", "seq 1 100; exec sleep 600"], in: session
            ) { program in
                _ = try await waitUntil { try await program.output().lines.count == 100 }
                try await server.run(
                    TmuxCommand(
                        "set-hook",
                        ["-g", "after-capture-pane", "run-shell \"echo >> '\(reached)'; sleep 1\""])
                )
                // Beside a hook the rows are read twice. The check ahead of the
                // second read finds a pane respawned during the first.
                let other = Task {
                    #expect(
                        try await waitUntil {
                            (try? String(contentsOfFile: reached, encoding: .utf8)) == "\n\n"
                        })
                    try await server.respawn(program.pane, running: ["sleep", "616"])
                }
                await #expect(throws: TmuxError.staleServerValue) {
                    try await program.output()
                }
                try await other.value
            }
        }
    }

    @Test("a program that closed its terminal and ignores SIGHUP is still reached by a signal")
    func signalWithoutATerminal() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let record = directory.appendingPathComponent("pid").path
            // What `nohup` with its output sent elsewhere amounts to. From 3.8
            // tmux reports no process for a pane whose terminal is closed.
            let detach =
                #"trap '' HUP; echo $$ > "$1"; exec <&- >&- 2>&-; exec sleep 600"#
            let (processID, exit) = try await server.withProgram(
                ["/bin/sh", "-c", detach, "sh", record], in: session
            ) { program in
                #expect(
                    try await waitUntil {
                        (try? String(contentsOfFile: record, encoding: .utf8))?.hasSuffix("\n")
                            == true
                    })
                let text = try String(contentsOfFile: record, encoding: .utf8)
                let processID = try #require(
                    Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
                // Long enough for tmux to see the terminal close.
                #expect(try await program.wait(timeout: .milliseconds(500)) == nil)
                #expect(isRunning(processID))

                try await program.terminate()
                let ended = try await program.wait(timeout: .seconds(5))
                // Ended here when the signal did not arrive, so that a failed
                // case leaves nothing running.
                if ended == nil { _ = kill(processID, SIGKILL) }
                return (processID, ended)
            }
            #expect(exit == .signalled(.terminate))
            #expect(!isRunning(processID))
        }
    }

    @Test("a client that dies while tmux sends a signal leaves the server up")
    func clientDiesDuringASignal() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            // tmux takes half a second to send the signal, and the client is
            // killed before that if it is still there.
            let dying = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case "$*" in
                    *"/bin/sh -c 'parent="*)
                        for argument; do
                            shift
                            case "$argument" in
                            "/bin/sh -c "*) argument="sleep 0.5; echo noise; $argument";;
                            esac
                            set -- "$@" "$argument"
                        done
                        "$real" "$@" & client=$!
                        sleep 0.2; kill -9 $client 2>/dev/null
                        wait $client; exit $?;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            try await dying.withProgram(["sleep", "600"], in: session) { program in
                try await program.terminate()
                #expect(
                    try await program.wait(timeout: .seconds(5)) == .signalled(.terminate))
            }
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a signal whose shell prints and fails draws over no pane")
    func signalThatFails() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let done = directory.appendingPathComponent("done").path
            let failing = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case "$*" in
                    *"/bin/sh -c 'parent="*)
                        for argument; do
                            shift
                            case "$argument" in
                            "/bin/sh -c "*)
                                argument="echo noise; $argument; : > '\(done)'; exit 3";;
                            esac
                            set -- "$@" "$argument"
                        done;;
                    esac
                    """))
            try await failing.withProgram(["sleep", "600"], in: session) { program in
                try await program.terminate()
                #expect(try await program.wait(timeout: .seconds(5)) == .signalled(.terminate))
                #expect(try await waitUntil { FileManager.default.fileExists(atPath: done) })
                try await Task.sleep(for: .milliseconds(200))
                let modes = try await server.run(
                    TmuxCommand("list-panes", ["-a", "-F", "#{pane_in_mode}"]))
                #expect(modes.text == "0\n0\n")
            }
        }
    }

    @Test("a signal for a program that has ended is left out, also once its pane is gone")
    func signalAfterTheEnd() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let program = try await server.withProgram(
                ["/bin/sh", "-c", "exit 3"], in: session
            ) { program in
                #expect(try await program.wait(timeout: .seconds(30)) == .exited(status: 3))
                try await program.terminate()
                return program
            }
            try await program.terminate()
            #expect(try await program.wait() == .exited(status: 3))
        }
    }

    @Test("a process that is not tmux's is not signalled, whatever its number")
    func signalToAReusedProcessID() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let bystander = Process()
            bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
            bystander.arguments = ["600"]
            try bystander.run()
            // The test runner can start it with `SIGTERM` blocked.
            defer {
                _ = kill(bystander.processIdentifier, SIGKILL)
                bystander.waitUntilExit()
            }
            // From 3.8 nothing in the pane names the process of a program that
            // closed its terminal, so only the process itself can.
            let detach = "trap '' HUP; exec <&- >&- 2>&-; exec sleep 600"
            try await server.withProgram(["/bin/sh", "-c", detach], in: session) { program in
                #expect(try await program.wait(timeout: .milliseconds(500)) == nil)
                // The pane says that the bystander's number is the program's.
                let record = "@libtmux-program-start"
                let pane = program.pane.id.rawValue
                let recorded = try await server.run(
                    TmuxCommand("show-options", ["-p", "-v", "-t", pane, record])
                ).text.trimmingCharacters(in: .newlines)
                let number = bystander.processIdentifier
                _ = try await server.run(
                    TmuxCommand(
                        "set-option",
                        ["-p", "-F", "-t", pane, record, "\(number) #{pane_start_command} #{pid}"]))
                let mistaken = Program(
                    server: server, pane: program.pane, processID: Int(number))
                if try #require(tmuxLaneRelease()) >= TmuxVersion(major: 3, minor: 8) {
                    try await mistaken.terminate(with: .kill)
                } else {
                    // 3.7 still names the program's own process.
                    await #expect(throws: TmuxError.staleServerValue) {
                        try await mistaken.terminate(with: .kill)
                    }
                }
                _ = try await server.run(
                    TmuxCommand("set-option", ["-p", "-t", pane, record, recorded]))
                try await program.terminate()
                #expect(try await program.wait(timeout: .seconds(30)) == .signalled(.terminate))
            }
            #expect(bystander.isRunning)
        }
    }

    @Test("a window whose program tmux refused to start is removed again")
    func refusedLaunchIsRemoved() async throws {
        // Without `-k` tmux does not end what the pane holds.
        try await expectLaunchIsRemoved(
            launching: """
                for argument; do
                    shift
                    [ "$argument" = -k ] || set -- "$@" "$argument"
                done
                """)
    }

    @Test(
        "a window whose program could not be started is removed again",
        .enabled(if: canLimitProcesses, "the server's process limit cannot be lowered"))
    func failedLaunchIsRemoved() async throws {
        // tmux ends what a pane held before it starts the new program, so a
        // fork that fails leaves a pane that holds nothing.
        try await expectLaunchIsRemoved(
            launching: """
                server=$("$real" -S "$socket" display-message -p '#{pid}')
                prlimit --pid "$server" --nproc=1:
                "$real" "$@"; status=$?
                prlimit --pid "$server" --nproc="$(ulimit -H -u):"
                exit $status
                """)
    }

    @Test("a program whose start was not answered is found by the record of it")
    func unansweredLaunch() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let losing = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" respawn-pane "*) "$real" "$@" > /dev/null; sleep 0.3; kill -9 $$;;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            let result = try await losing.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    /// `sh` for a ``shim(in:_:)`` that empties every check of a request while
    /// `condition` holds.
    ///
    /// tmux gives up on a format 100 ms after it began one, so a daemon that is
    /// held up for that long reads a check that holds as false, as it does an
    /// empty one.
    private static func emptyingChecks(while condition: String) -> String {
        """
        if \(condition); then
            for argument; do
                shift
                case "$argument" in '#{&&:'*'#{pid}}') argument=;; esac
                set -- "$@" "$argument"
            done
        fi
        """
    }

    @Test("a check that tmux gave up on is asked again, and does not leave the program behind")
    func checkCutShort() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let odd = directory.appendingPathComponent("odd").path
            // Two of three requests, so a second refusal says no more than the
            // first.
            let held = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    Self.emptyingChecks(
                        while: """
                            mkdir '\(odd)' 2>/dev/null || mkdir '\(odd)2' 2>/dev/null \
                                || { rmdir '\(odd)' '\(odd)2'; false; }
                            """)))
            let before = try await server.panes().map(\.id)
            try await held.withProgram(["sleep", "600"], in: session) { program in
                let listed = try await server.panes().map(\.id)
                #expect(listed.contains(program.pane.id))
            }
            #expect(try await server.panes().map(\.id) == before)
            let result = try await held.runProgram(["/bin/sh", "-c", "exit 7"], in: session)
            #expect(result.exit == .exited(status: 7))
            #expect(try await server.panes().map(\.id) == before)
        }
    }

    @Test("a scope that never gets an answer about its pane says so")
    func checkNeverAnswered() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let stuck = directory.appendingPathComponent("stuck")
            let held = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory, Self.emptyingChecks(while: "[ -e '\(stuck.path)' ]")))
            // The pane is still there, so an end without an error would be a
            // false one.
            await #expect(throws: Support.Versions.heldUp) {
                try await held.withProgram(["sleep", "600"], in: session) { _ in
                    try Data().write(to: stuck)
                }
            }
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount + 1])
        }
    }

    @Test("an answer that tmux cut short is asked for again, and is not taken for a shorter one")
    func answerCutShort() async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let odd = directory.appendingPathComponent("odd").path
            // Every other answer loses the end of its rows, and the first
            // reading of the scrollback loses how far back it starts.
            let cutting = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    case " $* " in
                    *" capture-pane "*)
                        if mkdir '\(odd)-capture' 2>/dev/null; then
                            for argument; do
                                shift
                                case "$argument" in -1000) argument=;; esac
                                set -- "$@" "$argument"
                            done
                            exec "$real" "$@"
                        fi;;
                    esac
                    case "$*" in
                    *libtmux-program-*)
                        if mkdir '\(odd)' 2>/dev/null; then
                            "$real" "$@" | sed 's/end[0-9][0-9]*$//'
                            exit 0
                        fi
                        rmdir '\(odd)';;
                    esac
                    """))
            let gate = directory.appendingPathComponent("gate")
            let count = ["/bin/sh", "-c", Self.countThenStay, "sh", gate.path]
            let output = try await cutting.withProgram(count, in: session) { program in
                #expect(
                    try await waitUntil { try await server.capture(program.pane).contains("300") })
                #expect(try await program.wait(timeout: .milliseconds(100)) == nil)
                return try await program.output()
            }
            #expect(output.lines == (1...300).map(String.init))
            #expect(output.droppedLines == dropped(0))
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount])
        }
    }

    /// Has `launching` change the launch or run it, and checks that the error is
    /// what tmux said and that the window made for the program is gone.
    private func expectLaunchIsRemoved(launching: String) async throws {
        try await withTmuxServer { server in
            let session = try await bootstrap(server)
            guard case let .socketPath(socket) = server.endpoint else { return }
            let directory = try scratchDirectory()
            defer { removeScratch(directory) }
            let failing = Server(
                endpoint: server.endpoint,
                tmuxExecutable: try shim(
                    in: directory,
                    """
                    socket='\(socket)'
                    case " $* " in
                    *" respawn-pane "*)
                    \(launching);;
                    esac
                    """))
            let before = try await server.panes().map(\.id)
            await #expect {
                try await failing.runProgram(["sleep", "600"], in: session)
            } throws: { error in
                guard case let .invocationFailed(reason) = error as? TmuxError else {
                    return false
                }
                return reason.contains("respawn pane failed")
            }
            #expect(try await server.panes().map(\.id) == before)
            #expect(try await server.sessions().map(\.windowCount) == [session.windowCount])
        }
    }
}

/// Whether a case can have the tmux server fail to fork. The superuser's
/// processes are not limited.
private let canLimitProcesses =
    FileManager.default.isExecutableFile(atPath: "/usr/bin/prlimit") && getuid() != 0
