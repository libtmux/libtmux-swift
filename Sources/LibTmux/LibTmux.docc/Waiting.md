# Waiting

Anything driving a terminal spends most of its time waiting. This page is
about which wait to reach for, and what each one costs.

## Overview

tmux offers no hook that fires when a pane prints something — the `notify_*`
set in its `notify.c` covers session, window and client lifetime only. So a
wait built from commands alone has to re-read the pane on a timer, and every
tick costs a tmux process whether or not anything happened.

A control connection is told instead. `%output` arrives as the pane writes,
and `%subscription-changed` arrives when a format's value changes. A bare
notification stream is free while nothing is happening. `waitForOutput` also
checks its target once per quiet second so removing a silent pane ends the
wait instead of looking like a timeout.

Below tmux 3.7 no control connection is opened. `waitForOutput` reads the pane
on a timer instead and answers the same questions from the rows it finds, so
output that changes no row, such as a line of only blanks, is not seen as an
event. See <doc:PlatformSupport>.

Patterns match whole lines, joined the way `capture-pane -J` joins them. A line
wider than the pane is shown on several rows, and a pattern that spans the
break still matches, on a timer and on a connection alike.

A wait ends as ``OutputWait/Outcome/paneClosed``, with the output that arrived
before, when the pane is killed and when the whole server is killed. That holds
while another client keeps the dying server up: tmux stays until every client
has left, and a request to it then fails with the daemon gone rather than with
a missing pane. A connection that drops while the pane lives is a different
answer, ``TmuxError/connectionClosed``, because the pane is still there.

## Pick the cheapest one that answers the question

**You start the program: own it.**
``Server/runProgram(_:in:startDirectory:environment:timeout:maximumOutputLines:)``
starts a program in a pane of its own, waits for it to end and removes the
pane. `arguments` is the executable and its arguments, such as
`["make", "test"]`; tmux executes them as they are, and no shell reads them.
The answer is the program's exit status or the signal that ended it, read from
tmux and not from the screen, with the newest rows it printed:

```swift
let result = try await server.runProgram(
    arguments,
    in: session,
    timeout: .seconds(600)
)
if !result.exit.isSuccess {
    print(result.output.lines.joined(separator: "\n"))
}
```

A program that stays up runs in
``Server/withProgram(_:in:startDirectory:environment:_:)``. The scope hands
its body the running ``Program`` and ends the program when the body returns or
throws, and when the task is cancelled:

```swift
let ready = try RegexPattern("ready")
let exit = try await server.withProgram(arguments, in: session) { program in
    _ = try await server.waitForOutput(in: program.pane, matching: [ready])
    try await program.terminate()
    return try await program.wait()
}
```

Both need tmux 3.7 or newer, and an older daemon refuses them before a pane is
made: <doc:PlatformSupport> lists the release each feature needs. The wait reads
the pane's state on a timer, on every release. The exit status and signal are
exact.

The output is rows of the pane as tmux drew them, and not the bytes the program
wrote: escape sequences are gone, and a line longer than the pane is wide
continues on the next row. One read holds 1 MiB at most, and tmux discards the
oldest rows above its `history-limit`. ``ProgramOutput/droppedLines`` says how
many of the older rows are missing, exactly or as a lower bound. It is a lower
bound on 3.7, where tmux does not count the rows it discards, and from 3.8 on
when rows went that tmux does not count, as when somebody clears the scrollback
or the program uses the alternate screen. The end of the output can be missing
when the program exits right after writing. A process the program leaves behind
is not waited for, and its terminal closes with the pane.

Removing a pane throws away what tmux still holds for a command somebody piped
it to with `pipe-pane`. The pane therefore stays until that command has read
everything, for the rest of the timeout at most, or for 30 seconds when there is
none.

``Program/terminate(with:)`` signals the one process tmux started, and not its
process group. The pane is removed by the process that made it: if that process
dies first, the window stays in the session with the program in it. ``Program``
lists the other cases in which a pane stays, and what tmux does not show from
3.8 on about a pane that somebody respawned.

**You wrote the command: signal it.** Compose a channel into the command and
block on it. tmux blocks server-side and returns on the signal itself, so
nothing is inferred from what the screen looks like:

```swift
try await server.run(
    "make; \(server.shellInvocation) wait-for -S built",
    in: pane
)
try await server.wait(for: "built")
```

The `;` matters: the signal has to fire after failure too, or the wait
deadlocks on the failure it exists to report. ``Server/shellInvocation`` names
the same tmux binary and endpoint as `server` rather than whichever `tmux`
happens to be on the pane's `PATH`.

**The question is about state: subscribe to a format.** The foreground command,
pane death and a window's bell state are formats tmux can report without being
asked. A command name does not prove a submitted job finished; use a signalled
channel for completion. No scrollback is read:

```swift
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
```

tmux reports changed values at most once a second and sends the current value
once when the subscription is made — which is why the loop above leaves
on its first report: a watcher learns where it is starting from without asking
for it, and every report after that is a change.

**You did not write the command: wait on its output.**
``Server/waitForOutput(in:matching:stoppingAt:requiringFreshOutput:startingAt:timeout:tailLimit:)`` is for a
daemon printing `ready`, a dev server someone else started, a build you
attached to:

```swift
let ready = try RegexPattern("Listening on")
let failed = try RegexPattern("EADDRINUSE|error", options: [.caseInsensitive])
let waited = try await server.waitForOutput(
    in: pane,
    matching: [ready],
    stoppingAt: [failed]
)
```

Compile patterns before starting the wait. ``RegexPattern`` supports a bounded
dialect, rejects lookaround and backreferences, and refuses oversized input or
matching that exhausts its work budget. Those refusals surface through
``OutputWaitError`` rather than becoming a false non-match.

Pass `stops` whenever a failure marker exists. A build that fails after five
seconds should end the wait then, rather than holding it open for the rest of
the timeout to report the same failure later.

## Watching, rather than waiting

Waiting blocks until something happens. *Watching* is the other shape: come
back now and then and ask what has happened since. Capturing the pane each
time answers that with the whole screen, nearly all of which the caller has
already read — which for an agent is context spent on nothing.

``Server/capture(_:since:limit:)`` answers the difference:

```swift
var mark = try await server.capture(pane, since: nil).cursor
while building {
    let update = try await server.capture(pane, since: mark)
    for line in update.lines { print(line) }
    mark = update.cursor
}
```

The first call with `nil` establishes where the pane is and returns nothing,
so a watcher starts at "from now on" rather than with a screenful of backlog.
A pane that has been quiet answers an empty list.

The cursor is positional *and* remembers what the last row said, because a row
can be rewritten in place — a spinner, a progress bar, a prompt redrawing. A
position alone cannot tell a row already reported from the same row saying
something new. It also carries the pane's process, so a respawn is reported as
``IncrementalCapture/restarted`` instead of one program's output being read as
another's.

## Why waitForOutput captures instead of reading the stream

`%output` carries raw terminal bytes rather than text. A line typed into a
shell arrives as one notification per character — the echo, not the output —
and a program that redraws with cursor motion rewrites rows that were already
sent. Matching against that stream directly finds the user's keystrokes and
misses words split across two notifications.

So the stream is used as a doorbell. A burst of `%output` for the pane wakes
one capture, and the matching runs against the rendered grid — the same text a
person reads. Captures therefore happen only after output; a separate low-rate
liveness check is what distinguishes a removed pane from a quiet one.

## Reading the result

A wait that ends without a match has several quite different causes, and the
result distinguishes them rather than leaving it to be guessed:

| Field | What it means |
| --- | --- |
| `sawNewOutput: false`, `outcome: .timedOut` | No new output was observed during the wait. A silent command may still have run. |
| `sawNewOutput: true`, `outcome: .timedOut` | Output arrived and did not match. `tail` holds what it actually said. |
| `matchedAtEntry: true` | It was on screen when the wait started — matched at once, or waited past under `requiringFreshOutput`. |
| `outcome: .stopped` | A `stops` marker hit first. `matchedIndex` says which. |
| `outcome: .paneClosed` | The pane went away, so nothing more can arrive. |
| `outcome: .expiredWhileReading` | The timeout ran out before a read finished, so nothing above it was established. Ask again with a longer one. |
| `outcome: .alternateScreen` | A pager, editor, or full-screen program held the pane. tmux fills that grid without adding to history, so matching was suppressed rather than run against paint. Read the screen with ``Server/capture(_:includingHistory:)``; a different pattern changes nothing. |

`matchedAtEntry` is the one worth knowing about. The condition is checked
before it is blocked on, the way any other wait on a predicate works: a pattern
already on screen returns at once rather than holding the caller for the rest
of the timeout to report something that was true on arrival. That matters most
where the two steps are separable — sending a command and waiting for its
output can lose the race on a loaded machine, and the answer should not depend
on which won.

Pass `requiringFreshOutput` for the other reading. Re-running a command whose
output looks identical to last time needs a *new* occurrence, and there the
line on screen is exactly what must be waited past. A channel is the fix when
the two steps must not be separable at all.

## What each one costs

Measured by `swift run --package-path Benchmarks libtmux-bench`, waiting for a
line that arrives after the wait starts — a daemon coming up, which is the case
this is for:

<!-- waiting-matrix:start -->

<!-- generated by `swift run --package-path Benchmarks libtmux-bench --markdown`; do not edit -->

| Waiting for a line that has not been printed yet | Polling | waitForOutput |
| --- | --- | --- |
| pane captures taken | one per tick, for as long as the wait lasts | 6 captures |
| quiet liveness | checked by every capture | one in-band target check per second |
| tmux processes spent | one per capture | 11; quiet checks reuse the connection |

<!-- waiting-matrix:end -->

A pattern matches whole lines, so a capture that holds a row of half the
pane's width or more, such as the long command line the benchmark types, is
read twice more, once as rows and once joined, to tell a wrapped line from
separate rows. That is why the right column counts two more captures and two
more processes than it did before patterns matched whole lines. A screen of
shorter rows takes neither read.

Only the right column is a measurement. Polling's cost is a function of how
fast the machine gets round its loop — three runs of the benchmark saw 31, 35
and 37 processes for the same two-second wait — and a number that moves is not
a claim worth writing down.

What does not move is the point: polling re-reads the pane to find out whether
anything happened, so its cost is set by how long the wait lasts.
`waitForOutput` is told and captures only at entry and after output. Its quiet
liveness checks reuse the control process, so waiting longer does not create
more processes or captures, but it does spend one additional in-band round
trip per second.

## Topics

### Waiting on output

- ``Server/waitForOutput(in:matching:stoppingAt:requiringFreshOutput:startingAt:timeout:tailLimit:)``
- ``OutputWait``
- ``OutputWaitError``
- ``RegexPattern``

### Watching a pane

- ``Server/capture(_:since:limit:)``
- ``CaptureCursor``
- ``IncrementalCapture``

### Watching a format

- ``FormatSubscription``
- ``SubscriptionChange``
- ``ControlSession/watch(_:)``
- ``ControlSession/stopWatching(_:)``
- ``ControlSession/changes(named:)``

### Channels

- ``Server/wait(for:)``
- ``Server/signal(_:)``
