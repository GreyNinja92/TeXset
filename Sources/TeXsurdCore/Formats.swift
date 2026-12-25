import Foundation
import CryptoKit

/// Precompiled preambles. Loading `amsmath` and friends on every run is a large part of a
/// pdflatex run; with `mylatexformat` the preamble is dumped once into a format file, and later
/// runs start from it. Formats are built in the background the first time a preamble is seen, so
/// that run is never slowed down, and are used from the next run on.
///
/// Only pdfLaTeX and LaTeX: XeLaTeX and LuaLaTeX cannot dump system fonts loaded by `fontspec`.
public actor FormatCache {
    public static let shared = FormatCache()

    let folder: URL
    private var building: Set<String> = []
    private var failed: Set<String> = []
    private var available: Bool?
    public var isEnabled = true

    public init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TeXsurd/Formats", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    public func setEnabled(_ enabled: Bool) { isEnabled = enabled }

    static func supports(_ engine: Engine) -> Bool { engine == .pdflatex || engine == .latexDvipdf }

    /// The format's base name for `-fmt=`, if one is ready for this preamble head. Otherwise a
    /// build is started (at most one per preamble) and nil is returned.
    func format(head: String, engine: Engine, compiler: String, environment: ToolEnvironment, additionalFiles: [URL]) -> String? {
        guard isEnabled, Self.supports(engine) else { return nil }
        let key = Self.key(head: head, engine: engine, compiler: compiler, additionalFiles: additionalFiles)
        let directory = folder.appendingPathComponent(key, isDirectory: true)
        let file = directory.appendingPathComponent("eqfmt.fmt")
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.path)
            return directory.appendingPathComponent("eqfmt").path
        }
        guard !building.contains(key), !failed.contains(key), mylatexformatAvailable(environment) else { return nil }
        building.insert(key)
        let formatName = engine == .latexDvipdf ? "latex" : "pdflatex"
        Task.detached(priority: .utility) {
            let ok = Self.build(head: head, formatName: formatName, compiler: compiler, directory: directory,
                                environment: environment, additionalFiles: additionalFiles)
            await self.finished(key, ok: ok)
        }
        return nil
    }

    /// Forgets a format that could not be loaded (for example after a TeX Live update).
    func invalidate(_ base: String) {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: base).deletingLastPathComponent())
    }

    public func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        failed.removeAll()
    }

    private func finished(_ key: String, ok: Bool) {
        building.remove(key)
        if !ok { failed.insert(key) }
        prune(keeping: 24)
    }

    private func mylatexformatAvailable(_ environment: ToolEnvironment) -> Bool {
        if let available { return available }
        var found = false
        if let kpsewhich = environment.find("kpsewhich"),
           let result = try? ProcessRunner.runBlocking(kpsewhich, ["mylatexformat.ltx"], environment: environment.variables, timeout: 10) {
            found = result.succeeded && !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        available = found
        return found
    }

    static func key(head: String, engine: Engine, compiler: String, additionalFiles: [URL]) -> String {
        var text = "\(engine.rawValue)\n\(compiler)\n\(head)"
        for file in additionalFiles {
            let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            text += "\n\(file.path)@\(date?.timeIntervalSince1970 ?? 0)"
        }
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func build(head: String, formatName: String, compiler: String, directory: URL, environment: ToolEnvironment,
                      additionalFiles: [URL]) -> Bool {
        let work = directory.appendingPathExtension("building")
        try? FileManager.default.removeItem(at: work)
        guard (try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: work) }
        for file in additionalFiles {
            try? FileManager.default.createSymbolicLink(at: work.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
        }
        let source = head + "\\begin{document}\\end{document}\n"
        guard (try? source.write(to: work.appendingPathComponent("eqfmt-source.tex"), atomically: true, encoding: .utf8)) != nil else { return false }
        let result = try? ProcessRunner.runBlocking(compiler, ["-ini", "-interaction=nonstopmode", "-halt-on-error", "-jobname=eqfmt",
                                                              "&\(formatName)", "mylatexformat.ltx", "eqfmt-source.tex"],
                                                    directory: work, environment: environment.variables, timeout: 120)
        let built = work.appendingPathComponent("eqfmt.fmt")
        guard result?.succeeded == true, FileManager.default.fileExists(atPath: built.path) else { return false }
        try? FileManager.default.removeItem(at: directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: built, to: directory.appendingPathComponent("eqfmt.fmt"))
            return true
        } catch {
            return false
        }
    }

    /// Keeps the most recently used formats.
    private func prune(keeping count: Int) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let formats = urls.filter { $0.pathExtension.isEmpty }
        guard formats.count > count else { return }
        let sorted = formats.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for url in sorted.dropFirst(count) { try? FileManager.default.removeItem(at: url) }
    }
}

extension Typesetter {
    /// Typesets many requests at once, a few at a time (one per processor core), keeping their order.
    public func typesetAll(_ requests: [TypesetRequest], maxConcurrent: Int = ProcessInfo.processInfo.activeProcessorCount) async -> [TypesetResult?] {
        await withTaskGroup(of: (Int, TypesetResult?).self) { group in
            var results = [TypesetResult?](repeating: nil, count: requests.count)
            var next = 0
            let limit = max(1, min(maxConcurrent, requests.count))
            func add() {
                let index = next
                let request = requests[index]
                group.addTask { (index, try? await self.typeset(request)) }
                next += 1
            }
            for _ in 0..<limit where next < requests.count { add() }
            for await (index, result) in group {
                results[index] = result
                if next < requests.count { add() }
            }
            return results
        }
    }
}
