import AppKit
import ReviewCore

// The pieces of a local review: find your checkout of the PR's repository, check out
// the PR in its own worktree, and start / find / reopen a Claude Code session there.

/// Where reviews run. Picked in onboarding and Settings › Review.
enum ReviewRunner: String, Codable, CaseIterable, Identifiable {
    case app, cli, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: "Claude app"
        case .cli: "Claude Code CLI"
        case .off: "Off"
        }
    }

    var isAvailable: Bool {
        switch self {
        case .app: ClaudeApp.isInstalled
        case .cli: ClaudeCLI.executable != nil
        case .off: true
        }
    }

    /// The first choice for someone who hasn't picked: what they have installed.
    static var suggested: ReviewRunner {
        [.app, .cli].first(where: \.isAvailable) ?? .off
    }
}

enum LocalReviewError: LocalizedError {
    case claudeAppMissing
    case claudeCLIMissing
    case noCheckout(repository: String)
    case git(String)
    case cli(String)

    var errorDescription: String? {
        switch self {
        case .claudeAppMissing:
            "The Claude app isn't installed."
        case .claudeCLIMissing:
            "Claude Code (the claude command) isn't installed."
        case .cli(let message):
            message
        case .noCheckout(let repository):
            "No local checkout of \(repository) found. Add the folder it's in under Settings › Review."
        case .git(let message):
            "Git failed: \(message)"
        }
    }
}

enum LocalRepos {
    /// Your checkout of `repository` (owner/name), if one is in `roots`.
    static func find(_ repository: String, in roots: [String]) async -> URL? {
        let wanted = repository.lowercased()
        return await clones(in: roots).first { $0.repository == wanted }?.folder
    }

    /// GitHub clones two levels deep in each folder (~/Code/api, ~/Code/acme/api). Reads
    /// .git/config directly, so no git process per folder.
    static func clones(in roots: [String]) async -> [(folder: URL, repository: String)] {
        await Task.detached {
            let fm = FileManager.default
            var found: [(folder: URL, repository: String)] = []
            for root in roots.map({ URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) {
                let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
                let grandchildren = children.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
                for folder in [root] + children + grandchildren {
                    let config = folder.appendingPathComponent(".git/config")
                    guard let text = try? String(contentsOf: config, encoding: .utf8),
                          let origin = GitRemote.originURL(fromGitConfig: text),
                          let repository = GitRemote.repository(fromRemoteURL: origin) else { continue }
                    found.append((folder, repository))
                }
            }
            return found
        }.value
    }
}

enum Worktrees {
    /// One folder per review thread, outside your checkout, so reviewing never touches your
    /// working copy and parallel threads never share files (or test runs). It's also how we
    /// find each thread's Claude session afterwards: its folder is this path.
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".reviewqueue/worktrees")

    /// Thread 1 is `<owner>-<repo>-<number>`, the next ones get `-2`, `-3`.
    static func path(for request: ReviewRequest, thread: Int) -> URL {
        let name = "\(request.repository.replacingOccurrences(of: "/", with: "-"))-\(request.number)"
        return root.appendingPathComponent(thread == 1 ? name : "\(name)-\(thread)")
    }

    /// Fetches the PR's head into a private ref and checks it out in `count` worktrees, creating
    /// them the first time and moving them to the new head after that. Worktrees of threads
    /// beyond `count`, left from an earlier bigger run, are removed.
    static func prepare(repo: URL, request: ReviewRequest, count: Int) async throws -> [URL] {
        try await perClone.run(repo.path) {
            let ref = "refs/reviewqueue/pr-\(request.number)"
            try await git(["fetch", "--quiet", "origin", "+pull/\(request.number)/head:\(ref)"], in: repo,
                          token: await TokenProvider.resolve().token)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var worktrees: [URL] = []
            for thread in 1...count {
                let worktree = path(for: request, thread: thread)
                if FileManager.default.fileExists(atPath: worktree.path) {
                    try await git(["checkout", "--quiet", "--force", "--detach", ref], in: worktree)
                } else {
                    try await git(["worktree", "add", "--quiet", "--detach", worktree.path, ref], in: repo)
                }
                worktrees.append(worktree)
            }
            for thread in (count + 1)...max(count + 1, ReviewRun.maxThreads) {
                let leftover = path(for: request, thread: thread)
                if FileManager.default.fileExists(atPath: leftover.path) {
                    _ = try? await git(["worktree", "remove", "--force", leftover.path], in: repo)
                }
            }
            return worktrees
        }
    }

    static func remove(_ worktrees: [URL], repo: URL, number: Int) async {
        _ = try? await perClone.run(repo.path) {
            for worktree in worktrees {
                _ = try? await git(["worktree", "remove", "--force", worktree.path], in: repo)
            }
            _ = try? await git(["update-ref", "-d", "refs/reviewqueue/pr-\(number)"], in: repo)
        }
    }

    /// Git in one clone runs one job at a time: two reviews of the same repository starting
    /// together would otherwise race for its lock files, and one would fail.
    private static let perClone = SerialQueues()

    @discardableResult
    private static func git(_ arguments: [String], in folder: URL, token: String? = nil) async throws -> String {
        try await Task.detached {
            let process = Process()
            let output = Pipe()
            let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = folder
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_TERMINAL_PROMPT"] = "0"  // fail instead of hanging on a credentials prompt
            if let token {
                // Fetch with the app's GitHub token instead of the keychain: /usr/bin/git's credential
                // helper isn't the one that saved your github.com login, so macOS would ask for your
                // keychain password on every review. Passed through the environment, not argv, so it
                // doesn't show up in `ps`. SSH remotes ignore it.
                let basic = Data("x-access-token:\(token)".utf8).base64EncodedString()
                environment["GIT_CONFIG_COUNT"] = "2"
                environment["GIT_CONFIG_KEY_0"] = "credential.helper"
                environment["GIT_CONFIG_VALUE_0"] = ""
                environment["GIT_CONFIG_KEY_1"] = "http.https://github.com/.extraheader"
                environment["GIT_CONFIG_VALUE_1"] = "Authorization: Basic \(basic)"
            }
            process.environment = environment
            process.standardOutput = output
            process.standardError = errors
            try process.run()
            let out = output.fileHandleForReading.readDataToEndOfFile()
            let err = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw LocalReviewError.git(String(message.prefix(300)))
            }
            return String(decoding: out, as: UTF8.self)
        }.value
    }
}

/// Runs work one at a time per key, in the order it was asked for.
actor SerialQueues {
    private var tails: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ key: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tails[key]
        let task = Task {
            await previous?.value
            return try await work()
        }
        tails[key] = Task { _ = try? await task.value }
        return try await task.value
    }
}

/// The Claude app's own links (the ones its Finder action uses), and what it saves about
/// each Code session. The links are stable; the session files are undocumented internals,
/// so everything that reads them returns nil rather than failing when they change.
enum ClaudeApp {
    struct Session {
        let localID: String
        let cliSessionIDs: [String]
        let createdAt: Date
        let completedTurns: Int
        let turnOpen: Bool
    }

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!) != nil
    }

    /// A new Code session in `folder` with `prompt` as its first message.
    @MainActor static func startSession(in folder: URL, prompt: String) -> Bool {
        var link = URLComponents()
        link.scheme = "claude"
        link.host = "code"
        link.path = "/new"
        // The app won't take a first message starting with "/" from a link; a space makes it plain text.
        let prompt = prompt.hasPrefix("/") ? " " + prompt : prompt
        link.queryItems = [URLQueryItem(name: "folder", value: folder.path), URLQueryItem(name: "q", value: prompt)]
        guard let url = link.url else { return false }
        return NSWorkspace.shared.open(url)
    }

    @MainActor static func openSession(_ localID: String) {
        guard let url = URL(string: "claude://code/continue?session=\(localID)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens a session the claude command ran. The app doesn't list those by itself: the
    /// first time, its resume link imports the session (as "local_<id>"); after that it's a
    /// session like any other, so it's opened directly.
    @MainActor static func openCLISession(_ sessionID: String) async {
        let imported = await hasSession(localID: "local_\(sessionID)")
        let link = imported ? "claude://code/continue?session=local_\(sessionID)"
            : "claude://resume?session=\(sessionID)"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    static func importLink(for sessionID: String) -> URL? {
        URL(string: "claude://resume?session=\(sessionID)")
    }

    private static func hasSession(localID: String) async -> Bool {
        await Task.detached {
            let root = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return false }
            while let file = files.nextObject() as? URL {
                if file.lastPathComponent == "\(localID).json" { return true }
            }
            return false
        }.value
    }

    /// The newest session working in `folder` that started after `date`, or, once its
    /// id is known, that session.
    static func session(in folder: URL, startedAfter date: Date, id: String? = nil) async -> Session? {
        await Task.detached {
            let wanted = folder.resolvingSymlinksInPath().path
            let root = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }

            var newest: Session?
            while let file = files.nextObject() as? URL {
                guard file.lastPathComponent.hasPrefix("local_"), file.pathExtension == "json",
                      let data = try? Data(contentsOf: file),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let localID = record["sessionId"] as? String,
                      id == nil || localID == id,
                      (record["isArchived"] as? Bool) != true,
                      let created = (record["createdAt"] as? NSNumber).map({ Date(timeIntervalSince1970: $0.doubleValue / 1000) }),
                      created >= date else { continue }
                let folders = [record["cwd"], record["originCwd"], (record["folderPlace"] as? [String: Any])?["realPath"]]
                    .compactMap { $0 as? String }
                    .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
                guard folders.contains(wanted), created > (newest?.createdAt ?? .distantPast) else { continue }

                let millis = { (key: String) in (record[key] as? NSNumber)?.int64Value ?? 0 }
                newest = Session(
                    localID: localID,
                    cliSessionIDs: ["lastAssistantCliSessionId", "cliSessionId"].compactMap { record[$0] as? String },
                    createdAt: created,
                    completedTurns: (record["completedTurns"] as? NSNumber)?.intValue ?? 0,
                    turnOpen: millis("turnOpenAt") > millis("lastTurnEdgeAt"))
            }
            return newest
        }.value
    }

    static func latestScore(of session: Session) async -> Int? {
        await Transcripts.latestScore(sessionIDs: session.cliSessionIDs)
    }
}

/// Claude Code's transcripts: ~/.claude/projects/<folder>/<session id>.jsonl, for the app and the CLI alike.
enum Transcripts {
    static func find(_ sessionID: String) -> URL? {
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.lazy.map { $0.appendingPathComponent("\(sessionID).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func wasStopped(sessionIDs: [String]) async -> Bool {
        await Task.detached {
            sessionIDs.contains { id in
                find(id).flatMap { try? Data(contentsOf: $0) }.map(Verdict.wasStopped(transcript:)) ?? false
            }
        }.value
    }

    /// The latest verdict score in the first of these sessions that has one.
    static func latestScore(sessionIDs: [String]) async -> Int? {
        await Task.detached {
            for id in sessionIDs {
                if let file = find(id), let data = try? Data(contentsOf: file),
                   let score = Verdict.latestScore(inTranscript: data) {
                    return score
                }
            }
            return nil
        }.value
    }
}

/// Runs reviews with the `claude` command, headless (`-p`), so there's nothing to set up:
/// - No trust prompt. Every PR gets a new worktree folder, and Claude Code trusts folders one
///   by one, so a background session would ask for each PR. Opening the review later asks once.
/// - The PR's code isn't yours, so its own Claude settings (hooks) and MCP servers are ignored:
///   only your user settings load. Auto mode lets it run gh, git and tests; risky actions are blocked.
/// - We pick the session id, so its transcript (and the verdict) is easy to find.
enum ClaudeCLI {
    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static let logs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".reviewqueue/logs")

    /// Starts the review and returns its process id. Runs through a login shell, so the
    /// session has your PATH (gh, node, your test tools) the way a terminal would.
    static func start(_ claude: URL, in folder: URL, prompt: String, sessionID: String) throws -> Int32 {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let log = logs.appendingPathComponent("\(sessionID).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", #"cd "$1" && shift && exec "$@""#, "reviewqueue", folder.path, claude.path,
                             "-p", prompt, "--session-id", sessionID, "--permission-mode", "auto",
                             "--setting-sources", "user", "--strict-mcp-config"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        // A handler makes Foundation reap the process when it exits, so `isRunning` turns false.
        process.terminationHandler = { _ in }
        try process.run()
        return process.processIdentifier
    }

    /// Whether the CLI is signed in. It has its own login, separate from the Claude app's.
    /// Nil if it couldn't tell.
    static func isSignedIn() async -> Bool? {
        guard let claude = executable else { return nil }
        return await Task.detached {
            let process = Process()
            let output = Pipe()
            process.executableURL = claude
            process.arguments = ["auth", "status"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return status?["loggedIn"] as? Bool
        }.value
    }

    @MainActor static func signIn() {
        guard let claude = executable else { return }
        runInTerminal("exec \(quoted(claude.path)) auth login", name: "sign-in")
    }

    static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    static func stop(_ pid: Int32) {
        kill(pid, SIGTERM)
    }

    /// Why a run stopped without a review, in words.
    static func failure(of sessionID: String) -> String {
        guard let output = lastOutput(of: sessionID) else { return "Claude Code stopped before the review started." }
        if output.localizedCaseInsensitiveContains("authenticate") {
            return "Claude Code isn't signed in. Sign in from Settings › Review."
        }
        return "Claude Code stopped: \(output)"
    }

    /// The end of the run's output, for when it failed.
    static func lastOutput(of sessionID: String) -> String? {
        guard let data = try? Data(contentsOf: logs.appendingPathComponent("\(sessionID).log")) else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.suffix(300))
    }

    /// Opens the session in Terminal (`claude --resume`). The first time in a folder,
    /// Claude Code asks whether you trust it there.
    @MainActor static func open(sessionID: String, in folder: URL) {
        guard let claude = executable else { return }
        runInTerminal("cd \(quoted(folder.path)) && exec \(quoted(claude.path)) --resume \(sessionID)", name: "open-\(sessionID)")
    }

    /// Opens Terminal running `command`, through a .command file: no automation permission needed.
    @MainActor private static func runInTerminal(_ command: String, name: String) {
        let script = "#!/bin/zsh -l\n\(command)\n"
        let file = logs.appendingPathComponent("\(name).command")
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch {}
    }

    private static func quoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
