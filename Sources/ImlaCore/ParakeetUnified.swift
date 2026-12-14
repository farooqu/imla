import CParakeet
import Foundation

/// Parakeet Unified English in batch mode. One warm decoder, used serially.
public final class ParakeetUnifiedEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "imla.parakeet-unified")
    private var decoder: OpaquePointer?

    public init(model: URL) throws {
        if let error = model.path.withCString({ imla_parakeet_open($0, &decoder) }) {
            throw NemotronError(message: "Couldn't load Parakeet Unified: \(String(cString: error))")
        }
    }

    deinit {
        if let decoder { imla_parakeet_close(decoder) }
    }

    public func close() {
        queue.sync {
            if let decoder { imla_parakeet_close(decoder) }
            decoder = nil
        }
    }

    public func startBatch(phrases: [String]) -> ParakeetBatch {
        ParakeetBatch(engine: self, phrases: phrases)
    }

    fileprivate func transcribe(_ samples: [Float], phrases: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.decode(samples, phrases: phrases) })
            }
        }
    }

    private func decode(_ samples: [Float], phrases: [String]) throws -> String {
        guard let decoder else { throw CancellationError() }
        let strings = phrases.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        var text: UnsafePointer<CChar>?
        let error = strings.map { UnsafePointer($0) }.withUnsafeBufferPointer { terms in
            samples.withUnsafeBufferPointer { audio in
                imla_parakeet_run(decoder, audio.baseAddress, Int32(audio.count), terms.baseAddress, Int32(terms.count), &text)
            }
        }
        if let error { throw NemotronError(message: "Couldn't transcribe with Parakeet Unified: \(String(cString: error))") }
        return text.map { String(cString: $0) } ?? ""
    }
}

/// Buffers one recording until stop. The tap and finish/cancel share the lock.
public final class ParakeetBatch: @unchecked Sendable {
    private static let sampleLimit = 10 * 60 * 16_000
    private let engine: ParakeetUnifiedEngine
    private let phrases: [String]
    private let lock = NSLock()
    private var samples: [Float]? = []
    private var tooLong = false

    fileprivate init(engine: ParakeetUnifiedEngine, phrases: [String]) {
        self.engine = engine
        self.phrases = phrases
    }

    public func push(_ chunk: [Float]) {
        lock.withLock {
            guard let count = samples?.count else { return }
            if chunk.count > Self.sampleLimit - count {
                tooLong = true
                samples = nil
            } else {
                samples?.append(contentsOf: chunk)
            }
        }
    }

    public func finish() async throws -> String {
        let audio = try lock.withLock {
            if tooLong {
                throw NemotronError(message: "Parakeet Unified dictation is limited to 10 minutes. Record a shorter dictation.")
            }
            guard let audio = samples else { throw CancellationError() }
            samples = nil
            return audio
        }
        try Task.checkCancellation()
        return audio.isEmpty ? "" : try await engine.transcribe(audio, phrases: phrases)
    }

    public func cancel() { lock.withLock { samples = nil } }
}
