import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// Optional particles when the cursor jumps, in the spirit of Neovide's
/// cursor effects. Each mode is PicoVim's own small design.
package enum ParticleMode: String, Sendable, CaseIterable {
    case off
    /// Sparks left along the path, drifting outwards.
    case railgun
    /// A short burst trailing behind the cursor where it set off.
    case torpedo
    /// Glitter that falls from the path.
    case pixiedust
    /// A ring that spreads from where the cursor lands.
    case ripple

    package var title: String {
        switch self {
        case .off: "None"
        case .railgun: "Railgun"
        case .torpedo: "Torpedo"
        case .pixiedust: "Pixie dust"
        case .ripple: "Ripple"
        }
    }
}

/// One drawn particle: a dot, or a ring when `ring` is set.
package struct Particle: Sendable, Equatable {
    package var center: CGPoint
    package var radius: CGFloat
    package var alpha: CGFloat
    package var ring: Bool
}

/// Particles spawned by cursor jumps, each living `lifetime` seconds.
/// Deterministic for a given seed, so tests and redraws agree.
package struct CursorParticles: Sendable {
    package static let lifetime = 0.5
    private static let limit = 240

    private struct Seed: Sendable {
        let origin: CGPoint
        let velocity: CGVector
        let gravity: CGFloat
        let radius: CGFloat
        let ring: Bool
        let born: TimeInterval
    }

    private var seeds: [Seed] = []
    private var random: UInt64

    package init(seed: UInt64 = 0x9E37_79B9_7F4A_7C15) { random = seed | 1 }

    private mutating func next() -> CGFloat {
        // xorshift64*: cheap, and enough for sparkles.
        random ^= random >> 12
        random ^= random << 25
        random ^= random >> 27
        return CGFloat((random &* 0x2545_F491_4F6C_DD1D) >> 11) / CGFloat(1 << 53)
    }

    /// A jump from `from` to `to` (cell rects in view points) at `time`.
    /// Jumps within one cell's width spawn nothing, so typing stays calm.
    package mutating func jump(from: CGRect, to: CGRect, mode: ParticleMode, at time: TimeInterval) {
        seeds.removeAll { time - $0.born >= Self.lifetime }
        let start = CGPoint(x: from.midX, y: from.midY)
        let end = CGPoint(x: to.midX, y: to.midY)
        let distance = hypot(end.x - start.x, end.y - start.y)
        let cell = max(to.height, 1)
        guard mode != .off, distance > max(to.width, 1) * 1.5 else { return }
        switch mode {
        case .off: return
        case .railgun:
            let count = min(48, Int(distance / cell * 3) + 6)
            for index in 0..<count {
                let along = CGFloat(index) / CGFloat(max(count - 1, 1))
                let point = CGPoint(x: start.x + (end.x - start.x) * along, y: start.y + (end.y - start.y) * along)
                let angle = next() * 2 * .pi
                let speed = cell * (0.6 + next() * 1.4)
                add(point, CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed), 0, cell * 0.08, time)
            }
        case .torpedo:
            let back = CGVector(dx: (start.x - end.x) / distance, dy: (start.y - end.y) / distance)
            for _ in 0..<18 {
                let spread = (next() - 0.5) * 1.2
                let speed = cell * (2 + next() * 3)
                let dx = back.dx * cos(spread) - back.dy * sin(spread)
                let dy = back.dx * sin(spread) + back.dy * cos(spread)
                add(end, CGVector(dx: dx * speed, dy: dy * speed), 0, cell * 0.1, time)
            }
        case .pixiedust:
            let count = min(40, Int(distance / cell * 2) + 8)
            for _ in 0..<count {
                let along = next()
                let point = CGPoint(
                    x: start.x + (end.x - start.x) * along + (next() - 0.5) * cell,
                    y: start.y + (end.y - start.y) * along + (next() - 0.5) * cell)
                add(point, CGVector(dx: (next() - 0.5) * cell, dy: -cell * next()), cell * 4, cell * 0.07, time)
            }
        case .ripple:
            seeds.append(
                Seed(origin: end, velocity: .zero, gravity: 0, radius: cell * 2.5, ring: true, born: time))
        }
        if seeds.count > Self.limit { seeds.removeFirst(seeds.count - Self.limit) }
    }

    private mutating func add(
        _ origin: CGPoint, _ velocity: CGVector, _ gravity: CGFloat, _ radius: CGFloat, _ time: TimeInterval
    ) {
        seeds.append(
            Seed(origin: origin, velocity: velocity, gravity: gravity, radius: radius, ring: false, born: time))
    }

    /// What to draw at `time`: positions move with velocity and gravity and
    /// fade out; a ripple's ring grows as it fades.
    package func particles(at time: TimeInterval) -> [Particle] {
        seeds.compactMap { seed in
            let age = time - seed.born
            guard age >= 0, age < Self.lifetime else { return nil }
            let t = CGFloat(age)
            let fade = 1 - CGFloat(age / Self.lifetime)
            if seed.ring {
                return Particle(
                    center: seed.origin, radius: seed.radius * (0.2 + 0.8 * (1 - fade)), alpha: fade, ring: true)
            }
            let center = CGPoint(
                x: seed.origin.x + seed.velocity.dx * t,
                y: seed.origin.y + seed.velocity.dy * t + seed.gravity * t * t / 2)
            return Particle(center: center, radius: seed.radius * (0.5 + 0.5 * fade), alpha: fade, ring: false)
        }
    }

    /// The area the particles cover at `time`, or nil when there are none.
    package func bounds(at time: TimeInterval) -> CGRect? {
        let boxes = particles(at: time).map {
            CGRect(x: $0.center.x, y: $0.center.y, width: 0, height: 0).insetBy(dx: -$0.radius, dy: -$0.radius)
        }
        return boxes.isEmpty ? nil : boxes.reduce(.null) { $0.union($1) }
    }

    package func alive(at time: TimeInterval) -> Bool { seeds.contains { time - $0.born < Self.lifetime } }
}
