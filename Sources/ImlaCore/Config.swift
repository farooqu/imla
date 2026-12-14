import Foundation

/// A word or phrase you use that speech recognition tends to get wrong.
public struct VocabularyEntry: Codable, Hashable, Identifiable {
    public var id = UUID()
    /// The correct spelling, such as "Kubernetes" or "MR".
    public var term: String
    /// What recognition produces instead, such as "cube" or "em are". Replaced
    /// with `term` before cleanup, as whole words, ignoring case.
    public var soundsLike: [String]

    public init(term: String, soundsLike: [String] = []) {
        self.term = term
        self.soundsLike = soundsLike
    }

    enum CodingKeys: String, CodingKey { case term, soundsLike }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        term = try c.decode(String.self, forKey: .term)
        soundsLike = try c.decodeIfPresent([String].self, forKey: .soundsLike) ?? []
    }
}

public struct Hotkey: Codable, Hashable {
    /// Carbon virtual key code.
    public var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Control-Option-Space.
    public static let `default` = Hotkey(keyCode: 49, modifiers: 0x1000 | 0x0800)
}

public enum LocalSpeechModel: String, Codable, CaseIterable, Sendable {
    case nemotron
    case parakeetUnified

    public var title: String {
        switch self {
        case .nemotron: "Nemotron Streaming"
        case .parakeetUnified: "Parakeet Unified (Q4)"
        }
    }

    public var url: URL {
        switch self {
        case .nemotron: NemotronModel.url
        case .parakeetUnified: HuggingFaceModel.parakeetUnified.url
        }
    }

    public var downloadBytes: Int64 {
        switch self {
        case .nemotron: NemotronModel.downloadBytes
        case .parakeetUnified: HuggingFaceModel.parakeetUnified.downloadBytes
        }
    }

    public func isInstalled() -> Bool {
        switch self {
        case .nemotron: NemotronModel.isInstalled()
        case .parakeetUnified: HuggingFaceModel.parakeetUnified.isInstalled()
        }
    }

    public func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        switch self {
        case .nemotron: try await NemotronModel.install(progress: progress)
        case .parakeetUnified: try await HuggingFaceModel.parakeetUnified.install(progress: progress)
        }
    }
}

/// S1-mini's trained registers, from least to most formal.
public enum CleanupStyle: String, Codable, CaseIterable {
    case casual
    case semiCasual = "semi-casual"
    case semiFormal = "semi-formal"
    case formal

    public var title: String {
        switch self {
        case .casual: "Casual"
        case .semiCasual: "Semi-casual"
        case .semiFormal: "Semi-formal"
        case .formal: "Formal"
        }
    }

    /// What the style does, with the model card's example.
    public var detail: String {
        switch self {
        case .casual: "All lowercase, no apostrophes, and light punctuation: “im gonna be late. i cant walk past him”."
        case .semiCasual: "Keeps a relaxed tone with light capitalization: “hmm, I'm gonna be late. there's a cute dog outside”."
        case .semiFormal: "Sentence case and full punctuation, keeping contractions: “I'm going to be late. There's a cute dog outside.”"
        case .formal: "Sentence case and full punctuation, with contractions spelled out: “I am going to be late. There is a cute dog outside.”"
        }
    }
}

public struct ImlaConfig: Codable, Equatable {
    public var localSpeechModel = LocalSpeechModel.nemotron
    public var llmCleanup = true
    /// The register S1-mini writes in.
    public var cleanupStyle = CleanupStyle.semiFormal
    public var hotkey = Hotkey.default
    public var playSounds = true
    /// Show the words as they're recognized in the pill, instead of the waveform.
    public var liveTranscript = false
    public var boostFromWindow = false
    public var vocabulary: [VocabularyEntry] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        // Tolerate missing keys so new settings don't reset existing files.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ImlaConfig()
        localSpeechModel = (try? c.decodeIfPresent(LocalSpeechModel.self, forKey: .localSpeechModel)) ?? d.localSpeechModel
        llmCleanup = try c.decodeIfPresent(Bool.self, forKey: .llmCleanup) ?? d.llmCleanup
        cleanupStyle = (try? c.decodeIfPresent(CleanupStyle.self, forKey: .cleanupStyle)) ?? d.cleanupStyle
        hotkey = try c.decodeIfPresent(Hotkey.self, forKey: .hotkey) ?? d.hotkey
        playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? d.playSounds
        liveTranscript = try c.decodeIfPresent(Bool.self, forKey: .liveTranscript) ?? d.liveTranscript
        boostFromWindow = try c.decodeIfPresent(Bool.self, forKey: .boostFromWindow) ?? d.boostFromWindow
        vocabulary = try c.decodeIfPresent([VocabularyEntry].self, forKey: .vocabulary) ?? d.vocabulary
    }

    /// Phrases the selected decoder is biased toward.
    public func boostTerms(windowText: () -> String = { "" }) -> [String] {
        var seen = Set<String>()
        let saved = vocabulary.map { $0.term.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard boostFromWindow else { return saved }

        // Prefer distinctive casing (GitHub, HTTP) over title case, which also
        // catches sentence starts. Repeated long words can be lowercase jargon.
        var distinctive = [String](), names = [String](), repeated = [String]()
        var lowercase = Set<String>()
        for token in windowText().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) {
            guard (3...32).contains(token.count), token.allSatisfy(\.isLetter) else { continue }
            let key = token.lowercased()
            guard !seen.contains(key) else { continue }
            if token.dropFirst().contains(where: \.isUppercase) {
                distinctive.append(String(token))
            } else if token.first!.isUppercase {
                names.append(String(token))
            } else if token.count >= 8, !lowercase.insert(key).inserted {
                repeated.append(String(token))
            } else { continue }
            seen.insert(key)
        }
        return saved + (distinctive + names + repeated).prefix(30)
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Imla/config.json")
    }

    /// Moves settings and history from the app's old name, Scribe, the first time Imla runs.
    public static func migrateFromScribe() {
        let support = fileURL.deletingLastPathComponent()
        let old = support.deletingLastPathComponent().appendingPathComponent("Scribe")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: support.path), fm.fileExists(atPath: old.path) else { return }
        try? fm.moveItem(at: old, to: support)
    }

    public static func load(from url: URL = fileURL) -> ImlaConfig {
        guard let data = try? Data(contentsOf: url) else { return ImlaConfig() }
        return (try? JSONDecoder().decode(ImlaConfig.self, from: data)) ?? ImlaConfig()
    }

    public func save(to url: URL = ImlaConfig.fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
