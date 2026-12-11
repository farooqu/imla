import AppKit
import AVFoundation
import ImlaCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        TabView(selection: $controller.settingsTab) {
            GeneralTab(controller: controller).tabItem { Label("General", systemImage: "gearshape") }.tag(0)
            VocabularyTab(controller: controller).tabItem { Label("Vocabulary", systemImage: "character.book.closed") }.tag(1)
            HistoryTab(controller: controller).tabItem { Label("History", systemImage: "clock.arrow.circlepath") }.tag(2)
        }
        .frame(width: 640, height: 520)
        // A menu bar app has no Dock icon; show one only while Settings is open,
        // so the window can be found with Cmd-Tab and the Dock.
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}

/// Shown above Settings until the models are installed, so a first launch has one obvious step.
private struct ModelSetupBanner: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        Group {
            if let progress = controller.downloadProgress {
                ProgressView(value: progress) {
                    Text("Downloading Imla's models… \(Int(progress * 100))%")
                } currentValueLabel: {
                    Text("You can close this window; the download keeps going.").font(.caption)
                }
            } else if !controller.missingModels.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill").font(.title).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download the selected local models").font(.headline)
                        Text("Imla keeps local models in shared caches.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Download (\(ByteCountFormatter.string(fromByteCount: controller.missingModels.reduce(0, +), countStyle: .file)))") {
                        controller.installModels()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, controller.downloadProgress == nil && controller.missingModels.isEmpty ? 0 : 14)
    }
}

private struct GeneralTab: View {
    @ObservedObject var controller: DictationController
    @ViewState private var openAIStatus: String?
    @ViewState private var apiKeyDraft = ""
    @ViewState private var transcriptionKeyStatus: String?
    @ViewState private var transcriptionKeyDraft = ""
    @ViewState private var trusted = Paster.canPaste
    @ViewState private var mic = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        VStack(spacing: 0) {
            ModelSetupBanner(controller: controller)
            form
        }
    }

    private var form: some View {
        Form {
            Section("Shortcut") {
                LabeledContent("Start / stop dictation") {
                    HotkeyRecorder(hotkey: $controller.config.hotkey)
                }
                if !controller.hotkeyRegistered {
                    Text("That shortcut is taken by another app. Choose another.").foregroundStyle(.red).font(.caption)
                }
                Text("Tap to start and tap again to finish, or hold while you talk. Esc cancels.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Play sounds", isOn: $controller.config.playSounds)
            }
            Section("Speech recognition") {
                Picker("Backend", selection: $controller.config.speechEngine) {
                    Text("Local").tag(SpeechEngine.local)
                    Text("OpenAI-compatible").tag(SpeechEngine.openAICompatible)
                }
                .pickerStyle(.segmented)
                .disabled(controller.phase.isBusy)
                switch controller.config.speechEngine {
                case .local:
                    LabeledContent("Nemotron Speech Streaming English 0.6B") {
                        ModelStatus(state: controller.modelState, url: NemotronModel.url,
                                    downloadBytes: NemotronModel.downloadBytes, install: controller.installModel)
                    }
                    Text("Runs on this Mac. The model is kept in NeMo-Speech's shared cache, so other apps using it share one copy.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Show live transcript instead of the waveform", isOn: $controller.config.liveTranscript)
                case .openAICompatible:
                    TextField("Endpoint URL", text: $controller.config.transcriptionURL,
                              prompt: Text("https://gateway.example/v1/audio/transcriptions"))
                        .onChange(of: controller.config.transcriptionURL) {
                            transcriptionKeyDraft = ""
                            transcriptionKeyStatus = nil
                        }
                    TextField("Model", text: $controller.config.transcriptionModel, prompt: Text("Provider model ID"))
                    TextField("Prompt", text: $controller.config.transcriptionPrompt, prompt: Text("Optional"))
                    SecureField("API key", text: $transcriptionKeyDraft, prompt: Text("Stored in Keychain"))
                    HStack {
                        Button("Save Key") { saveTranscriptionKey(transcriptionKeyDraft) }
                            .disabled(transcriptionKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Remove Key") { saveTranscriptionKey("") }
                    }
                    if let transcriptionKeyStatus {
                        Text(transcriptionKeyStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Imla sends microphone audio to this endpoint when you stop. Live words are unavailable. Choose Local to dictate offline.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Cleanup") {
                Toggle("Polish with LLM: remove fillers and apply self-corrections", isOn: $controller.config.llmCleanup)
                Picker("Model", selection: $controller.config.cleanupEngine) {
                    Text("Built-in").tag(CleanupEngine.builtIn)
                    Text("OpenAI-compatible").tag(CleanupEngine.openAICompatible)
                }
                .pickerStyle(.segmented)
                .disabled(!controller.config.llmCleanup)
                switch controller.config.cleanupEngine {
                case .builtIn:
                    LabeledContent("S1-mini by Superwhisper") {
                        ModelStatus(state: controller.cleanupModelState, url: S1MiniModel.url,
                                    downloadBytes: S1MiniModel.downloadBytes, install: controller.installCleanupModel)
                    }
                    .disabled(!controller.config.llmCleanup)
                    Picker("Style", selection: $controller.config.cleanupStyle) {
                        ForEach(CleanupStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(!controller.config.llmCleanup)
                    Text("\(controller.config.cleanupStyle.detail) Runs on this Mac. The model is kept in the Hugging Face cache, so other apps using it share one copy.")
                        .font(.caption).foregroundStyle(.secondary)
                case .openAICompatible:
                    TextField("Base URL", text: $controller.config.openAIURL, prompt: Text("https://gateway.example/v1"))
                        .onChange(of: controller.config.openAIURL) {
                            apiKeyDraft = ""
                            openAIStatus = nil
                        }
                    TextField("Model", text: $controller.config.openAIModel, prompt: Text("Provider model ID"))
                        .onChange(of: controller.config.openAIModel) { openAIStatus = nil }
                    SecureField("API key", text: $apiKeyDraft, prompt: Text("Optional; stored in Keychain"))
                    HStack {
                        Button("Save Key") { saveOpenAIKey(apiKeyDraft) }
                            .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Remove Key") { saveOpenAIKey("") }
                    }
                    StatusRow(label: "Check model", status: openAIStatus) { await checkOpenAI() }
                    Text("Cleanup sends transcript text, vocabulary, and the target app name to this server. It doesn't send audio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Permissions") {
                LabeledContent("Microphone") {
                    PermissionBadge(granted: mic == .authorized) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
                LabeledContent("\(Paster.permissionName) (to paste)") {
                    PermissionBadge(granted: trusted) {
                        Paster.requestAccessibility()
                        Paster.openPermissionSettings()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            trusted = Paster.canPaste
            mic = AVCaptureDevice.authorizationStatus(for: .audio)
        }
    }

    private func saveTranscriptionKey(_ key: String) {
        do {
            let c = controller.config
            try TranscriptionClient(endpoint: c.transcriptionURL, model: c.transcriptionModel).saveAPIKey(key)
            transcriptionKeyDraft = ""
            transcriptionKeyStatus = key.isEmpty ? "Key removed" : "Key saved in Keychain"
        } catch {
            transcriptionKeyStatus = error.localizedDescription
        }
    }

    private func saveOpenAIKey(_ key: String) {
        do {
            let c = controller.config
            try OpenAIClient(baseURL: c.openAIURL, model: c.openAIModel).saveAPIKey(key)
            apiKeyDraft = ""
            openAIStatus = key.isEmpty ? "Key removed" : "Key saved in Keychain"
        } catch {
            openAIStatus = "⚠️ \(error.localizedDescription)"
        }
    }

    private func checkOpenAI() async {
        let c = controller.config
        let status: String
        do {
            let client = try OpenAIClient(baseURL: c.openAIURL, model: c.openAIModel)
            _ = try await client.complete(system: "Fix the capitalization and punctuation. Return only the corrected text.",
                                          user: "ship it friday", apiKey: client.apiKey())
            status = "✅ Model responded"
        } catch {
            status = "⚠️ \(error.localizedDescription)"
        }
        if c.openAIURL == controller.config.openAIURL && c.openAIModel == controller.config.openAIModel {
            openAIStatus = status
        }
    }
}

private struct ModelStatus: View {
    let state: DictationController.ModelState
    let url: URL
    let downloadBytes: Int64
    let install: () -> Void

    var body: some View {
        switch state {
        case .ready:
            HStack {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.borderless)
            }
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
        case .missing:
            Button("Download (\(ByteCountFormatter.string(fromByteCount: downloadBytes, countStyle: .file)))", action: install)
        case .installing(let progress):
            ProgressView(value: progress) { Text(progress < 0.99 ? "Downloading…" : "Preparing…").font(.caption) }
                .frame(width: 180)
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                Text(message).font(.caption).foregroundStyle(.red).lineLimit(3).multilineTextAlignment(.trailing)
                Button("Try Again", action: install)
            }
        }
    }
}

private struct StatusRow: View {
    let label: String
    let status: String?
    let action: () async -> Void
    @ViewState private var running = false

    var body: some View {
        HStack {
            Button(label) { running = true; Task { await action(); running = false } }.disabled(running)
            if running { ProgressView().controlSize(.small) }
            if let status { Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
        }
    }
}

private struct PermissionBadge: View {
    let granted: Bool
    let open: () -> Void

    var body: some View {
        if granted {
            Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Button("Grant…", action: open)
        }
    }
}

private struct HotkeyRecorder: View {
    @Binding var hotkey: Hotkey
    @ViewState private var recording = false
    @ViewState private var monitor: Any?

    var body: some View {
        Button(recording ? "Press a shortcut…" : hotkey.displayString) {
            recording ? end() : begin()
        }
        .font(.system(.body, design: .rounded).weight(.medium))
        .onDisappear(perform: end)
    }

    private func begin() {
        recording = true
        // Let the recorder see the current shortcut instead of triggering dictation.
        HotkeyCenter.shared.unregister(1)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { end(); return nil }
            if let key = Hotkey(event: event) { hotkey = key; end() }
            return nil
        }
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { NotificationCenter.default.post(name: .imlaHotkeyChanged, object: nil) }
        recording = false
    }
}

extension Notification.Name {
    static let imlaHotkeyChanged = Notification.Name("imlaHotkeyChanged")
}

private struct VocabularyTab: View {
    @ObservedObject var controller: DictationController
    @ViewState private var selection = Set<VocabularyEntry.ID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Terms you use. Recognition is biased toward every term while you speak. "
                 + "“Sounds like” spellings are replaced with the term after recognition. External cleanup also gets the whole list.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Table($controller.config.vocabulary, selection: $selection) {
                TableColumn("Term") { $entry in TextField("Term", text: $entry.term) }
                TableColumn("Sounds like (comma-separated)") { $entry in
                    TextField("misheard as…", text: Binding(
                        get: { entry.soundsLike.joined(separator: ", ") },
                        set: { entry.soundsLike = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
                }
            }
            HStack {
                Button { controller.config.vocabulary.append(VocabularyEntry(term: "")) } label: { Image(systemName: "plus") }
                Button { controller.config.vocabulary.removeAll { selection.contains($0.id) } } label: { Image(systemName: "minus") }
                    .disabled(selection.isEmpty)
                Spacer()
                Button("Reveal config file") { NSWorkspace.shared.activateFileViewerSelecting([ImlaConfig.fileURL]) }
            }
        }
        .padding()
    }
}

private struct Stat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Milliseconds under a second, then seconds, then minutes.
func duration(_ seconds: TimeInterval) -> String {
    if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
    if seconds < 60 { return String(format: seconds < 10 ? "%.1f s" : "%.0f s", seconds) }
    return "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"
}

private struct HistoryTab: View {
    @ObservedObject var controller: DictationController

    /// The typical wait for text after you stop talking, which is what makes dictation feel instant.
    private func summary(_ waits: [TimeInterval]) -> some View {
        let audio = controller.history.reduce(0) { $0 + $1.seconds }
        return HStack(spacing: 24) {
            Stat(value: duration(waits[waits.count / 2]), label: "typical wait for text")
            Stat(value: duration(waits[waits.count - 1]), label: "longest wait")
            Stat(value: duration(audio), label: "dictated in \(controller.history.count) dictations")
        }
        .padding(.vertical, 4)
    }

    /// "12 s audio · text in 92 ms: transcript 31 ms, cleanup 48 ms"
    private func timing(_ item: HistoryItem) -> String {
        var line = "\(duration(item.seconds)) audio"
        if let ready = item.ready {
            line += " · text in \(duration(ready))"
            var parts: [String] = []
            if let transcribed = item.transcribed { parts.append("transcript \(duration(transcribed))") }
            if let cleanup = item.cleanup { parts.append("cleanup \(duration(cleanup))") }
            if !parts.isEmpty { line += ": " + parts.joined(separator: ", ") }
        }
        return line
    }

    var body: some View {
        if controller.history.isEmpty {
            ContentUnavailableView("No dictations yet", systemImage: "waveform",
                                   description: Text("Press \(controller.config.hotkey.displayString) in any app to start."))
        } else {
            let waits = controller.history.compactMap(\.ready).sorted()
            List {
                if !waits.isEmpty { Section { summary(waits) } }
                ForEach(controller.history) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.date, style: .time).font(.caption).foregroundStyle(.secondary)
                            if let app = item.app { Text("→ \(app)").font(.caption).foregroundStyle(.secondary) }
                            if let style = item.style { Text(style).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Copy") { controller.copy(item.final) }.buttonStyle(.borderless)
                        }
                        Text(item.final).textSelection(.enabled)
                        if item.raw != item.final {
                            Text("Heard: " + item.raw).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Text(timing(item)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}
