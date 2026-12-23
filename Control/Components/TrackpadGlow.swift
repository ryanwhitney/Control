import UIKit

/// The glow's falloff, drawn here rather than by `CAGradientLayer` so it can
/// be dithered. A 10% tint fading out over hundreds of points spans only a
/// couple dozen 8-bit steps, which show as rings; noise of about a step,
/// added before rounding, turns them into grain too fine to see. Drawn at
/// one pixel per point, the size of the dither's grain, and kept per color.
@MainActor
enum GlowImage {
    typealias Stops = [(location: Double, alpha: Double)]

    private static var cache: [String: CGImage] = [:]
    private static var waiting: [String: [(CGImage?) -> Void]] = [:]

    /// Drawn off the main thread: a debug build takes a good fraction of a
    /// second, and touches can't wait for it. `ready` runs on the main
    /// thread, at once if it's drawn already.
    static func image(color: UIColor, radius: CGFloat, stops: Stops, ready: @escaping (CGImage?) -> Void) {
        let (key, rgb, size) = describe(color, radius, stops)
        if let image = cache[key] { return ready(image) }
        let first = waiting[key] == nil
        waiting[key, default: []].append(ready)
        guard first else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let image = render(rgb: rgb, size: size, stops: stops)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    cache[key] = image
                    waiting.removeValue(forKey: key)?.forEach { $0(image) }
                }
            }
        }
    }

    private static func describe(
        _ color: UIColor, _ radius: CGFloat, _ stops: Stops
    ) -> (key: String, rgb: [Double], size: Int) {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let components = color.cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let rgb = components.prefix(3).map { min(max(Double($0), 0), 1) }
        let size = Int((radius * 2).rounded(.up))
        let key = "\(rgb) \(size) \(stops.map { "\($0.location):\($0.alpha)" })"
        return (key, rgb, size)
    }

    nonisolated private static func render(rgb: [Double], size: Int, stops: Stops) -> CGImage? {
        guard size > 0, stops.count >= 2 else { return nil }
        let half = Double(size) / 2
        // The falloff by distance, in quarter pixels, so the loop below only
        // looks it up: it runs a million times, unoptimized in debug builds.
        let steps = Int(half * 4) + 1
        let profile = (0..<steps).map { step -> Double in
            let r = Double(step) / Double(steps - 1)
            for (low, high) in zip(stops, stops.dropFirst()) where r <= high.location {
                let t = (r - low.location) / max(high.location - low.location, .ulpOfOne)
                return (low.alpha + (high.alpha - low.alpha) * t) * 255
            }
            return stops.last!.alpha * 255
        }
        let (red, green, blue) = (rgb[0], rgb[1], rgb[2])
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        // xorshift: fast, and any noise will do.
        var seed: UInt32 = 0x9E37_79B9
        pixels.withUnsafeMutableBufferPointer { buffer in
            let out = buffer.baseAddress!
            profile.withUnsafeBufferPointer { profile in
                for y in 0..<size {
                    let dy = Double(y) + 0.5 - half
                    let reach = (half * half - dy * dy)
                    guard reach > 0 else { continue }
                    // Only the pixels inside the circle.
                    let span = reach.squareRoot()
                    let first = max(0, Int(half - span))
                    let last = min(size - 1, Int(half + span))
                    for x in first...last {
                        let dx = Double(x) + 0.5 - half
                        let index = Int((dx * dx + dy * dy).squareRoot() * 4)
                        guard index < steps else { continue }
                        let a = profile[index]
                        // Triangular noise of ±1 step, the same in every
                        // channel so the color stays put and premultiplied.
                        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                        let u1 = Double(seed & 0xFFFF)
                        let u2 = Double(seed >> 16)
                        let noise = (u1 + u2) / 65535 - 1 + 0.5
                        let i = (y * size + x) * 4
                        out[i] = byte(red * a + noise)
                        out[i + 1] = byte(green * a + noise)
                        out[i + 2] = byte(blue * a + noise)
                        out[i + 3] = byte(a + noise)
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Rounded down, with the half already added: the value plus noise,
    /// clamped to a byte.
    @inline(__always)
    nonisolated private static func byte(_ value: Double) -> UInt8 {
        value <= 0 ? 0 : value >= 255 ? 255 : UInt8(value)
    }
}

/// A glow that follows its finger on a spring, so it trails a little behind
/// a fast swipe, and stretches along its motion on a second, looser spring,
/// so it squashes and wobbles back to round when the finger stops.
final class JellyGlow {
    let layer: CALayer
    var target: CGPoint
    private var position: CGPoint
    private var velocity = CGVector.zero
    /// How far it's stretched, as a traceless symmetric tensor: (a, b) is a
    /// stretch of length √(a²+b²) along the angle atan2(b, a) / 2. Springing
    /// the components lets it overshoot through round into a squash.
    private var deformation = CGVector.zero
    private var deformationVelocity = CGVector.zero

    /// Stiff and nearly critical: close behind the finger, barely overshooting.
    private static let follow = (frequency: 38.0, damping: 0.8)
    /// Loose and underdamped, for the wobble.
    private static let jelly = (frequency: 16.0, damping: 0.5)
    /// The most it stretches, on the log scale `deformation` is in.
    private static let maxStretch = 0.28
    /// The speed, in points per second, that gets most of the way there.
    private static let stretchSpeed = 2200.0

    init(layer: CALayer, at location: CGPoint) {
        self.layer = layer
        target = location
        position = location
    }

    func step(by elapsed: CFTimeInterval) {
        // Small steps keep the stiff spring stable through a dropped frame.
        var remaining = min(max(elapsed, 0), 1.0 / 20)
        while remaining > 0 {
            let dt = min(remaining, 1.0 / 240)
            remaining -= dt
            integrate(dt)
        }
        layer.position = position
        layer.setAffineTransform(transform)
    }

    private func integrate(_ dt: Double) {
        velocity = Self.spring(
            Self.follow, from: CGVector(dx: position.x, dy: position.y),
            to: CGVector(dx: target.x, dy: target.y), velocity: velocity, dt: dt
        )
        position.x += velocity.dx * dt
        position.y += velocity.dy * dt

        let speed = hypot(velocity.dx, velocity.dy)
        let stretch = Self.maxStretch * tanh(speed / Self.stretchSpeed)
        let angle = 2 * atan2(velocity.dy, velocity.dx)
        let goal = speed > 0 ? CGVector(dx: stretch * cos(angle), dy: stretch * sin(angle)) : .zero
        deformationVelocity = Self.spring(
            Self.jelly, from: deformation, to: goal, velocity: deformationVelocity, dt: dt
        )
        deformation.dx += deformationVelocity.dx * dt
        deformation.dy += deformationVelocity.dy * dt
    }

    /// Semi-implicit Euler: the new velocity, to move by.
    private static func spring(
        _ spring: (frequency: Double, damping: Double),
        from value: CGVector, to goal: CGVector, velocity: CGVector, dt: Double
    ) -> CGVector {
        let k = spring.frequency * spring.frequency
        let c = 2 * spring.damping * spring.frequency
        return CGVector(
            dx: velocity.dx + (k * (goal.dx - value.dx) - c * velocity.dx) * dt,
            dy: velocity.dy + (k * (goal.dy - value.dy) - c * velocity.dy) * dt
        )
    }

    /// Stretched by e^s along the axis and e^-s across it, so its area holds.
    private var transform: CGAffineTransform {
        let s = hypot(deformation.dx, deformation.dy)
        guard s > 0.0001 else { return .identity }
        let axis = atan2(deformation.dy, deformation.dx) / 2
        let (c, n) = (cos(axis), sin(axis))
        let (along, across) = (exp(s), exp(-s))
        let shear = c * n * (along - across)
        return CGAffineTransform(
            a: c * c * along + n * n * across, b: shear,
            c: shear, d: n * n * along + c * c * across,
            tx: 0, ty: 0
        )
    }
}
