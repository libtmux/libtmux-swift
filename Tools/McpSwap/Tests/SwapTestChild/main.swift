import Foundation

#if os(Linux)
    import Glibc
#else
    import Darwin
#endif

private func recordLock(holding: Bool, path: String) throws {
    let flags = holding ? O_RDWR | O_CREAT | O_EXCL : O_RDWR
    let descriptor = open(path, flags, mode_t(0o600))
    guard descriptor >= 0 else {
        perror("open")
        exit(1)
    }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    if lockf(descriptor, F_TLOCK, 0) == 0 {
        try FileHandle.standardOutput.write(contentsOf: Data("acquired\n".utf8))
        if holding {
            // Change the file after the contender opens it but before it gets the lock.
            _ = readLine()
            Thread.sleep(forTimeInterval: 0.2)
            try file.write(contentsOf: Data("foreign-lock-token".utf8))
            try file.synchronize()
        }
    } else if errno == EACCES || errno == EAGAIN {
        try FileHandle.standardOutput.write(contentsOf: Data("blocked\n".utf8))
    } else {
        perror("lockf")
        exit(1)
    }
    try file.close()
}

// Keep the descendant in the server's process group so the test can observe
// whether preflight cleans up the entire group.
private func startDescendant(pidFile: String) throws {
    let executable = CommandLine.arguments[0]
    var arguments = [strdup(executable), strdup("sleep"), nil]
    defer { for pointer in arguments { free(pointer) } }
    var environment: [UnsafeMutablePointer<CChar>?] = [nil]
    var child: pid_t = 0
    guard posix_spawn(&child, executable, nil, nil, &arguments, &environment) == 0 else {
        exit(1)
    }
    try String(child).write(toFile: pidFile, atomically: true, encoding: .utf8)
}

private func server(_ mode: String) throws {
    guard readLine() != nil else { exit(1) }
    let stdout = FileHandle.standardOutput
    let stderr = FileHandle.standardError
    switch mode {
    case "initialize", "environment", "live":
        if mode == "environment"
            && ProcessInfo.processInfo.environment["MCP_SWAP_PROBE"] != "expected"
        {
            exit(7)
        }
        if mode == "live" {
            guard CommandLine.arguments.count == 4 else { exit(2) }
            try String(getpid()).write(
                toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
            try startDescendant(pidFile: CommandLine.arguments[3])
        }
        let reply = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#
        try stdout.write(contentsOf: Data((reply + "\n").utf8))
        if mode != "live" { return }
    case "reply":
        guard CommandLine.arguments.count == 3 else { exit(2) }
        try stdout.write(contentsOf: Data((CommandLine.arguments[2] + "\n").utf8))
        return
    case "error":
        try stderr.write(contentsOf: Data("first\nsecond\ncould not initialize\n".utf8))
        exit(1)
    case "stdout", "stderr":
        guard CommandLine.arguments.count == 3 else { exit(2) }
        try startDescendant(pidFile: CommandLine.arguments[2])
        let stream = mode == "stderr" ? stderr : stdout
        try stream.write(contentsOf: Data(repeating: 120, count: 8192))
    case "combined":
        try stdout.write(contentsOf: Data(repeating: 120, count: 600))
        try stderr.write(contentsOf: Data(repeating: 121, count: 600))
    default:
        exit(2)
    }
    Thread.sleep(forTimeInterval: 30)
}

guard let mode = CommandLine.arguments.dropFirst().first else { exit(2) }
switch mode {
case "hold", "probe":
    guard CommandLine.arguments.count == 3 else { exit(2) }
    try recordLock(holding: mode == "hold", path: CommandLine.arguments[2])
case "sleep":
    Thread.sleep(forTimeInterval: 30)
default:
    try server(mode)
}
