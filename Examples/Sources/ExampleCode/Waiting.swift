// The examples in <doc:Waiting>, and the waiting section of the README.

import LibTmux

public func waitingOnAChannel(_ server: Server, pane: Pane) async throws {
    // region: guides-capturing-output-176
    try await server.run(
        "make; \(server.shellInvocation) wait-for -S built",
        in: pane
    )
    try await server.wait(for: "built")
    // endregion
}

public func watchingAFormat(_ server: Server, pane: Pane) async throws -> String? {
    try await server.connected(attachingTo: "work") { server, control in
        try await control.watch(
            FormatSubscription(
                name: "cmd",
                scope: .pane(pane.id),
                format: "#{pane_current_command}"
            )
        )
        for try await change in control.changes(named: "cmd") {
            return change.value
        }
        return nil
    }
}

public func runningAProgram(
    _ server: Server,
    session: Session,
    arguments: [String]
) async throws -> ProgramResult {
    let result = try await server.runProgram(
        arguments,
        in: session,
        timeout: .seconds(600)
    )
    if !result.exit.isSuccess {
        print(result.output.lines.joined(separator: "\n"))
    }
    return result
}

public func owningAProgram(
    _ server: Server,
    session: Session,
    arguments: [String]
) async throws -> ProgramExit? {
    let ready = try RegexPattern("ready")
    let exit = try await server.withProgram(arguments, in: session) { program in
        _ = try await server.waitForOutput(in: program.pane, matching: [ready])
        try await program.terminate()
        return try await program.wait()
    }
    return exit
}

public func waitingOnOutput(
    _ server: Server,
    pane: Pane
) async throws -> OutputWait {
    let ready = try RegexPattern("Listening on")
    let failed = try RegexPattern("EADDRINUSE|error", options: [.caseInsensitive])
    let waited = try await server.waitForOutput(
        in: pane,
        matching: [ready],
        stoppingAt: [failed]
    )
    return waited
}

public func watchingForChanges(
    _ server: Server,
    pane: Pane,
    building: Bool
) async throws {
    var mark = try await server.capture(pane, since: nil).cursor
    while building {
        let update = try await server.capture(pane, since: mark)
        for line in update.lines { print(line) }
        mark = update.cursor
    }
}
