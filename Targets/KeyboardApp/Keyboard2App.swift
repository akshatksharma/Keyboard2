import KeyboardCore
import KeyboardUI
import SwiftUI
import UIKit

@main
struct Keyboard2App: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
    }
}

private struct RootTabView: View {
    var body: some View {
        TabView {
            Tab("Playground", systemImage: "keyboard") {
                PlaygroundView()
            }
            Tab("Live Preview", systemImage: "paintbrush") {
                LivePreviewView()
            }
            Tab("Setup", systemImage: "gear") {
                SetupGuideView()
            }
        }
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

/// Interactive in-app keyboard preview powered by the exact same KeyboardUI + KeyboardCore stack.
private struct LivePreviewView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var previewBufferText = ""
    @State private var selectedTheme: KeyboardTheme = .system
    @State private var selectedFieldType: KeyboardFieldType = .default
    @State private var suggestionsEnabled: Bool = true
    @State private var controller: KeyboardController?
    @State private var mockProxy: MockTextDocumentProxy?
    @State private var inputViewRef: KeyboardInputView?
    @State private var traceRecorder = TouchTraceRecorder()
    @State private var traceSummary = TouchTraceRecorder.Summary()
    @State private var copiedFeedback = false

    private let themeStore = KeyboardThemeStore()

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Live Buffer (type fast below to test multi-touch)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ScrollView {
                        Text(previewBufferText.isEmpty ? "Start typing on the preview keyboard…" : previewBufferText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(previewBufferText.isEmpty ? .tertiary : .primary)
                            .padding(10)
                    }
                    .frame(height: 84)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)

                // Live multi-touch diagnostics bar
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Down: \(traceSummary.totalDowns)")
                        Text("Roll: \(traceSummary.rollovers)")
                        Text("Probe: \(traceSummary.probeOnly)")
                            .foregroundStyle(traceSummary.probeOnly > 0 ? .purple : .secondary)
                        Text("Stall: \(traceSummary.stalls)")
                            .foregroundStyle(traceSummary.stalls > 0 ? .orange : .secondary)
                        Text("Hitch: \(traceSummary.hitches)")
                            .foregroundStyle(traceSummary.hitches > 0 ? .red : .secondary)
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
                        .disabled(traceSummary.totalDowns == 0 && traceSummary.misses == 0 && traceSummary.probeOnly == 0)

                        ShareLink(item: currentTraceReport()) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(traceSummary.totalDowns == 0 && traceSummary.misses == 0 && traceSummary.probeOnly == 0)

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

                Toggle("UITextChecker Suggestions (A/B test)", isOn: $suggestionsEnabled)
                    .font(.caption)
                    .padding(.horizontal)

                Spacer(minLength: 4)

                if let controller {
                    KeyboardInputViewRepresentable(
                        controller: controller,
                        traceRecorder: traceRecorder,
                        onInputViewReady: { inputView in
                            Task { @MainActor in
                                inputViewRef = inputView
                            }
                        }
                    )
                    .frame(height: KeyboardLayoutMetrics.portraitPhone.totalHeight)
                }
            }
            .padding(.top, 8)
            .navigationTitle("Live Preview")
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
