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
                        Text("Download models for offline dictation").font(.headline)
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
                let model = controller.config.localSpeechModel
                Picker("Model", selection: $controller.config.localSpeechModel) {
                    ForEach(LocalSpeechModel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!controller.canChangeSpeechModel)
                LabeledContent("Model status") {
                    ModelStatus(state: controller.modelState, url: model.url,
                                downloadBytes: model.downloadBytes, install: controller.installModel)
                }
                if model == .nemotron {
                    Toggle("Show live transcript instead of the waveform", isOn: $controller.config.liveTranscript)
                } else {
                    Text("Shows the waveform while you record and transcribes when you stop recording.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Cleanup") {
                Toggle("Polish with LLM: remove fillers and apply self-corrections", isOn: $controller.config.llmCleanup)
                LabeledContent("S1-mini by Superwhisper") {
                    if controller.config.llmCleanup {
                        ModelStatus(state: controller.cleanupModelState, url: HuggingFaceModel.s1Mini.url,
                                    downloadBytes: HuggingFaceModel.s1Mini.downloadBytes, install: controller.installCleanupModel)
                    } else {
                        Text("Off").foregroundStyle(.secondary)
                    }
                }
                Picker("Style", selection: $controller.config.cleanupStyle) {
                    ForEach(CleanupStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!controller.config.llmCleanup)
                Text("\(controller.config.cleanupStyle.detail) Runs on this Mac. The model is kept in the Hugging Face cache, so other apps using it share one copy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Permissions") {
                LabeledContent("Microphone") {
                    PermissionBadge(granted: mic == .authorized) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
                AccessibilityPermission()
            }
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            mic = AVCaptureDevice.authorizationStatus(for: .audio)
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

private struct AccessibilityPermission: View {
    @ViewState private var trusted = Paster.canPaste

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(Paster.permissionName)
                Text(trusted ? "Allows pasting and optional word boosting from the active window."
                             : "Turn on Imla in System Settings to allow pasting and optional word boosting.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            PermissionBadge(granted: trusted, open: Paster.openPermissionSettings)
        }
        .onAppear { trusted = Paster.canPaste }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            trusted = Paster.canPaste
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
            Button("Open System Settings", action: open)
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
                 + "“Sounds like” spellings are replaced with the term after recognition.")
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
            Divider()
            Toggle("Boost words from the active window", isOn: $controller.config.boostFromWindow)
            Text("When dictation starts, Imla looks for names and terms in visible text. They stay on this Mac and apply only to that dictation.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            AccessibilityPermission()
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
