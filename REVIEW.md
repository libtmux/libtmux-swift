# Code and architecture review

Posture: `experimental` (pre-1.0 Swift 6 package for `tmux`; align observable
semantics, capability claims, error categories, and target resolution with the
libtmux ports documented at [libtmux.org](https://libtmux.org) while expressing
APIs in `Sendable` value types, actor isolation, structured concurrency, and
`TmuxError`).

[Posture](https://github.com/libtmux/.github/blob/HEAD/CONTRIBUTING.md#posture)
defines `experimental`, `stable` and `private`.

Review the complete change against `<base>`, including untracked files. Report
all findings in one pass without editing files. Keep total Markdown links in
this file at `64` or fewer and do not add symbolic links. See
[WRITING.md](.github/WRITING.md) and
[AI_POLICY.md](https://github.com/libtmux/.github/blob/HEAD/AI_POLICY.md).

## 1. Layer ownership

| Layer | Paths | Owns | Must not own |
| --- | --- | --- | --- |
| Core snapshots, filters, and mutations (`LibTmux`) | `Sources/LibTmux/{Server,Session,Window,Pane,Snapshot,Identity,Lookup,Navigation,FilterExpr,FilterFields,FilterLookup,FilterLowering,FilterSchema,FilteredListings,Creation,Mutations,WindowTransfers,Layout,Options,Environment,Buffers,Formats,Duration,RegexPattern,RegexProgram,RegexSyntax,TmuxVersion,Features,LibTmuxVersion}.swift`, `Sources/LibTmux/Support/{Capabilities,Versions}.swift` | `Sendable` `Snapshot` entities, `FilterExpr` compilation and evaluation, option/buffer/layout mutations, release floor checks (`3.3a`), and capability tables | YAML workspace parsing (`Yams`), CLI argument parsing, or MCP JSON-RPC envelopes |
| Core transport, control mode, and output waits (`LibTmux`) | `Sources/LibTmux/{Transport,Client,Endpoint,Discovery,ExecutableLookup,ProcessEnvironment,TmuxCommand,CommandList,CommandTable,TmuxContext,TmuxMode,TmuxError,TypedErrorScope,GuardedRequest,ControlMode,ControlProtocol,ControlSession,ControlCommandEncoding,BoundedLineFramer,NonblockingLineWriter,DescriptorReadiness,NotificationBroadcast,Wait,WaitForOutput,OutputWaitSession,OutputWaitEvents,CaptureSince,IncrementalCapture,PaneInteraction,Program,Watch}.swift` | Subprocess and `-C` control-mode execution, split-frame and octal decoding, `%begin`/`%end`/`%error` pairing, cancellable continuations, incremental pane capture, and owned program runs | Caller-specific CLI rendering or MCP tool authorization |
| Workspace library and CLI (`TmuxWorkspace`, `TmuxWorkspaceCLI`) | `Sources/TmuxWorkspace/{Workspace,WorkspaceBuilder,WorkspaceLayout}.swift`, `Sources/TmuxWorkspaceCLI/*.swift` | Swift/JSON/YAML (`YAMLWorkspaces` trait) workspace plans (`TmuxWorkspace`) and the `tmux-workspace` executable (`TmuxWorkspaceCLI`) | Bypassing `LibTmux` public APIs where `LibTmux` owns the `tmux` operation |
| MCP library, executable, and swap tool (`LibTmuxMCP`, `libtmux-mcp`, `McpSwap`) | `Sources/LibTmuxMCP/*.swift`, `Sources/libtmux-mcp/main.swift`, `Tools/McpSwap/` | Detached-safe MCP tool catalog, schema validation, caller authority, bounded output budgets, stdio framing, and binary swap utility | Interactive human-client modal UX (copy mode, menus, prompts) or duplicated `LibTmux` wire parsers |
| Fixtures, tests, examples, and scripts | `Tests/TmuxFixture/`, `Tests/{LibTmuxTests,TmuxWorkspaceTests,TmuxWorkspaceCLITests,LibTmuxMCPTests}/`, `Examples/`, `Benchmarks/`, `scripts/` | Sandboxed `/tmp/libtmux-swift-test/` server provisioning and reaping, consumer-compiled examples, benchmarks, and typed Python verification gates | Sockets outside `/tmp/libtmux-swift-{test,dev}/` or mocked `tmux` servers in integration suites |

### Changing the map

Do not `BLOCK` against `<base>:REVIEW.md`'s prior owner row when a pull request
migrates an invariant cleanly to a single owner, updates callers, tests, DocC
comments, and `REVIEW.md` in the same diff, and states the old and new owner in
the pull request description. Before blocking on placement, state the strongest
case that the change is a valid boundary adapter or ownership transfer and
explain why that case fails.

### Rejected here

- **Pythonic class hierarchies, untyped dictionaries, or stale Python rules**:
  Express the contracts the ports share, documented at
  [libtmux.org](https://libtmux.org), with `Sendable` Swift `struct` and `enum`
  values, actor-isolated sessions, and `TmuxError` / `TypedErrorScope`. Keep
  `## Python typing` instructions out of repository guides.
- **Uncancelled continuations, force unwraps, or macOS > 13 availability
  leaks**: Block suspended continuations without `withTaskCancellationHandler`
  (`scripts/check_continuations/check_continuations.py`), `try!` / `!` / silent
  `try?` in `Sources/`, unjustified `@unchecked Sendable`, and unguarded APIs
  newer than `macOS(.v13)` in `Package.swift`.
- **Fixed `Task.sleep` polling or unsanctioned socket paths**: Every socket
  must live under `/tmp/libtmux-swift-test/` or `/tmp/libtmux-swift-dev/` with
  `-f /dev/null` (`scripts/check_socket_namespace/check_socket_namespace.py`).
  Establish event subscriptions before triggering actions and wait on control
  notifications, format readiness, or descriptor EOF rather than fixed sleeps.
- **Unverified capability or performance claims**: Root `README.md`,
  `Sources/*/README.md`, DocC `.docc` articles, and
  [capabilities.json](capabilities.json) must claim only features implemented,
  compiled in `Examples/`, and exercised by tests. Keep benchmark tables
  generated by `scripts/update_mode_matrix/update_mode_matrix.py`.
- **Lower-layer format leaks**: `Sources/LibTmux/` must not depend on `Yams`,
  parse MCP JSON-RPC payloads, mutate process-wide `setenv`, or carry test-only
  stored properties on public types.

## 2. Interoperability and runtime checks

1. **Rule, owner, and siblings**: Derive the invariant from `<base>` before
   trusting the diff's framing. Trace to the first target and type where the
   rule breaks and check sibling entry points (subprocess vs `ControlSession`
   modes, `TmuxCommand` vs `TmuxCommandList`, trait-off vs `--traits YAMLWorkspaces`
   builds, and `LibTmux` vs `LibTmuxMCP` / `TmuxWorkspace`).
2. **Control-mode and subprocess lifecycle**: Check `BoundedLineFramer`
   split-frame reads, octal escape decoding, `%begin`/`%end`/`%error` pairing,
   `DescriptorDrain` pipe cleanup, server reaping on task cancellation, and
   partial multi-step failure reporting. Verify `Package.resolved` retains its
   `Yams` pin (`--force-resolved-versions`).
3. **Clean-room specification discipline**: Derive wire, control-mode, and
   workspace parsers from `tmux(1)` documentation, black-box `tmux -C` runs,
   and permissive (`MIT`, `ISC`, `BSD`, `Apache-2.0`) workspace specifications.

## 3. Regression baseline and decision

- **Baseline selection (for bug fixes and behavioral changes)**: Reproduce the
  failure on `<base>` before the fix. When a follow-up commit fixes a defect
  introduced earlier in the same open pull request that did not exist on
  `<base>`, cite `<pre_fix_head>` and prove the regression test fails there.
- **Test bite and real owners**: Exercise the real target against a real
  sandboxed `tmux` server (`scripts/swift_test/swift_test.py`). Confirm that
  reverting production changes under `Sources/` while keeping `Tests/` at
  `HEAD` makes the new test fail for the expected reason.
- **Decision**: Emit `BLOCK` or `NO FINDINGS` (plus optional non-blocking
  `NOTE` items). Every `BLOCK` must cite the file and invariant or failing
  input, and state a concrete test, command, or code observation that would
  prove the finding wrong.

## 4. Verdict

These rules decide which findings block.

- **Base run**: A finding that code misbehaves shows its check run on `<base>`
  and on the change, with one line of output from each.
- **Existing and separate**: Behavior `<base>` already has does not block.
  Report it as a `NOTE`, unless the change adds a promise the behavior breaks;
  then the broken promise is the finding.
- **Unverified**: A gate nobody ran is unverified. Name the command that would
  run it. It holds the merge until someone runs it, and it does not make the
  verdict `BLOCK`.
- **Behavior defects**: A behavior defect blocks when a caller can reach it in
  a supported environment, or when it breaks a promise in the pull request
  description, a docstring, help text or the changelog. Otherwise it is a
  `NOTE`.
- **Checks and claims**: A weakened check, a rule written in a second place and
  a behavior claimed as tested with no test that bites block whether or not a
  caller reaches them.
