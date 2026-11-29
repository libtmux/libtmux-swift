# Examples

Every Swift example in the documentation, as code the compiler accepts. A
snippet on a page is prose until something builds it — it can name an API that
was renamed, or quietly keep compiling while it stops being true — so each one
lives here, and [`scripts/check_examples/check_examples.py`](../scripts/check_examples/check_examples.py)
fails the build when a documented block appears in no file below.

```console
$ uv run scripts/check_examples/check_examples.py
```

## Run the control mode demo

`ControlModeDemo` starts a private tmux server, attaches to the `demo`
session, and splits its `jobs` window. It sends a line to the worker pane and
reads its reply when tmux sends a `%output` notification.

```console
$ swift run --package-path Examples --force-resolved-versions ControlModeDemo
Attached to demo
jobs has 2 panes
%output from worker
Received hello from Swift
```

Use tmux 3.7 or newer. Set `LIBTMUX_TEST_TMUX` to the executable's absolute
path to select a particular installation. The demo removes its private
directory under `/tmp/libtmux-swift-dev/` when it exits.

## Why this is its own package

`Examples/` depends on the library rather than living inside it, so an example
reaches the products the way a reader does — no `@testable`, no internals. An
example kept in the suite could use what a consumer cannot and still pass,
which is the thing this split exists to prevent. The sibling ports settled on
the same shape: `libtmux-go` keeps `examples/` as its own module, `libtmux-ts`
as a private workspace package.

It also resolves the root package with `traits: [.defaults, "YAMLWorkspaces"]`,
which is why a trait-gated API is called unguarded here — see the traps below.

## How a fence finds its example

A documented block matches when its lines appear, in order and unbroken, inside
one example. Both sides are dedented first, so a fence shown at column zero
matches the same code nested inside a function:

```swift
public func travelling(_ server: Server) async throws -> [Pane] {
    let expression = try FilterExpr<Pane>.where(
        \.currentCommand,
        .isIn(["nvim", "vim"])
    )
    let matching = try await server.panes().filter(expression)
    return matching
}
```

The middle lines are what the README shows. The signature and the `return`
are not, which is the point: the example is a function so that a test can call
it.

A fence may open with `import` lines, so a reader can paste it into a file. The
lines after them must match an example as above, and each `import` must be one
that example's file makes.

An example is one **unit**, and a unit is one function. A new `func` starts a
new unit, so a block spanning two functions matches neither. `main.swift` has
no function to name, so it takes the name of the directory it builds —
`QuickStart`.

A unit has a **live-test call site** when a test under `Tests/` names it: by
calling `unit(...)`, or for an executable by naming `"QuickStart"` as a string
and spawning it. This static check does not invoke Swift. Compiling catches a
call that was renamed; only running catches one that kept its name and began
answering something else. `--min-executed` keeps the call-site count from
sliding.

## What is checked, and what is not

The reader-facing Swift documentation is scanned:

| Scanned | Not scanned |
| --- | --- |
| top-level `README.md` | `Benchmarks/README.md` |
| the product READMEs under `Sources/` | |
| every `Sources/**/*.docc/*.md` | |

Two more things the check does not do:

- **An example nothing quotes is not reported.** Code here that no page shows
  still compiles and still runs, so it goes stale silently. Delete an example
  when the prose that quoted it goes.
- **Manifest excerpts are exempt by name.** The `.package(...)` and
  `.product(...)` blocks in the README's Install section are Swift, and fenced
  as Swift so they highlight, but none is a statement that compiles alone. They
  are listed in the script rather than detected, so the next one is a decision
  somebody made rather than a heuristic somebody's example happened to match.
  Adding one means adding it to `MANIFEST_EXCERPTS`.

## Adding or changing an example

Edit the code here, never the block on the page, then bring the check across:

```console
$ uv run scripts/check_examples/check_examples.py
```

Compile and run them for real:

```console
$ scripts/swift_test/swift_test.py --package-path Examples
```

Three things fail quietly, and all three have cost time:

- **A trait defines its compilation condition only inside the package that
  declares it.** `#if YAMLWorkspaces` here is always false, so it deletes the
  example rather than guarding it. Call the trait-gated API unguarded — this
  package resolves the dependency with the trait on.
- **The `return` a test asserts on goes after the documented block**, never
  inside it. Inside, it breaks the unbroken run of lines the fence matches.
- **A line inserted into the middle of a quoted span breaks the match**, even
  though both the example and the page still read correctly on their own.

Some documented blocks compile without counting as executed:

- **Import-only** product examples.
- **The process-global `SIGPIPE` example,** which the test harness has already
  decided.
- **`TmuxContext.current()`,** which is only non-nil inside a pane.
- **The regular-expression filter,** which has no example test.

The quick start is top-level code, but its test spawns it, so it counts as
executed.

Every test here provisions servers through the same fixture as the main suite,
so every socket stays under `/tmp/libtmux-swift-test/`.

## Complete API programs

`api-examples.json` maps API declarations to whole executable source files,
their purpose, and their expected output. The documentation publisher reads
those files at the cited source revision. It includes every import and the
entry point, together with `Standalone/Package.swift` for a consumer package.

The `Api*` targets use the public `TmuxFixture` product. `withTmuxServer` starts
a private server with a `bootstrap` session and cleans it up when the body
returns or throws. `ApiServer` demonstrates how an application constructs a
`Server` for its own socket.
These examples use the fixture until their setup moves to ordinary server
objects. A failed operation exits with a diagnostic after fixture cleanup.

Run a complete program from this checkout:

```console
$ swift run --package-path Examples --jobs 5 --force-resolved-versions ApiCapture
```

The native test suite spawns the compiled entry points and checks their exact
output against the manifest:

```console
$ scripts/swift_test/swift_test.py \
    --package-path Examples \
    --jobs 5 \
    --force-resolved-versions \
    --filter ApiExamplesTests
```

To check the same source as a standalone consumer, create a new directory,
clone the documented libtmux revision into `libtmux-source`, and save
`Standalone/Package.swift` as `Package.swift`. Save the selected complete
program as `Sources/Example.swift`, then run it:

```console
$ swift run --jobs 5 ApiExample
```

Use Swift 6.2 or newer on Linux, or Xcode 26's Swift toolchain on macOS, and
tmux 3.3a or newer. Set `LIBTMUX_TEST_TMUX` to an absolute tmux executable path
to select a particular release (`LIBTMUX_TMUX_BIN` remains a fallback).
