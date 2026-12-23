import Foundation
import Synchronization

/// The PATH and environment used to run TeX and helper programs.
///
/// GUI apps start with a minimal PATH, so like LaTeXiT this collects the usual Unix and TeX
/// folders, the system's `/etc/paths` files and the process PATH. Reading `/etc/paths` directly
/// replaces LaTeXiT's `. /etc/profile && echo $PATH` shell call.
public struct ToolEnvironment: Sendable {
    public var searchPaths: [String]
    public var variables: [String: String]

    public static let usualPaths = [
        "/Library/TeX/texbin", "/usr/local/texlive/bin", "/opt/homebrew/bin", "/usr/local/bin",
        "/usr/texbin", "/usr/local/texbin", "/opt/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        "/opt/homebrew/sbin", "/usr/local/sbin", "/opt/local/sbin",
    ]

    public init(searchPaths: [String], variables: [String: String]) {
        self.searchPaths = searchPaths
        self.variables = variables
        self.variables["PATH"] = searchPaths.joined(separator: ":")
    }

    private static let cache = Mutex<ToolEnvironment?>(nil)
    private static let loginCache = Mutex<[String]?>(nil)

    /// The environment, computed once.
    public static var current: ToolEnvironment {
        cache.withLock { cached in
            if let cached { return cached }
            let made = discover()
            cached = made
            return made
        }
    }

    public static func discover(extraPaths: [String] = []) -> ToolEnvironment {
        var paths: [String] = []
        func add(_ list: [String]) {
            for path in list where !path.isEmpty && path != "." && !paths.contains(path) { paths.append(path) }
        }
        add(systemPaths())
        add(usualPaths)
        let process = ProcessInfo.processInfo.environment
        add((process["PATH"] ?? "").split(separator: ":").map(String.init))
        add([NSHomeDirectory() + "/bin"])
        add(extraPaths)
        var variables = process
        variables["LANG"] = variables["LANG"] ?? "en_US.UTF-8"
        return ToolEnvironment(searchPaths: paths, variables: variables)
    }

    /// `/etc/paths` and `/etc/paths.d/*`, what `path_helper` reads.
    static func systemPaths() -> [String] {
        var files = ["/etc/paths"]
        if let names = try? FileManager.default.contentsOfDirectory(atPath: "/etc/paths.d") {
            files += names.sorted().map { "/etc/paths.d/" + $0 }
        }
        return files.flatMap { file -> [String] in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
            return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// The PATH a login shell sets up (for "Use login shell"); computed once, with a timeout.
    public static func loginShellPaths() -> [String] {
        loginCache.withLock { cached in
            if let cached { return cached }
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            let result = try? ProcessRunner.runBlocking(shell, ["-l", "-c", "/bin/echo $PATH"], timeout: 10)
            let paths = result.map { String(decoding: $0.stdout, as: UTF8.self) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ":").map(String.init) ?? []
            cached = paths
            return paths
        }
    }

    /// This environment with a login shell's PATH folders in front.
    public func withLoginShellPaths() -> ToolEnvironment {
        var paths = Self.loginShellPaths()
        for path in searchPaths where !paths.contains(path) { paths.append(path) }
        return ToolEnvironment(searchPaths: paths, variables: variables)
    }

    /// The full path of a program found in the search paths.
    public func find(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        for folder in searchPaths {
            let path = (folder as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}

public struct ProcessResult: Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public var output: String { String(decoding: stdout, as: UTF8.self) }
    public var errorOutput: String { String(decoding: stderr, as: UTF8.self) }
    public var succeeded: Bool { status == 0 && !timedOut }
}

public enum ProcessError: Error, LocalizedError, Sendable {
    case notFound(String)
    case launchFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let name): "The program “\(name)” could not be found. Check Settings ▸ Typesetting."
        case .launchFailed(let name, let reason): "“\(name)” could not be started: \(reason)"
        }
    }
}

/// Runs external programs. Output pipes are drained on their own threads so a chatty program
/// cannot block, and a cancelled task terminates its process.
public enum ProcessRunner {
    public static func run(_ executable: String, _ arguments: [String], directory: URL? = nil,
                           environment: [String: String]? = nil, input: Data? = nil,
                           timeout: TimeInterval = 120) async throws -> ProcessResult {
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let result = try runBlocking(executable, arguments, directory: directory, environment: environment,
                                                     input: input, timeout: timeout, box: box)
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.terminate()
        }
    }

    final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func set(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !cancelled
            }
        }

        func terminate() {
            lock.withLock {
                cancelled = true
                if let process, process.isRunning { process.terminate() }
            }
        }
    }

    public static func runBlocking(_ executable: String, _ arguments: [String], directory: URL? = nil,
                                   environment: [String: String]? = nil, input: Data? = nil,
                                   timeout: TimeInterval = 120) throws -> ProcessResult {
        try runBlocking(executable, arguments, directory: directory, environment: environment, input: input,
                        timeout: timeout, box: ProcessBox())
    }

    static func runBlocking(_ executable: String, _ arguments: [String], directory: URL?,
                            environment: [String: String]?, input: Data?, timeout: TimeInterval,
                            box: ProcessBox) throws -> ProcessResult {
        let env = environment ?? ToolEnvironment.current.variables
        let path: String
        if executable.hasPrefix("/") {
            path = executable
        } else if let found = ToolEnvironment(searchPaths: (env["PATH"] ?? "").split(separator: ":").map(String.init),
                                              variables: env).find(executable) {
            path = found
        } else {
            throw ProcessError.notFound(executable)
        }
        guard FileManager.default.isExecutableFile(atPath: path) else { throw ProcessError.notFound(path) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = env
        if let directory { process.currentDirectoryURL = directory }
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe
        // Writing to a process that exits early must not raise SIGPIPE in the app.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            throw ProcessError.launchFailed((path as NSString).lastPathComponent, error.localizedDescription)
        }
        if !box.set(process) { process.terminate() }

        let output = PipeReader(outPipe.fileHandleForReading)
        let errors = PipeReader(errPipe.fileHandleForReading)
        let writer = Thread {
            if let input, !input.isEmpty { try? inPipe.fileHandleForWriting.write(contentsOf: input) }
            try? inPipe.fileHandleForWriting.close()
        }
        writer.start()

        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL); done.wait() }
        }
        return ProcessResult(status: process.terminationStatus, stdout: output.finish(), stderr: errors.finish(), timedOut: timedOut)
    }

    /// Reads a pipe to its end on a background thread.
    final class PipeReader: @unchecked Sendable {
        private var data = Data()
        private let finished = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle) {
            Thread { [self] in
                data = (try? handle.readToEnd()) ?? Data()
                finished.signal()
            }.start()
        }

        func finish() -> Data {
            finished.wait()
            return data
        }
    }

    /// A shell-style rendering of a command for logs.
    public static func commandLine(_ executable: String, _ arguments: [String]) -> String {
        ([executable] + arguments).map { argument in
            argument.contains(where: { " \"'$\\".contains($0) }) ? "\"" + argument.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : argument
        }.joined(separator: " ")
    }
}
