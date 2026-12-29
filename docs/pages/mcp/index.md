---
title: tmux MCP server for Swift
description: Run the Swift MCP executable or embed its typed tool service with explicit authority.
port: swift
product: mcp
sidebar:
  label: Overview
  order: 0
cards:
  - label: Install
    href: '#install'
    body: Point an MCP client at this server.
  - label: Tools
    href: ./tools/
    body: Every MCP operation, with its arguments and results.
  - label: Guides
    href: ./guides/
    body: Build the executable and configure its environment.
  - label: Topics
    href: ./topics/
    body: Toolsets, command waits, and capability discovery.
  - label: Examples
    href: ./examples/
    body: Call a tool, then explore server internals.
  - label: Language API
    href: ./reference/
    body: Embedding and implementation types.
---

`libtmux-mcp` is the Swift stdio executable.
[`LibTmuxMCP`](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Package.swift)
is the SwiftPM library product for embedding the same
tools. They expose tmux discovery, captures, waits, input, configuration,
and process control.

The package requires Swift 6.2 or newer and supports Linux, including WSL.
macOS support is best effort, without CI. On macOS, the swift-subprocess
dependency fails to build under Swift 6.2. Build there with Xcode's toolchain,
not one from swift.org, by prefixing each `swift` command with `xcrun`.
`xcrun swift --version` must report Swift 6.3 or newer. tmux 3.3a or newer is
required at runtime.

The executable defaults to inspection, management, and execution, and offers
teardown tools only when its environment names them. The embedding
initializer defaults to inspection alone. Read `tmux://capabilities`
for the startup selection.

[Workspace Manager](../workspace/) is a separate library product. The
current MCP catalog does not include a workspace-file operation.

[Library contract](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/LibTmuxMCP/README.md),
[platform requirements](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/README.md#support-and-status)
and [Darwin build notes](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/.github/CONTRIBUTING.md#building).
