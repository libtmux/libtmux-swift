---
title: "Swift workspace builder API"
description: "Internal reference for the Swift workspace builder and configuration APIs."
port: swift
product: workspace
sidebar:
  group: Internals
  label: API
  order: 4
tableOfContents: true
---

Import `TmuxWorkspace` for the configuration and builder, and [`LibTmux`](../../reference/) for
the server and returned session value.

## Configuration values

[`Workspace`](./workspace/) contains the session name, optional
working directory, and ordered windows. `WindowPlan` contains its name,
directory, layout, panes, and an optional index, focus, environment, and shell.
`PanePlan` contains its commands and an optional directory, focus,
environment, shell, and pauses before and after each command. The values
conform to `Sendable`, `Hashable`, and `Codable`.

`Workspace.decode(json:)` reads JSON data. `Workspace.decode(yaml:)` reads a
string only when `YAMLWorkspaces` is enabled. Encoding these values writes the
existing description; it does not query tmux for a live export.

## Builder

[`WorkspaceBuilder`](./workspacebuilder/) exposes the async
`build(_:on:)` operation. It creates a new session on the supplied server and
returns a `Session`. Keep using the server for live observation; session
properties do not refresh themselves.

## Typed errors

[`WorkspaceBuilderError`](./workspacebuildererror/) distinguishes
an empty window list, an existing session name, a vanished session, underlying
tmux errors, and failure of rollback. Its `callback` case carries an error
raised by a build callback. `build(_:on:)` takes no callback, so it never
raises this case.

`rollbackFailed(original:cleanup:)` preserves both causes. The caller can
report the initiating problem and separately inspect whether cleanup left
objects behind. The supplied server remains owned by the caller.

[Value and decoding contracts](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/Workspace.swift); [Builder contract](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/WorkspaceBuilder.swift).
