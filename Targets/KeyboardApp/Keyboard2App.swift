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
    @State private var selectedHitZoneAlgorithm: HitZoneAlgorithm = .logOdds
    @State private var showsHitZoneOverlay = false
    @State private var controller: KeyboardController?
    @State private var mockProxy: MockTextDocumentProxy?
    @State private var lexiconModel: LexiconNextCharacterModel?

    private let themeStore = KeyboardThemeStore()
    private let hitZoneStore = HitZoneSettingsStore()

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Live Buffer (tap keys below)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ScrollView {
                        Text(previewBufferText.isEmpty ? "Start typing on the preview keyboard…" : previewBufferText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(previewBufferText.isEmpty ? .tertiary : .primary)
                            .padding(10)
                    }
                    .frame(height: 82)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)

                HStack {
                    Picker("Theme", selection: $selectedTheme) {
                        ForEach(KeyboardTheme.allBuiltIn) { theme in
                            Text(theme.name).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button("Clear") {
                        mockProxy?.beforeCursor = ""
                        mockProxy?.afterCursor = ""
                        previewBufferText = ""
                        controller?.syncHostContext()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal)

                HStack {
                    Picker("Tap Zones", selection: $selectedHitZoneAlgorithm) {
                        ForEach(HitZoneAlgorithm.allCases) { algorithm in
                            Text(algorithm.displayName).tag(algorithm)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Zones", isOn: $showsHitZoneOverlay)
                        .toggleStyle(.button)
                }
                .padding(.horizontal)

                Picker("Field Type", selection: $selectedFieldType) {
                    Text("Default").tag(KeyboardFieldType.default)
                    Text("Email").tag(KeyboardFieldType.emailAddress)
                    Text("URL").tag(KeyboardFieldType.url)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                Spacer(minLength: 4)

                if let controller {
                    KeyboardInputViewRepresentable(
                        controller: controller,
                        showsHitZoneOverlay: showsHitZoneOverlay
                    )
                    .frame(
                        height: KeyboardLayoutMetrics.metrics(
                            forWidth: 393,
                            isCompactHeight: false
                        ).totalHeight
                    )
                }
            }
            .padding(.top, 8)
            .navigationTitle("Live Preview")
            .onAppear(perform: setupPreviewIfNeeded)
            .onChange(of: selectedTheme) { _, newTheme in
                themeStore.saveSelectedTheme(newTheme)
                controller?.updateTheme(newTheme)
            }
            .onChange(of: selectedHitZoneAlgorithm) { _, newAlgorithm in
                hitZoneStore.saveSelectedAlgorithm(newAlgorithm)
                controller?.setHitZoneResolver(
                    HitZoneResolverFactory.makeResolver(
                        algorithm: newAlgorithm,
                        model: lexiconModel
                    )
                )
            }
            .onChange(of: selectedFieldType) { _, newType in
                mockProxy?.traits.keyboardType = newType
                controller?.syncHostContext()
            }
            .onChange(of: systemColorScheme) { _, newScheme in
                let mapped: KeyboardColorScheme = (newScheme == .dark) ? .dark : .light
                mockProxy?.traits.colorScheme = mapped
                controller?.updateColorScheme(mapped)
            }
        }
    }

    private func setupPreviewIfNeeded() {
        let savedAlgorithm = hitZoneStore.loadSelectedAlgorithm()
        if selectedHitZoneAlgorithm != savedAlgorithm {
            selectedHitZoneAlgorithm = savedAlgorithm
        }
        guard controller == nil else {
            controller?.setHitZoneResolver(
                HitZoneResolverFactory.makeResolver(
                    algorithm: savedAlgorithm,
                    model: lexiconModel
                )
            )
            return
        }

        let initialTheme = themeStore.loadSelectedTheme()
        selectedTheme = initialTheme

        let model = LexiconNextCharacterModel.bundled(locale: "en")
        lexiconModel = model

        let scheme: KeyboardColorScheme = (systemColorScheme == .dark) ? .dark : .light
        let proxy = MockTextDocumentProxy(
            traits: TextInputTraits(keyboardType: selectedFieldType, colorScheme: scheme)
        )
        proxy.onChange = { text in
            previewBufferText = text
        }

        let suggestionProvider = UITextCheckerSuggestionProvider()
        let keyboardController = KeyboardController(
            documentProxy: proxy,
            theme: initialTheme,
            suggestionProvider: suggestionProvider,
            hitZoneResolver: HitZoneResolverFactory.makeResolver(
                algorithm: savedAlgorithm,
                model: model
            )
        )
        keyboardController.updateNeedsGlobeKey(false)

        self.mockProxy = proxy
        self.controller = keyboardController

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                keyboardController.warmUpHitZoneResolver()
                suggestionProvider.warmUp()
            }
        }
    }
}

/// Guides the user through enabling the KeyboardExtension in iOS Settings.
private struct SetupGuideView: View {
    @State private var selectedHitZoneAlgorithm: HitZoneAlgorithm = .logOdds
    private let hitZoneStore = HitZoneSettingsStore()

    var body: some View {
        NavigationStack {
            List {
                Section("Enable Keyboard2 on iPhone") {
                    Label("1. Open Settings → General → Keyboard", systemImage: "1.circle")
                    Label("2. Tap Keyboards → Add New Keyboard…", systemImage: "2.circle")
                    Label("3. Select Keyboard2", systemImage: "3.circle")
                    Label("4. Tap Keyboard2 and enable Allow Full Access (for key clicks, haptics, and App Group settings sync)", systemImage: "4.circle")
                }

                Section {
                    Picker("Dynamic Tap Zones", selection: $selectedHitZoneAlgorithm) {
                        ForEach(HitZoneAlgorithm.allCases) { algorithm in
                            Text(algorithm.displayName).tag(algorithm)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Tap Zone Algorithm")
                } footer: {
                    Text("Applies to both Live Preview and the system Keyboard Extension (with Full Access).")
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

                Section("Lexicon Acknowledgements") {
                    Text("English frequency data derived from Google Books Ngram v3 (CC BY 3.0), SCOWL, and the Leipzig Corpora Collection (CC BY 4.0), packaged via anomalyco/hex (MIT).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Setup")
            .onAppear {
                selectedHitZoneAlgorithm = hitZoneStore.loadSelectedAlgorithm()
            }
            .onChange(of: selectedHitZoneAlgorithm) { _, newValue in
                hitZoneStore.saveSelectedAlgorithm(newValue)
            }
        }
    }
}
