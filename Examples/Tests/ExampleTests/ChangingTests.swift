import ExampleCode
import LibTmux
import Testing
import TmuxFixture

@Suite("changing", .timeLimit(.minutes(1)))
struct ChangingTests {
    @Test("the session the README builds is the session tmux ends up with")
    func theDocumentedSessionIsBuilt() async throws {
        try await withTmuxServer { server in
            let pane = try await buildASessionByHand(server)

            let snapshot = try await server.snapshot()
            #expect(snapshot.sessions.contains { $0.name == "work" })

            let work = try #require(
                snapshot.sessions.first { $0.name == "work" })
            #expect(
                try await server.option("@purpose", scope: .session(work))
                    == "development"
            )
            let windows = snapshot.windows(of: work)
            #expect(windows.map(\.name).sorted() == ["editor", "logs"])

            let logs = try #require(windows.first { $0.name == "logs" })
            let panes = snapshot.panes(of: logs)
            #expect(panes.count == 2)
            #expect(panes.contains { $0.id == pane.id })
        }
    }

    @Test("capture reads back what a pane printed")
    func captureReadsBackWhatWasPrinted() async throws {
        try await withTmuxServer { server in
            let marker = "libtmux-capture-marker"
            let pane = try #require(try await server.panes().first)
            _ = try await server.run(
                TmuxCommand(
                    "send-keys",
                    ["-t", pane.id.rawValue, "echo \(marker)", "Enter"])
            )
            let arrived = try await waitUntil {
                try await readBackWhatAPanePrinted(server, pane)
                    .contains { $0.contains(marker) }
            }
            #expect(arrived, "the marker never reached the pane's history")
        }
    }

    @Test("sendKeys presses Enter as a key and types a literal Enter")
    func sendKeysTypesIntoAPane() async throws {
        try await withTmuxServer { server in
            let pane = try #require(try await server.panes().first)
            try await typeIntoAPane(server, pane)
            let typed = try await waitUntil {
                let lines = try await server.capture(pane)
                let hasEnter = lines.contains { $0.hasSuffix("Enter") }
                return lines.contains("hello") && hasEnter
            }
            #expect(typed, "the pane never showed hello and the typed Enter")
        }
    }

    @Test("resize sets a pane's width and then moves its edge")
    func resizeMovesAPaneEdge() async throws {
        try await withTmuxServer { server in
            let first = try #require(try await server.panes().first)
            let pane = try await server.split(first, direction: .right)
            let resized = try #require(try await moveAPaneEdge(server, pane))
            #expect(resized.width == 35)
        }
    }

    @Test("a command list spends one invocation on all of it")
    func aCommandListSpendsOneInvocation() async throws {
        try await withTmuxServer { server in
            try await spendOneProcessOnAllOfIt(server)
            let names = try await server.windows().map(\.name)
            for wanted in ["edit", "test", "logs"] {
                #expect(
                    names.contains(wanted), "window \(wanted) was not created")
            }
        }
    }
}
