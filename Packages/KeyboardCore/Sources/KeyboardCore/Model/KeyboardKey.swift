import CoreGraphics
import Foundation

public struct KeyID: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct KeyboardKey: Equatable, Identifiable, Sendable {
    public enum Action: Equatable, Sendable {
        case character(lower: String, upper: String)
        case symbol(String)
        case shift
        case backspace
        case planeSwitch(KeyboardPlane, label: String)
        case space
        case `return`
        case globe
    }

    public enum Role: Equatable, Sendable {
        case character
        case system
        case primaryAction
        case space
    }

    public enum Width: Equatable, Sendable {
        /// Width measured in standard key units (1.0 = standard letter key).
        case standard(CGFloat)
        /// Consumes remaining horizontal space on the row (typically Spacebar).
        case flexible
    }

    public let id: KeyID
    public let action: Action
    public let role: Role
    public let width: Width
    public let variants: [String]

    public init(
        id: KeyID,
        action: Action,
        role: Role = .character,
        width: Width = .standard(1.0),
        variants: [String] = []
    ) {
        self.id = id
        self.action = action
        self.role = role
        self.width = width
        self.variants = variants
    }

    public var isCharacterInput: Bool {
        switch action {
        case .character, .symbol:
            true
        default:
            false
        }
    }

    public var supportsCallout: Bool {
        switch action {
        case .character, .symbol:
            true
        default:
            false
        }
    }

    public func outputText(for shift: ShiftState) -> String? {
        switch action {
        case let .character(lower, upper):
            shift.isShifted ? upper : lower
        case let .symbol(value):
            value
        case .space:
            " "
        case .return:
            "\n"
        case .shift, .backspace, .planeSwitch, .globe:
            nil
        }
    }

    public func displayTitle(shift: ShiftState, returnKey: ReturnKeyKind) -> String? {
        switch action {
        case let .character(lower, upper):
            shift.isShifted ? upper : lower
        case let .symbol(value):
            value
        case let .planeSwitch(_, label):
            label
        case .space:
            nil
        case .return:
            returnKey == .return ? nil : returnKey.displayTitle
        case .shift, .backspace, .globe:
            nil
        }
    }

    public func systemImageName(shift: ShiftState, returnKey: ReturnKeyKind = .return) -> String? {
        switch action {
        case .shift:
            switch shift {
            case .lowercase: "shift"
            case .uppercase: "shift.fill"
            case .capsLock: "capslock.fill"
            }
        case .backspace:
            "delete.left"
        case .globe:
            "globe"
        case .return:
            returnKey == .return ? "return" : nil
        default:
            nil
        }
    }
}
