import SwiftUI
import UIKit

enum DisplayCorners {
    private static let key = ["_display", "Corner", "Radius"].joined()

    private static var windowScene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    static var keyWindow: UIWindow? {
        windowScene?.keyWindow ?? windowScene?.windows.first
    }

    static var screen: UIScreen? {
        windowScene?.screen
    }

    static var radius: CGFloat {
        let value = screen?.value(forKey: key) as? CGFloat ?? 0
        return value > 0 ? value : 55
    }

    static var bounds: CGRect {
        keyWindow?.bounds ?? screen?.bounds ?? .zero
    }

    static var safeAreaTop: CGFloat {
        keyWindow?.safeAreaInsets.top ?? 0
    }

    /// Radius that keeps an even gap to the display's corner, given how far the shape's corner sits from the screen edges.
    static func concentricRadius(gap: CGFloat, minimum: CGFloat) -> CGFloat {
        max(minimum, radius - gap)
    }

    /// Distance from the screen's side edges a capsule must keep so its rounded end stays `gap` inside the display corner.
    static func capsuleSideInset(bottomGap: CGFloat, capsuleRadius r: CGFloat, gap: CGFloat) -> CGFloat {
        let R = radius
        guard bottomGap + r < R else { return gap }
        let reach = max(0, R - gap - r)
        let dy = min(reach, R - bottomGap - r)
        return max(gap, R - r - (reach * reach - dy * dy).squareRoot())
    }
}
