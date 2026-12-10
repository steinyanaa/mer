import Foundation

/// Selective single-pass ZIP extraction for Office XML containers (DOCX, XLSX).
/// Extracts only requested XML entries to a temporary directory, reads raw bytes directly,
/// and deletes the temporary directory on exit.
enum OfficeArchive {
    /// Extracts the requested `required` and `optional` entry paths in a single `/usr/bin/unzip` pass
    /// and returns a map of extracted entry path to raw file `Data`.
    ///
    /// - Exit code `11` (unmatched entry) is treated as partial success only when `optional` is non-empty.
    /// - Other non-zero exit codes are treated as archive failures and throw `MerError.failed`.
    /// - Throws `MerError.failed` if any entry in `required` is missing after extraction.
    static func readEntries(from archive: URL,
                            required: [String] = [],
                            optional: [String] = []) async throws -> [String: Data] {
        let entries = required + optional
        guard !entries.isEmpty else { return [:] }

        let tmp = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let allowMissing = !optional.isEmpty
        try await extract(from: archive, patterns: entries, into: tmp, allowMissing: allowMissing)

        var result: [String: Data] = [:]
        let fm = FileManager.default
        for entry in entries {
            guard let fileURL = validatedFileURL(tmp.appendingPathComponent(entry), inside: tmp),
                  !fileURL.isDirectory,
                  fm.fileExists(atPath: fileURL.path) else {
                continue
            }
            if let data = try? Data(contentsOf: fileURL) {
                result[entry] = data
            }
        }

        for req in required where result[req] == nil {
            throw MerError.failed("Missing required archive entry: \(req)")
        }
        return result
    }

    /// Extracts entries matching `pattern` in a single `/usr/bin/unzip` pass and returns the raw `Data`
    /// of the first lexicographically sorted file ending with `suffix` inside `subdirectory`.
    static func readFirstMatching(from archive: URL,
                                  pattern: String,
                                  subdirectory: String,
                                  suffix: String = ".xml") async throws -> Data? {
        let tmp = try OutputNamer.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        try await extract(from: archive, patterns: [pattern], into: tmp, allowMissing: true)

        guard let dirURL = validatedURL(tmp.appendingPathComponent(subdirectory, isDirectory: true), inside: tmp) else {
            return nil
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: dirURL.path),
              let contents = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        let matches = contents
            .filter { !$0.isDirectory && $0.lastPathComponent.hasSuffix(suffix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        for candidate in matches {
            guard let safeURL = validatedFileURL(candidate, inside: tmp) else { continue }
            return try Data(contentsOf: safeURL)
        }
        return nil
    }

    // MARK: - Private helpers

    private static func extract(from archive: URL, patterns: [String], into tmp: URL, allowMissing: Bool) async throws {
        let args = ["-qq", "-o", archive.path] + patterns + ["-d", tmp.path]
        let r = try await Shell.run("/usr/bin/unzip", args, allowFailure: true)
        let ok = r.status == 0 || (allowMissing && r.status == 11)
        guard ok else {
            let tail = r.err.split(separator: "\n").suffix(4).joined(separator: "\n")
            throw MerError.failed("unzip exited with \(r.status)\(tail.isEmpty ? "" : ": " + tail)")
        }
    }

    private static func validatedURL(_ url: URL, inside baseDir: URL) -> URL? {
        let base = baseDir.standardizedFileURL
        let basePrefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        let standardized = url.standardizedFileURL
        guard standardized.path.hasPrefix(basePrefix) else { return nil }
        return standardized
    }

    private static func validatedFileURL(_ url: URL, inside baseDir: URL) -> URL? {
        guard let standardized = validatedURL(url, inside: baseDir) else { return nil }
        let resolvedBase = baseDir.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedPrefix = resolvedBase.path.hasSuffix("/") ? resolvedBase.path : resolvedBase.path + "/"
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(resolvedPrefix) else { return nil }
        return resolved
    }
}
