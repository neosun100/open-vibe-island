import SwiftUI

/// The single morphing body of the island. At `morphProgress == 0` it is the
/// closed pill (flat top, semicircular-ish bottom keyed by `closedBottomRadius`);
/// at `morphProgress == 1` it is the opened panel. Driving one shape's frame +
/// radii from a shared progress is what lets the notch pill physically *grow*
/// into the panel (mass-conserving morph) instead of cross-fading two shapes.
///
/// `topProfile` only matters near the opened end: on a notched display the top
/// corners curve *inward* (concave) to blend with the physical notch; on an
/// external display the top stays flat like the closed pill. The concave inset
/// is itself scaled by progress so the closed pill never shows a notch lip.
struct OpenedIslandSurfaceShape: Shape {
    enum TopProfile: Equatable {
        case notch
        case topBar
    }

    var topProfile: TopProfile

    /// Bottom corner radius at the opened end.
    var bottomCornerRadius: CGFloat = NotchShape.openedBottomRadius
    /// Bottom corner radius at the closed end (pill: ~height/2).
    var closedBottomRadius: CGFloat = NotchShape.openedBottomRadius
    /// 0 = closed pill geometry, 1 = opened panel geometry.
    var morphProgress: CGFloat = 1

    /// Animate the bottom radius *and* the morph progress together so the
    /// concave top lip and the bottom rounding resolve continuously.
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomCornerRadius, morphProgress) }
        set {
            bottomCornerRadius = newValue.first
            morphProgress = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let p = max(0, min(1, morphProgress))
        // Bottom rounding interpolates between the closed pill bottom and the
        // opened panel bottom. Both shapes share this family so it tweens.
        let bottomR = (closedBottomRadius * (1 - p)) + (bottomCornerRadius * p)

        switch topProfile {
        case .topBar:
            // Flat-top rounded body the whole way through — only the radius and
            // the frame (driven by the caller) change. Identical family closed
            // and opened, so the morph is purely geometric.
            return V6ClosedPillShape(cornerRadius: bottomR).path(in: rect)
        case .notch:
            // The concave top corners are the opened hallmark. Scale the top
            // inward radius by progress so the closed pill is flat-topped and
            // the inward "notch" lip only forms as the panel expands.
            let topR = NotchShape.openedTopRadius * p
            return NotchShape(
                topCornerRadius: topR,
                bottomCornerRadius: bottomR
            )
            .path(in: rect)
        }
    }
}
