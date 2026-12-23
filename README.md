# Keyboard2

An iOS 26+ custom keyboard extension built for native feel, 120Hz responsiveness, theming, and future dictation/autocorrect extensibility.

## Architecture

- **`Packages/KeyboardCore`** — Pure Swift (no UIKit views, Swift 6 strict concurrency, unit-tested via Swift Testing):
  - Single `@MainActor @Observable KeyboardController` state owner
  - Data-driven `KeyboardLayoutProvider` (QWERTY, `123`, `#+=`, email/URL field adaptations, diacritic/TLD variants)
  - Geometry math (`KeyboardLayoutMetrics`, `KeyboardKeyLayoutAttributes` with edge-to-edge `hitFrame`s)
  - Swappable dynamic tap zones (`KeyHitZoneResolving`, `GatedHitZoneResolver`, `LogOddsBorderHitZoneResolver`, `PatentAreaScalingHitZoneResolver`, memory-mapped `LexiconNextCharacterModel` + `en.k2lex`, App Group `HitZoneSettingsStore`)
  - Stateless `TextInputRules` (auto-caps with manual un-shift override, double-space period, word deletion, smart plane return)
  - `KeyRepeatController` (backspace char → word acceleration)
  - Tokenized `KeyboardTheme` + `KeyboardThemeStore`
- **`Packages/KeyboardUI`** — Pure UIKit shared by both the Extension and the Containing App's live preview:
  - `KeyboardInputView` (`: UIInputView, UIInputViewAudioFeedback`) with iOS 26 `UIGlassEffect` backdrop & non-flickering height constraint
  - `KeyboardAccessoryBar` (3 suggestion slots + reserved dictation slot, driven by iOS 26 `updateProperties()`)
  - `KeyboardGridView` (pooled `KeyboardKeyView`s with manual frames—zero Auto Layout churn on Shift)
  - `KeyboardTouchController` (multi-touch two-thumb rollover with post-rollover dynamic hit resolution, hold-Shift+letter, slide-between-keys with escape cushion, backspace repeat, spacebar trackpad cursor scrubbing, long-press variants)
  - `HitZoneDebugOverlayView` (opt-in live decision-boundary heatmap in `Live Preview`)
  - `KeyCalloutView` & `KeyVariantsView`
  - `UITextCheckerSuggestionProvider` (`UITextChecker` + `UILexicon`)
- **`Targets/KeyboardExtension`** — Thin `KeyboardViewController` (`: UIInputViewController`) + `UITextDocumentProxyAdapter`
- **`Targets/KeyboardApp`** — Scene-based SwiftUI companion app (`Playground`, `Live Preview` with live Tap Zones switcher + overlay, `Setup`)

## Getting Started on macOS

1. Clone the repo and open the checked-in Xcode project directly (no XcodeGen required):
   ```bash
   git clone https://github.com/akshatksharma/Keyboard2.git
   cd Keyboard2
   open Keyboard2.xcodeproj
   ```
   *(A [`project.yml`](project.yml) spec is also included if you ever want to regenerate the project with `xcodegen generate`.)*
2. Select your **Signing Team** on both `KeyboardApp` and `KeyboardExtension` under *Signing & Capabilities*.
   - Free Apple IDs work immediately for testing typing, suggestions, and the in-app preview.
   - To sync themes across App ↔ Extension via **App Groups**, add the **App Groups** capability (`group.com.akshatksharma.keyboard2`) to both targets (requires a paid Apple Developer account).
3. Run the **`KeyboardApp`** scheme on your iPhone once.
4. On your iPhone:
   - **Settings → General → Keyboard → Keyboards → Add New Keyboard… → Keyboard2**
   - Tap **Keyboard2** → enable **Allow Full Access** (for clicks, haptics, and App Group theme sync).
5. To debug the keyboard extension directly, select the **`KeyboardExtension`** scheme, hit `Cmd+R`, and choose `KeyboardApp` (or Notes/Messages) as the host app.

## Running Unit Tests

```bash
cd Packages/KeyboardCore && swift test
```
