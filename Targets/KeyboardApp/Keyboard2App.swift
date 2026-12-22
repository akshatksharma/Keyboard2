import KeyboardCore
import KeyboardUI
import QuartzCore
import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let diagnosticWindow = TouchDiagnosticWindow(windowScene: windowScene)
        diagnosticWindow.rootViewController = UIHostingController(rootView: RootTabView())
        diagnosticWindow.makeKeyAndVisible()
        self.window = diagnosticWindow
    }
}

private struct RootTabView: View {
    var body: some View {
        TabView {
            Tab("Touch Lab", systemImage: "waveform.path.ecg") {
                TouchLabView()
            }
            Tab("Live Preview", systemImage: "paintbrush") {
                LivePreviewView()
            }
            Tab("Playground", systemImage: "keyboard") {
                PlaygroundView()
            }
            Tab("Setup", systemImage: "gear") {
                SetupGuideView()
            }
        }
    }
}

/// Controlled diagnostic lab:
/// 1) Bare-Metal Raw Keyboard (zero subviews/recognizers/haptics/callouts/glass) + raw UIWindow.sendEvent counter
/// 2) System Keyboard vs Keyboard2 A/B Benchmark (autocorrect OFF, per-character timing + gap report)
private struct TouchLabView: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case bareMetal = "Bare-Metal Raw"
        case benchmark = "System vs KB2 A/B"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .bareMetal

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("Lab Mode", selection: $mode) {
                    ForEach(Mode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                switch mode {
                case .bareMetal:
                    BareMetalLabPane()
                case .benchmark:
                    SystemKeyboardBenchmarkPane()
                }
            }
            .padding(.top, 6)
            .navigationTitle("Touch Lab")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct BareMetalLabPane: View {
    @State private var rawViewRef: RawTouchKeyboardView?
    @State private var stats = RawTouchKeyboardView.Stats()
    @State private var copied = false

    private let prompt = "hey my name is akshat and i like to eat salad i think it is really difficult"

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Zero recognizers, zero haptics, zero callouts, zero glass. Compares UIWindow.sendEvent vs UIView.touchesBegan:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Prompt: \(prompt)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)

            ScrollView {
                Text(stats.committedText.isEmpty ? "Type fast on the bare-metal keys below…" : stats.committedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(stats.committedText.isEmpty ? .tertiary : .primary)
                    .padding(10)
            }
            .frame(height: 82)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)

            HStack(spacing: 10) {
                Text("WinDown: \(stats.windowBegan)")
                Text("ViewDown: \(stats.viewBegan)")
                Text("WinOnly: \(stats.winOnlyDrops)")
                    .foregroundStyle(stats.winOnlyDrops > 0 ? .red : .secondary)
                Text("NilView: \(stats.windowNilView)")
                    .foregroundStyle(stats.windowNilView > 0 ? .orange : .secondary)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(copied ? "Copied!" : "Copy Raw Report") {
                    if let report = rawViewRef?.formattedReport() {
                        UIPasteboard.general.string = report
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(stats.windowBegan == 0 && stats.viewBegan == 0)

                Button("Reset") {
                    rawViewRef?.resetSession()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer(minLength: 4)

            RawTouchKeyboardRepresentable(
                onViewReady: { view in
                    Task { @MainActor in
                        rawViewRef = view
                    }
                },
                onStatsChanged: { updated in
                    stats = updated
                }
            )
            .frame(height: KeyboardLayoutMetrics.portraitPhone.gridHeight)
        }
    }
}

private struct SystemKeyboardBenchmarkPane: View {
    private struct CharEvent {
        let elapsedMs: Double
        let deltaMs: Double
        let inserted: String
        let totalLength: Int
    }

    @State private var label: String = "Apple System (Autocorrect OFF)"
    @State private var text: String = ""
    @State private var events: [CharEvent] = []
    @State private var startWall: TimeInterval?
    @State private var lastWall: TimeInterval?
    @State private var copied = false

    private let prompt = "hey my name is akshat and i like to eat salad i think it is really difficult"

    var body: some View {
        VStack(spacing: 10) {
            Picker("Keyboard Under Test", selection: $label) {
                Text("Apple System").tag("Apple System (Autocorrect OFF)")
                Text("Keyboard2").tag("Keyboard2 (Autocorrect OFF)")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            VStack(alignment: .leading, spacing: 4) {
                Text("Autocorrection & spell-check are disabled on this field. Type the prompt fast on Apple's keyboard, copy report, then switch keyboards and repeat:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(prompt)
                    .font(.footnote.monospaced())
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(.horizontal)

            TextEditor(text: $text)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .font(.body)
                .frame(height: 110)
                .padding(6)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
                .onChange(of: text) { oldValue, newValue in
                    recordEdit(oldValue: oldValue, newValue: newValue)
                }

            HStack(spacing: 10) {
                Text("Chars: \(text.count)/\(prompt.count)")
                Text("Edits: \(events.count)")
                if let maxGap = events.dropFirst().map(\.deltaMs).max() {
                    Text(String(format: "MaxIKI: %.0fms", maxGap))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(copied ? "Copied!" : "Copy A/B Report") {
                    UIPasteboard.general.string = formattedBenchmarkReport()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(text.isEmpty)

                Button("Reset") {
                    text = ""
                    events.removeAll()
                    startWall = nil
                    lastWall = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer()
        }
    }

    private func recordEdit(oldValue: String, newValue: String) {
        let now = CACurrentMediaTime()
        if startWall == nil {
            startWall = now
        }
        let elapsed = max(0, (now - (startWall ?? now)) * 1000.0)
        let delta = lastWall.map { max(0, (now - $0) * 1000.0) } ?? 0
        lastWall = now

        let diff: String
        if newValue.count >= oldValue.count, newValue.hasPrefix(oldValue) {
            diff = String(newValue.dropFirst(oldValue.count))
        } else if oldValue.count > newValue.count, oldValue.hasPrefix(newValue) {
            diff = "<BS:\(oldValue.count - newValue.count)>"
        } else {
            diff = "<EDIT:\(oldValue.count)->\(newValue.count)>"
        }

        events.append(CharEvent(elapsedMs: elapsed, deltaMs: delta, inserted: diff, totalLength: newValue.count))
    }

    private func formattedBenchmarkReport() -> String {
        let ikis = events.dropFirst().map(\.deltaMs).sorted()
        let p50 = ikis.isEmpty ? 0 : ikis[ikis.count / 2]
        let p95 = ikis.isEmpty ? 0 : ikis[min(ikis.count - 1, Int(Double(ikis.count - 1) * 0.95))]
        let maxIKI = ikis.last ?? 0

        var lines: [String] = []
        lines.append("# Keyboard2 Typing A/B Benchmark (\(label))")
        lines.append("# prompt: \"\(prompt)\"")
        lines.append("# actual: \"\(text.replacingOccurrences(of: "\n", with: "\\n"))\"")
        lines.append(String(format: "# stats: expected=%d actual=%d edits=%d iki_p50=%.1fms iki_p95=%.1fms iki_max=%.1fms", prompt.count, text.count, events.count, p50, p95, maxIKI))
        let gaps = events.filter { $0.deltaMs >= 200.0 }
        if !gaps.isEmpty {
            let summary = gaps.map { String(format: "@%.0fms(+%.0fms '%@')", $0.elapsedMs, $0.deltaMs, $0.inserted) }.joined(separator: ", ")
            lines.append("# gaps>=200ms: \(summary)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Real UIKit/SwiftUI text fields for testing the installed KeyboardExtension on device.
private struct PlaygroundView: View {
    @State private var notesText = ""
    @State private var emailText = ""
    @State private var urlText = ""
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Standard Text (Sentences + Autocorrect)") {
                    TextEditor(text: $notesText)
                        .frame(minHeight: 110)
                }

                Section("Field Trait Variations") {
                    TextField("Email address", text: $emailText)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Website URL", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("Search query", text: $searchText)
                        .submitLabel(.search)
                }

                Section {
                    Button("Clear All", role: .destructive) {
                        notesText = ""
                        emailText = ""
                        urlText = ""
                        searchText = ""
                    }
                }
            }
            .navigationTitle("Playground")
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

/// Interactive in-app keyboard preview powered by the exact same KeyboardUI + KeyboardCore stack,
/// with per-subsystem A/B toggles and raw UIWindow.sendEvent comparison.
private struct LivePreviewView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var previewBufferText = ""
    @State private var selectedTheme: KeyboardTheme = .system
    @State private var selectedFieldType: KeyboardFieldType = .default
    @State private var suggestionsEnabled: Bool = true
    @State private var hapticsEnabled: Bool = true
    @State private var clicksEnabled: Bool = true
    @State private var calloutsEnabled: Bool = true
    @State private var commitOnDown: Bool = false
    @State private var controller: KeyboardController?
    @State private var mockProxy: MockTextDocumentProxy?
    @State private var inputViewRef: KeyboardInputView?
    @State private var traceRecorder = TouchTraceRecorder()
    @State private var traceSummary = TouchTraceRecorder.Summary()
    @State private var copiedFeedback = false

    private let themeStore = KeyboardThemeStore()

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                ScrollView {
                    Text(previewBufferText.isEmpty ? "Start typing on the preview keyboard…" : previewBufferText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(previewBufferText.isEmpty ? .tertiary : .primary)
                        .padding(10)
                }
                .frame(height: 70)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                // Live multi-touch + window sendEvent diagnostics bar
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Win: \(traceSummary.windowBegan)")
                        Text("Hit: \(traceSummary.hitTestTouches)")
                        Text("Down: \(traceSummary.totalDowns)")
                        Text("UnmHit: \(traceSummary.unmatchedHits)")
                            .foregroundStyle(traceSummary.unmatchedHits > 0 ? .red : .secondary)
                        Text("Probe: \(traceSummary.probeOnly)")
                            .foregroundStyle(traceSummary.probeOnly > 0 ? .purple : .secondary)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Button(copiedFeedback ? "Copied!" : "Copy Trace") {
                            let report = currentTraceReport()
                            UIPasteboard.general.string = report
                            copiedFeedback = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedFeedback = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(traceSummary.totalDowns == 0 && traceSummary.windowBegan == 0)

                        ShareLink(item: currentTraceReport()) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(traceSummary.totalDowns == 0 && traceSummary.windowBegan == 0)

                        Button("Reset") {
                            mockProxy?.beforeCursor = ""
                            mockProxy?.afterCursor = ""
                            previewBufferText = ""
                            traceRecorder.clear()
                            controller?.syncHostContext()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal)

                // Compact subsystem A/B toggles for isolating lag/drops
                VStack(spacing: 4) {
                    HStack(spacing: 12) {
                        Toggle("Haptics", isOn: $hapticsEnabled)
                        Toggle("Clicks", isOn: $clicksEnabled)
                        Toggle("Callouts", isOn: $calloutsEnabled)
                    }
                    HStack(spacing: 12) {
                        Toggle("Commit Down", isOn: $commitOnDown)
                        Toggle("Suggestions", isOn: $suggestionsEnabled)
                    }
                }
                .toggleStyle(.button)
                .font(.caption2)
                .controlSize(.mini)
                .padding(.horizontal)

                HStack {
                    Picker("Theme", selection: $selectedTheme) {
                        ForEach(KeyboardTheme.allBuiltIn) { theme in
                            Text(theme.name).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Field", selection: $selectedFieldType) {
                        Text("Std").tag(KeyboardFieldType.default)
                        Text("Email").tag(KeyboardFieldType.emailAddress)
                        Text("URL").tag(KeyboardFieldType.url)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal)

                Spacer(minLength: 4)

                if let controller {
                    KeyboardInputViewRepresentable(
                        controller: controller,
                        traceRecorder: traceRecorder,
                        playsHaptics: hapticsEnabled,
                        playsInputClicks: clicksEnabled,
                        showsCallouts: calloutsEnabled,
                        commitOnTouchDown: commitOnDown,
                        onInputViewReady: { inputView in
                            Task { @MainActor in
                                inputViewRef = inputView
                            }
                        }
                    )
                    .frame(height: KeyboardLayoutMetrics.portraitPhone.totalHeight)
                }
            }
            .padding(.top, 6)
            .navigationTitle("Live Preview")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear(perform: setupPreviewIfNeeded)
            .onChange(of: selectedTheme) { _, newTheme in
                themeStore.saveSelectedTheme(newTheme)
                controller?.updateTheme(newTheme)
            }
            .onChange(of: selectedFieldType) { _, newType in
                mockProxy?.traits.keyboardType = newType
                controller?.syncHostContext()
            }
            .onChange(of: suggestionsEnabled) { _, enabled in
                mockProxy?.traits.autocorrectionEnabled = enabled
                controller?.syncHostContext()
            }
            .onChange(of: systemColorScheme) { _, newScheme in
                let mapped: KeyboardColorScheme = (newScheme == .dark) ? .dark : .light
                mockProxy?.traits.colorScheme = mapped
                controller?.updateColorScheme(mapped)
            }
        }
    }

    private func currentTraceReport() -> String {
        if let inputViewRef {
            return inputViewRef.formattedTraceReport(
                hasFullAccess: nil,
                hostContextTail: previewBufferText
            )
        }
        let plane = controller?.plane ?? .alphabetic
        return traceRecorder.formattedReport(
            gridSize: CGSize(width: 393, height: KeyboardLayoutMetrics.portraitPhone.gridHeight),
            plane: plane,
            hasFullAccess: nil,
            hostContextTail: previewBufferText
        )
    }

    private func setupPreviewIfNeeded() {
        guard controller == nil else { return }

        let initialTheme = themeStore.loadSelectedTheme()
        selectedTheme = initialTheme

        traceRecorder.onUpdate = { summary in
            traceSummary = summary
        }

        let scheme: KeyboardColorScheme = (systemColorScheme == .dark) ? .dark : .light
        let proxy = MockTextDocumentProxy(
            traits: TextInputTraits(
                keyboardType: selectedFieldType,
                autocorrectionEnabled: suggestionsEnabled,
                colorScheme: scheme
            )
        )
        proxy.onChange = { text in
            previewBufferText = text
        }

        let suggestionProvider = UITextCheckerSuggestionProvider()
        let recorder = traceRecorder
        suggestionProvider.onQueryMeasured = { durationMs, timestamp, prefix in
            recorder.recordLatency(
                category: .textChecker,
                durationMs: durationMs,
                timestamp: timestamp,
                detail: "prefix=\(prefix)"
            )
        }
        let keyboardController = KeyboardController(
            documentProxy: proxy,
            theme: initialTheme,
            suggestionProvider: suggestionProvider
        )
        keyboardController.updateNeedsGlobeKey(false)

        self.mockProxy = proxy
        self.controller = keyboardController

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                suggestionProvider.warmUp()
            }
        }
    }
}

/// Guides the user through enabling the KeyboardExtension in iOS Settings.
private struct SetupGuideView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Enable Keyboard2 on iPhone") {
                    Label("1. Open Settings → General → Keyboard", systemImage: "1.circle")
                    Label("2. Tap Keyboards → Add New Keyboard…", systemImage: "2.circle")
                    Label("3. Select Keyboard2", systemImage: "3.circle")
                    Label("4. Tap Keyboard2 and enable Allow Full Access (for key clicks, haptics, and theme sync)", systemImage: "4.circle")
                }

                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open Settings", systemImage: "arrow.up.right.square")
                    }
                }
            }
            .navigationTitle("Setup")
        }
    }
}
