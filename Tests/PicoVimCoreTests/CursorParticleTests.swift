import CoreGraphics
import PicoVimPresentation
import Testing

struct CursorParticleTests {
    private let from = CGRect(x: 0, y: 0, width: 8, height: 16)
    private let to = CGRect(x: 400, y: 160, width: 8, height: 16)

    @Test func longJumpsSpawnParticlesThatFadeAway() {
        for mode in ParticleMode.allCases where mode != .off {
            var particles = CursorParticles()
            particles.jump(from: from, to: to, mode: mode, at: 10)
            let start = particles.particles(at: 10)
            #expect(!start.isEmpty, "\(mode)")
            #expect(start.allSatisfy { $0.alpha == 1 })
            let later = particles.particles(at: 10 + CursorParticles.lifetime / 2)
            #expect(later.allSatisfy { $0.alpha < 1 && $0.alpha > 0 })
            #expect(particles.alive(at: 10.1))
            #expect(particles.particles(at: 11).isEmpty && !particles.alive(at: 11))
        }
    }

    @Test func typingAndOffSpawnNothing() {
        var particles = CursorParticles()
        particles.jump(from: from, to: from.offsetBy(dx: 8, dy: 0), mode: .railgun, at: 0)
        particles.jump(from: from, to: to, mode: .off, at: 0)
        #expect(particles.particles(at: 0).isEmpty)
    }

    @Test func aRippleGrowsAndManyJumpsStayBounded() {
        var particles = CursorParticles()
        particles.jump(from: from, to: to, mode: .ripple, at: 0)
        let early = particles.particles(at: 0.05)[0]
        let late = particles.particles(at: 0.4)[0]
        #expect(early.ring && late.radius > early.radius && late.center == CGPoint(x: to.midX, y: to.midY))
        for index in 0..<100 { particles.jump(from: from, to: to, mode: .railgun, at: Double(index) * 0.001) }
        #expect(particles.particles(at: 0.1).count <= 240)
    }
}
