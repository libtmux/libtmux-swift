import Foundation
import Testing
import TmuxFixture

@testable import LibTmux

private actor ControlBodyProbe {
    private(set) var entered = false
    private(set) var wasCancelled = false

    func recordEntry() {
        entered = true
    }

    func recordCancellation() {
        wasCancelled = true
    }
}

@Suite("control mode", .timeLimit(.minutes(5)))
struct ControlModeTests {
    @Test(
        "a rejected attachment never enters the body",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func rejectedAttachmentNeverEntersBody() async throws {
        try await withTmuxServer { server in
            let probe = ControlBodyProbe()
            var attachmentError: TmuxError?

            do {
                try await server.withControlMode(attachingTo: "missing-control-session") { _ in
                    await probe.recordEntry()
                    try? await Task.sleep(for: .milliseconds(250))
                }
                Issue.record("a rejected attachment returned successfully")
            } catch let error as TmuxError {
                attachmentError = error
            }

            guard case let .invocationFailed(reason)? = attachmentError else {
                Issue.record(
                    "expected an invocation failure, got \(String(describing: attachmentError))"
                )
                return
            }
            #expect(reason.contains("missing-control-session"))
            #expect(!(await probe.entered))
        }
    }

    @Test(
        "losing the output stream cancels a sleeping body",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func outputLossCancelsSleepingBody() async throws {
        try await withTmuxServer { server in
            let probe = ControlBodyProbe()
            let (started, startWitness) = AsyncStream.makeStream(of: Void.self)
            var startIterator = started.makeAsyncIterator()
            let connection = Task { () -> TmuxError? in
                do {
                    try await server.withControlMode(attachingTo: "bootstrap") { control in
                        _ = try await control.send(
                            TmuxCommand("display-message", ["-p", "attached"])
                        )
                        await probe.recordEntry()
                        startWitness.yield()
                        do {
                            try await Task.sleep(for: .milliseconds(500))
                            Issue.record("the body was not cancelled")
                        } catch is CancellationError {
                            await probe.recordCancellation()
                        }
                    }
                    return nil
                } catch let error as TmuxError {
                    return error
                } catch {
                    Issue.record("unexpected connection error: \(error)")
                    return nil
                }
            }

            _ = await startIterator.next()
            _ = try await server.run(TmuxCommand("kill-server"))

            #expect(await connection.value == .connectionClosed)
            #expect(await probe.entered)
            #expect(await probe.wasCancelled)
        }
    }

    @Test(
        "a reply belongs to the command that produced it",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func replyBelongsToItsCommand() async throws {
        try await withTmuxServer { server in
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                let sessions = try await control.send(
                    TmuxCommand("list-sessions", ["-F", "#{session_name}"])
                )
                #expect(!sessions.isError)
                #expect(sessions.lines == ["bootstrap"])

                let message = try await control.send(
                    TmuxCommand("display-message", ["-p", "second"])
                )
                #expect(message.lines == ["second"])
                // Attribution, not concatenation: the second reply carries only
                // the second command's output, and a later block number.
                #expect(message.number > sessions.number)
            }
        }
    }

    @Test(
        "multi-byte pane output does not end the connection",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func multiByteOutputDoesNotEndTheConnection() async throws {
        try await withTmuxServer { server in
            let pane = try #require(try await server.panes().first)
            let done = "multibyte-\(UUID().uuidString.prefix(8))"
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                // tmux reports pane bytes as it reads them, and a read can end
                // inside a character: the `%output` line that results is not
                // UTF-8 on its own, though the stream as a whole is.
                try await server.run(
                    "i=0; while [ \"$i\" -lt 20000 ]; do printf '\\342\\202\\254\\360\\237\\230\\200'; "
                        + "i=$((i + 1)); done; printf '\\n'; "
                        + "\(server.shellInvocation) wait-for -S \(done)",
                    in: pane
                )
                try await server.wait(for: done)
                let reply = try await control.send(
                    TmuxCommand("display-message", ["-p", "alive"])
                )
                #expect(reply.lines == ["alive"])
            }
        }
    }

    @Test(
        "a rejected command closes its block with an error, not the connection",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func rejectedCommandDoesNotCloseTheConnection() async throws {
        try await withTmuxServer { server in
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                let failed = try await control.send(TmuxCommand("no-such-command"))
                #expect(failed.isError)
                #expect(failed.lines.contains { $0.contains("no-such-command") })

                // The connection survives it.
                let after = try await control.send(
                    TmuxCommand("display-message", ["-p", "alive"])
                )
                #expect(!after.isError)
                #expect(after.lines == ["alive"])
            }
        }
    }

    @Test(
        "a command that prints nothing yields an empty reply",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func silentCommandYieldsAnEmptyReply() async throws {
        try await withTmuxServer { server in
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                let reply = try await control.send(
                    TmuxCommand("set-option", ["-s", "@quiet", "yes"])
                )
                #expect(!reply.isError)
                #expect(reply.lines.isEmpty)
            }
        }
    }

    @Test(
        "two observers each see every notification, rather than half each",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func observersDoNotDivideNotifications() async throws {
        try await withTmuxServer { server in
            let counts = try await server.withControlMode(attachingTo: "bootstrap") {
                control in
                // Subscribed before the send, and out here because an
                // `async let` evaluates its initializer in the child task.
                let toFirst = control.notifications
                let toSecond = control.notifications
                async let first = Self.namesUntilWindow(toFirst)
                async let second = Self.namesUntilWindow(toSecond)
                _ = try await control.send(
                    TmuxCommand("new-window", ["-d", "-t", "bootstrap"])
                )
                return try await [first, second]
            }
            // Iterating one AsyncStream twice hands each iterator a share of
            // the elements, so the notification only one of them needed can
            // reach the other instead.
            #expect(counts.allSatisfy { $0 })
        }
    }

    private static func namesUntilWindow(
        _ notifications: ControlNotificationStream
    ) async throws -> Bool {
        for try await notification in notifications
        where notification.name.hasPrefix("window") {
            return true
        }
        return false
    }

    @Test(
        "pane output arrives as it happens, not by polling",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func paneOutputArrivesAsItHappens() async throws {
        try await withTmuxServer { server in
            let marker = "libtmux-stream-marker"
            let seen = try await server.withControlMode(attachingTo: "bootstrap") {
                control in
                // %output is only reported for a session the connection is
                // attached to, which is why this runs inside the scope rather
                // than being set up beforehand.
                _ = try await control.send(
                    TmuxCommand(
                        "send-keys",
                        ["-t", "bootstrap", "echo \(marker)", "Enter"]
                    )
                )
                for try await notification in control.notifications
                where notification.name == "output" {
                    if notification.arguments.contains(marker) { return true }
                }
                return false
            }
            #expect(seen, "pane output never reached the control connection")
        }
    }

    @Test(
        "the server volunteers what changed without being asked",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func serverVolunteersWhatChanged() async throws {
        try await withTmuxServer { server in
            let names = try await server.withControlMode(attachingTo: "bootstrap") {
                control in
                _ = try await control.send(
                    TmuxCommand("new-window", ["-d", "-t", "bootstrap"])
                )
                var seen: [String] = []
                for try await notification in control.notifications {
                    seen.append(notification.name)
                    if seen.contains(where: { $0.hasPrefix("window") }) { break }
                }
                return seen
            }
            // Which notifications a release sends varies; that it reports a
            // window appearing does not.
            #expect(names.contains { $0.hasPrefix("window") })
        }
    }

    @Test(
        "work done through control mode is visible to ordinary commands",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func controlModeWorkIsVisibleOutside() async throws {
        try await withTmuxServer { server in
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                _ = try await control.send(
                    TmuxCommand("new-session", ["-d", "-s", "made-in-control"])
                )
            }
            let sessions = try await server.sessions()
            #expect(sessions.contains { $0.name == "made-in-control" })
        }
    }

    @Test(
        "the connection closes when its scope ends",
        .enabled(if: laneSupportsControl, "control mode needs tmux 3.7"))
    func connectionClosesWithItsScope() async throws {
        try await withTmuxServer { server in
            try await server.withControlMode(attachingTo: "bootstrap") { control in
                _ = try await control.send(TmuxCommand("display-message", ["-p", "hi"]))
            }
            // The control client is gone, but the server it attached to is not.
            let clients = try await server.clients()
            #expect(clients.isEmpty)
            let running = try await server.isRunning()
            #expect(running)
        }
    }
}
