import Foundation

public enum KeyboardPlane: String, CaseIterable, Sendable, Equatable {
    case alphabetic
    case numeric
    case symbolic
}

public enum ShiftState: String, CaseIterable, Sendable, Equatable {
    case lowercase
    case uppercase
    case capsLock

    public var isShifted: Bool {
        self != .lowercase
    }
}
