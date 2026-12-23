import CoreGraphics
import SwiftUI
import XCTest
@testable import Insomnia

/// The menu bar moon: the right phase for the date, the right side lit, and
/// replaced by the sun while keeping awake.
final class MoonPhaseTests: XCTestCase {
    private let grid = CGRect(x: 0, y: 0, width: 24, height: 24)

    private func phase(_ iso: String) throws -> MoonPhase {
        MoonPhase(date: try XCTUnwrap(ISO8601DateFormatter().date(from: iso)))
    }

    /// Published instants, eclipses included: those are new and full moons
    /// by definition.
    func testPhaseMatchesPublishedMoonTimes() throws {
        let known: [(String, Double)] = [
            ("2024-04-08T18:21:00Z", 0), ("2026-08-12T17:37:00Z", 0),
            ("2024-04-15T19:13:00Z", 90),
            ("2025-03-14T06:55:00Z", 180), ("2026-03-03T11:38:00Z", 180), ("2026-12-24T01:28:00Z", 180),
            ("2024-05-01T11:27:00Z", 270),
        ]
        for (date, expected) in known {
            let gap = abs(try phase(date).elongation - expected)
            XCTAssertLessThan(min(gap, 360 - gap), 1, "\(date): off by \(gap) degrees")
        }
    }

    func testIlluminationAndWrapping() {
        XCTAssertEqual(MoonPhase(elongation: 0).illumination, 0, accuracy: 1e-9)
        XCTAssertEqual(MoonPhase(elongation: 90).illumination, 0.5, accuracy: 1e-9)
        XCTAssertEqual(MoonPhase(elongation: 180).illumination, 1, accuracy: 1e-9)
        XCTAssertEqual(MoonPhase(elongation: -90).elongation, 270, accuracy: 1e-9)
        XCTAssertEqual(MoonPhase(elongation: 810).elongation, 90, accuracy: 1e-9)
    }

    func testWaxingLightsTheRightAndWaningTheLeft() {
        let left = CGPoint(x: 4, y: 12), right = CGPoint(x: 20, y: 12), middle = CGPoint(x: 12, y: 12)
        func lit(_ elongation: Double, _ point: CGPoint) -> Bool {
            MoonPhaseGeometry.lit(MoonPhase(elongation: elongation), in: grid).contains(point)
        }
        for (elongation, l, m, r) in [
            (45.0, false, false, true), (135, false, true, true), (180, true, true, true),
            (225, true, true, false), (315, true, false, false), (0, false, false, false),
        ] {
            XCTAssertEqual(lit(elongation, left), l, "left at \(elongation)")
            XCTAssertEqual(lit(elongation, middle), m, "middle at \(elongation)")
            XCTAssertEqual(lit(elongation, right), r, "right at \(elongation)")
        }
    }

    @MainActor
    func testMoonIsMonochromeWhileOffAndBecomesTheSunWhileOn() throws {
        for scheme in [ColorScheme.dark, .light] {
            for elongation in [0.0, 60, 180, 300] {
                func render(_ awake: Bool) throws -> Raster {
                    try .render(MoonMark(phase: MoonPhase(elongation: elongation), awake: awake), scheme: scheme, scale: 4)
                }
                let off = try render(false), on = try render(true)
                XCTAssertGreaterThan(off.count { $0.alpha > 0.2 }, 1000, "\(scheme) \(elongation): the disc is always visible")
                XCTAssertEqual(off.count { $0.alpha > 0.2 && $0.rgb.saturation > 0.1 }, 0, "\(scheme) \(elongation): off has no colour")
                XCTAssertEqual(
                    on.count { $0.alpha > 0.2 && !($0.rgb.saturation > 0.5 && $0.rgb.red > $0.rgb.green && $0.rgb.green > $0.rgb.blue) },
                    0, "\(scheme) \(elongation): on is sun-coloured"
                )
                // 20 pt at 4x: the disc, a gap, then a ray, with a gap between
                // neighbouring rays. No trace of the moon's wider disc.
                func radial(_ units: Double, _ degrees: Double) -> CGFloat {
                    let r = units * 80 / 24, a = degrees * .pi / 180
                    return on.alpha(Int(40 + r * sin(a)), Int(40 - r * cos(a)))
                }
                for turn in stride(from: 0.0, to: 360, by: 45) {
                    XCTAssertGreaterThan(radial(3, turn), 0.9, "\(scheme) \(elongation): sun disc at \(turn)")
                    XCTAssertLessThan(radial(6.3, turn), 0.1, "\(scheme) \(elongation): gap at \(turn)")
                    XCTAssertGreaterThan(radial(9, turn), 0.9, "\(scheme) \(elongation): ray at \(turn)")
                    XCTAssertLessThan(radial(9, turn + 22.5), 0.1, "\(scheme) \(elongation): between rays at \(turn)")
                }
            }
        }
    }

    /// The real status item content, not just the mark: white moon while
    /// idle, golden sun from the moment a session starts.
    @MainActor
    func testStatusItemBecomesTheSunWhenASessionStarts() throws {
        let harness = Harness()
        defer { harness.home.destroy() }
        let manager = harness.makeManager()
        func colouredPixels(_ phase: MenuBarModel.Phase) throws -> (coloured: Int, drawn: Int) {
            let model = MenuBarModel()
            model.phase = phase
            let root = StatusRootView(
                model: model, manager: manager, onTapIcon: {}, onTapPill: { _ in },
                onTapCountdown: {}, onHoldEnd: {}, onWidthChange: { _ in }
            )
            let raster = try Raster.render(root, scheme: .dark, scale: 4)
            return (raster.count { $0.alpha > 0.2 && $0.rgb.saturation > 0.5 }, raster.count { $0.alpha > 0.2 })
        }
        let off = try colouredPixels(.idle), on = try colouredPixels(.starting)
        XCTAssertGreaterThan(off.drawn, 1000)
        XCTAssertEqual(off.coloured, 0)
        XCTAssertGreaterThan(on.drawn, 1000)
        XCTAssertEqual(on.coloured, on.drawn)
    }
}
