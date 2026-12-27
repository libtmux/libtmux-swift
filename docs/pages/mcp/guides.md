---
title: Connect a Swift MCP client
description: Build the Swift MCP executable, choose its tmux server, and configure a client to start it.
port: swift
product: mcp
equivalence: mcp-client-setup
sidebar:
  label: Guides
  order: 2
---

Build the Swift executable, then configure your MCP client to start it. The
executable serves only the tools you select. Launching it starts no tmux
server, and closing it stops none.

<a id="build-and-launch"></a>

## Build the executable

Use Swift 6.2.4, Git, and tmux 3.3a or newer on Linux. Create an empty directory
for the source checkout:

```console
$ mkdir swift-mcp-client && cd swift-mcp-client
```

Fetch the library's [0.1.1 release](https://github.com/libtmux/libtmux-swift/tree/e28b31d25dd9f3efcb7536de7930414f29b36e10)
and build its stdio server:

```console
$ git clone \
    --depth=1 \
    --branch 0.1.1 \
    https://github.com/libtmux/libtmux-swift.git libtmux-source && \
  swift build --package-path libtmux-source --product libtmux-mcp --jobs 2
```

## Connect a client

The executable accepts no flags; its endpoint and tool selection come from
environment variables. Print the absolute path of the built executable:

```console
$ realpath libtmux-source/.build/debug/libtmux-mcp
```

Configure the client to run that path with the environment below, which selects
the `list_sessions` tool alone. The client must have tmux on its `PATH`.

```json
{
  "mcpServers": {
    "tmux": {
      "command": "<absolute path printed above>",
      "env": {
        "LIBTMUX_TOOLSETS": "",
        "LIBTMUX_TOOLS": "list_sessions"
      }
    }
  }
}
```

Without `LIBTMUX_SOCKET` or `LIBTMUX_SOCKET_PATH`, the executable passes tmux
no socket, and tmux picks the server: the one `TMUX` names when the client runs
inside tmux, otherwise the default socket.

Run it directly to check startup:

```console
$ LIBTMUX_TOOLSETS= LIBTMUX_TOOLS=list_sessions \
    libtmux-source/.build/debug/libtmux-mcp
```

It reports the selected server and tool selection on stderr, then waits for
MCP messages on stdin. Send EOF to close the process.

<a id="verify-and-narrow-the-surface"></a>

Start an `mcp-check` session for the client's `list_sessions` call to find.
Run this command and the `kill-session` command below where tmux picks the
client's server: in a shell outside tmux when the client runs outside tmux,
or in a pane of the client's tmux server when the client runs inside tmux.
If you already have a session named `mcp-check`, use another name, such as
`mcp-check-2`, in both commands:

```console
$ tmux new-session -d -s mcp-check
```

Ask the client to list its tools, then call
[`list_sessions`](../tools/list_sessions/). The offered surface contains only
that tool. The result lists the sessions on the server tmux picked, including
`mcp-check`. When no server runs there, the call returns an error result naming
the socket it tried.

Stop the session once the check is done. The leading `=` makes tmux match the
name exactly, so a session such as `mcp-checker` is left alone:

```console
$ tmux kill-session -t '=mcp-check'
```

An empty `LIBTMUX_TOOLSETS` plus the named `LIBTMUX_TOOLS` selection excludes
other operations. Reconnect after changing the selection. Invalid selections
fail startup and write diagnostics to stderr.

To use another server, select its absolute socket with `LIBTMUX_SOCKET_PATH`
or its socket name with `LIBTMUX_SOCKET`. When both are set, the path wins, and
an empty or blank socket variable counts as unset. `LIBTMUX_TMUX_BIN` selects
a specific tmux executable.

The [complete embedded example](../examples/) calls the Swift tool surface
inside a consumer program. The
[launch contract](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/docs/mcp-contract.md#default-launch-and-teardown)
describes how the executable picks its server and when teardown tools join.
The
[configuration source](https://github.com/libtmux/libtmux-swift/blob/e28b31d25dd9f3efcb7536de7930414f29b36e10/Sources/LibTmuxMCP/Configuration.swift#L124-L164)
shows how it reads the tool selection and rejects unknown names.
