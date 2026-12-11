import AppKit
import AVFoundation
import ImlaCore

private protocol RecognitionSession: AnyObject {
    func push(_ samples: [Float])
    func finish() async throws -> String
    func cancel()
}

extension NemotronStream: RecognitionSession {}
extension BatchTranscription: RecognitionSession {}

struct HistoryItem: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    let raw: String
    let final: String
    let app: String?
    /// How long you spoke.
    let seconds: TimeInterval
    /// After you stopped: until the final transcript, how long cleanup took, and until the
    /// text was pasted. Missing in dictations from older versions, and cleanup when it's off.
    var transcribed: TimeInterval?
    var cleanup: TimeInterval?
    var ready: TimeInterval?
    /// How S1-mini styled it, such as "Semi-formal, email". Missing for other cleanup.
    var style: String?
}

@MainActor
final class DictationController: ObservableObject {
    enum ModelState: Equatable {
        case missing
        case installing(progress: Double)
        case loading
        case ready
        case failed(String)
    }

    enum Phase: Equatable {
        case idle, listening, transcribing, polishing
        /// The notice is only for something the user must act on.
        case done(notice: String?)
        case failed(String)

        var isBusy: Bool { self == .listening || self == .transcribing || self == .polishing }
    }

    @Published private(set) var phase: Phase = .idle
    /// Microphone loudness from 0 to 1, about ten times a second.
    @Published private(set) var level: Float = 0
    /// The transcript so far, for the pill's live preview.
    @Published private(set) var preview = ""
    /// Saved to disk so a dictation that couldn't be pasted survives a restart.
    @Published private(set) var history: [HistoryItem]
    /// Where the caret was when dictation started, in screen points with a top-left origin.
    @Published private(set) var anchor: CGRect?
    @Published var settingsTab = 0
    @Published private(set) var hotkeyRegistered = true
    @Published private(set) var modelState: ModelState = .loading
    /// The built-in cleanup model, S1-mini.
    @Published private(set) var cleanupModelState: ModelState = .loading
    /// The failure on the pill is that the models aren't set up; clicking it opens Settings.
    @Published private(set) var failureOpensSettings = false
    /// Opens the Settings window. The menu bar icon provides it, since it's always on screen.
    var showSettingsWindow: (() -> Void)?
    /// Models whose downloads overlap, so the progress covers all of them.
    private var downloads: [(bytes: Int64, state: KeyPath<DictationController, ModelState>)] = []
    @Published var config: ImlaConfig {
        didSet {
            guard config != oldValue else { return }
            try? config.save()
            if config.hotkey != oldValue.hotkey { registerHotkey() }
            if config.speechEngine != oldValue.speechEngine {
                if config.speechEngine == .local {
                    switch modelState {
                    case .installing: break
                    default:
                        modelState = .loading
                        Task { await loadModel() }
                    }
                } else {
                    modelLoadID = UUID()
                    engine = nil
                }
            }
            if config.usesBuiltInCleanup != oldValue.usesBuiltInCleanup { Task { await loadCleanupModel() } }
        }
    }

    private static let mainHotkey: UInt32 = 1
    private static let cancelHotkey: UInt32 = 2

    private let recorder = AudioRecorder()
    private var engine: NemotronEngine?
    private var modelLoadID = UUID()
    private var cleaner: S1MiniEngine?
    private var recognition: (any RecognitionSession)?
    private var targetApp: NSRunningApplication?
    private var target: FocusTarget?
    private var startedAt = Date()
    private var pressedAt = Date.distantPast
    private var work: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?

    init() {
        ImlaConfig.migrateFromScribe()
        history = Self.loadHistory()
        config = ImlaConfig.load()
        if !FileManager.default.fileExists(atPath: ImlaConfig.fileURL.path) { try? config.save() }
        registerHotkey()
        // Permissions are asked for in the welcome window, after it says what each is for.
        Task { await loadModel() }
        Task { await loadCleanupModel() }
    }

    // MARK: Models

    /// Frees both models. ggml's Metal device is torn down when the process exits,
    /// and it aborts if a model's GPU buffers are still alive then.
    func unloadModels() {
        cancel()
        modelLoadID = UUID()
        engine = nil
        cleaner = nil
    }

    /// Loads the shared model if it's installed; otherwise Settings offers to download it.
    func loadModel() async {
        modelState = .loading
        guard config.speechEngine == .local else { return }
        let id = UUID()
        modelLoadID = id
        let url = NemotronModel.url
        let result: Result<NemotronEngine?, Error> = await Task.detached {
            guard NemotronModel.isInstalled() else { return .success(nil) }
            return Result { try NemotronEngine(model: url) }
        }.value
        guard modelLoadID == id else { return }
        switch result {
        case .success(let loaded?): engine = loaded; modelState = .ready
        case .success(nil): modelState = .missing
        case .failure(let error): modelState = .failed(error.localizedDescription)
        }
    }

    /// Loads S1-mini while it's the cleanup engine and frees it otherwise.
    func loadCleanupModel() async {
        guard config.usesBuiltInCleanup else { cleaner = nil; cleanupModelState = .loading; return }
        guard cleaner == nil else { cleanupModelState = .ready; return }
        cleanupModelState = .loading
        let url = S1MiniModel.url
        let result: Result<S1MiniEngine?, Error> = await Task.detached {
            guard S1MiniModel.isInstalled() else { return .success(nil) }
            return Result { try S1MiniEngine(model: url) }
        }.value
        // The setting may have changed while it loaded.
        guard config.usesBuiltInCleanup else { return }
        switch result {
        case .success(let loaded?): cleaner = loaded; cleanupModelState = .ready
        case .success(nil): cleanupModelState = .missing
        case .failure(let error): cleanupModelState = .failed(error.localizedDescription)
        }
    }

    func installModel() {
        guard config.speechEngine == .local else { return }
        install(\.modelState, NemotronModel.downloadBytes, NemotronModel.install, then: loadModel)
    }

    func installCleanupModel() {
        install(\.cleanupModelState, S1MiniModel.downloadBytes, S1MiniModel.install, then: loadCleanupModel)
    }

    /// The models dictation needs that aren't installed, with their download sizes.
    var missingModels: [Int64] {
        var sizes: [Int64] = []
        if config.speechEngine == .local, Self.needsInstall(modelState) { sizes.append(NemotronModel.downloadBytes) }
        if config.usesBuiltInCleanup, Self.needsInstall(cleanupModelState) { sizes.append(S1MiniModel.downloadBytes) }
        return sizes
    }

    /// Downloads every model in `missingModels`.
    func installModels() {
        installModel()
        if config.usesBuiltInCleanup, Self.needsInstall(cleanupModelState) { installCleanupModel() }
    }

    /// From 0 to 1 across the downloads in progress, by size; nil when nothing is downloading.
    var downloadProgress: Double? {
        var done = 0.0, total = 0.0, active = false
        for download in downloads {
            switch self[keyPath: download.state] {
            case .installing(let progress): done += progress * Double(download.bytes); active = true
            case .loading, .ready: done += Double(download.bytes)
            case .missing, .failed: continue
            }
            total += Double(download.bytes)
        }
        return active && total > 0 ? done / total : nil
    }

    private static func needsInstall(_ state: ModelState) -> Bool {
        switch state {
        case .missing, .failed: true
        default: false
        }
    }

    private func install(_ state: ReferenceWritableKeyPath<DictationController, ModelState>, _ bytes: Int64,
                         _ install: @escaping (@escaping @Sendable (Double) -> Void) async throws -> Void,
                         then load: @escaping () async -> Void) {
        guard Self.needsInstall(self[keyPath: state]) else { return }
        if downloadProgress == nil { downloads = [] }
        downloads.append((bytes, state))
        self[keyPath: state] = .installing(progress: 0)
        Task {
            do {
                try await install { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, case .installing = self[keyPath: state] else { return }
                        self[keyPath: state] = .installing(progress: fraction)
                    }
                }
                await load()
            } catch {
                self[keyPath: state] = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Hotkey

    func registerHotkey() {
        hotkeyRegistered = HotkeyCenter.shared.register(Self.mainHotkey, config.hotkey,
            pressed: { [weak self] in self?.hotkeyPressed() },
            released: { [weak self] in self?.hotkeyReleased() })
    }

    /// Tap to start and tap again to stop, or hold while speaking and release.
    private func hotkeyPressed() {
        switch phase {
        case .listening: stop()
        case .transcribing, .polishing: break
        default:
            pressedAt = Date()
            start()
        }
    }

    private func hotkeyReleased() {
        if phase == .listening, Date().timeIntervalSince(pressedAt) > 0.45 { stop() }
    }

    // MARK: Dictation

    func toggle() { phase == .listening ? stop() : start() }

    func start() {
        guard !phase.isBusy else { return }
        hideTask?.cancel()
        targetApp = NSWorkspace.shared.frontmostApplication
        target = nil
        if Paster.canPaste {
            switch FocusTarget.capture() {
            case .field(let found), .unknown(let found): target = found
            case .notEditable: anchor = nil; return fail("Click into a text field first")
            case nil: break
            }
        }
        anchor = target?.anchor
        level = 0
        preview = ""
        startedAt = Date()
        do {
            let session: any RecognitionSession
            if config.speechEngine == .openAICompatible {
                do {
                    session = try BatchTranscription(client: TranscriptionClient(endpoint: config.transcriptionURL,
                        model: config.transcriptionModel, prompt: config.transcriptionPrompt))
                } catch {
                    return fail(error.localizedDescription, opensSettings: true)
                }
            } else {
                guard let engine else {
                    if modelState == .loading { return fail("The speech model is still loading") }
                    return fail(downloadProgress != nil ? "Imla's models are still downloading" : "Click here to set up Imla's speech model",
                                opensSettings: true)
                }
                let stream = try engine.startStream(phrases: config.boostTerms)
                if config.liveTranscript { stream.onPartial = { [weak self] text in
                    DispatchQueue.main.async { if self?.phase == .listening { self?.preview = text } }
                } }
                session = stream
            }
            recognition = session
            try recorder.start { [weak self] samples, level in
                // Recognition consumes audio off the main thread; only the level goes to the UI.
                session.push(samples)
                DispatchQueue.main.async { if self?.phase == .listening { self?.level = level } }
            }
        } catch {
            recognition?.cancel()
            recognition = nil
            return fail(error.localizedDescription)
        }
        phase = .listening
        HotkeyCenter.shared.register(Self.cancelHotkey, .escape, pressed: { [weak self] in self?.cancel() })
        if config.playSounds { NSSound(named: "Tink")?.play() }
    }

    func stop() {
        guard phase == .listening, let recognition else { return }
        recorder.stop()
        if config.playSounds { NSSound(named: "Pop")?.play() }
        self.recognition = nil
        phase = .transcribing
        let stoppedAt = Date()
        let seconds = stoppedAt.timeIntervalSince(startedAt)
        work = Task { await self.complete(recognition, seconds: seconds, stoppedAt: stoppedAt) }
    }

    func cancel() {
        HotkeyCenter.shared.unregister(Self.cancelHotkey)
        guard phase.isBusy else { return }
        if phase == .listening { recorder.stop() }
        recognition?.cancel()
        recognition = nil
        work?.cancel()
        phase = .idle
    }

    private func complete(_ recognition: any RecognitionSession, seconds: TimeInterval, stoppedAt: Date) async {
        do {
            let raw = try await recognition.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            let transcribed = Date().timeIntervalSince(stoppedAt)
            try Task.checkCancellation()
            guard !raw.isEmpty else { return finishQuietly() }

            var text = TextRules.apply(raw, vocabulary: config.vocabulary)
            var cleanup: TimeInterval?
            var style: String?
            if config.llmCleanup {
                phase = .polishing
                let cleanupStart = Date()
                let email = S1MiniEngine.emailApps.contains(targetApp?.bundleIdentifier ?? "")
                if let polished = await polish(text, email: email) {
                    text = polished
                    if config.cleanupEngine == .builtIn { style = config.cleanupStyle.title + (email ? ", email" : "") }
                }
                cleanup = Date().timeIntervalSince(cleanupStart)
            }
            try Task.checkCancellation()
            HotkeyCenter.shared.unregister(Self.cancelHotkey)

            // Record it before pasting, so nothing is lost if the paste goes wrong.
            var item = HistoryItem(raw: raw, final: text, app: targetApp?.localizedName, seconds: seconds,
                                   transcribed: transcribed, cleanup: cleanup, style: style)
            remember(item)
            let notice: String?
            if let target, !(await target.restore()) {
                Paster.copy(text)
                notice = "Couldn't get back to the text field. It's copied and in Recent Dictations."
            } else if Paster.insert(text, into: target == nil ? targetApp : nil) {
                notice = nil
            } else {
                notice = "Copied. Allow \(Paster.permissionName) to paste automatically"
            }
            item.ready = Date().timeIntervalSince(stoppedAt)
            updateHistory(item)
            phase = .done(notice: notice)
            scheduleHide(after: notice == nil ? 0.7 : 4)
        } catch {
            // Cancel already reset the phase. This task may finish during the next dictation.
            guard !Task.isCancelled else { return }
            fail(error.localizedDescription)
        }
    }

    /// Returns nil to keep the rule-cleaned text, such as when the model isn't available.
    private func polish(_ text: String, email: Bool) async -> String? {
        let output: String
        do {
            switch config.cleanupEngine {
            case .builtIn:
                // S1-mini has its own trained prompt; the vocabulary reaches it through recognition and the rules.
                guard let cleaner, let cleaned = try await cleaner.clean(text, style: config.cleanupStyle, email: email) else { return nil }
                output = cleaned
            case .openAICompatible:
                let client = try OpenAIClient(baseURL: config.openAIURL, model: config.openAIModel)
                let system = CleanupPrompt.system(vocabulary: config.vocabulary, targetApp: targetApp?.localizedName)
                output = try await client.complete(system: system, user: CleanupPrompt.user(text), apiKey: client.apiKey())
            }
        } catch {
            NSLog("Imla: LLM cleanup failed: \(error.localizedDescription)")
            return nil
        }
        return CleanupPrompt.accept(output, input: text)
    }

    /// Nothing was heard: let the pill go without a message.
    private func finishQuietly() {
        HotkeyCenter.shared.unregister(Self.cancelHotkey)
        phase = .idle
    }

    private func fail(_ message: String, opensSettings: Bool = false) {
        HotkeyCenter.shared.unregister(Self.cancelHotkey)
        if config.playSounds { NSSound(named: "Basso")?.play() }
        failureOpensSettings = opensSettings
        phase = .failed(message)
        scheduleHide(after: opensSettings ? 6 : 4)
    }

    func openSettings(tab: Int = 0) {
        settingsTab = tab
        showSettingsWindow?()
        NSApp.activate()
    }

    /// The pill was clicked while it said the models need setting up.
    func failureClicked() {
        guard failureOpensSettings, case .failed = phase else { return }
        hideTask?.cancel()
        phase = .idle
        openSettings()
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, !phase.isBusy { phase = .idle }
        }
    }

    // MARK: Settings support

    private static let historyLimit = 20
    private static var historyURL: URL {
        ImlaConfig.fileURL.deletingLastPathComponent().appendingPathComponent("history.json")
    }

    private static func loadHistory() -> [HistoryItem] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryItem].self, from: data)) ?? []
    }

    private func remember(_ item: HistoryItem) {
        history.insert(item, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        saveHistory()
    }

    /// Replaces an entry `remember` added, such as with its timing once it's pasted.
    private func updateHistory(_ item: HistoryItem) {
        guard let index = history.firstIndex(where: { $0.id == item.id }) else { return }
        history[index] = item
        saveHistory()
    }

    private func saveHistory() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: Self.historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(history).write(to: Self.historyURL, options: [.atomic, .completeFileProtection])
    }

    func copy(_ text: String) { Paster.copy(text) }
}
