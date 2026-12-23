import CoreGraphics
import Foundation

/// Where the real moon is in its cycle, computed offline from the date.
struct MoonPhase: Equatable, Sendable {
    /// Sun-to-moon angle seen from Earth, in degrees: 0 new, 90 first
    /// quarter, 180 full, 270 last quarter.
    let elongation: Double

    init(elongation: Double) {
        let wrapped = elongation.truncatingRemainder(dividingBy: 360)
        self.elongation = wrapped < 0 ? wrapped + 360 : wrapped
    }

    /// Meeus, Astronomical Algorithms, ch. 48: the mean elongation plus its
    /// largest periodic terms. Good to a fraction of a degree, where the
    /// moon itself moves about half a degree an hour.
    init(date: Date) {
        let julianDay = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let t = (julianDay - 2_451_545) / 36_525
        let d = 297.8501921 + 445_267.1114034 * t
        let sun = 357.5291092 + 35_999.0502909 * t
        let moon = 134.9633964 + 477_198.8675055 * t
        func sine(_ degrees: Double) -> Double { sin(degrees * .pi / 180) }
        self.init(elongation: d
            + 6.289 * sine(moon)
            - 2.100 * sine(sun)
            + 1.274 * sine(2 * d - moon)
            + 0.658 * sine(2 * d)
            + 0.214 * sine(2 * moon)
            + 0.110 * sine(d))
    }

    var isWaxing: Bool { elongation < 180 }
    /// Lit share of the disc, 0 (new) to 1 (full).
    var illumination: Double { (1 - cos(elongation * .pi / 180)) / 2 }
}

/// The menu bar moon and sun on the same 24-unit grid as the other marks. The
/// moon is a full disc, the part of it that is lit, and a few craters that
/// keep a full moon from reading as a plain dot. The sun is that disc made
/// smaller, with rays.
enum MoonPhaseGeometry {
    private static let center = CGPoint(x: 12, y: 12)
    private static let radius: CGFloat = 9.6
    private static let craterCircles: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = [
        (8.9, 8.7, 2.3), (14.9, 11.6, 1.6), (10.2, 15.7, 1.7), (15.6, 16.6, 1.1),
    ]

    static func disc(in rect: CGRect) -> CGPath {
        circle(center.x, center.y, radius, in: rect)
    }

    static func craters(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        for crater in craterCircles {
            path.addPath(circle(crater.x, crater.y, crater.radius, in: rect))
        }
        return path
    }

    /// The lit area as seen from the northern hemisphere: the right side
    /// while waxing, the left while waning. One edge is the moon's limb, the
    /// other the terminator, a half ellipse whose width follows the phase.
    static func lit(_ phase: MoonPhase, in rect: CGRect) -> CGPath {
        let side: CGFloat = phase.isWaxing ? 1 : -1
        let terminator = side * cos(phase.elongation * .pi / 180)
        let steps = 48
        let angles = (0...steps).map { CGFloat($0) / CGFloat(steps) * .pi - .pi / 2 }
        func point(_ angle: CGFloat, _ width: CGFloat) -> CGPoint {
            CGPoint(x: center.x + width * radius * cos(angle), y: center.y + radius * sin(angle))
        }
        let path = CGMutablePath()
        path.addLines(
            between: angles.map { point($0, side) } + angles.reversed().map { point($0, terminator) },
            transform: EyeMoonGeometry.gridTransform(in: rect)
        )
        path.closeSubpath()
        return path
    }

    /// How far the disc shrinks to become the sun, leaving room for the rays.
    static let sunScale: CGFloat = 5.3 / radius

    /// Eight round-ended rays around the shrunken disc.
    static func rays(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let ray = CGPath(
            roundedRect: CGRect(x: -0.95, y: -11, width: 1.9, height: 3.7),
            cornerWidth: 0.95, cornerHeight: 0.95, transform: nil
        )
        for step in 0..<8 {
            let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: CGFloat(step) * .pi / 4)
            path.addPath(ray, transform: turn.concatenating(EyeMoonGeometry.gridTransform(in: rect)))
        }
        return path
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, in rect: CGRect) -> CGPath {
        var t = EyeMoonGeometry.gridTransform(in: rect)
        return CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: &t)
    }
}
