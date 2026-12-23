import SwiftUI

/// The menu bar mark: tonight's moon while off, the sun while keeping the Mac
/// awake. Both share one disc, so an animated change of `awake` shrinks the
/// moon into the sun as the rays grow out of it, and back.
struct MoonMark: View {
    let phase: MoonPhase
    let awake: Bool
    var size: CGFloat = 20
    /// Reduce Motion: cross-fade the two without scaling or turning.
    var reduceMotion = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let disc = MoonPhaseGeometry.disc(in: rect)
        let discScale = awake || reduceMotion ? MoonPhaseGeometry.sunScale : 1
        ZStack {
            moon(in: rect, disc: disc)
                .scaleEffect(awake && !reduceMotion ? MoonPhaseGeometry.sunScale : 1)
                .opacity(awake ? 0 : 1)
            Path(disc)
                .fill(sunColor)
                .scaleEffect(discScale)
                .opacity(awake ? 1 : 0)
            Path(MoonPhaseGeometry.rays(in: rect))
                .fill(sunColor)
                .scaleEffect(awake || reduceMotion ? 1 : 0.5)
                .rotationEffect(.degrees(awake || reduceMotion ? 0 : -45))
                .opacity(awake ? 1 : 0)
        }
        .frame(width: size, height: size)
    }

    /// The unlit part stays as a faint disc so the moon never vanishes when new.
    private func moon(in rect: CGRect, disc: CGPath) -> some View {
        let lit = MoonPhaseGeometry.lit(phase, in: rect)
        let craters = MoonPhaseGeometry.craters(in: rect)
        return ZStack {
            Path(disc.subtracting(lit)).fill(Color.primary.opacity(0.28))
            Path(lit.subtracting(craters)).fill(Color.primary)
            Path(lit.intersection(craters)).fill(Color.primary.opacity(0.68))
        }
    }

    private var sunColor: Color {
        Color(brand: colorScheme == .dark ? BrandPalette.sun : BrandPalette.sunOnLight)
    }
}
