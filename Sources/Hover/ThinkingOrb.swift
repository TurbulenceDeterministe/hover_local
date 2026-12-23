import AppKit
import QuartzCore

// The thinking orb of Cilo (MIT licence, github.com/htmlstreamofficial/cilo, cilo.sh/docs/components/
// thinking-orb), in Swift: 96 dots, each state a function of time that places every dot, and a
// 300 ms morph from where the dots stand when the state changes. The maths follow
// registry/cilo/components/thinking-orb/thinking-orb-frames.tsx line for line.

enum ThinkingOrbMath {
    enum State: String, CaseIterable {
        case thinking, planning, searching, reading, working, writing, saving, listening, waiting, done, failed, asking
    }

    static let count = 96
    static let rest: [State: Double] = [
        .thinking: 2.4, .planning: 3.2, .searching: 0.36, .reading: 1.35, .working: 1,
        .writing: 1.3, .saving: 1.25, .listening: 0.3, .waiting: 1.9, .done: 2, .failed: 2, .asking: 1.3,
    ]
    /// When a tick or a cross has landed (it then holds still).
    static let settles: [State: Double] = [.done: 1, .failed: 0.9]

    static let tau = Double.pi * 2
    static let golden = Double.pi * (3 - 5.0.squareRoot())
    static let near = 0.16
    static let tip = 0.42
    static let tipC = cos(tip), tipS = sin(tip)
    static let r = 0.043, R = 0.9

    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (Double) -> Double {
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        return { x in
            if x <= 0 { return 0 }
            if x >= 1 { return 1 }
            var t = x
            for _ in 0..<8 {
                let slope = (3 * ax * t + 2 * bx) * t + cx
                if abs(slope) < 1e-6 { break }
                t = min(1, max(0, t - (((ax * t + bx) * t + cx) * t - x) / slope))
            }
            return ((ay * t + by) * t + cy) * t
        }
    }
    static let ease = bezier(0.77, 0, 0.175, 1)

    /// Dot i: x, y, radius, light (y up, in a circle of radius 1).
    static func put(_ out: inout [Double], _ i: Int, _ x: Double, _ y: Double, _ z: Double, _ rad: Double, _ k: Double) {
        let s = 1 / (1 - z * near)
        let o = i * 4
        out[o] = x * s; out[o + 1] = y * s; out[o + 2] = rad * s
        out[o + 3] = k <= 0 ? 0 : (k >= 1 ? 1 : k)
    }

    private static func globe(_ i: Int, _ n: Int, _ turn: Double) -> (Double, Double, Double) {
        let y = 1 - (2 * (Double(i) + 0.5)) / Double(n)
        let rad = (1 - y * y).squareRoot()
        let a = Double(i) * golden + turn
        let z = sin(a) * rad
        return (cos(a) * rad, y * tipC - z * tipS, y * tipS + z * tipC)
    }

    static func thinking(_ t: Double, _ out: inout [Double]) {
        let reach = R * (1 + 0.03 * sin(t * 1.25))
        let la = 0.9 - t * 1.1
        let lx = cos(la) * 0.62, ly = sin(la) * 0.62
        for i in 0..<count {
            let p = globe(i, count, t * 0.55)
            let nr = 0.5 + 0.5 * p.2
            let lit = pow(max(0, p.0 * lx + p.1 * ly + p.2 * 0.78), 3)
            put(&out, i, p.0 * reach, p.1 * reach, p.2, r * (0.7 + 0.3 * nr) * (1 + 0.3 * lit), 0.08 + 0.4 * nr + 0.62 * lit)
        }
    }

    static let grid: [Double] = {
        var at: [Double] = []
        let m = 12, pitch = 0.155, cut = 5.53
        let mid = Double(m - 1) / 2
        for row in 0..<m {
            for col in 0..<m {
                if hypot(Double(col) - mid, Double(row) - mid) > cut { continue }
                at += [(Double(col) - mid) * pitch, (mid - Double(row)) * pitch, Double(col + row) / Double(2 * (m - 1))]
            }
        }
        return at
    }()

    static func planning(_ t: Double, _ out: inout [Double]) {
        let span = 5.2, settle = 1.1, hold = 1.7, release = 4.4, moves = 0.6
        let tt = t.truncatingRemainder(dividingBy: span)
        let set = tt < settle ? 0 : tt < hold ? ease((tt - settle) / moves) : tt < release ? 1 : 1 - ease((tt - release) / moves)
        let front = -0.2 + 1.4 * ((tt - hold) / (release - hold))
        for i in 0..<count {
            let p = globe(i, count, t * 0.9)
            let nr = 0.5 + 0.5 * p.2
            let along = grid[i * 3 + 2]
            let head = exp(-pow((along - front) / 0.1, 2))
            let stepped = 1 / (1 + exp((along - front) / 0.03))
            let loose = 0.08 + 0.4 * nr
            let held = 0.24 + 0.3 * stepped + 0.5 * head
            put(
                &out, i, p.0 * R * 0.82 * (1 - set) + grid[i * 3] * set, p.1 * R * 0.82 * (1 - set) + grid[i * 3 + 1] * set,
                p.2 * (1 - set), r * ((0.7 + 0.3 * nr) * (1 - set) + (1 + 0.3 * head) * set), loose * (1 - set) + held * set)
        }
    }

    static func searching(_ t: Double, _ out: inout [Double]) {
        let rings = 8, per = count / rings
        let spread = 0.88, band = 0.2
        let scan = 0.9 * sin(t * 1.5)
        for j in 0..<rings {
            for m in 0..<per {
                let lat = ((Double(j) + 0.5) / Double(rings) - 0.5) * Double.pi * spread
                let y0 = sin(lat), rad = cos(lat)
                let a = (Double(m) / Double(per)) * tau + t * 0.7 + Double(j) * 0.3
                let z0 = sin(a) * rad
                let y = y0 * tipC - z0 * tipS, z = y0 * tipS + z0 * tipC
                let nr = 0.5 + 0.5 * z
                let hit = exp(-pow((y - scan) / band, 2))
                put(
                    &out, j * per + m, cos(a) * rad * R, y * R, z, r * (0.7 + 0.3 * nr) * (1 + 0.5 * hit),
                    0.06 + 0.32 * nr + 0.8 * hit * (0.35 + 0.65 * nr))
            }
        }
    }

    static let lines: [Double] = {
        var at: [Double] = []
        let rows = [8, 12, 14, 14, 14, 14, 12, 8], dx = 0.108, dy = 0.2
        for (j, c) in rows.enumerated() {
            for m in 0..<c {
                at += [(Double(m) - Double(c - 1) / 2) * dx, (Double(rows.count - 1) / 2 - Double(j)) * dy]
            }
        }
        return at
    }()

    static func reading(_ t: Double, _ out: inout [Double]) {
        let n = Double(count), pace = 40.0, tail = 5.0
        let restT = 0.8 * pace
        let head = (t * pace).truncatingRemainder(dividingBy: n + restT) - 0.5
        let turned = head > n ? ease((head - n) / (restT * 0.6)) : 0
        for i in 0..<count {
            let back = head - Double(i)
            let glow = back >= 0 ? exp(-back / tail) : 0
            let read = back >= 0 ? (0.5 + 0.5 * glow) * (1 - turned) + 0.2 * turned : 0.2
            put(&out, i, lines[i * 2], lines[i * 2 + 1], 0, r * (1 + 0.4 * glow), read)
        }
    }

    static func working(_ t: Double, _ out: inout [Double]) {
        let paces = [2.3, -1.8, 1.4]
        let rings = 3, per = count / rings
        let spin = t * 0.4, cs = cos(spin), ss = sin(spin)
        for j in 0..<rings {
            let lean = Double(j - 1) * (Double.pi / 3)
            let cl = cos(lean), sl = sin(lean)
            let pace = paces[j], head = t * pace
            for m in 0..<per {
                let a = (Double(m) / Double(per)) * tau
                let x0 = cos(a) * cl, y0 = cos(a) * sl, z0 = sin(a)
                let x = x0 * cs + z0 * ss
                let z1 = z0 * cs - x0 * ss
                let y = y0 * tipC - z1 * tipS, z = y0 * tipS + z1 * tipC
                let nr = 0.5 + 0.5 * z
                let d = pace > 0 ? head - a : a - head
                let behind = (d.truncatingRemainder(dividingBy: tau) + tau).truncatingRemainder(dividingBy: tau)
                let glow = exp(-behind / 0.85)
                put(
                    &out, j * per + m, x * R, y * R, z, r * (0.7 + 0.3 * nr) * (1 + 0.45 * glow),
                    0.05 + 0.3 * nr + 0.85 * glow * (0.4 + 0.6 * nr))
            }
        }
    }

    static func writing(_ t: Double, _ out: inout [Double]) {
        let strands = 3, per = count / strands, twist = 1.3
        let pen = (t * 0.5).truncatingRemainder(dividingBy: 1.3) - 0.15
        let lifted = pen > 1 ? ease((pen - 1) / 0.15) : 0
        for s in 0..<strands {
            for m in 0..<per {
                let q = (Double(m) + 0.5) / Double(per)
                let x = (q - 0.5) * 1.84
                let girth = 0.1 + 0.46 * max(0, 1 - pow(x / 0.95, 2)).squareRoot()
                let th = q * tau * twist - t * 2.1 + (Double(s) / Double(strands)) * tau
                let nr = 0.5 + 0.5 * sin(th)
                let glow = exp(-pow((q - pen) / 0.1, 2))
                let inked = (1 / (1 + exp((q - pen) / 0.03))) * (1 - lifted)
                put(
                    &out, s * per + m, x * R, cos(th) * girth * R, sin(th) * girth, r * 0.84 * (0.7 + 0.3 * nr) * (1 + 0.4 * glow),
                    0.06 + 0.26 * nr + 0.24 * inked * (0.4 + 0.6 * nr) + 0.62 * glow * (0.45 + 0.55 * nr))
            }
        }
    }

    static func saving(_ t: Double, _ out: inout [Double]) {
        let layers = 4, per = count / layers, gap = 0.36, wide = 0.74
        let front = (t.truncatingRemainder(dividingBy: 2.8) / 2.8) * (Double(layers) + 2.2) - 0.8
        let cleared = front > Double(layers) + 0.4 ? ease((front - Double(layers) - 0.4) / 0.8) : 0
        for j in 0..<layers {
            for m in 0..<per {
                let a = (Double(m) / Double(per)) * tau + t * 0.45 * (j % 2 == 1 ? -1 : 1) + Double(j) * 0.4
                let hit = exp(-pow((Double(j) - front) / 0.5, 2))
                let kept = (1 / (1 + exp((Double(j) - front) / 0.12))) * (1 - cleared)
                let y0 = (Double(layers - 1) / 2 - Double(j)) * gap - 0.05 * hit
                let rad = wide * (1 + 0.05 * hit)
                let z0 = sin(a) * rad
                let nr = 0.5 + 0.5 * sin(a)
                put(
                    &out, j * per + m, cos(a) * rad * R, (y0 * tipC - z0 * tipS) * R, y0 * tipS + z0 * tipC,
                    r * (0.7 + 0.3 * nr) * (1 + 0.35 * hit), 0.06 + 0.28 * nr + 0.24 * kept * (0.4 + 0.6 * nr) + 0.6 * hit * (0.45 + 0.55 * nr))
            }
        }
    }

    static func listening(_ t: Double, _ out: inout [Double], _ level: Double) {
        let rings: [(Int, Double)] = [4, 8, 12, 16, 24, 32].enumerated().map { ($0.element, 0.13 + Double($0.offset) * 0.16) }
        let voice = 0.3 + 0.7 * (level >= 0 ? min(1, level) : 0.45 + 0.55 * abs(sin(t * 6.5) * sin(t * 2.1)))
        var i = 0
        for (j, ring) in rings.enumerated() {
            let wave = sin(t * 5.4 - Double(j) * 1.05)
            let push = max(0, wave) * voice
            let rad = ring.1 * (1 + 0.06 * wave * voice) * R
            for m in 0..<ring.0 {
                let a = (Double(m) / Double(ring.0)) * tau + (j % 2 == 1 ? Double.pi / Double(ring.0) : 0) + t * 0.1 * (j % 2 == 1 ? 1 : -1)
                put(&out, i, cos(a) * rad, sin(a) * rad, 0, r * (1 + 0.45 * push), 0.14 + 0.26 * (1 - Double(j) / Double(rings.count)) + 0.6 * push)
                i += 1
            }
        }
    }

    static func waiting(_ t: Double, _ out: inout [Double]) {
        let breath = 0.5 - 0.5 * cos((t * tau) / 3.8)
        let reach = R * (0.8 + 0.06 * breath)
        for i in 0..<count {
            let p = globe(i, count, 0.5 + t * 0.08)
            let nr = 0.5 + 0.5 * p.2
            put(&out, i, p.0 * reach, p.1 * reach, p.2, r * (0.72 + 0.28 * nr), (0.08 + 0.3 * nr) * (0.6 + 0.4 * breath) + 0.26 * breath * nr)
        }
    }

    private static func along(_ path: [Double], _ share: Double) -> (Double, Double) {
        var total = 0.0
        for i in stride(from: 2, to: path.count, by: 2) { total += hypot(path[i] - path[i - 2], path[i + 1] - path[i - 1]) }
        var left = min(1, max(0, share)) * total
        for i in stride(from: 2, to: path.count, by: 2) {
            let leg = hypot(path[i] - path[i - 2], path[i + 1] - path[i - 1])
            if left <= leg || i == path.count - 2 {
                let f = leg > 0 ? left / leg : 0
                return (path[i - 2] + (path[i] - path[i - 2]) * f, path[i - 1] + (path[i + 1] - path[i - 1]) * f)
            }
            left -= leg
        }
        return (0, 0)
    }

    static let ringCount = 48
    private static func ring(_ t: Double, _ out: inout [Double], _ lit: Double) {
        let closed = (t - 0.08) / 0.5
        for m in 0..<ringCount {
            let q = Double(m) / Double(ringCount)
            let a = Double.pi / 2 - q * tau
            let head = exp(-pow((q - closed) / 0.07, 2))
            put(&out, m * 2, cos(a) * R, sin(a) * R, 0, r * 0.82 * (1 + 0.3 * head), (q <= closed ? lit : 0.14) + 0.5 * head)
        }
    }

    static let tick: [Double] = [-0.4, 0.02, -0.12, -0.28, 0.42, 0.34]
    static func done(_ t: Double, _ out: inout [Double]) {
        let rows = 3, per = ringCount / rows
        let pen = (t - 0.14) / 0.42
        ring(t, &out, 0.4)
        for row in 0..<rows {
            for m in 0..<per {
                let q = (Double(m) + 0.5) / Double(per)
                let p = along(tick, q)
                let head = exp(-pow((q - pen) / 0.1, 2))
                let i = row * per + m
                put(&out, i * 2 + 1, p.0, p.1 + (Double(row) - Double(rows - 1) / 2) * 0.11, 0, r * 1.05 * (1 + 0.35 * head), q <= pen ? 1 : 0.3 + 0.7 * head)
            }
        }
    }

    static func failed(_ t: Double, _ out: inout [Double]) {
        let reach = 0.36, rows = 2, per = ringCount / 2 / rows
        let lit = (t - 0.1) / 0.26
        let s = t - 0.3
        let shake = s > 0 && s < 0.5 ? 0.06 * exp(-s / 0.09) * sin(s * 52) : 0
        ring(t, &out, 0.4)
        var i = 0
        for stroke in 0..<2 {
            for row in 0..<rows {
                for m in 0..<per {
                    let q = (Double(m) + 0.5) / Double(per)
                    let u = (q - 0.5) * 2 * reach
                    let across = (Double(row) - Double(rows - 1) / 2) * 0.064
                    let k = min(1, max(0, (lit - abs(q - 0.5) * 2) * 4 + 0.5))
                    put(&out, i * 2 + 1, u + (stroke == 1 ? across : -across) + shake, (stroke == 1 ? -u : u) + across, 0, r * 1.05, 0.3 + 0.7 * k)
                    i += 1
                }
            }
        }
    }

    static func asking(_ t: Double, _ out: inout [Double]) {
        let breath = 0.5 - 0.5 * cos((t * tau) / 2.6)
        let lit = 0.7 + 0.3 * breath, swell = 1 + 0.07 * breath
        ring(t, &out, 0.26 + 0.16 * breath)
        var i = 0
        for row in 0..<12 {
            for col in 0..<3 {
                put(&out, i * 2 + 1, Double(col - 1) * (0.1 - 0.045 * (Double(row) / 11)), 0.47 - Double(row) * 0.05, 0, r * 1.05 * swell, lit)
                i += 1
            }
        }
        for m in 0..<12 {
            let rad = m < 4 ? 0.045 : 0.105
            let a = m < 4 ? (Double(m) / 4) * tau + Double.pi / 4 : (Double(m - 4) / 8) * tau
            put(&out, i * 2 + 1, cos(a) * rad, -0.37 + sin(a) * rad, 0, r * 1.05 * swell, lit)
            i += 1
        }
    }

    static func frame(_ state: State, _ t: Double, _ out: inout [Double], level: Double = -1) {
        switch state {
        case .thinking: thinking(t, &out)
        case .planning: planning(t, &out)
        case .searching: searching(t, &out)
        case .reading: reading(t, &out)
        case .working: working(t, &out)
        case .writing: writing(t, &out)
        case .saving: saving(t, &out)
        case .listening: listening(t, &out, level)
        case .waiting: waiting(t, &out)
        case .done: done(t, &out)
        case .failed: failed(t, &out)
        case .asking: asking(t, &out)
        }
    }
}

/// The orb on screen: its dots drawn each display frame in one ink, or the H Iris paint laid along
/// the rising diagonal (five bands, like Cilo's paints). A dot never fades under 12 % of its ink.
/// Under the pointer, the dots turn towards violet and lean to it, the closest ones the most.
final class ThinkingOrbView: NSView {
    typealias State = ThinkingOrbMath.State
    enum Ink { case iris, steel, red, paper }

    var state: State = .waiting {
        didSet {
            guard state != oldValue else { return }
            from = cur
            mix = 0
            if state == .done || state == .failed || state == .asking { t = 0 }
        }
    }
    var ink: Ink = .steel { didSet { needsDisplay = true } }
    /// The voice while listening, 0…1; below 0 the orb keeps a voice of its own.
    var level: Double = -1

    private var t: Double = ThinkingOrbMath.rest[.waiting] ?? 1.9
    private var cur = [Double](repeating: 0, count: ThinkingOrbMath.count * 4)
    private var from = [Double](repeating: 0, count: ThinkingOrbMath.count * 4)
    private var mix: Double = 1
    private var last: CFTimeInterval = 0
    private var link: CADisplayLink?
    /// How much the dots feel the pointer, 0…1, and where they feel it (the orb is a circle of radius 1).
    private var touch: Double = 0
    private var pointer = CGPoint.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .clear
        ThinkingOrbMath.frame(state, t, &cur)
        from = cur
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = last > 0 ? min(0.05, now - last) : 0
        last = now
        let touched = feel(dt)
        // A tick or a cross that has landed holds still.
        if let lands = ThinkingOrbMath.settles[state], mix >= 1, t > lands {
            if touched { needsDisplay = true }
            return
        }
        t += dt
        var next = cur
        ThinkingOrbMath.frame(state, t, &next, level: level)
        if mix < 1 {
            mix = min(1, mix + dt / 0.3)
            let e = ThinkingOrbMath.ease(mix)
            for i in 0..<next.count { next[i] = from[i] + (next[i] - from[i]) * e }
        }
        cur = next
        needsDisplay = true
    }

    /// The dots follow the pointer with a little delay, and let go of it slowly. True while they feel it.
    /// The panel gets no mouse events most of the time: compare positions instead.
    private func feel(_ dt: Double) -> Bool {
        let before = touch
        var over = false
        if let window, bounds.width > 0 {
            let p = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            let unit = min(bounds.width, bounds.height) / 2
            let at = CGPoint(x: (p.x - bounds.midX) / unit, y: (p.y - bounds.midY) / unit)
            over = hypot(at.x, at.y) < Self.reach
            if over {
                let follow = touch == 0 ? 1 : 1 - exp(-dt / 0.06)
                pointer.x += (at.x - pointer.x) * follow
                pointer.y += (at.y - pointer.y) * follow
            }
        }
        touch += ((over ? 1 : 0) - touch) * (1 - exp(-dt / (over ? 0.1 : 0.2)))
        if !over, touch < 0.005 { touch = 0 }
        return touch > 0 || before > 0
    }
    /// The capsule's edge, a little outside the dots.
    private static let reach = StatusOrb.height / StatusOrb.orbSize

    private static let iris: [NSColor] = [H.hex(0x7C3AED), H.hex(0xA57AF0), H.hex(0xD9C6F7)]

    private func color(x: Double, y: Double) -> NSColor {
        switch ink {
        case .steel: return H.hex(0xB8B8BF)
        case .red: return NSColor(red: 0.98, green: 0.47, blue: 0.47, alpha: 1)
        case .paper: return H.paper
        case .iris:
            let bands = 5
            let band = max(0, min(bands - 1, Int(floor(((x + y) * 0.55 + 0.5) * Double(bands)))))
            let p = Self.iris
            if band % 2 == 0 { return p[band / 2] }
            return p[(band - 1) / 2].blended(withFraction: 0.5, of: p[(band + 1) / 2]) ?? p[0]
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let unit = side / 2
        let gain = pow(64 / Double(side), 0.3)
        let cx = bounds.midX, cy = bounds.midY
        let pull: Double = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.42 * touch
        for o in stride(from: 0, to: cur.count, by: 4) {
            let dx = Double(pointer.x) - cur[o], dy = Double(pointer.y) - cur[o + 1]
            let close: Double = touch > 0 ? exp(-(dx * dx + dy * dy) / 0.5) : 0
            let rad = CGFloat(cur[o + 2] * gain * (1 + 0.25 * touch * close)) * unit
            let x = cx + CGFloat(cur[o] + dx * pull * close) * unit, y = cy + CGFloat(cur[o + 1] + dy * pull * close) * unit
            let light = min(1, cur[o + 3] + touch * (0.1 + 0.35 * close))
            let stepped = min(19, floor(light * 20))
            let alpha = (12 + 88 * stepped / 19) / 100
            var ink = color(x: cur[o], y: cur[o + 1])
            // Red keeps saying that something failed.
            if touch > 0, self.ink != .red { ink = ink.blended(withFraction: touch * (0.35 + 0.5 * close), of: H.iris300) ?? ink }
            ctx.setFillColor(ink.withAlphaComponent(CGFloat(alpha)).cgColor)
            ctx.fillEllipse(in: CGRect(x: x - rad, y: y - rad, width: 2 * rad, height: 2 * rad))
        }
    }
}
