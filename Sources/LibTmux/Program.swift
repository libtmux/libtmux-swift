import Foundation

#if canImport(Glibc)
    import Glibc
#elseif canImport(Darwin)
    import Darwin
#endif

/// A signal, by its number on this system.
///
/// versionadded: 0.1.2
public struct ProgramSignal: Sendable, Hashable, CustomStringConvertible {
    /// The number the system gives the signal: 15 for `SIGTERM`.
    public let number: Int32

    public init(number: Int32) {
        self.number = number
    }

    /// `SIGHUP`, what a program receives when its terminal goes away.
    public static let hangUp = ProgramSignal(number: SIGHUP)
    /// `SIGINT`, what Control-C sends.
    public static let interrupt = ProgramSignal(number: SIGINT)
    /// `SIGKILL`, which a program cannot catch or ignore.
    public static let kill = ProgramSignal(number: SIGKILL)
    /// `SIGTERM`, the request to end that a program can catch.
    public static let terminate = ProgramSignal(number: SIGTERM)

    /// `SIGTERM` for a signal with a name here, and `signal 64` for one
    /// without.
    public var description: String {
        Self.names.first { $0.number == number }.map { "SIG" + $0.name } ?? "signal \(number)"
    }

    /// Reads a signal as tmux reports it in `pane_dead_signal`.
    ///
    /// tmux prints the number where the system has no table of signal names,
    /// as on Linux, and the name from that table where it has one: `term` on
    /// macOS and `TERM` on the BSDs.
    init?(reported text: String) {
        if let number = Int32(text) {
            guard number > 0 else { return nil }
            self.init(number: number)
            return
        }
        var name = text.uppercased()
        if name.hasPrefix("SIG") { name.removeFirst(3) }
        guard let known = Self.names.first(where: { $0.name == name }) else { return nil }
        self.init(number: known.number)
    }

    private static let names: [(name: String, number: Int32)] = {
        var names: [(name: String, number: Int32)] = [
            ("HUP", SIGHUP), ("INT", SIGINT), ("QUIT", SIGQUIT), ("ILL", SIGILL),
            ("TRAP", SIGTRAP), ("ABRT", SIGABRT), ("BUS", SIGBUS), ("FPE", SIGFPE),
            ("KILL", SIGKILL), ("USR1", SIGUSR1), ("SEGV", SIGSEGV), ("USR2", SIGUSR2),
            ("PIPE", SIGPIPE), ("ALRM", SIGALRM), ("TERM", SIGTERM), ("CHLD", SIGCHLD),
            ("CONT", SIGCONT), ("STOP", SIGSTOP), ("TSTP", SIGTSTP), ("TTIN", SIGTTIN),
            ("TTOU", SIGTTOU), ("URG", SIGURG), ("XCPU", SIGXCPU), ("XFSZ", SIGXFSZ),
            ("VTALRM", SIGVTALRM), ("PROF", SIGPROF), ("WINCH", SIGWINCH), ("IO", SIGIO),
            ("SYS", SIGSYS),
        ]
        #if canImport(Darwin)
            names += [("EMT", SIGEMT), ("INFO", SIGINFO)]
        #endif
        return names
    }()
}

/// How a program ended.
///
/// versionadded: 0.1.2
public enum ProgramExit: Sendable, Hashable {
    /// The program returned this status.
    ///
    /// A program that could not be executed reads the same as one that ran:
    /// the status is 1 when it was given arguments. A name without any is
    /// executed by `env`, which reports 126 or 127 and says why in the output.
    case exited(status: Int32)
    /// A signal ended the program.
    case signalled(ProgramSignal)

    /// Whether the program returned status 0.
    public var isSuccess: Bool { self == .exited(status: 0) }

    /// Reads `pane_dead_status` and `pane_dead_signal`. tmux fills one of the
    /// two once it has collected the program, and neither before that.
    init?(status: String, signal: String) {
        if !signal.isEmpty {
            guard let signal = ProgramSignal(reported: signal) else { return nil }
            self = .signalled(signal)
        } else if let status = Int32(status) {
            self = .exited(status: status)
        } else {
            return nil
        }
    }
}

/// The newest rows of a program's pane, and how many older ones are missing.
///
/// The end of what the program printed can be missing as well, when it exited
/// right after writing, or when the window got lower while the cursor was above
/// the last row. tmux does not report that, so nothing here does.
///
/// versionadded: 0.1.2
public struct ProgramOutput: Sendable, Hashable {
    /// The rows, from the oldest to the newest.
    public let lines: [String]
    /// The rows that scrolled off the screen or were left out of ``lines``.
    public let droppedLines: DroppedLines

    /// How many rows ahead of the ones returned are missing.
    ///
    /// tmux itself discards the oldest rows once the scrollback holds as many
    /// as the `history-limit` option allows, and counts them from 3.8 on.
    public enum DroppedLines: Sendable, Hashable {
        /// This many: 0 says that none of the older rows is missing.
        case exactly(Int)
        /// This many, and others can be missing without a count: on 3.7, while
        /// `history-limit` is 0, once somebody cleared the scrollback or the
        /// pane got another width, once the program used the alternate screen,
        /// and when it wrote on while an `after-capture-pane` hook held the
        /// count back.
        case atLeast(Int)
    }
}

/// What ``Server/runProgram(_:in:startDirectory:environment:timeout:maximumOutputLines:)``
/// hands back once the program has ended and its pane is gone.
///
/// versionadded: 0.1.2
public struct ProgramResult: Sendable, Hashable {
    /// How the program ended. After a timeout this is how it ended once it was
    /// told to: usually ``ProgramExit/signalled(_:)`` with
    /// ``ProgramSignal/terminate``.
    public let exit: ProgramExit
    /// Whether the timeout passed before the program was seen to end by
    /// itself.
    public let timedOut: Bool
    /// The newest rows of the program's pane, read after it ended.
    public let output: ProgramOutput
}

/// A program running in a pane that
/// ``Server/withProgram(_:in:startDirectory:environment:_:)`` created for it.
///
/// The scope owns the program: when its body returns or throws, or its task is
/// cancelled, the scope ends the program and removes the pane. A `Program` can
/// be handed to other tasks. A task that waits here and is cancelled stops
/// waiting, and the program keeps running for its owner.
///
/// Every call goes to tmux in a process of its own, as arguments and not as a
/// command line, so it works the same on a connected server.
///
/// A pane somebody respawned is no longer the program's: the calls throw
/// ``TmuxError/staleServerValue``, and the scope leaves the pane alone. From
/// 3.8 tmux does not show every respawn. A pane that was given the same
/// command, or none, reads as this program's once the replacement has ended or
/// closed its terminal. One that was emptied with `respawn-pane -E` does so at
/// once on 3.8, and is told apart from 3.8a on: the end reported is the
/// program's own, and the text can be somebody else's. The scope removes the
/// pane in these cases.
///
/// A command that somebody piped the pane to with `pipe-pane` loses what tmux
/// still holds for it when the pane is removed. Once the program has ended, the
/// scope therefore waits for that command to read on, for 30 seconds at most,
/// before it removes the pane. A scope whose task is cancelled does not.
///
/// The scope removes the program's pane and nobody else's. A pane that
/// somebody put in the same window, or a hook of the user's did, keeps the
/// window open. The program's pane stays as well when tmux is held up so often
/// that it never finishes an answer about it, and when it was held up at the
/// start and nothing names the process it started: the pane could be somebody
/// else's by then. The call that opened the scope then throws
/// ``TmuxError/invocationFailed(reason:)``, or the error it already had to
/// throw.
///
/// The scope lives in the process that opened it. If that process dies before
/// the scope ends, nothing removes the pane: its window stays in the session
/// with the program in it, or with the `sleep` a pane starts with when the
/// process died before the program started.
///
/// versionadded: 0.1.2
public actor Program {
    /// The pane the program runs in.
    ///
    /// Pass it to ``Server/sendKeys(_:to:literally:)`` to type into the
    /// program, or to
    /// ``Server/waitForOutput(in:matching:stoppingAt:requiringFreshOutput:startingAt:timeout:tailLimit:)``
    /// to wait for what it prints. The scope removes the pane when it ends.
    public nonisolated let pane: Pane

    private let server: Server
    /// The process tmux started for the program. It tells the program's pane
    /// from the same pane after somebody respawned it.
    private let processID: Int
    private var exit: ProgramExit?
    /// Whether a `pipe-pane` command of the user's can have output left to read.
    private var isPiped = false
    private var isReleased = false

    /// The first and the longest pause between two reads of the pane's state.
    private static let firstPause = Duration.milliseconds(10)
    private static let longestPause = Duration.milliseconds(200)
    /// How long a program has to end after each signal the scope sends it.
    static let terminationGrace = Duration.seconds(2)
    /// How long the scope waits for a `pipe-pane` command of the user's when
    /// its caller set no deadline.
    private static let pipeGrace = Duration.seconds(30)

    init(server: Server, pane: Pane, processID: Int) {
        self.server = server
        self.pane = pane
        self.processID = processID
    }

    /// Waits until the program has ended, and says how.
    ///
    /// Only this wait ends when its task is cancelled or the timeout passes:
    /// the program keeps running, and a later call waits again. Once the
    /// program has ended every call returns the same answer, also after the
    /// scope has removed the pane.
    ///
    /// - Parameter timeout: how long to wait. Omitted, the wait has no limit.
    /// - Returns: how the program ended, or `nil` when the timeout passed first.
    /// - Throws: ``TmuxError/cancelled`` when the waiting task is cancelled, and
    ///   ``TmuxError/staleServerValue`` when the pane went away, or somebody
    ///   respawned it, before the program's end was read, because tmux no
    ///   longer holds it.
    public func wait(timeout: Duration? = nil) async throws(TmuxError) -> ProgramExit? {
        let clock = ContinuousClock()
        let deadline = timeout.map { clock.now.advanced(by: $0) }
        var pause = Self.firstPause
        while true {
            if let ended = try await observe() { return ended }
            var next = pause
            if let deadline {
                let remaining = clock.now.duration(to: deadline)
                guard remaining > .zero else { return nil }
                next = min(pause, remaining)
            }
            do {
                try await Task.sleep(for: next)
            } catch {
                throw .cancelled
            }
            pause = min(pause * 2, Self.longestPause)
        }
    }

    /// Reads the newest rows the program has printed, scrollback included.
    ///
    /// The rows are the pane's, as tmux drew them, and not the bytes the
    /// program wrote: escape sequences are gone, a line longer than the pane
    /// is wide continues on the next row, spaces at the end of a row are left
    /// out, and a byte that is not UTF-8 reads as U+FFFD.
    ///
    /// Empty rows at the end are left out. tmux keeps as much scrollback as
    /// the `history-limit` option allows. One read holds 1 MiB at most: when
    /// the rows asked for hold more, the read is repeated over half as much
    /// scrollback until it fits, so fewer rows are returned. No row is
    /// returned when the screen alone holds more than that.
    /// ``ProgramOutput/droppedLines`` counts the rows that are missing for any
    /// of these reasons, or says that tmux did not count them all. A row the
    /// program cleared or drew over is not one of them.
    ///
    /// Once the program has ended, the end of what it printed can be missing
    /// when it exited right after writing, as for
    /// ``Server/runProgram(_:in:startDirectory:environment:timeout:maximumOutputLines:)``.
    ///
    /// - Parameter maximumLines: how many rows to keep, counted from the newest:
    ///   1 to `Int32.max`.
    /// - Returns: the rows, and how many older ones are missing.
    /// - Throws: ``TmuxError/staleServerValue`` when the pane is gone or holds
    ///   what somebody respawned it with.
    public func output(maximumLines: Int = 1_000) async throws(TmuxError) -> ProgramOutput {
        try await server.programOutput(pane, running: processID, maximumLines: maximumLines)
    }

    /// Asks tmux to send the program a signal, and returns without waiting for
    /// the program to end. Call ``wait(timeout:)`` to see it end.
    ///
    /// The tmux server sends the signal to the process it started in the pane,
    /// once it has seen that the process is still its own child. It does not
    /// signal that process's group, so a process the program started is not
    /// signalled by this call. A program that has already ended is left alone.
    /// The call does not say whether the signal reached the program.
    ///
    /// On Linux the server finds its child in `/proc`. In a container whose
    /// `/proc` shows the processes of another PID namespace it does not, and no
    /// signal is sent. A program that runs into its timeout, or is still
    /// running when its scope ends, ends with its pane then, and the call
    /// throws ``TmuxError/invocationFailed(reason:)`` once it has waited for
    /// both signals.
    ///
    /// - Parameter signal: the signal to send. Omitted, it is
    ///   ``ProgramSignal/terminate``, which a program can catch to shut down.
    /// - Throws: ``TmuxError/staleServerValue`` when the pane went away, or
    ///   somebody respawned it, before the program's end was read. No signal
    ///   is sent then.
    public func terminate(with signal: ProgramSignal = .terminate) async throws(TmuxError) {
        // A process ID has no meaning once tmux has collected the program.
        guard try await observe() == nil else { return }
        try await server.signalProgram(in: pane, running: processID, with: signal)
    }

    /// How the program ended, or `nil` while it runs.
    private func observe() async throws(TmuxError) -> ProgramExit? {
        if let exit { return exit }
        let ended: ProgramEnd?
        do {
            ended = try await server.programEnd(in: pane, running: processID)
        } catch {
            // Another call can read the end while this read is on its way,
            // and the scope can remove the pane before this read reaches
            // tmux. The end is known then, whatever this read met.
            if let exit { return exit }
            throw error
        }
        if let ended {
            exit = ended.exit
            isPiped = ended.isPiped
        }
        return exit
    }

    /// Ends a program that is still running: `SIGTERM`, and `SIGKILL` when it
    /// has not ended within the grace period.
    func end() async throws(TmuxError) -> ProgramExit {
        for signal in [ProgramSignal.terminate, .kill] {
            try await terminate(with: signal)
            if let ended = try await wait(timeout: Self.terminationGrace) { return ended }
        }
        throw .invocationFailed(reason: "tmux reported no end of the program after SIGKILL")
    }

    /// Ends the program if it still runs and removes its pane.
    ///
    /// Runs in a task of its own, so a caller that was cancelled still gets its
    /// pane removed: a cancelled task cannot run the tmux commands this takes.
    ///
    /// - Parameter deadline: how long to wait for a `pipe-pane` command of the
    ///   user's. Omitted, it is ``pipeGrace``. A cancelled caller waits for none.
    /// - Returns: what kept the pane from being removed, or `nil`.
    func release(by deadline: ContinuousClock.Instant? = nil) async -> TmuxError? {
        let cancellation = ProgramCancellation()
        return await withTaskCancellationHandler {
            await Task { await self.settle(by: deadline, unless: cancellation) }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func settle(
        by deadline: ContinuousClock.Instant?,
        unless cancellation: ProgramCancellation
    ) async -> TmuxError? {
        guard !isReleased else { return nil }
        isReleased = true
        var failure: TmuxError?
        do {
            _ = try await end()
            await finishPipe(by: deadline, unless: cancellation)
        } catch {
            failure = error
        }
        do {
            try await server.removeProgramPane(pane, running: processID)
        } catch {
            failure = failure ?? error
        }
        guard let failure else { return nil }
        // A pane that is already gone, with or without its daemon, is the
        // state this was asked for. A pane somebody respawned reads as gone
        // too, and what runs in it now is not the scope's to end or remove.
        if failure == .staleServerValue || failure == .serverRestarted { return nil }
        if await server.hasLostDaemon() { return nil }
        return failure
    }

    /// Waits for a command that somebody piped the pane to.
    ///
    /// Removing the pane throws away what tmux still holds for that command.
    /// tmux calls the pane dead only once nothing is left, neither for the
    /// command nor in the terminal, and it does not say how much that is.
    /// https://github.com/tmux/tmux/blob/3.7/window.c#L372-L384
    private func finishPipe(
        by deadline: ContinuousClock.Instant?,
        unless cancellation: ProgramCancellation
    ) async {
        let clock = ContinuousClock()
        let deadline = deadline ?? clock.now.advanced(by: Self.pipeGrace)
        var pause = Self.firstPause
        while isPiped, !cancellation.isCancelled {
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { return }
            try? await Task.sleep(for: min(pause, remaining))
            pause = min(pause * 2, Self.longestPause)
            // The removal meets what an error here is about.
            let now = try? await server.programEnd(in: pane, running: processID)
            isPiped = now?.isPiped ?? false
        }
    }
}

/// What tmux says about a program that has ended.
private struct ProgramEnd {
    let exit: ProgramExit
    /// Whether the pane is piped to a command and tmux does not call it dead.
    let isPiped: Bool
}

extension Server {
    // MARK: Running a program

    /// Runs a program to its end in a pane of its own and returns how it ended
    /// and what it printed.
    ///
    /// The arguments reach the program as they are written: tmux executes the
    /// first one with the rest as its arguments, and no shell reads them. The
    /// program runs in a pane in a new window of `session`, and this call
    /// removes the pane before it returns or throws, with the exceptions
    /// ``Program`` lists. Nothing else in the session is changed.
    ///
    /// Cancelling the task ends the program and removes the pane, and the call
    /// throws ``TmuxError/cancelled``. A task that is cancelled before the
    /// program was launched does not launch it.
    ///
    /// The call needs tmux 3.7 or newer and is refused on an older daemon
    /// before it creates anything.
    ///
    /// The output is what the pane holds once the program has ended: rows as
    /// tmux drew them, as for ``Program/output(maximumLines:)``, and not the
    /// bytes the program wrote. Its end can be missing when the program exits
    /// right after writing. That was seen on every tmux release tested, 3.8
    /// included. The exit status and signal are exact.
    ///
    /// The call waits for the program and not for a process it leaves behind.
    /// What such a process prints later is not in the output, and its terminal
    /// closes with the pane. When somebody piped the pane to a command that has
    /// not read everything yet, the call returns once it has, or when `timeout`
    /// passes, or after 30 seconds without one. The exit is the program's own
    /// either way.
    ///
    /// The pane is removed by this process. If it dies before the call
    /// returns, the window stays in the session, as for ``Program``.
    ///
    /// - Parameters:
    ///   - arguments: the executable, then its arguments. A name with no
    ///     slash in it is looked up on the `PATH` of this process, which tmux
    ///     gives the pane. tmux takes a command of 16 KiB at most, which the
    ///     arguments share with the directory, the variables and the checks
    ///     sent ahead of them: a longer one throws
    ///     ``TmuxError/commandTooLarge(actualBytes:maximumBytes:)`` and
    ///     nothing is left behind.
    ///   - session: the session whose new window holds the program.
    ///   - startDirectory: where the program starts. Omitted, tmux chooses, as
    ///     it does for a new window. tmux starts the program in the home
    ///     directory when it cannot enter the one given.
    ///   - environment: variables set for the program, added to the
    ///     environment tmux gives the pane. tmux replaces a `PATH` given here
    ///     with the one this process has. Each variable is an argument of the
    ///     `tmux` client that starts the program, and the process list shows
    ///     it while that client runs.
    ///   - timeout: how long the program may run. When it passes, the program
    ///     is sent `SIGTERM`, then `SIGKILL` if it is still running two seconds
    ///     later, and the result says so. Omitted, there is no limit.
    ///   - maximumOutputLines: how many rows of output to return, counted from
    ///     the newest. Fewer are returned when they hold more than 1 MiB, as
    ///     for ``Program/output(maximumLines:)``, and the result keeps the
    ///     exit either way.
    /// - Throws: ``TmuxError/unsupportedTmuxVersion(reported:required:operation:)``
    ///   before any pane is created when the daemon is older than tmux 3.7,
    ///   and ``TmuxError/invocationFailed(reason:)`` before any pane is created
    ///   when `maximumOutputLines` is below 1 or above `Int32.max`.
    ///
    /// versionadded: 0.1.2
    public func runProgram(
        _ arguments: [String],
        in session: Session,
        startDirectory: String? = nil,
        environment: [String: String] = [:],
        timeout: Duration? = nil,
        maximumOutputLines: Int = 1_000
    ) async throws(TmuxError) -> ProgramResult {
        // Checked before anything is created: a count the read would refuse
        // is known now, not once the program has run to its end.
        try Self.requireRowCount(maximumOutputLines)
        let program = try await startProgram(
            arguments, in: session, startDirectory: startDirectory, environment: environment)
        let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
        let outcome: Result<ProgramResult, TmuxError>
        do {
            let finished = try await program.wait(timeout: timeout)
            let exit: ProgramExit
            if let finished { exit = finished } else { exit = try await program.end() }
            let output = try await program.output(maximumLines: maximumOutputLines)
            outcome = .success(
                ProgramResult(exit: exit, timedOut: finished == nil, output: output))
        } catch {
            outcome = .failure(error)
        }
        let cleanup = await program.release(by: deadline)
        let result = try outcome.get()
        if let cleanup { throw cleanup }
        return result
    }

    /// Starts a program in a pane of its own and runs `body` with it.
    ///
    /// The arguments reach the program as they are written, as for
    /// ``runProgram(_:in:startDirectory:environment:timeout:maximumOutputLines:)``.
    /// The scope owns the program. When `body` returns or throws, a program
    /// that is still running is sent `SIGTERM`, then `SIGKILL` if it has not
    /// ended two seconds later, and its pane is removed before this call
    /// returns. Cancelling the task that called this does the same once `body`
    /// has thrown, which a suspended ``Program/wait(timeout:)`` does at once.
    /// A task that is cancelled before the program was launched does not launch
    /// it, and `body` does not run.
    ///
    /// An error `body` throws is rethrown as it is. An error from removing the
    /// pane is thrown only when `body` returned.
    ///
    /// The call needs tmux 3.7 or newer and is refused on an older daemon
    /// before it creates anything or runs `body`.
    ///
    /// - Parameters:
    ///   - arguments: the executable, then its arguments.
    ///   - session: the session whose new window holds the program.
    ///   - startDirectory: where the program starts.
    ///   - environment: variables set for the program.
    ///   - body: the work to do while the program runs.
    /// - Returns: whatever `body` returned.
    /// - Throws: ``TmuxError/unsupportedTmuxVersion(reported:required:operation:)``
    ///   before any pane is created when the daemon is older than tmux 3.7.
    ///
    /// versionadded: 0.1.2
    public func withProgram<Result: Sendable>(
        _ arguments: [String],
        in session: Session,
        startDirectory: String? = nil,
        environment: [String: String] = [:],
        _ body: @escaping @Sendable (Program) async throws -> Result
    ) async throws -> Result {
        let program = try await startProgram(
            arguments, in: session, startDirectory: startDirectory, environment: environment)
        let result: Result
        do {
            result = try await body(program)
        } catch {
            // The body's error is the one the caller asked about, so a failed
            // cleanup after it does not replace it.
            _ = await program.release()
            throw error
        }
        if let cleanup = await program.release() { throw cleanup }
        return result
    }

    /// Creates the pane and starts the program in it.
    ///
    /// The steps run in a task of their own. A tmux client that is stopped by
    /// cancellation can leave the window it asked for behind with nothing
    /// holding its ID, so a step that has begun finishes. A caller that was
    /// cancelled meanwhile gets the pane removed, and no program is started
    /// for one that was cancelled before the launch.
    func startProgram(
        _ arguments: [String],
        in session: Session,
        startDirectory: String?,
        environment: [String: String]
    ) async throws(TmuxError) -> Program {
        var launch = try environmentFlags(environment)
        if let startDirectory { launch += ["-c", tmuxLiteralArgument(startDirectory)] }
        launch += ["--"] + (try Self.programCommand(arguments))

        let server = self
        let cancellation = ProgramCancellation()
        let started = await withTaskCancellationHandler {
            await Task { [launch] in
                await server.acquiredProgram(launch, in: session, unless: cancellation)
            }.value
        } onCancel: {
            cancellation.cancel()
        }
        let program = try started.get()
        guard !Task.isCancelled else {
            _ = await program.release()
            throw .cancelled
        }
        return program
    }

    private func acquiredProgram(
        _ launch: [String],
        in session: Session,
        unless cancellation: ProgramCancellation
    ) async -> Result<Program, TmuxError> {
        do {
            return .success(
                try await acquireProgram(launch, in: session, unless: cancellation))
        } catch {
            return .failure(error)
        }
    }

    /// - Parameter launch: what follows the target in `respawn-pane`: its
    ///   flags, `--` and the program.
    private func acquireProgram(
        _ launch: [String],
        in session: Session,
        unless cancellation: ProgramCancellation
    ) async throws(TmuxError) -> Program {
        let (pane, mark) = try await waitingPane(in: session, unless: cancellation)
        let waiting = ProgramFence.pane(pane.id, waitingFor: mark, of: session.incarnation)
        do {
            try await keepPaneOfEndedProgram(pane.id, fencedBy: waiting)
        } catch {
            _ = await removedProgramPane(pane.id, fencedBy: waiting)
            throw error
        }
        let processID = try await launchedProcess(
            launch, in: pane.id, waitingFor: mark, fencedBy: waiting, unless: cancellation)
        return Program(server: self, pane: pane, processID: processID)
    }

    /// Opens a window whose pane only waits.
    ///
    /// The pane starts with a program that waits because `remain-on-exit` has
    /// to be on before the real program can end, or one that ends at once
    /// takes the pane and its exit status with it.
    ///
    /// The window is there even when tmux's answer is not: the client can
    /// die, and a server that is held up cuts the answer short. The command
    /// that waits therefore carries a mark, and the pane is looked up by the
    /// whole command when the answer does not name it. A hook of the user's
    /// can read the command and print or start something that holds the mark.
    ///
    /// - Returns: the pane, and the mark.
    private func waitingPane(
        in session: Session,
        unless cancellation: ProgramCancellation
    ) async throws(TmuxError) -> (Pane, String) {
        var request = ProgramRequest()
        let isWaiting = ProgramFence.isWaiting(for: request.mark)
        let description = [Pane.projection.template]
        request.commands = [
            [
                "new-window", "-d", "-P", "-F",
                request.row("pane", [isWaiting.text] + description),
                "-t", session.id.rawValue, "--",
            ] + ProgramFence.waitingCommand(for: request.mark)
        ]
        let fence = ProgramFence.session(session)
        var row: ProgramRow?
        var failure: TmuxError
        do {
            let answer = try await programAnswer(
                to: request, fencedBy: fence, requiring: [.ownedProgram, .programArguments],
                unless: cancellation)
            row = answer.rows.first { $0.fields.first == "1" }
            failure = .invocationFailed(reason: answer.reason)
        } catch {
            switch error {
            // The command may have reached tmux all the same.
            case .invocationFailed, .outputLimitExceeded: failure = error
            default: throw error
            }
        }
        var id = row?.fields.dropFirst().first.flatMap(PaneID.init(rawValue:))
        if id == nil {
            do {
                id = try await pane(waitingFor: request.mark, fencedBy: fence)
            } catch {
                // What went wrong first is the error to report.
                throw failure
            }
        }
        guard let id else { throw failure }

        let waiting = ProgramFence.pane(id, waitingFor: request.mark, of: session.incarnation)
        do {
            let fields: [String]
            if let row, row.isComplete {
                fields = Array(row.fields.dropFirst())
            } else {
                fields = try await programRow(description, of: id, fencedBy: waiting)
            }
            return (try describedPane(fields), request.mark)
        } catch {
            // Only the program that waits is in the window, and what kept its
            // description from being read is the error to report.
            _ = await removedProgramPane(id, fencedBy: waiting)
            throw error
        }
    }

    /// The pane that waits for `mark`, or `nil` when tmux listed every pane in
    /// full and not exactly one does.
    private func pane(
        waitingFor mark: String,
        fencedBy fence: ProgramFence
    ) async throws(TmuxError) -> PaneID? {
        for _ in 1...Support.Versions.heldUpAttempts {
            var request = ProgramRequest()
            request.commands = [
                [
                    "list-panes", "-a", "-F",
                    request.row(
                        "pane", [ProgramFence.isWaiting(for: mark).text, "#{pane_id}"]),
                ]
            ]
            let answer = try await programAnswer(to: request, fencedBy: fence)
            // A row tmux gave up on at once is empty.
            guard answer.isFinished, answer.rows.allSatisfy(\.isComplete),
                !answer.lines.contains("")
            else { continue }
            // A pane is listed once for each session its window is linked to.
            let found = Set(answer.rows.filter { $0.fields.first == "1" }.map(\.fields.last))
            guard found.count == 1, let id = found.first else { return nil }
            return id.flatMap(PaneID.init(rawValue:))
        }
        throw Support.Versions.heldUp
    }

    /// Reads the fields `new-window` printed about its pane.
    private func describedPane(_ fields: [String]) throws(TmuxError) -> Pane {
        let rows: [FormatRow]
        do {
            rows = try Pane.projection.decode(
                Array(fields.joined(separator: ProgramRequest.separator).utf8))
        } catch {
            throw .decodingFailed(error)
        }
        guard let row = rows.first else {
            throw .invocationFailed(reason: "tmux did not describe the pane it created")
        }
        return Pane(row: row, endpoint: endpoint)
    }

    /// Has tmux keep a pane, and the exit status, once what runs in it ends.
    private func keepPaneOfEndedProgram(
        _ id: PaneID,
        fencedBy fence: ProgramFence
    ) async throws(TmuxError) {
        var request = ProgramRequest()
        request.commands = [
            ["set-option", "-p", "-t", id.rawValue, "remain-on-exit", "on"],
            // tmux writes a line into a dead pane by default, below the
            // program's output; the output is returned as printed.
            ["set-option", "-p", "-t", id.rawValue, "remain-on-exit-format", ""],
        ]
        var failure = Support.Versions.heldUp
        // A held-up server reads the name of an option as empty and refuses it.
        for _ in 1...Support.Versions.heldUpAttempts {
            let answer = try await programAnswer(to: request, fencedBy: fence)
            if answer.isFinished { return }
            failure = answer.failure(of: "set-option")
        }
        throw failure
    }

    /// Starts the program in the pane that waits.
    ///
    /// Everything later tells the pane from one that somebody respawned by the
    /// process this returns, so it is one that tmux named right behind the
    /// launch. When tmux gave up on both the record and its answer, or a hook
    /// of the user's could have let somebody respawn the pane between the two,
    /// nothing says whose process is there. The pane is left alone then.
    ///
    /// - Returns: the process tmux started.
    private func launchedProcess(
        _ launch: [String],
        in id: PaneID,
        waitingFor mark: String,
        fencedBy waiting: ProgramFence,
        unless cancellation: ProgramCancellation
    ) async throws(TmuxError) -> Int {
        let target = id.rawValue
        let server = waiting.incarnation
        let formats = ProgramStart.formats(waitingFor: mark, server: server.processID)
        // `respawn-pane` runs no hook, so nothing comes between it and the
        // command after it. That one records all there is to know about the
        // start: a hook of the user's can hold back the commands that follow
        // until the program has ended, or until another client has respawned
        // the pane.
        var request = ProgramRequest()
        request.commands = [
            ["respawn-pane", "-k", "-t", target] + launch,
            ProgramStart.record("#{pane_pid}", in: target),
            ["display-message", "-p", "-t", target, request.row("start", formats)],
        ]
        var own: ProgramStart?
        var failure = Support.Versions.heldUp
        do {
            let answer = try await programAnswer(
                to: request, fencedBy: waiting, unless: cancellation)
            own = ProgramStart(answer.row("start"))
            if !answer.isFinished { failure = .invocationFailed(reason: answer.reason) }
        } catch {
            if error == .staleServerValue || error == .serverRestarted { throw error }
            failure = error
        }
        let start: ProgramStart
        if let own {
            start = own
        } else {
            // The launch may have reached tmux all the same.
            do {
                let fields = try await programRow(
                    formats, of: id, fencedBy: .pane(id, of: server))
                guard let asked = ProgramStart(fields) else { throw failure }
                start = asked
            } catch {
                // What went wrong first is the error to report.
                throw failure
            }
        }
        if start.isWhole, let process = Int(start.recorded) { return process }

        var process = start.recorded
        if process.isEmpty, own != nil, !start.isHooked { process = start.process }
        if !process.isEmpty, !start.process.isEmpty, process != start.process {
            throw .staleServerValue
        }
        guard process == start.process, let processID = Int(process) else {
            if own == nil {
                // tmux refused the launch: the pane still waits, or it holds
                // nothing when tmux had ended what waited.
                _ = await removedProgramPane(
                    id, fencedBy: start.isWaiting ? waiting : .emptyPane(id, of: server))
            }
            throw failure
        }
        do {
            try await recordStart(start, of: processID, in: id, on: server, reading: formats)
        } catch {
            if error != .staleServerValue, error != .serverRestarted {
                _ = await removedProgramPane(
                    id, fencedBy: .pane(id, running: processID, of: server))
            }
            throw error
        }
        return processID
    }

    /// Makes the record of a start again after tmux gave up on it.
    ///
    /// From 3.8 tmux names no process for a pane whose program has ended, so
    /// the command says whether the pane is still the one that was started.
    private func recordStart(
        _ start: ProgramStart,
        of processID: Int,
        in id: PaneID,
        on server: ServerIncarnation,
        reading formats: [String]
    ) async throws(TmuxError) {
        let process = String(processID)
        let fence = ProgramFence(
            incarnation: server, target: id.rawValue,
            condition: FormatCondition(
                text: "#{||:#{==:#{pane_pid},\(process)},#{==:#{pane_pid},}}"))
        for _ in 1...Support.Versions.heldUpAttempts {
            var request = ProgramRequest()
            request.commands = [
                ProgramStart.record(process, in: id.rawValue),
                ["display-message", "-p", "-t", id.rawValue, request.row("start", formats)],
            ]
            let answer = try await programAnswer(to: request, fencedBy: fence)
            guard let now = ProgramStart(answer.row("start")) else { continue }
            guard now.process.isEmpty || now.process == process, now.command == start.command
            else { throw .staleServerValue }
            if now.isWhole, now.recorded == process { return }
        }
        throw Support.Versions.heldUp
    }

    /// The argument vector tmux is given for `arguments`.
    ///
    /// tmux executes two or more arguments directly, and hands a single one to
    /// the default shell as a command line. A program with no arguments is
    /// therefore started by `env`, which executes it in its own place, prints
    /// nothing when it can and changes no variable. A shell can print: bash
    /// warns of a locale that is not installed, and `SHELLOPTS` can have it
    /// show what it runs.
    ///
    /// `env` reads a name with `=` in it as a variable. `nice` does not, and
    /// executes the program the same way.
    static func programCommand(_ arguments: [String]) throws(TmuxError) -> [String] {
        guard let executable = arguments.first, !executable.isEmpty else {
            throw .invocationFailed(reason: "a program needs an executable")
        }
        guard arguments.allSatisfy({ !$0.contains("\0") }) else {
            throw .invocationFailed(reason: "a program argument cannot contain a NUL byte")
        }
        guard arguments.count == 1 else { return arguments }
        let starter = executable.contains("=") ? ["nice", "-n", "0"] : ["/usr/bin/env"]
        return starter + ["--", executable]
    }

    /// How the program in `pane` ended, or `nil` while it runs.
    fileprivate func programEnd(
        in pane: Pane,
        running processID: Int
    ) async throws(TmuxError) -> ProgramEnd? {
        let fields = try await programRow(
            [
                "#{pane_dead_status}", "#{pane_dead_signal}",
                "#{?pane_dead,0,#{?pane_pipe,1,0}}",
            ], of: pane.id, fencedBy: .pane(pane, running: processID))
        guard fields.count == 3 else {
            throw .invocationFailed(reason: "tmux returned an invalid program state")
        }
        // Both are empty until tmux has collected the program, also once the
        // program has closed its terminal and keeps running.
        if fields[0].isEmpty, fields[1].isEmpty { return nil }
        guard let ended = ProgramExit(status: fields[0], signal: fields[1]) else {
            throw .invocationFailed(reason: "tmux reported an unreadable program exit")
        }
        return ProgramEnd(exit: ended, isPiped: fields[2] == "1")
    }

    /// What `formats` read in a pane, asked for until tmux answers in full.
    private func programRow(
        _ formats: [String],
        of id: PaneID,
        fencedBy fence: ProgramFence
    ) async throws(TmuxError) -> [String] {
        for _ in 1...Support.Versions.heldUpAttempts {
            var request = ProgramRequest()
            request.commands = [
                ["display-message", "-p", "-t", id.rawValue, request.row("row", formats)]
            ]
            let answer = try await programAnswer(to: request, fencedBy: fence)
            if let row = answer.row("row") { return row.fields }
            guard answer.isFinished else { throw answer.failure(of: "display-message") }
        }
        throw Support.Versions.heldUp
    }

    /// Has the tmux server signal the process it started in `pane`.
    ///
    /// The server runs `kill` itself, so the number is used where it means
    /// something. It is the one tmux gave the process it started: from 3.8
    /// `#{pane_pid}` is empty once the program has closed its terminal, which
    /// a program that ignores `SIGHUP` outlives.
    fileprivate func signalProgram(
        in pane: Pane,
        running processID: Int,
        with signal: ProgramSignal
    ) async throws(TmuxError) {
        guard signal.number > 0 else {
            throw .invocationFailed(reason: "a signal number is positive")
        }
        let script = Self.signalScript(
            signal, to: processID, childOf: pane.incarnation.processID)
        var request = ProgramRequest()
        // tmux drops what an `if-shell` prints, and runs nothing when it exits
        // 1 and no other command is given. What `run-shell` prints, and a
        // status other than 0, tmux draws over a pane or writes to the client,
        // and a 3.7 server crashes when that client has died. The script
        // prints nothing, and its shell can still fail or be killed.
        // https://github.com/tmux/tmux/blob/3.7/cmd-run-shell.c#L79-L105
        // https://github.com/tmux/tmux/blob/3.7/file.c#L183-L191
        request.commands = [
            ["if-shell", "-b", "-t", pane.id.rawValue, "/bin/sh -c '\(script); exit 1'", ""]
        ]
        let answer = try await programAnswer(
            to: request, fencedBy: .pane(pane, running: processID))
        guard answer.isFinished else { throw answer.failure(of: "if-shell") }
    }

    /// `sh` that signals a process while it is a child of `parent`.
    ///
    /// Once tmux has collected a process, the system can give its number to
    /// another one. The program is a child of the tmux server, so a process
    /// with another parent is not it. What another pane was started with is a
    /// child too, and is not told apart when it has got the number.
    ///
    /// `ps` is not on every Linux, and `/proc` is only there.
    /// tmux expands the script as a format and hands it over in single quotes,
    /// so it holds no `#` and no quote of that kind.
    static func signalScript(
        _ signal: ProgramSignal,
        to processID: Int,
        childOf parent: Int
    ) -> String {
        """
        parent=; \
        if [ -r /proc/\(processID)/status ]; then \
        while read -r key value; do [ "$key" = PPid: ] && parent=$value; done \
        < /proc/\(processID)/status; \
        else parent=$(ps -o ppid= -p \(processID)); fi; \
        [ "$((parent))" = \(parent) ] && kill -\(signal.number) \(processID) 2>/dev/null; :
        """
    }

    /// tmux reads the count of rows as a C `int`.
    static func requireRowCount(_ maximumLines: Int) throws(TmuxError) {
        guard maximumLines > 0, maximumLines <= Int(Int32.max) else {
            throw .invocationFailed(
                reason: "a bounded capture needs 1 to \(Int32.max) lines")
        }
    }

    /// The newest rows of `pane`, without the empty rows at the end.
    ///
    /// One read holds 1 MiB at most. When the rows asked for hold more, the
    /// read is repeated over half as much scrollback until it fits, so the
    /// caller gets the newest rows and a count of the others. An error here
    /// would cost `runProgram` the exit it already holds.
    fileprivate func programOutput(
        _ pane: Pane,
        running processID: Int,
        maximumLines: Int
    ) async throws(TmuxError) -> ProgramOutput {
        try Self.requireRowCount(maximumLines)
        var scrollback = maximumLines
        while true {
            do {
                return try await programRows(
                    pane, running: processID, scrollback: scrollback, maximumLines: maximumLines)
            } catch {
                guard case .outputLimitExceeded = error else { throw error }
                guard scrollback > 0 else { break }
                scrollback /= 2
            }
        }
        // The screen alone holds more than one read may, so no row is
        // returned and every row counts as left out.
        let history = try ProgramHistory(
            try await programRow(
                ProgramHistory.formats, of: pane.id, fencedBy: .pane(pane, running: processID)))
        return ProgramOutput(
            lines: [], droppedLines: history.dropped(history.size + history.height))
    }

    /// Reads the screen of `pane` and `scrollback` rows above it, and keeps
    /// the newest `maximumLines` of them.
    private func programRows(
        _ pane: Pane,
        running processID: Int,
        scrollback: Int,
        maximumLines: Int
    ) async throws(TmuxError) -> ProgramOutput {
        let id = pane.id.rawValue
        let holds = ProgramFence.holds(processID, of: pane.incarnation)
        var earlier: ProgramHistory?
        for _ in 1...Support.Versions.heldUpAttempts {
            // One invocation reads the rows and the scrollback's length, so
            // the count of rows left out belongs to the rows returned. The
            // rows come first: a hook of the user's can print after any
            // command, and nothing tells its lines from the program's.
            var request = ProgramRequest()
            request.commands = [
                ["capture-pane", "-p", "-t", id, "-S", "-\(scrollback)", "-E", "-"],
                [
                    "display-message", "-p", "-t", id,
                    request.row(
                        "history",
                        ProgramHistory.formats + ["#{?after-capture-pane,1,0}", holds.text]),
                ],
            ]
            let answer = try await programAnswer(
                to: request, fencedBy: .pane(pane, running: processID),
                perStreamOutputLimit: Self.captureOutputByteLimit)
            guard answer.isFinished else { throw answer.failure(of: "capture-pane") }
            guard let row = answer.row("history") else { continue }
            // A hook of the user's can hold the count back until somebody has
            // respawned the pane.
            guard row.fields.last == "1" else { throw .staleServerValue }
            let isHooked = row.fields.dropLast().last != "0"
            let history = try ProgramHistory(row.fields.dropLast(2))
            // Behind a hook, the count can be ahead of the rows: the program
            // writes on meanwhile. The rows were there then that the answer
            // before this one had counted, and the count is exact when it has
            // not changed since.
            defer { earlier = history }
            guard let counted = isHooked ? earlier : history, counted.size <= history.size,
                counted.height == history.height
            else { continue }
            // tmux prints a row for each it was asked for. Fewer are the
            // screen alone, from a server that was held up while it read how
            // far back to start, and more are what a hook of the user's
            // printed.
            let printed = answer.lines[..<row.line]
            let read = min(scrollback, counted.size)
            guard printed.count >= read + counted.height else { continue }
            var rows = Array(printed.prefix(read + counted.height))
            while rows.last?.isEmpty == true { rows.removeLast() }
            let kept = rows.suffix(maximumLines)
            return ProgramOutput(
                lines: Array(kept),
                droppedLines: counted.dropped(
                    counted.size - read + rows.count - kept.count, isCurrent: counted == history))
        }
        throw Support.Versions.heldUp
    }

    /// Removes the pane a program ran in, and with it the window made for it.
    fileprivate func removeProgramPane(
        _ pane: Pane,
        running processID: Int
    ) async throws(TmuxError) {
        let fence = ProgramFence.pane(pane, running: processID)
        if let failure = await removedProgramPane(pane.id, fencedBy: fence) {
            throw failure
        }
    }

    /// - Returns: what kept the pane from being removed, or `nil`.
    private func removedProgramPane(
        _ id: PaneID,
        fencedBy fence: ProgramFence
    ) async -> TmuxError? {
        do {
            var request = ProgramRequest()
            request.commands = [["kill-pane", "-t", id.rawValue]]
            let answer = try await programAnswer(to: request, fencedBy: fence)
            return answer.isFinished ? nil : answer.failure(of: "kill-pane")
        } catch {
            return error
        }
    }

    /// What a program command is checked against before it runs: the daemon
    /// its value was read from, and a target that is still there and still
    /// holds what the command is meant for.
    private struct ProgramFence {
        let incarnation: ServerIncarnation
        let target: String
        let condition: FormatCondition

        static func session(_ session: Session) -> Self {
            Self(
                incarnation: session.incarnation, target: session.id.rawValue,
                condition: .equals("session_id", session.id.rawValue))
        }

        static func pane(_ id: PaneID, of incarnation: ServerIncarnation) -> Self {
            Self(
                incarnation: incarnation, target: id.rawValue,
                condition: .equals("pane_id", id.rawValue))
        }

        /// A pane that still holds what waits for the program.
        static func pane(
            _ id: PaneID,
            waitingFor mark: String,
            of incarnation: ServerIncarnation
        ) -> Self {
            Self(
                incarnation: incarnation, target: id.rawValue,
                condition: .all(.equals("pane_id", id.rawValue), isWaiting(for: mark)))
        }

        /// A pane that holds nothing and has held nothing since its last start,
        /// as `respawn-pane` leaves one when it cannot start a process. 3.7
        /// says -1 for the process then.
        static func emptyPane(_ id: PaneID, of incarnation: ServerIncarnation) -> Self {
            Self(
                incarnation: incarnation, target: id.rawValue,
                condition: .all(
                    .equals("pane_id", id.rawValue),
                    FormatCondition(text: "#{||:#{==:#{pane_pid},},#{==:#{pane_pid},-1}}"),
                    .equals("pane_dead_status", ""), .equals("pane_dead_signal", ""),
                    .equals(startOption, "")))
        }

        /// What a window waits with, as tmux spells it in `pane_start_command`.
        static func waitingCommand(for mark: String) -> [String] {
            ["/usr/bin/env", "LIBTMUX_PROGRAM=\(mark)", "sleep", "2147483647"]
        }

        static func isWaiting(for mark: String) -> FormatCondition {
            .equals("pane_start_command", waitingCommand(for: mark).joined(separator: " "))
        }

        /// A pane that still holds the process the library started in it.
        ///
        /// tmux keeps a pane's ID when somebody respawns the pane, so the ID
        /// alone would let a command meant for the program reach what
        /// replaced it. The process ID tells the two apart.
        ///
        /// From 3.8 tmux reports no process ID for a pane whose terminal is
        /// closed, and the program's own pane is in that state once the
        /// program has ended or has closed its terminal. A pane without one
        /// passes when the command it was started with is still the one tmux
        /// recorded at the launch, which a respawn with another command
        /// changes, and it still names a terminal. After 3.8 itself, a pane
        /// that was emptied with `respawn-pane -E` names none, and tmux would
        /// never report an end for it.
        /// https://github.com/tmux/tmux/blob/3.8a/spawn.c#L459-L467
        ///
        /// Nothing tells a pane that was respawned with the same command or
        /// with none once its terminal is closed as well, nor one that 3.8
        /// emptied.
        static func holds(
            _ processID: Int,
            of incarnation: ServerIncarnation
        ) -> FormatCondition {
            let recorded = "\(processID) #{pane_start_command} \(incarnation.processID)"
            let withoutTerminal = FormatCondition.all(
                .equals("pane_pid", ""), FormatCondition(text: "#{!=:#{pane_tty},}"),
                FormatCondition(text: "#{==:#{\(startOption)},\(recorded)}"))
            let isRunning = FormatCondition.equals("pane_pid", processID)
            return FormatCondition(text: "#{||:\(isRunning.text),\(withoutTerminal.text)}")
        }

        /// The pane option that holds how the program was started: its process
        /// ID, the command as tmux spells it in `pane_start_command`, and the
        /// server's process ID, without which tmux gave up on the record.
        static let startOption = "@libtmux-program-start"

        static func pane(_ pane: Pane, running processID: Int) -> Self {
            .pane(pane.id, running: processID, of: pane.incarnation)
        }

        static func pane(
            _ id: PaneID,
            running processID: Int,
            of incarnation: ServerIncarnation
        ) -> Self {
            Self(
                incarnation: incarnation, target: id.rawValue,
                condition: .all(
                    .equals("pane_id", id.rawValue), holds(processID, of: incarnation)))
        }
    }

    /// What tmux says about the start of a program, and of its pane.
    private struct ProgramStart {
        /// The process the record names. The launch makes the record right behind
        /// the program's start, so it is the program's.
        let recorded: String
        /// Whether tmux read the record's formats to their end.
        let isWhole: Bool
        /// The process in the pane. A hook of the user's can have let somebody
        /// respawn the pane since the record was made.
        let process: String
        /// Whether the pane still waits for its program.
        let isWaiting: Bool
        /// Whether a hook of the user's runs once the record has been made.
        let isHooked: Bool
        /// The command in the pane, as tmux spells it.
        let command: String

        /// Makes the record. tmux escapes a line break in the command.
        ///
        /// `-q` keeps a name that a held-up server reads as empty from ending the
        /// list, which would hide that the program has started.
        static func record(_ process: String, in target: String) -> [String] {
            [
                "set-option", "-p", "-q", "-F", "-t", target, ProgramFence.startOption,
                "\(process) #{pane_start_command} #{pid}",
            ]
        }

        static func formats(waitingFor mark: String, server processID: Int) -> [String] {
            [
                // The process ID ends at the first space.
                "#{=12:\(ProgramFence.startOption)}",
                "#{m:* \(processID),#{\(ProgramFence.startOption)}}",
                "#{pane_pid}", ProgramFence.isWaiting(for: mark).text, "#{?after-set-option,1,0}",
                "#{pane_start_command}",
            ]
        }

        init?(_ row: ProgramRow?) {
            guard let row else { return nil }
            self.init(row.fields)
        }

        init?(_ fields: [String]) {
            guard fields.count >= 6 else { return nil }
            self.recorded = String(fields[0].prefix { $0 != " " })
            self.isWhole = fields[1] == "1"
            self.process = fields[2]
            self.isWaiting = fields[3] == "1"
            self.isHooked = fields[4] != "0"
            // The command can hold the separator.
            self.command = fields[5...].joined(separator: ProgramRequest.separator)
        }
    }

    /// Runs a request as the arguments of one tmux client of its own, behind
    /// two fences: one refuses a daemon that is not the one the fence's value
    /// was read from, and one a target that is gone.
    ///
    /// A guarded request spells its command as a string for tmux to parse
    /// again, which cannot carry every argument a program can be given. Here
    /// each argument is one argument of the tmux client, so only a trailing
    /// `;` needs spelling. A fence that fails runs a command tmux does not
    /// know, which ends the list before anything after it runs.
    ///
    /// A format that a held-up server gives up on reads as false, and a scope
    /// that took that for an answer would leave its program running. So a
    /// refusal counts only when tmux read the whole condition and found it
    /// false, and the commands run only when it read the whole condition and
    /// found it true. Between the two, nothing has run and tmux is asked again.
    ///
    /// - Parameter cancellation: what keeps the request from being sent.
    private func programAnswer(
        to request: ProgramRequest,
        fencedBy fence: ProgramFence,
        requiring features: [TmuxFeature] = [],
        unless cancellation: ProgramCancellation? = nil,
        perStreamOutputLimit: Int = defaultTmuxReplyByteLimit
    ) async throws(TmuxError) -> ProgramAnswer {
        let incarnation = try expectedIncarnation([fence.incarnation])
        let sameDaemon = GuardedRequest.incarnationCondition(incarnation)
        let restarted = "\(request.mark)-restarted"
        let stale = "\(request.mark)-stale"
        let unread = "\(request.mark)-unread"
        // Once a format is given up, every expansion after it is empty. The
        // process ID behind a condition is therefore there only when the
        // condition was read to its end.
        func read(_ condition: FormatCondition) -> String { "#{&&:\(condition.text),#{pid}}" }
        func refuted(_ condition: FormatCondition) -> String {
            read(FormatCondition(text: "#{==:\(condition.text),0}"))
        }
        let check = [
            "-F", refuted(sameDaemon), restarted, "", ";",
            "if-shell", "-F", "-t", fence.target, refuted(fence.condition), stale, "", ";",
            "if-shell", "-F", "-t", fence.target, read(.all(sameDaemon, fence.condition)), "",
            unread,
        ]
        let commands = (request.commands + [request.end]).flatMap {
            [";"] + $0.map(tmuxArgumentData)
        }
        let command = TmuxCommand("if-shell", check + commands)
        for _ in 1...Support.Versions.heldUpAttempts {
            if cancellation?.isCancelled == true { throw .cancelled }
            let reply = try await runIsolated(
                command, requiring: features, perStreamOutputLimit: perStreamOutputLimit)
            let refusals = reply.errorText.split(separator: "\n")
            if refusals.contains("unknown command: \(restarted)") { throw .serverRestarted }
            if refusals.contains("unknown command: \(stale)") { throw .staleServerValue }
            if refusals.contains("unknown command: \(unread)") { continue }
            return ProgramAnswer(reply, to: request, from: incarnation)
        }
        throw Support.Versions.heldUp
    }
}

/// Whether the task that asked for a program was cancelled, for the task that
/// starts it.
private final class ProgramCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}

/// The commands one tmux client is given for a program, and the rows they
/// print.
///
/// A client prints what its commands print and also what a hook of the user's
/// prints, and it exits with status 1 when such a hook fails although every
/// command ran. So a row is known by a mark no hook has, and the commands ran
/// when the last row is there, whatever the exit status is.
private struct ProgramRequest {
    let mark =
        "libtmux-program-"
        + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    var commands: [[String]] = []

    static let separator = String(FormatProjection.separator)

    /// A format that prints `formats` on a marked row.
    ///
    /// The last field tells a whole row from one tmux cut short: a format that
    /// is given up expands nothing after that point.
    func row(_ tag: String, _ formats: [String]) -> String {
        ([mark, tag] + formats + ["end#{pid}"]).joined(separator: Self.separator)
    }

    /// Prints the last row. `-l` keeps tmux from expanding it.
    var end: [String] { ["display-message", "-p", "-l", "\(mark)-end"] }
}

/// One marked row of a tmux reply.
private struct ProgramRow {
    let tag: String
    let fields: [String]
    /// Whether tmux expanded the row to its end.
    let isComplete: Bool
    /// The row's place among the reply's lines.
    let line: Int
}

/// What tmux printed for a ``ProgramRequest``.
private struct ProgramAnswer {
    /// Whether every command ran.
    let isFinished: Bool
    /// What was printed ahead of the last row.
    let lines: [String]
    let rows: [ProgramRow]
    /// What tmux said on its error output, or that it said nothing.
    let reason: String
    private let exitCode: Int32

    init(_ reply: TmuxReply, to request: ProgramRequest, from incarnation: ServerIncarnation) {
        var lines = reply.standardOutput.split(
            separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false
        ).map { String(decoding: $0, as: UTF8.self) }
        if lines.last?.isEmpty == true { lines.removeLast() }
        let end = lines.lastIndex(of: "\(request.mark)-end")
        if let end { lines.removeSubrange(end...) }
        self.isFinished = end != nil
        self.lines = lines
        self.rows = lines.enumerated().compactMap { index, line in
            guard line.hasPrefix(request.mark) else { return nil }
            var fields = line.components(separatedBy: ProgramRequest.separator)
            guard fields.count > 1 else { return nil }
            let isComplete = fields.count > 2 && fields.last == "end\(incarnation.processID)"
            if isComplete { fields.removeLast() }
            return ProgramRow(
                tag: fields[1], fields: Array(fields.dropFirst(2)), isComplete: isComplete,
                line: index)
        }
        self.reason =
            reply.errorText.isEmpty ? "the tmux client did not finish its answer" : reply.errorText
        self.exitCode = reply.exitCode
    }

    /// The row with this tag, when tmux expanded it to its end.
    func row(_ tag: String) -> ProgramRow? {
        rows.first { $0.tag == tag && $0.isComplete }
    }

    func failure(of command: String) -> TmuxError {
        .commandFailed(command: command, exitCode: exitCode, reason: reason)
    }
}

/// How many rows a program's pane holds.
private struct ProgramHistory: Equatable {
    static let formats = [
        "#{history_size}", "#{pane_height}", "#{history_limit}", "#{history_collected}",
        "#{history_generation}", "#{alternate_on}", "#{alternate_saved_x}",
    ]

    /// The rows above the screen.
    let size: Int
    /// The rows of the screen.
    let height: Int
    /// The rows tmux discarded and counted, which it does from 3.8 on.
    private let discarded: Int
    /// Whether no other row can have gone.
    ///
    /// tmux counts the rows that `history-limit` left no room for, and none
    /// when that is 0. A new generation begins when somebody clears the
    /// scrollback, and when a new width wraps its rows anew. The alternate
    /// screen has no scrollback, and tmux has saved a place for the cursor
    /// once a program has switched to it.
    private let isCounted: Bool

    private static let noSavedCursor = String(UInt32.max)

    init(_ fields: some Collection<String>) throws(TmuxError) {
        let fields = Array(fields)
        guard fields.count == Self.formats.count, let size = Int(fields[0]),
            let height = Int(fields[1]), size >= 0, height >= 0
        else {
            throw .invocationFailed(reason: "tmux returned an invalid scrollback size")
        }
        self.size = size
        self.height = height
        let discarded = Int(fields[3])
        self.discarded = discarded ?? 0
        self.isCounted =
            discarded != nil && fields[2] != "0" && fields[4] == "0" && fields[5] == "0"
            && fields[6] == Self.noSavedCursor
    }

    /// The count to report when `held` of the rows tmux still holds are not
    /// returned.
    ///
    /// - Parameter isCurrent: whether the rows are the ones this counts.
    func dropped(_ held: Int, isCurrent: Bool = true) -> ProgramOutput.DroppedLines {
        isCounted && isCurrent ? .exactly(discarded + held) : .atLeast(discarded + held)
    }
}
