import Foundation
import LibTmux
import TmuxFixture

@main
struct ControlModeDemo {
    static func main() async {
        do {
            try await withTmuxServer { @Sendable server in
                let session = try await server.newSession(
                    named: "demo", windowName: "jobs")
                try await server.connected(attachingTo: session.id.rawValue) {
                    connected, control in
                    guard
                        let window = try await connected.snapshot().windows(
                            of: session
                        ).first
                    else {
                        throw DemoError(
                            description: "The demo session has no window.")
                    }

                    let command =
                        #"while IFS= read -r line; do "#
                        + #"printf 'Received %s\n' "$line"; done"#
                    let worker = try await connected.splitWindow(
                        window, direction: .below, shell: command)
                    // Taking the stream subscribes before the worker can reply.
                    let notifications = control.notifications
                    let message = "hello from Swift"
                    try await connected.sendKeys(
                        [message], to: worker, literally: true)
                    try await connected.sendKeys(["Enter"], to: worker)

                    let reply = try await readReply(
                        "Received \(message)", from: worker, on: connected,
                        in: notifications)
                    let panes = try await connected.panes().filter {
                        $0.windowID == window.id
                    }
                    print("Attached to \(session.name)")
                    print("\(window.name) has \(panes.count) panes")
                    print(reply)
                }
            }
        } catch {
            let message: String
            if case let TmuxError.unsupportedTmuxVersion(
                reported, required, _) = error
            {
                message =
                    "This demo requires tmux \(required) or newer."
                    + " Found \(reported)."
            } else {
                message = String(describing: error)
            }
            FileHandle.standardError.write(Data("\(message)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func readReply(
        _ expected: String, from worker: Pane, on server: Server,
        in notifications: ControlNotificationStream
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                for try await event in notifications
                where event.name == "output"
                    && event.arguments.hasPrefix("\(worker.id.rawValue) ")
                {
                    // A notification may contain only part of the reply.
                    let rows = try await server.capture(worker)
                    if let reply = rows.first(where: { $0 == expected }) {
                        return "%\(event.name) from worker\n\(reply)"
                    }
                }
                throw TmuxError.connectionClosed
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw DemoError(
                    description:
                        "Timed out waiting for the worker pane to reply.")
            }
            defer { group.cancelAll() }
            guard let reply = try await group.next() else {
                throw TmuxError.connectionClosed
            }
            return reply
        }
    }

    private struct DemoError: Error, CustomStringConvertible {
        let description: String
    }
}
