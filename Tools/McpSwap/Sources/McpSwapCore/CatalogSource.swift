import Foundation

enum SwapError: Error, Equatable, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let text): text
        }
    }
}

enum ClientName: String, CaseIterable, Codable, Sendable {
    case claude
    case codex
    case cursor
    case gemini
    case grok
    case agy
    case opencode
    case pi
}

enum ConfigFormat: String, Codable, Sendable {
    case json
    case jsonc
    case toml
}

enum EntryDialect: String, Codable, Sendable {
    case standard
    case claude
    case opencode
}

enum Scope: String, CaseIterable, Codable, Sendable {
    case user
    case project

    static func normalized(for client: ClientName, requested: Scope?) -> Scope {
        client == .claude ? requested ?? .project : .user
    }
}

struct Roots: Equatable, Sendable {
    let home: URL
    let configHome: URL
    let stateHome: URL

    init(home: URL, configHome: URL, stateHome: URL) throws {
        guard home.path.hasPrefix("/"), configHome.path.hasPrefix("/"),
            stateHome.path.hasPrefix("/")
        else {
            throw SwapError.message("configuration roots must be absolute")
        }
        self.home = home.standardizedFileURL
        self.configHome = configHome.standardizedFileURL
        self.stateHome = stateHome.standardizedFileURL
    }

    static func discover(environment: [String: String] = ProcessInfo.processInfo.environment) throws
        -> Roots
    {
        guard let rawHome = environment["HOME"], rawHome.hasPrefix("/") else {
            throw SwapError.message("HOME must name an absolute directory")
        }
        let home = URL(fileURLWithPath: rawHome)
        func absolute(_ name: String, fallback: URL) -> URL {
            guard let value = environment[name], value.hasPrefix("/") else { return fallback }
            return URL(fileURLWithPath: value)
        }
        return try Roots(
            home: home,
            configHome: absolute(
                "XDG_CONFIG_HOME", fallback: home.appending(path: ".config")),
            stateHome: absolute(
                "XDG_STATE_HOME", fallback: home.appending(path: ".local/state"))
        )
    }

    var swapDirectory: URL { stateHome.appending(path: "libtmux-mcp-dev/swap") }
    var stateDirectory: URL { swapDirectory.appending(path: "swift") }
    var stateFile: URL { stateDirectory.appending(path: "state.json") }
    var lockFile: URL { swapDirectory.appending(path: "state.lock") }
}

struct Client: Equatable, Sendable {
    let name: ClientName
    let binary: String
    let configPath: URL
    let format: ConfigFormat
    let container: String
    let dialect: EntryDialect
}

func knownClients(roots: Roots) -> [Client] {
    [
        Client(
            name: .claude,
            binary: "claude",
            configPath: roots.home.appending(path: ".claude.json"),
            format: .json,
            container: "mcpServers",
            dialect: .claude
        ),
        Client(
            name: .codex,
            binary: "codex",
            configPath: roots.home.appending(path: ".codex/config.toml"),
            format: .toml,
            container: "mcp_servers",
            dialect: .standard
        ),
        Client(
            name: .cursor,
            binary: "cursor-agent",
            configPath: roots.home.appending(path: ".cursor/mcp.json"),
            format: .json,
            container: "mcpServers",
            dialect: .standard
        ),
        Client(
            name: .gemini,
            binary: "gemini",
            configPath: roots.home.appending(path: ".gemini/settings.json"),
            format: .json,
            container: "mcpServers",
            dialect: .standard
        ),
        Client(
            name: .grok,
            binary: "grok",
            configPath: roots.home.appending(path: ".grok/config.toml"),
            format: .toml,
            container: "mcp_servers",
            dialect: .standard
        ),
        Client(
            name: .agy,
            binary: "agy",
            configPath: roots.home.appending(path: ".gemini/config/mcp_config.json"),
            format: .json,
            container: "mcpServers",
            dialect: .standard
        ),
        Client(
            name: .opencode,
            binary: "opencode",
            configPath: roots.configHome.appending(path: "opencode/opencode.jsonc"),
            format: .jsonc,
            container: "mcp",
            dialect: .opencode
        ),
        Client(
            name: .pi,
            binary: "pi",
            configPath: roots.home.appending(path: ".pi/agent/mcp.json"),
            format: .jsonc,
            container: "mcpServers",
            dialect: .standard
        ),
    ]
}

func selectClientNames(_ selectors: [String]) throws -> [ClientName] {
    guard !selectors.isEmpty else { return [] }
    var wanted = Set<ClientName>()
    for selector in selectors.flatMap({ $0.split(separator: ",").map(String.init) }) {
        let normalized = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = normalized == "antigravity" ? "agy" : normalized
        guard let name = ClientName(rawValue: canonical) else {
            throw SwapError.message("unknown client \(normalized.debugDescription)")
        }
        wanted.insert(name)
    }
    return ClientName.allCases.filter(wanted.contains)
}

struct RepoMetadata: Equatable, Sendable {
    let package: URL
    let server: String
    let entry: String
}

enum SourceFlavor: String, CaseIterable, Sendable {
    case dev
    case debug
    case release
    case installed
}

struct ServerSpec: Equatable, Codable, Sendable {
    var command: String
    var arguments: [String]
    var environment: [String: String]

    func entry(for dialect: EntryDialect) -> [String: Any] {
        switch dialect {
        case .claude:
            return [
                "type": "stdio",
                "command": command,
                "args": arguments,
                "env": environment,
            ]
        case .opencode:
            var entry: [String: Any] = [
                "type": "local",
                "command": [command] + arguments,
            ]
            if !environment.isEmpty { entry["environment"] = environment }
            return entry
        case .standard:
            var entry: [String: Any] = ["command": command, "args": arguments]
            if !environment.isEmpty { entry["env"] = environment }
            return entry
        }
    }

    var localRepository: URL? {
        if URL(fileURLWithPath: command).lastPathComponent == "swift",
            let option = arguments.firstIndex(of: "--package-path"),
            arguments.indices.contains(option + 1)
        {
            return repositoryRoot(forPackage: URL(fileURLWithPath: arguments[option + 1]))
        }
        let components = URL(fileURLWithPath: command).standardizedFileURL.pathComponents
        guard let build = components.firstIndex(of: ".build") else { return nil }
        return repositoryRoot(
            forPackage: URL(
                fileURLWithPath: NSString.path(withComponents: Array(components[..<build])))
        )
    }
}

private func repositoryRoot(forPackage package: URL) -> URL {
    let standardized = package.standardizedFileURL
    return standardized.lastPathComponent == "swift"
        ? standardized.deletingLastPathComponent() : standardized
}

func resolveRepoMetadata(repo: URL) throws -> RepoMetadata {
    let root = repo.standardizedFileURL
    let rootManifest = root.appending(path: "Package.swift")
    let nested = root.appending(path: "swift")
    let package = FileManager.default.fileExists(atPath: rootManifest.path) ? root : nested
    let manifest = package.appending(path: "Package.swift")
    guard let data = FileManager.default.contents(atPath: manifest.path),
        let text = String(data: data, encoding: .utf8)
    else {
        throw SwapError.message("\(manifest.path) does not exist or is not UTF-8")
    }
    let expression = try NSRegularExpression(
        pattern: #"\.executable\(\s*name:\s*\"([^\"]+)\""#
    )
    let range = NSRange(text.startIndex..., in: text)
    guard let match = expression.firstMatch(in: text, range: range),
        let nameRange = Range(match.range(at: 1), in: text)
    else {
        throw SwapError.message("\(manifest.path) declares no executable product")
    }
    let entry = String(text[nameRange])
    let server = entry.hasSuffix("-mcp") ? String(entry.dropLast(4)) : entry
    return RepoMetadata(package: package, server: server, entry: entry)
}

func buildLocalSpec(
    repo: URL,
    entry: String,
    flavor: SourceFlavor = .dev,
    executableLookup: (String) -> URL? = executableOnPath
) throws -> ServerSpec {
    let metadata = try resolveRepoMetadata(repo: repo)
    switch flavor {
    case .dev:
        return try swiftRunSpec(
            package: metadata.package, entry: entry, executableLookup: executableLookup)
    case .installed:
        return ServerSpec(command: entry, arguments: [], environment: [:])
    case .debug, .release:
        guard entry != ".", entry != "..", !entry.isEmpty, !entry.contains("/") else {
            throw SwapError.message("a prebuilt entry must be a single executable name")
        }
        let binary = metadata.package.appending(path: ".build/\(flavor.rawValue)/\(entry)")
        guard FileManager.default.fileExists(atPath: binary.path) else {
            throw SwapError.message("\(binary.path) does not exist; build it first")
        }
        return ServerSpec(
            command: binary.resolvingSymlinksInPath().path,
            arguments: [],
            environment: [:]
        )
    }
}

private func swiftRunSpec(package: URL, entry: String, executableLookup: (String) -> URL?) throws
    -> ServerSpec
{
    guard let executable = executableLookup("swift") else {
        throw SwapError.message("swift is not available on PATH")
    }
    return ServerSpec(
        command: executable.standardizedFileURL.path,
        arguments: ["run", "--package-path", package.path, entry],
        environment: [:]
    )
}

struct PullRequestSource {
    private let checkout: URL
    private let ref: String
    private let revision: String

    init(repo: URL, number: Int, cache: URL) throws {
        guard number > 0 else { throw SwapError.message("pull request number must be positive") }
        ref = "refs/pull/\(number)/head"
        let head = try git(["ls-remote", "--exit-code", "origin", ref], in: repo)
        let fields = head.split(separator: "\t")
        guard fields.count == 2, fields[1] == ref, [40, 64].contains(fields[0].count),
            fields[0].allSatisfy(\.isHexDigit)
        else { throw SwapError.message("origin did not return a commit for \(ref)") }
        revision = String(fields[0])
        checkout = cache.appending(path: "libtmux-mcp-dev/swift/pr-\(number)/\(revision)")
    }

    func spec(entry: String, executableLookup: (String) -> URL?) throws -> ServerSpec {
        try swiftRunSpec(package: checkout, entry: entry, executableLookup: executableLookup)
    }

    func prepare(repo: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: checkout.path) {
            let parent = checkout.deletingLastPathComponent()
            let staging = parent.appending(path: UUID().uuidString)
            try files.createDirectory(
                at: staging, withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: UInt16(0o700))])
            defer { try? files.removeItem(at: staging) }
            let remote = try gitRemoteURL(repo: repo)
            let format = revision.count == 40 ? "sha1" : "sha256"
            try git(["init", "--quiet", "--object-format=\(format)"], in: staging)
            try git(
                [
                    "fetch", "--quiet", "--depth=1", "--no-tags", "--no-write-fetch-head", "--",
                    remote, ref,
                ],
                in: staging)
            // If the ref moved since planning, never substitute the new head.
            try git(["checkout", "--quiet", "--detach", revision], in: staging)
            try files.moveItem(at: staging, to: checkout)
        }
        guard try FileIdentity.captureMetadata(checkout, follow: false).kind == .directory,
            try git(["rev-parse", "HEAD"], in: checkout) == revision,
            try git(
                [
                    "status", "--porcelain", "--untracked-files=normal", "--", ".",
                    ":(exclude).build", ":(exclude).swiftpm",
                ],
                in: checkout
            ).isEmpty,
            files.fileExists(atPath: checkout.appending(path: "Package.swift").path)
        else { throw SwapError.message("expected a clean Swift package at \(checkout.path)") }
    }
}

func gitRemoteURL(repo: URL) throws -> String {
    let remote = try git(["remote", "get-url", "origin"], in: repo)
    if remote.hasPrefix("/") || remote.contains(":") { return remote }
    return repo.appending(path: remote).standardizedFileURL.path
}

@discardableResult
private func git(_ arguments: [String], in repo: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", repo.path] + arguments
    var environment = ProcessInfo.processInfo.environment
    for key in [
        "GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
    ] {
        environment.removeValue(forKey: key)
    }
    environment["GIT_TERMINAL_PROMPT"] = "0"
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw SwapError.message("git \(arguments[0]) failed while preparing the pull request")
    }
    return try strictUTF8(data, label: "git output").trimmingCharacters(in: .whitespacesAndNewlines)
}

func executableOnPath(_ name: String) -> URL? {
    executableOnPath(name, environment: ProcessInfo.processInfo.environment)
}

func executableOnPath(_ name: String, environment: [String: String]) -> URL? {
    guard let path = environment["PATH"] else { return nil }
    for directory in path.split(separator: ":") {
        let candidate = URL(fileURLWithPath: String(directory)).appending(path: name)
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    return nil
}
