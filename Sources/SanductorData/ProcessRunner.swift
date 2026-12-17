import Foundation
import SanductorDomain
import Synchronization

// MARK: - ProcessResult

/// The captured outcome of a finished process.
public struct ProcessResult: Sendable {
    // MARK: Lifecycle

    /// Creates a result.
    public init(
        status: Int32,
        standardOutput: String,
        standardError: String,
        outputLimitExceeded: Bool = false,
    ) {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.outputLimitExceeded = outputLimitExceeded
    }

    // MARK: Public

    /// The process's exit status.
    public let status: Int32

    /// Captured standard output, up to the requested byte limit.
    public let standardOutput: String

    /// Captured standard error, up to the requested byte limit.
    public let standardError: String

    /// Whether either captured stream exceeded its byte limit.
    public let outputLimitExceeded: Bool

    /// Whether the process exited zero without exceeding its output limit.
    public var succeeded: Bool {
        status == 0 && outputLimitExceeded == false
    }
}

// MARK: - CommandError

/// An error from a failed external command; handled as a generic
/// Error outside this module.
struct CommandError: Error, LocalizedError {
    // MARK: Lifecycle

    /// Creates a command error.
    init(command: String, result: ProcessResult) {
        self.command = command
        self.result = result
    }

    // MARK: Internal

    /// The command that failed, for display.
    let command: String

    /// The failing process's captured result.
    let result: ProcessResult

    /// A readable failure description.
    var errorDescription: String? {
        let detail = result.standardError.isEmpty ? result.standardOutput : result.standardError
        return "`\(command)` failed (\(result.status)): \(detail)"
    }
}

// MARK: - Shell helpers

extension String {
    /// The string single-quoted for a POSIX shell: quotes close,
    /// escape the quote and reopen, so no content can break out of
    /// the quoting. The one quoting implementation for every shell
    /// payload this module builds.
    var shellQuoted: String {
        "'" + replacing("'", with: "'\\''") + "'"
    }
}

// MARK: - ProcessEnvironment

/// The one environment every spawned process starts from.
enum ProcessEnvironment {
    static let searchPath = [
        ProcessInfo.processInfo.environment["PATH"], "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    .compactMap(\.self)
    .joined(separator: ":")

    /// The inherited environment with the tool prefixes on PATH and
    /// any surrounding herdr scrubbed: an inherited HERDR_SESSION or
    /// HERDR_SOCKET_PATH (a dev build or test running inside a herdr
    /// pane) makes every child herdr command target the surrounding
    /// server; a surrounding-server teardown once killed a
    /// production multiplexer and every agent on it that way.
    /// Servers are only ever selected explicitly.
    static func scrubbed(merging extra: [String: String] = [:]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        for variable in [
            "HERDR_SESSION", "HERDR_SOCKET_PATH", "HERDR_ENV",
            "HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID",
        ] {
            environment[variable] = nil
        }
        environment.merge(extra) { _, new in new }
        // Exit tests need TSan preloaded; uninstrumented external tools do not.
        if let preloads = environment["DYLD_INSERT_LIBRARIES"] {
            let libraries = preloads.split(separator: ":").filter { library in
                library.split(separator: "/").last != "libclang_rt.tsan_osx_dynamic.dylib"
            }
            environment["DYLD_INSERT_LIBRARIES"] = libraries.isEmpty ? nil : libraries.joined(separator: ":")
        }
        return environment
    }
}

// MARK: - ProcessRunner

/// Runs external commands and captures their output.
public protocol ProcessRunner: Sendable {
    /// Runs an argv, resolved via `/usr/bin/env`; an optional byte limit caps each stream and stops overflow.
    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
        outputLimit: Int?,
    ) async throws -> ProcessResult

    /// Reads a file directly so binary input never passes through a Swift string.
    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
        outputLimit: Int?,
        standardInput: URL?,
    ) async throws -> ProcessResult
}

public extension ProcessRunner {
    /// Runs without an output limit, as required by callers that capture large diffs or logs.
    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
    ) async throws -> ProcessResult {
        try await run(arguments, workingDirectory: workingDirectory, environment: environment, outputLimit: nil)
    }

    /// Runners without file input must refuse a command that needs it.
    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
        outputLimit: Int?,
        standardInput: URL?,
    ) async throws -> ProcessResult {
        guard standardInput == nil else {
            throw POSIXError(.ENOTSUP)
        }

        return try await run(
            arguments, workingDirectory: workingDirectory, environment: environment, outputLimit: outputLimit,
        )
    }
}

// MARK: - FoundationProcessRunner

/// A `ProcessRunner` backed by Foundation's `Process`, capturing output
/// in temporary files or bounded, continuously drained pipes.
public struct FoundationProcessRunner: ProcessRunner {
    // MARK: Lifecycle

    /// Creates a runner.
    public init() {
        // No configuration is needed.
    }

    // MARK: Public

    public func run(
        _ arguments: [String], workingDirectory: String?, environment: [String: String], outputLimit: Int?,
    ) async throws -> ProcessResult {
        try await run(
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            outputLimit: outputLimit,
            standardInput: nil,
        )
    }

    /// Runs the argv and captures its output. The exit arrives
    /// through the process's own termination handler: parking a
    /// global-queue thread in `waitUntilExit` per process meant a
    /// fan-out of git reads held a blocked thread each, at default
    /// quality of service.
    @concurrent
    public func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
        outputLimit: Int?,
        standardInput: URL?,
    ) async throws -> ProcessResult {
        // Every process the app runs passes through here, so this is
        // where each one's cost is recorded: the command's first
        // words name it, the directory says what it was about.
        try await PerformanceLog.time(
            .process,
            Self.name(of: arguments),
            context: workingDirectory ?? "",
        ) {
            var environment = environment
            var arguments = arguments
            if let executable = arguments.first?.split(separator: "/").last, executable == "git" || executable == "gh" {
                let directory = try await Self.gitDirectory.value
                environment = GitClient.hardenedEnvironment(environment)
                environment["PATH"] = directory + ":" + (environment["PATH"] ?? ProcessEnvironment.searchPath)
                if executable == "git" {
                    arguments[0] = directory + "/git"
                }
                if let workingDirectory {
                    // gh also invokes Git to discover and check out repositories.
                    let result = try await Self.launch(
                        [directory + "/git"] + GitClient.configurationArguments,
                        workingDirectory,
                        environment,
                        outputLimit: nil,
                    )
                    try GitClient.checkConfiguration(result, in: workingDirectory)
                }
            }
            return try await Self.launch(
                arguments, workingDirectory, environment, outputLimit: outputLimit, standardInput: standardInput,
            )
        }
    }

    // MARK: Private

    /// The finished-process continuation; named so the closure's
    /// annotation, which inference needs, stays within line length.
    private typealias Exit = CheckedContinuation<ProcessResult, any Error>

    /// How many words of a command name it in the log: enough for
    /// `git rev-list --count` or `gh pr list` without the arguments
    /// that make every line unique. Git's `-c key=value` hardening
    /// pairs are skipped, or every git call read the same.
    private static let namedWords = 3

    private static let gitProbe: Mutex<Task<String, any Error>?> = .init(nil)

    /// Git and gh share one probe. Keep a successful selection, but let setup retry after installation.
    private static var gitDirectory: Task<String, any Error> {
        gitProbe.withLock { cached in
            if let cached {
                return cached
            }
            let probe = Task {
                try await findGit()
            }
            cached = probe
            return probe
        }
    }

    /// Git 2.54 understands named hooks but cannot turn off an entire event.
    private static func findGit() async throws -> String {
        for directory in ["/opt/homebrew/opt/git/bin", "/usr/bin"] {
            let git = directory + "/git"
            guard FileManager.default.isExecutableFile(atPath: git),
                  let result = try? await launch(
                      [git, "help", "--config"],
                      nil,
                      ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"],
                      outputLimit: nil,
                  ),
                  result.succeeded
            else {
                continue
            }

            let keys = result.standardOutput.split(separator: "\n")
            if keys.contains("core.hooksPath"),
               keys.contains("hook.<event>.enabled") || keys.contains("hook.<friendly-name>.command") == false
            {
                return URL(filePath: directory).resolvingSymlinksInPath().path
            }
        }
        gitProbe.withLock { $0 = nil }
        throw GitClient.ConfigurationError("Install a current Git with `brew install git` and recheck setup.")
    }

    private static func name(of arguments: [String]) -> String {
        // A sandbox launch reads as `sudo --login --set-home` whatever
        // it runs; its own label, in the environment it sets, is the
        // name worth logging.
        let label = arguments.first == "sudo" ? arguments.first { $0.hasPrefix("SANDUCTOR_SESSION=") } : nil
        if let label {
            return "sandbox " + label.dropFirst("SANDUCTOR_SESSION=".count)
        }
        var words = [String]()
        var skipNext = false
        for word in arguments {
            if skipNext {
                skipNext = false
                continue
            }
            if word == "-c" {
                skipNext = true
                continue
            }
            // A flag before the subcommand says nothing about what
            // was run: without this every git call in the log read
            // `git --no-optional-locks` and the subcommand was lost.
            // A flag after it, like `rev-list --count`, is kept.
            if word.hasPrefix("--"), words.count == 1 {
                continue
            }
            words.append(word)
            if words.count == namedWords {
                break
            }
        }
        return words.joined(separator: " ")
    }

    private static func launch(
        _ arguments: [String],
        _ workingDirectory: String?,
        _ extraEnvironment: [String: String],
        outputLimit: Int?,
        standardInput: URL? = nil,
    ) async throws -> ProcessResult {
        // Foundation raises an Objective-C exception when Process.arguments exceeds this count.
        let maximumArguments = 4_096
        guard arguments.count <= maximumArguments else {
            throw POSIXError(.E2BIG)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory ?? "/")
        process.environment = ProcessEnvironment.scrubbed(merging: extraEnvironment)
        process.environment?["PWD"] = process.currentDirectoryURL?.path
        process.standardInput = try standardInput.map(FileHandle.init(forReadingFrom:)) ?? FileHandle.nullDevice
        if let outputLimit {
            return try await BoundedProcessOutput(limit: outputLimit).run(process)
        }

        let outputURL = temporaryFile()
        let errorURL = temporaryFile()
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = outputHandle
        process.standardError = errorHandle

        return try await withCheckedThrowingContinuation { (continuation: Exit) in
            process.terminationHandler = { finished in
                // The parent's handles close once the child is done
                // with its copies, then the whole output reads back.
                try? outputHandle.close()
                try? errorHandle.close()
                continuation.resume(returning: ProcessResult(
                    status: finished.terminationStatus,
                    standardOutput: (try? String(contentsOf: outputURL, encoding: .utf8)) ?? "",
                    standardError: (try? String(contentsOf: errorURL, encoding: .utf8)) ?? "",
                ))
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                try? outputHandle.close()
                try? errorHandle.close()
                continuation.resume(throwing: error)
            }
        }
    }

    private static func temporaryFile() -> URL {
        let url = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("sanductor-" + UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return url
    }
}
