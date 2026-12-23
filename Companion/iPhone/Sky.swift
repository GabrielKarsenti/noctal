import CoreGraphics
import ImageIO
import SwiftUI
import UIKit

/// The sky over the horizon: daylight and the sun while the Mac is being
/// kept awake, night and tonight's moon while it is free to sleep. Sun and
/// moon sit on opposite sides of one wheel, so as one sets the other rises.
struct SkyScene: View {
    /// How far the sky continues above its frame, for pulling the page down.
    static let headroom: CGFloat = 500
    static let turnTime = 1.3

    let awake: Bool
    let phase: MoonPhase
    let bodySize: CGFloat
    /// Centre of the sun or moon, measured from the top of the scene.
    let bodyCenter: CGFloat
    /// Greys the sky when the state on show is only the last one known.
    let overcast: Bool

    /// Where the sun is, in degrees round the wheel. Each change goes on
    /// another half turn, so the sky always moves the same way.
    @State private var sun: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.skyPanel) private var panel

    init(awake: Bool, phase: MoonPhase, bodySize: CGFloat, bodyCenter: CGFloat, overcast: Bool) {
        self.awake = awake
        self.phase = phase
        self.bodySize = bodySize
        self.bodyCenter = bodyCenter
        self.overcast = overcast
        _sun = State(initialValue: awake ? 0 : 180)
    }

    var body: some View {
        // Large text and side panels make the sky taller, and the hidden one
        // of the pair must stay below it.
        let radius: CGFloat = panel != nil || type >= .xxLarge ? 900 : 290
        ZStack(alignment: .top) {
            SkyColor.nightTop
            SkyColor.dayTop.opacity(awake ? 1 : 0)
            ZStack(alignment: .top) {
                LinearGradient(stops: SkyColor.night, startPoint: .top, endPoint: .bottom)
                Stars().opacity(awake ? 0 : 1)
                LinearGradient(stops: SkyColor.day, startPoint: .top, endPoint: .bottom)
                    .opacity(awake ? 1 : 0)
                SunDisc(size: bodySize)
                    .modifier(Orbit(degrees: sun, radius: radius))
                    .padding(.top, bodyCenter - bodySize / 2)
                MoonDisc(phase: phase, size: bodySize)
                    .modifier(Orbit(degrees: sun + 180, radius: radius))
                    .padding(.top, bodyCenter - bodySize / 2)
            }
            .padding(.top, Self.headroom)
            Horizon().frame(maxHeight: .infinity, alignment: .bottom)
        }
        .clipped()
        .padding(.top, -Self.headroom)
        .saturation(overcast ? 0.25 : 1)
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : .smooth(duration: Self.turnTime), value: awake)
        .animation(.easeInOut(duration: 0.5), value: overcast)
        .onChange(of: awake) { _, _ in
            if reduceMotion { sun += 180 } else { withAnimation(.smooth(duration: Self.turnTime)) { sun += 180 } }
        }
        .accessibilityHidden(true)
    }
}

enum SkyColor {
    static let dayTop = Color(hex: 0x0C4FAE)
    static let nightTop = Color(hex: 0x050916)
    static let day: [Gradient.Stop] = [
        .init(color: dayTop, location: 0), .init(color: Color(hex: 0x1A69CB), location: 0.45),
        .init(color: Color(hex: 0x2F83DE), location: 0.8), .init(color: Color(hex: 0x8FCBFA), location: 1),
    ]
    static let night: [Gradient.Stop] = [
        .init(color: nightTop, location: 0), .init(color: Color(hex: 0x0D1531), location: 0.5),
        .init(color: Color(hex: 0x1A274F), location: 0.84), .init(color: Color(hex: 0x3B5089), location: 1),
    ]
}

/// Moves a view round a wheel whose top is the view's own place.
private struct Orbit: GeometryEffect {
    var degrees: Double
    let radius: CGFloat

    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let angle = degrees * .pi / 180
        return ProjectionTransform(CGAffineTransform(translationX: radius * sin(angle), y: radius * (1 - cos(angle))))
    }
}

/// The ground's edge: a shallow curve with a line of light along it.
struct Horizon: View {
    static let rise: CGFloat = 26

    var body: some View {
        ZStack {
            HorizonShape().fill(Color.white.opacity(0.75)).blur(radius: 9).offset(y: -3)
            HorizonShape().fill(Color.ground)
        }
        .frame(height: Self.rise)
    }
}

private struct HorizonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - 20, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + 20, y: rect.maxY),
                          control: CGPoint(x: rect.midX, y: rect.minY - rect.height))
        path.addLine(to: CGPoint(x: rect.maxX + 20, y: rect.maxY + 2))
        path.addLine(to: CGPoint(x: rect.minX - 20, y: rect.maxY + 2))
        path.closeSubpath()
        return path
    }
}

private struct Stars: View {
    var body: some View {
        Canvas { context, size in
            // A small fixed generator: the same stars every time.
            var seed: UInt64 = 0x4E6F6374
            func next() -> CGFloat {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return CGFloat(seed >> 40) / CGFloat(1 << 24)
            }
            for _ in 0..<130 {
                let point = CGPoint(x: next() * size.width, y: next() * size.height * 0.94)
                let glow = pow(next(), 3)
                // Keep the words under the moon on clear sky.
                if point.y > size.height * 0.4, abs(point.x - size.width / 2) < 190, glow > 0.02 { continue }
                let radius = 0.45 + glow * 1.05
                let fade = 1 - point.y / size.height
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                    with: .color(.white.opacity((0.28 + 0.72 * glow) * (0.25 + 0.75 * fade)))
                )
            }
        }
    }
}

struct SunDisc: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(
                stops: [.init(color: Color(hex: 0xFFF6D6).opacity(0.62), location: 0.2),
                        .init(color: Color(hex: 0xFFEFC0).opacity(0.24), location: 0.48),
                        .init(color: Color(hex: 0xFFF6D6).opacity(0), location: 1)],
                center: .center, startRadius: 0, endRadius: size * 1.45
            )).frame(width: size * 2.9, height: size * 2.9)
            Circle().fill(RadialGradient(
                stops: [.init(color: Color(hex: 0xFFFEF6), location: 0), .init(color: Color(hex: 0xFFF3B8), location: 0.5),
                        .init(color: Color(hex: 0xFFD84F), location: 0.86), .init(color: Color(hex: 0xFFC933), location: 1)],
                center: .center, startRadius: 0, endRadius: size / 2
            ))
            .frame(width: size, height: size)
            .shadow(color: Color(hex: 0xFFD75A).opacity(0.85), radius: size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

/// The moon as it looks tonight, lit from the sun's real direction.
struct MoonDisc: View {
    let phase: MoonPhase
    let size: CGFloat
    @State private var picture: CGImage?

    var body: some View {
        // The moon moves half a degree an hour, so a whole degree is plenty.
        let elongation = phase.elongation.rounded()
        ZStack {
            Circle().fill(Color(hex: 0xC9D6FF).opacity(0.05 + 0.2 * phase.illumination))
                .blur(radius: size * 0.2).scaleEffect(1.12)
            Circle().fill(Color(hex: 0x11162A)).padding(1)
            if let picture = picture ?? MoonPainter.ready(elongation: elongation) {
                Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .task(id: elongation) {
            let lit = await Task.detached(priority: .userInitiated) { MoonPainter.paint(elongation: elongation) }.value
            withAnimation(.easeOut(duration: 0.25)) { picture = lit }
        }
    }
}

/// Lights the baked brightness and relief maps from `Tools/MoonTexture.py`.
enum MoonPainter {
    /// NSCache is safe to use from any thread.
    nonisolated(unsafe) private static let finished = NSCache<NSNumber, CGImage>()

    nonisolated static func ready(elongation: Double) -> CGImage? { finished.object(forKey: elongation as NSNumber) }

    nonisolated static func paint(elongation: Double) -> CGImage? {
        if let picture = ready(elongation: elongation) { return picture }
        let picture = render(elongation: elongation)
        if let picture { finished.setObject(picture, forKey: elongation as NSNumber) }
        return picture
    }

    nonisolated private static func render(elongation: Double) -> CGImage? {
        guard let data = NSDataAsset(name: "Moon")?.data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let map = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let n = map.width
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        // Drawn in the map's own colour space, so the relief values survive unconverted.
        guard n == map.height, let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                                       space: map.colorSpace ?? space, bitmapInfo: info),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(map, in: CGRect(x: 0, y: 0, width: n, height: n))

        let angle = Float(elongation * .pi / 180)
        let lightX = sin(angle), lightZ = -cos(angle)
        let step = 2 / Float(n)
        for row in 0..<n {
            let y = 1 - (Float(row) + 0.5) * step
            for column in 0..<n {
                let x = (Float(column) + 0.5) * step - 1
                let pixel = bytes + (row * n + column) * 4
                let square = x * x + y * y
                guard square < 1 else {
                    pixel[0] = 0; pixel[1] = 0; pixel[2] = 0; pixel[3] = 0
                    continue
                }
                let z = (1 - square).squareRoot()
                let tone = Float(pixel[0]) / 255
                let nx = x + Float(pixel[1]) / 127.5 - 1
                let ny = y + Float(pixel[2]) / 127.5 - 1
                let length = (nx * nx + ny * ny + z * z).squareRoot()
                let sunlight = max(0, (nx * lightX + z * lightZ) / length)
                let edge = min(1, max(0, (x * lightX + z * lightZ) * 7 + 0.35))
                let light = min(1, tone * min(1.25, 2.05 * sunlight / (sunlight + max(z, 0.12) + 0.12)) * edge)
                let shade = 0.7 + 0.5 * tone
                let alpha = min(1, (1 - square.squareRoot()) * Float(n) / 2)
                pixel[0] = UInt8(max(light * 255, 17 * shade) * alpha)
                pixel[1] = UInt8(max(light * 250, 22 * shade) * alpha)
                pixel[2] = UInt8(max(light * 240, 42 * shade) * alpha)
                pixel[3] = UInt8(alpha * 255)
            }
        }
        return context.makeImage()?.copy(colorSpace: space)
    }
}
