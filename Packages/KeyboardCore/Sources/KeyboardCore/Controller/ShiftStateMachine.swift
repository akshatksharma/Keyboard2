import Foundation

/// Pure state machine for Shift and Caps Lock.
///
/// Engages immediately on touch-down (matching Apple's iOS keyboard) so keycaps flip
/// without waiting for lift-off, supports two-thumb Shift+letter chords, double-tap Caps Lock,
/// and preserves manual un-shift overrides against automatic capitalization.
public struct ShiftStateMachine: Equatable, Sendable {
    public static let doubleTapWindow: TimeInterval = 0.35

    public private(set) var state: ShiftState = .lowercase
    public private(set) var isHeld: Bool = false
    private var typedWhileHeld: Bool = false
    private var lastTapDown: TimeInterval?
    /// True when Shift was engaged by auto-capitalization rather than a user press or Caps Lock.
    public private(set) var isAutomatic: Bool = false
    /// True when the user explicitly tapped Shift off while auto-capitalization was active.
    public private(set) var didManuallyUnshift: Bool = false

    public init(state: ShiftState = .lowercase) {
        self.state = state
    }

    public var effectiveState: ShiftState {
        if state == .capsLock {
            return .capsLock
        }
        return (state == .uppercase || isHeld) ? .uppercase : .lowercase
    }

    public var isShifted: Bool {
        effectiveState.isShifted
    }

    /// True when uppercase came from a user press, hold, or Caps Lock rather than auto-caps.
    public var isUserShift: Bool {
        isHeld || state == .capsLock || (state == .uppercase && !isAutomatic)
    }

    /// Called immediately on Shift touch-down.
    public mutating func shiftDown(now: TimeInterval) {
        isHeld = true
        typedWhileHeld = false
        isAutomatic = false

        if state == .capsLock {
            state = .lowercase
            didManuallyUnshift = true
            lastTapDown = nil
        } else if let last = lastTapDown, now - last <= Self.doubleTapWindow {
            state = .capsLock
            didManuallyUnshift = false
            lastTapDown = nil
        } else if state == .lowercase {
            state = .uppercase
            didManuallyUnshift = false
            lastTapDown = now
        } else {
            state = .lowercase
            didManuallyUnshift = true
            lastTapDown = now
        }
    }

    /// Called on Shift touch-up (or cancellation of a held Shift touch).
    public mutating func shiftUp() {
        isHeld = false
        if typedWhileHeld {
            // Chorded "hold Shift + tap letter" neither stays latched nor arms Caps Lock.
            typedWhileHeld = false
            lastTapDown = nil
            if state != .capsLock {
                state = .lowercase
            }
        }
    }

    /// Engages single-shot uppercase for chorded calls without affecting double-tap timing.
    public mutating func engageTemporaryShift() {
        if state == .lowercase {
            state = .uppercase
            isAutomatic = false
            didManuallyUnshift = false
        }
    }

    /// Called after a character or symbol commits.
    public mutating func didType() {
        didManuallyUnshift = false
        if isHeld {
            typedWhileHeld = true
        } else if state == .uppercase {
            state = .lowercase
            isAutomatic = false
        }
        lastTapDown = nil
    }

    /// Clears manual un-shift override (e.g. after Space, Return, Backspace, or external field change).
    public mutating func clearManualUnshift() {
        didManuallyUnshift = false
    }

    /// Updates automatic capitalization without clobbering Caps Lock, a held Shift,
    /// a user-tapped Shift, or an explicit manual un-shift.
    public mutating func refreshAutoCapitalization(_ shouldCapitalize: Bool) {
        guard state != .capsLock, !isHeld else { return }
        if shouldCapitalize {
            guard !didManuallyUnshift, state == .lowercase else { return }
            state = .uppercase
            isAutomatic = true
        } else {
            guard isAutomatic else { return }
            state = .lowercase
            isAutomatic = false
        }
    }

    public mutating func reset() {
        self = ShiftStateMachine()
    }
}
