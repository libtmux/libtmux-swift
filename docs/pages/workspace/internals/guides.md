---
title: Use the Swift workspace builder
description: Build a workspace, inspect its current layout, and choose its lifetime.
port: swift
product: workspace
sidebar:
  group: Internals
  label: Guides
  order: 2
tableOfContents: true
---

Start with the [complete runnable example](../examples/). It includes the
SwiftPM manifest, a pinned library dependency, imports, an executable entry
point, a private tmux server, and cleanup.

## Describe the layout

A `Workspace` contains ordered windows. Each `WindowPlan` describes a window's
name, layout and panes, and can set its index, starting directory,
environment, shell and focus. Its `PanePlan` values describe commands to send
and can set a starting directory, environment, shell, focus and pauses before
and after each command.

The example keeps panes open with `/bin/cat`, so it needs no editor, application
or log file. Replace those choices with commands appropriate for the workspace
before using it as an application launcher.

<a id="build-an-isolated-session"></a>
<a id="build-on-a-running-server"></a>

## Choose the server

`WorkspaceBuilder.build(_:on:)` checks a running server's sessions before
creating its workspace. On a server that is not running yet, the workspace
becomes its first session. Either way, pass a server whose lifetime the
application owns. The example starts a private bootstrap session first, so
the options it sets on that server apply to the workspace's panes.

The builder rejects an existing session with the requested name. If a step
fails after it creates the session, it attempts to remove that session. A
cancelled build attempts no rollback and leaves the session in place. Inspect
`WorkspaceBuilderError.rollbackFailed` when both the operation and its rollback
fail; that error preserves both causes.

The example's final cleanup stops its whole private server, including the
bootstrap session. An application that wants the workspace to remain open
should retain its selected server and stop it when the application is done.

## Inspect the completed layout

Request a fresh `Server.snapshot()` after building. The returned session value
was captured when the first window was created; it does not become a live view
as later windows are added.

Use the snapshot's `windows(of:)` and `panes(of:)` methods to inspect membership.
The complete example asserts the final window and pane counts before printing
its result.

## Read configuration

`Workspace.decode(json:)` reads Foundation `Data`. The accepted model uses
tmuxp's key spelling, such as `session_name`, `window_name`, `panes` and
`shell_command`; unknown keys are ignored.

YAML input additionally requires the dependency's `YAMLWorkspaces` trait and
`Workspace.decode(yaml:)`. Enable that trait on the package dependency when
using YAML. A dependency trait does not define the same compilation condition
inside a consumer package, so do not wrap the consumer call in an
`#if YAMLWorkspaces` guard.

Swift values and JSON need no YAML dependency. The
[workspace model](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/Workspace.swift)
and [build contract](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/WorkspaceBuilder.swift)
describe the accepted fields and failure behavior.
