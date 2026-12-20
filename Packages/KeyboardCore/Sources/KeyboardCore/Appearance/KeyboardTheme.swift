import CoreGraphics
import Foundation

public struct KeyboardColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static func white(_ white: Double, alpha: Double = 1.0) -> KeyboardColor {
        KeyboardColor(red: white, green: white, blue: white, alpha: alpha)
    }

    public static func rgb(_ r: Int, _ g: Int, _ b: Int, alpha: Double = 1.0) -> KeyboardColor {
        KeyboardColor(
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            alpha: alpha
        )
    }
}

public struct KeyboardTheme: Codable, Equatable, Hashable, Identifiable, Sendable {
    public struct KeyConfiguration: Codable, Equatable, Hashable, Sendable {
        public var background: KeyboardColor
        public var pressedBackground: KeyboardColor
        public var foreground: KeyboardColor
        public var shadow: KeyboardColor

        public init(
            background: KeyboardColor,
            pressedBackground: KeyboardColor,
            foreground: KeyboardColor,
            shadow: KeyboardColor
        ) {
            self.background = background
            self.pressedBackground = pressedBackground
            self.foreground = foreground
            self.shadow = shadow
        }
    }

    public struct Palette: Codable, Equatable, Hashable, Sendable {
        public var backdrop: KeyboardColor
        public var accessorySeparator: KeyboardColor
        public var suggestionForeground: KeyboardColor
        public var suggestionHighlightBackground: KeyboardColor
        public var characterKey: KeyConfiguration
        public var systemKey: KeyConfiguration
        public var activeSystemKey: KeyConfiguration
        public var primaryActionKey: KeyConfiguration
        public var spaceKey: KeyConfiguration
        public var calloutBackground: KeyboardColor
        public var calloutForeground: KeyboardColor
        public var calloutBorder: KeyboardColor

        public init(
            backdrop: KeyboardColor,
            accessorySeparator: KeyboardColor,
            suggestionForeground: KeyboardColor,
            suggestionHighlightBackground: KeyboardColor,
            characterKey: KeyConfiguration,
            systemKey: KeyConfiguration,
            activeSystemKey: KeyConfiguration,
            primaryActionKey: KeyConfiguration,
            spaceKey: KeyConfiguration,
            calloutBackground: KeyboardColor,
            calloutForeground: KeyboardColor,
            calloutBorder: KeyboardColor
        ) {
            self.backdrop = backdrop
            self.accessorySeparator = accessorySeparator
            self.suggestionForeground = suggestionForeground
            self.suggestionHighlightBackground = suggestionHighlightBackground
            self.characterKey = characterKey
            self.systemKey = systemKey
            self.activeSystemKey = activeSystemKey
            self.primaryActionKey = primaryActionKey
            self.spaceKey = spaceKey
            self.calloutBackground = calloutBackground
            self.calloutForeground = calloutForeground
            self.calloutBorder = calloutBorder
        }
    }

    public let id: String
    public var name: String
    public var keyCornerRadius: CGFloat
    public var usesLiquidGlassBackdrop: Bool
    public var light: Palette
    public var dark: Palette

    public init(
        id: String,
        name: String,
        keyCornerRadius: CGFloat = 6.0,
        usesLiquidGlassBackdrop: Bool = true,
        light: Palette,
        dark: Palette
    ) {
        self.id = id
        self.name = name
        self.keyCornerRadius = keyCornerRadius
        self.usesLiquidGlassBackdrop = usesLiquidGlassBackdrop
        self.light = light
        self.dark = dark
    }

    public func palette(for colorScheme: KeyboardColorScheme) -> Palette {
        switch colorScheme {
        case .light: light
        case .dark: dark
        }
    }

    public func keyConfiguration(
        for role: KeyboardKey.Role,
        isProminentReturn: Bool,
        isActiveModifier: Bool,
        colorScheme: KeyboardColorScheme
    ) -> KeyConfiguration {
        let palette = palette(for: colorScheme)
        switch role {
        case .character:
            return palette.characterKey
        case .space:
            return palette.spaceKey
        case .system:
            return isActiveModifier ? palette.activeSystemKey : palette.systemKey
        case .primaryAction:
            return isProminentReturn ? palette.primaryActionKey : palette.systemKey
        }
    }

    // MARK: - Built-in Themes

    public static let system = KeyboardTheme(
        id: "system",
        name: "System",
        keyCornerRadius: 6.0,
        usesLiquidGlassBackdrop: true,
        light: Palette(
            backdrop: .rgb(209, 212, 217, alpha: 0.85),
            accessorySeparator: .white(0.0, alpha: 0.12),
            suggestionForeground: .white(0.08),
            suggestionHighlightBackground: .white(0.0, alpha: 0.08),
            characterKey: KeyConfiguration(
                background: .white(1.0),
                pressedBackground: .rgb(229, 231, 235),
                foreground: .white(0.0),
                shadow: .white(0.0, alpha: 0.28)
            ),
            systemKey: KeyConfiguration(
                background: .rgb(172, 179, 191),
                pressedBackground: .white(1.0),
                foreground: .white(0.0),
                shadow: .white(0.0, alpha: 0.28)
            ),
            activeSystemKey: KeyConfiguration(
                background: .white(1.0),
                pressedBackground: .rgb(229, 231, 235),
                foreground: .white(0.0),
                shadow: .white(0.0, alpha: 0.28)
            ),
            primaryActionKey: KeyConfiguration(
                background: .rgb(0, 122, 255),
                pressedBackground: .rgb(0, 99, 209),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.28)
            ),
            spaceKey: KeyConfiguration(
                background: .white(1.0),
                pressedBackground: .rgb(229, 231, 235),
                foreground: .white(0.0),
                shadow: .white(0.0, alpha: 0.28)
            ),
            calloutBackground: .white(1.0),
            calloutForeground: .white(0.0),
            calloutBorder: .white(0.0, alpha: 0.12)
        ),
        dark: Palette(
            backdrop: .rgb(36, 36, 38, alpha: 0.88),
            accessorySeparator: .white(1.0, alpha: 0.12),
            suggestionForeground: .white(0.95),
            suggestionHighlightBackground: .white(1.0, alpha: 0.12),
            characterKey: KeyConfiguration(
                background: .white(1.0, alpha: 0.30),
                pressedBackground: .white(1.0, alpha: 0.48),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.45)
            ),
            systemKey: KeyConfiguration(
                background: .white(1.0, alpha: 0.14),
                pressedBackground: .white(1.0, alpha: 0.30),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.45)
            ),
            activeSystemKey: KeyConfiguration(
                background: .white(0.92),
                pressedBackground: .white(1.0),
                foreground: .white(0.0),
                shadow: .white(0.0, alpha: 0.45)
            ),
            primaryActionKey: KeyConfiguration(
                background: .rgb(10, 132, 255),
                pressedBackground: .rgb(64, 156, 255),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.45)
            ),
            spaceKey: KeyConfiguration(
                background: .white(1.0, alpha: 0.30),
                pressedBackground: .white(1.0, alpha: 0.48),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.45)
            ),
            calloutBackground: .rgb(72, 72, 76),
            calloutForeground: .white(1.0),
            calloutBorder: .white(1.0, alpha: 0.16)
        )
    )

    public static let slate = KeyboardTheme(
        id: "slate",
        name: "Slate",
        keyCornerRadius: 8.0,
        usesLiquidGlassBackdrop: false,
        light: Palette(
            backdrop: .rgb(226, 232, 240),
            accessorySeparator: .rgb(148, 163, 184, alpha: 0.35),
            suggestionForeground: .rgb(15, 23, 42),
            suggestionHighlightBackground: .rgb(148, 163, 184, alpha: 0.25),
            characterKey: KeyConfiguration(
                background: .rgb(248, 250, 252),
                pressedBackground: .rgb(203, 213, 225),
                foreground: .rgb(15, 23, 42),
                shadow: .rgb(15, 23, 42, alpha: 0.20)
            ),
            systemKey: KeyConfiguration(
                background: .rgb(203, 213, 225),
                pressedBackground: .rgb(248, 250, 252),
                foreground: .rgb(15, 23, 42),
                shadow: .rgb(15, 23, 42, alpha: 0.20)
            ),
            activeSystemKey: KeyConfiguration(
                background: .rgb(15, 23, 42),
                pressedBackground: .rgb(30, 41, 59),
                foreground: .rgb(248, 250, 252),
                shadow: .rgb(15, 23, 42, alpha: 0.25)
            ),
            primaryActionKey: KeyConfiguration(
                background: .rgb(79, 70, 229),
                pressedBackground: .rgb(67, 56, 202),
                foreground: .white(1.0),
                shadow: .rgb(15, 23, 42, alpha: 0.25)
            ),
            spaceKey: KeyConfiguration(
                background: .rgb(248, 250, 252),
                pressedBackground: .rgb(203, 213, 225),
                foreground: .rgb(15, 23, 42),
                shadow: .rgb(15, 23, 42, alpha: 0.20)
            ),
            calloutBackground: .rgb(248, 250, 252),
            calloutForeground: .rgb(15, 23, 42),
            calloutBorder: .rgb(148, 163, 184, alpha: 0.45)
        ),
        dark: Palette(
            backdrop: .rgb(15, 23, 42),
            accessorySeparator: .rgb(148, 163, 184, alpha: 0.20),
            suggestionForeground: .rgb(241, 245, 249),
            suggestionHighlightBackground: .rgb(51, 65, 85),
            characterKey: KeyConfiguration(
                background: .rgb(30, 41, 59),
                pressedBackground: .rgb(51, 65, 85),
                foreground: .rgb(248, 250, 252),
                shadow: .white(0.0, alpha: 0.55)
            ),
            systemKey: KeyConfiguration(
                background: .rgb(51, 65, 85),
                pressedBackground: .rgb(71, 85, 105),
                foreground: .rgb(226, 232, 240),
                shadow: .white(0.0, alpha: 0.55)
            ),
            activeSystemKey: KeyConfiguration(
                background: .rgb(241, 245, 249),
                pressedBackground: .white(1.0),
                foreground: .rgb(15, 23, 42),
                shadow: .white(0.0, alpha: 0.55)
            ),
            primaryActionKey: KeyConfiguration(
                background: .rgb(99, 102, 241),
                pressedBackground: .rgb(129, 140, 248),
                foreground: .white(1.0),
                shadow: .white(0.0, alpha: 0.55)
            ),
            spaceKey: KeyConfiguration(
                background: .rgb(30, 41, 59),
                pressedBackground: .rgb(51, 65, 85),
                foreground: .rgb(248, 250, 252),
                shadow: .white(0.0, alpha: 0.55)
            ),
            calloutBackground: .rgb(51, 65, 85),
            calloutForeground: .rgb(248, 250, 252),
            calloutBorder: .rgb(148, 163, 184, alpha: 0.25)
        )
    )

    public static let allBuiltIn: [KeyboardTheme] = [.system, .slate]
}

public struct KeyboardThemeStore: Sendable {
    public static let defaultAppGroupID = "group.com.akshatksharma.keyboard2"
    private static let selectedThemeKey = "keyboard2.selectedThemeID"

    private let appGroupID: String

    public init(appGroupID: String = Self.defaultAppGroupID) {
        self.appGroupID = appGroupID
    }

    public func loadSelectedTheme() -> KeyboardTheme {
        let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        guard let id = defaults.string(forKey: Self.selectedThemeKey),
              let match = KeyboardTheme.allBuiltIn.first(where: { $0.id == id }) else {
            return .system
        }
        return match
    }

    public func saveSelectedTheme(_ theme: KeyboardTheme) {
        let defaults = UserDefaults(suiteName: appGroupID) ?? .standard
        defaults.set(theme.id, forKey: Self.selectedThemeKey)
    }
}
