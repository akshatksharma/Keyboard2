import KeyboardCore
import UIKit

/// Opt-in visual debugger rendering live dynamic tap-zone claims over the alphabetic key grid.
///
/// Works identically with any `KeyHitZoneResolving` implementation by sampling `resolveKeyHit`
/// across a coarse point grid whenever text context or algorithm selection changes.
/// Stays completely hidden and unsubscribed from Observation tracking unless explicitly enabled
/// (e.g. via the Live Preview toggle in the companion app).
final class HitZoneDebugOverlayView: UIView {
    private weak var controller: KeyboardController?
    private let attributesProvider: @MainActor () -> ([KeyboardKeyLayoutAttributes], Bool)

    private static let sampleStep: CGFloat = 4.0
    private static let palette: [UIColor] = [
        .systemBlue,
        .systemOrange,
        .systemGreen,
        .systemPink,
        .systemPurple,
        .systemTeal,
        .systemIndigo,
        .systemRed
    ]

    init(
        controller: KeyboardController,
        attributesProvider: @escaping @MainActor () -> ([KeyboardKeyLayoutAttributes], Bool)
    ) {
        self.controller = controller
        self.attributesProvider = attributesProvider
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateProperties() {
        super.updateProperties()
        // Skip reading observable state while hidden so UIKit registers zero observation dependencies.
        guard !isHidden, let controller else { return }
        _ = controller.hitZoneDisplayVersion
        _ = controller.plane
        _ = controller.shiftState
        _ = controller.keyboardType
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard !isHidden,
              let controller,
              bounds.width > 0,
              bounds.height > 0,
              let ctx = UIGraphicsGetCurrentContext() else {
            return
        }

        let (attributes, isLandscape) = attributesProvider()
        guard !attributes.isEmpty else { return }

        let letterAttrs = attributes.filter { KeyHitZoneGeometry.lowercaseLetter(for: $0.key) != nil }
        guard !letterAttrs.isEmpty else { return }

        // 1. Subtle static hitFrame outlines for reference.
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.label.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.5)
        for attr in letterAttrs {
            ctx.stroke(attr.hitFrame)
        }
        ctx.restoreGState()

        // 2. Compute bounding box of alphabetic letter rows to minimize sample work.
        var scanRect = letterAttrs[0].hitFrame
        for attr in letterAttrs.dropFirst() {
            scanRect = scanRect.union(attr.hitFrame)
        }

        let step = Self.sampleStep
        let half = step * 0.5
        var claimedBoundsByKey: [KeyID: CGRect] = [:]

        var y = scanRect.minY + half
        while y < scanRect.maxY {
            var x = scanRect.minX + half
            while x < scanRect.maxX {
                let sample = CGPoint(x: x, y: y)
                if let resolved = controller.resolveKeyHit(
                    at: sample,
                    in: attributes,
                    gridSize: bounds.size,
                    isLandscape: isLandscape
                ),
                resolved.wasAdjusted {
                    let cell = CGRect(x: x - half, y: y - half, width: step, height: step)
                    let color = Self.tintColor(for: resolved.attributes.key.id)
                    ctx.setFillColor(color.withAlphaComponent(0.42).cgColor)
                    ctx.fill(cell)

                    if let existing = claimedBoundsByKey[resolved.attributes.key.id] {
                        claimedBoundsByKey[resolved.attributes.key.id] = existing.union(cell)
                    } else {
                        claimedBoundsByKey[resolved.attributes.key.id] = resolved.attributes.hitFrame.union(cell)
                    }
                }
                x += step
            }
            y += step
        }

        // 3. Highlight the expanded boundary of each key that actively gained territory.
        for (keyID, expandedRect) in claimedBoundsByKey {
            let color = Self.tintColor(for: keyID)
            ctx.setStrokeColor(color.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(expandedRect.insetBy(dx: 0.75, dy: 0.75))
        }
    }

    private static func tintColor(for keyID: KeyID) -> UIColor {
        var hash = 0
        for scalar in keyID.rawValue.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        let index = abs(hash) % palette.count
        return palette[index]
    }
}
