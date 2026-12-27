---
title: "Swift workspace builder behavior"
description: "Internal configuration, application, and failure contracts of the Swift workspace builder."
port: swift
product: workspace
sidebar:
  group: Internals
  label: Topics
  order: 1
tableOfContents: true
---

`Workspace`, `WindowPlan`, and `PanePlan` are Swift values that describe the
objects to create. Their Codable keys use tmuxp's field spelling.

## Supported format

JSON decoding is always available. YAML decoding is compiled only when the
package enables `YAMLWorkspaces`, which brings in Yams. Unknown keys are
ignored by decoding. Validate field names against the model before loading
a configuration.

The model covers names, directories, layouts, window indexes, focus,
environment, shells, pane commands and the pauses around them. A window
directory overrides the workspace directory, and a pane directory overrides
its window's. The first pane's directory is also where its window is created.

Commands can request Enter or leave literal text unsubmitted. A successful
build means the builder delivered its operations, not that a program launched
in a pane is ready or has finished.

## Values and observation

The returned `Session` is a captured value, not a live object that refreshes
its properties. The builder creates additional windows after obtaining the
initial session value. Ask the server for a fresh snapshot when inspecting
the completed window and pane membership.

Encoding a `Workspace` serializes the description you already hold. It is not
a live-session freeze operation and does not export the current state of tmux.

## Existing names and failure cleanup

The builder refuses an existing session name. If a later operation fails, it
attempts cleanup using the exact created session, with an independent bounded
cleanup task. A cancelled build attempts no cleanup and leaves the session it
created, because the cancellation could interrupt the cleanup as well.

`WorkspaceBuilderError.rollbackFailed` carries the original error and the
cleanup error. Inspect both before deciding whether a partial session remains.
Removing a session cannot undo external effects already caused by its commands.

[Configuration model](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/Workspace.swift); [Builder and rollback](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/TmuxWorkspace/WorkspaceBuilder.swift).
