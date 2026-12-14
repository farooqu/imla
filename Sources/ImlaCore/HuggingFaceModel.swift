import Foundation

/// Pinned model files in the Hugging Face hub cache, shared with other apps.
public struct HuggingFaceModel: Sendable {
    /// "S1-mini" by "Superwhisper". Its license requires that exact name wherever it's used.
    public static let s1Mini = Self(repo: "superwhisper/s1-mini-GGUF",
        revision: "34add00a48a2e5d24e5a4ee5405a99620a3a240c", fileName: "s1-mini-q4_k_m.gguf",
        checksum: "3b41ebe2502cbd03e811d5d16b022f5ab551eda58d62597d152f89535003c634", downloadBytes: 484_219_808)

    public static let parakeetUnified = Self(repo: "handy-computer/parakeet-unified-en-0.6b-gguf",
        revision: "843b1b175ace04f5a89d379c79e2518c0d065b25", fileName: "parakeet-unified-en-0.6b-Q4_K_M.gguf",
        checksum: "a8bf3de2b393bd14ead5a858c3748d5e3b07a20fdeabdd3b498fba4f463fa929", downloadBytes: 477_274_496)

    private let repo: String
    private let revision: String
    private let fileName: String
    private let checksum: String
    public let downloadBytes: Int64

    /// The hub cache, resolved as huggingface_hub does.
    private static var hubCache: URL {
        let env = ProcessInfo.processInfo.environment
        func dir(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        if let path = dir("HF_HUB_CACHE") ?? dir("HUGGINGFACE_HUB_CACHE") { return URL(fileURLWithPath: path) }
        if let home = dir("HF_HOME") { return URL(fileURLWithPath: home).appendingPathComponent("hub") }
        let cache = dir("XDG_CACHE_HOME").map(URL.init(fileURLWithPath:))
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache")
        return cache.appendingPathComponent("huggingface/hub")
    }

    private var repoDirectory: URL { Self.hubCache.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--")) }
    public var url: URL { repoDirectory.appendingPathComponent("snapshots/\(revision)/\(fileName)") }

    /// Checked by size; the checksum is verified when it's downloaded.
    public func isInstalled() -> Bool {
        // The snapshot entry is a symlink to the blob, so measure what it points to.
        (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.size] as? Int64) == downloadBytes
    }

    public func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let blob = repoDirectory.appendingPathComponent("blobs/\(checksum)")
        if (try? FileManager.default.attributesOfItem(atPath: blob.path)[.size] as? Int64) != downloadBytes {
            let source = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(fileName)")!
            let file = try await Downloader.download(source, expectedBytes: downloadBytes, progress: progress)
            defer { try? fm.removeItem(at: file) }
            guard try sha256(of: file) == checksum else {
                throw NemotronError(message: "The downloaded model didn't match its expected checksum")
            }
            try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: blob)
            try fm.moveItem(at: file, to: blob)
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: url)
        try fm.createSymbolicLink(atPath: url.path, withDestinationPath: "../../blobs/\(checksum)")
        progress(1)
    }
}
