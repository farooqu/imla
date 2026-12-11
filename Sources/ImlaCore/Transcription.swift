import Foundation

public struct TranscriptionClient: Sendable {
    private let endpoint: URL
    private let model: String
    private let prompt: String

    public init(endpoint: String, model: String, prompt: String = "") throws {
        guard let url = OpenAIEndpoint.url(endpoint), !url.path.isEmpty, url.path != "/" else {
            throw transcriptionError("Enter a full transcription endpoint URL. Use HTTPS for servers outside this Mac.")
        }
        self.endpoint = url
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var credential: EndpointCredential { EndpointCredential(service: "Imla OpenAI Transcription", url: endpoint) }
    public func saveAPIKey(_ key: String) throws { try credential.save(key) }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config)
    }()

    fileprivate func validateModel() throws {
        guard !model.isEmpty else { throw transcriptionError("Enter a speech recognition model ID.") }
    }

    func transcribe(_ samples: [Float], apiKey: String? = nil, session: URLSession? = nil) async throws -> String {
        try Task.checkCancellation()
        try validateModel()
        let key = try apiKey ?? credential.read()
        let boundary = UUID().uuidString
        var body = Data()
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n".utf8)
        if !prompt.isEmpty {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"prompt\"\r\n\r\n\(prompt)\r\n".utf8)
        }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)

        // PCM WAV: mono, 16 kHz, signed 16-bit little-endian.
        let byteCount = UInt32(samples.count * 2)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { body.append(contentsOf: $0) }
        }
        body.append(contentsOf: "RIFF".utf8)
        appendLE(byteCount + 36)
        body.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(UInt16(1)) // mono
        appendLE(UInt32(16_000))
        appendLE(UInt32(32_000))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        body.append(contentsOf: "data".utf8)
        appendLE(byteCount)
        let pcm = samples.map { sample -> Int16 in
            guard sample.isFinite else { return 0 }
            let clipped = min(1, max(-1, sample))
            return Int16(clamping: Int((clipped * 32_768).rounded())).littleEndian
        }
        pcm.withUnsafeBytes { body.append(contentsOf: $0) }
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        try Task.checkCancellation()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await (session ?? Self.session).data(for: request, delegate: NoRedirect())
        } catch let error as URLError {
            try Task.checkCancellation()
            if error.code == .timedOut {
                throw transcriptionError("Speech server timed out. Check your connection or choose Local in Settings.")
            }
            throw transcriptionError("Couldn’t reach the speech server. Check your network or VPN, or choose Local in Settings.")
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            if [401, 403].contains(http.statusCode) {
                throw transcriptionError("Speech server denied access (HTTP \(http.statusCode)). Check the API key in Settings.")
            }
            throw transcriptionError("Speech server returned HTTP \(http.statusCode). Check the endpoint and model in Settings.")
        }
        struct Transcript: Decodable { let text: String }
        guard let transcript = try? JSONDecoder().decode(Transcript.self, from: data) else {
            throw transcriptionError("Speech server didn’t return a JSON transcript.")
        }
        return transcript.text
    }
}

/// Collects microphone chunks until stop. The lock keeps the tap and stop/cancel in sync.
public final class BatchTranscription: @unchecked Sendable {
    private static let sampleLimit = 10 * 60 * 16_000
    private let client: TranscriptionClient
    private let lock = NSLock()
    private var samples: [Float]? = []
    private var tooLong = false

    public init(client: TranscriptionClient) throws {
        try client.validateModel()
        self.client = client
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
            if tooLong { throw transcriptionError("Remote dictation is limited to 10 minutes. Record a shorter dictation.") }
            guard let audio = samples else { throw CancellationError() }
            samples = nil
            return audio
        }
        return audio.isEmpty ? "" : try await client.transcribe(audio)
    }

    public func cancel() { lock.withLock { samples = nil } }
}

private func transcriptionError(_ message: String) -> NSError {
    NSError(domain: "Imla.Transcription", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}
