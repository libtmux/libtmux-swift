// The examples in the README's "Change what is there" section.

import LibTmux

public func buildASessionByHand(_ server: Server) async throws -> Pane {
    let session = try await server.newSession(
        named: "work", windowName: "editor")
    _ = try await server.setOption(
        "@purpose", to: "development", scope: .session(session))
    let logs = try await server.newWindow(in: session, named: "logs").window
    let pane = try await server.splitWindow(logs, direction: .right)
    try await server.run("tail -f /tmp/build.log", in: pane)
    return pane
}

public func readBackWhatAPanePrinted(
    _ server: Server,
    _ pane: Pane
) async throws -> [String] {
    let lines = try await server.capture(pane)
    print(lines.suffix(5).joined(separator: "\n"))
    return lines
}

public func typeIntoAPane(_ server: Server, _ pane: Pane) async throws {
    try await server.sendKeys(["echo hello", "Enter"], to: pane)
    try await server.sendKeys(["Enter"], to: pane, literally: true)
}

public func moveAPaneEdge(
    _ server: Server,
    _ pane: Pane
) async throws -> Pane? {
    try await server.resize(pane, width: 30)
    try await server.resize(pane, by: 5, toward: .left)
    return try await server.refresh(pane)
}

public func spendOneProcessOnAllOfIt(_ server: Server) async throws {
    var plan = TmuxCommandList()
    for name in ["edit", "test", "logs"] {
        plan = plan.then("new-window", ["-d", "-n", name])
    }
    _ = try await server.run(plan)
}
