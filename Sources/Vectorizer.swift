// mFONTS — encre d'une case → contours lisses (CGPath). Écrit maison (pas de Potrace : licence GPL).
// Courbes de niveau (marching squares, interpolées) → simplification → courbes de Bézier (Catmull-Rom).
import Foundation
import CoreGraphics

enum Vectorizer {
    /// Contours de l'encre, en pixels de la case (y vers le bas).
    static func loops(_ c: InkCell, iso: Float = 0.5) -> [[CGPoint]] {
        let w = c.w, h = c.h
        @inline(__always) func v(_ i: Int, _ j: Int) -> Float { (i < 0 || j < 0 || i >= w || j >= h) ? 0 : c.ink[j * w + i] }
        // Clés d'arête : horizontale (i,j)-(i+1,j) ou verticale (i,j)-(i,j+1), décalées pour les indices -1.
        @inline(__always) func hk(_ i: Int, _ j: Int) -> Int { ((j + 1) * (w + 2) + (i + 1)) * 2 }
        @inline(__always) func vk(_ i: Int, _ j: Int) -> Int { ((j + 1) * (w + 2) + (i + 1)) * 2 + 1 }
        var pos: [Int: CGPoint] = [:], links: [Int: [Int]] = [:]
        func point(_ key: Int, _ i0: Int, _ j0: Int, _ i1: Int, _ j1: Int) {
            if pos[key] != nil { return }
            let a = v(i0, j0), b = v(i1, j1)
            let t = a == b ? 0.5 : Double((iso - a) / (b - a))
            pos[key] = CGPoint(x: Double(i0) + 0.5 + Double(i1 - i0) * t, y: Double(j0) + 0.5 + Double(j1 - j0) * t)
        }
        func link(_ a: Int, _ b: Int) { links[a, default: []].append(b); links[b, default: []].append(a) }
        for j in -1..<h {
            for i in -1..<w {
                let tl = v(i, j) > iso, tr = v(i + 1, j) > iso, br = v(i + 1, j + 1) > iso, bl = v(i, j + 1) > iso
                let idx = (tl ? 8 : 0) | (tr ? 4 : 0) | (br ? 2 : 0) | (bl ? 1 : 0)
                if idx == 0 || idx == 15 { continue }
                let T = hk(i, j), B = hk(i, j + 1), L = vk(i, j), R = vk(i + 1, j)
                func need(_ k: Int) {
                    if k == T { point(T, i, j, i + 1, j) } else if k == B { point(B, i, j + 1, i + 1, j + 1) }
                    else if k == L { point(L, i, j, i, j + 1) } else { point(R, i + 1, j, i + 1, j + 1) }
                }
                let center = (v(i, j) + v(i + 1, j) + v(i + 1, j + 1) + v(i, j + 1)) / 4 > iso
                var segs: [(Int, Int)] = []
                switch idx {
                case 1, 14: segs = [(L, B)]
                case 2, 13: segs = [(B, R)]
                case 3, 12: segs = [(L, R)]
                case 4, 11: segs = [(T, R)]
                case 6, 9: segs = [(T, B)]
                case 7, 8: segs = [(T, L)]
                case 5: segs = center ? [(T, L), (B, R)] : [(T, R), (L, B)]
                case 10: segs = center ? [(T, R), (L, B)] : [(T, L), (B, R)]
                default: break
                }
                for (a, b) in segs { need(a); need(b); link(a, b) }
            }
        }
        // Chaînage des segments en boucles fermées.
        var out: [[CGPoint]] = [], done = Set<Int>()
        for start in links.keys where !done.contains(start) {
            var loop: [CGPoint] = [], prev = -1, cur = start
            while !done.contains(cur) {
                done.insert(cur); loop.append(pos[cur]!)
                guard let next = links[cur]?.first(where: { $0 != prev && !done.contains($0) }) else { break }
                prev = cur; cur = next
            }
            if loop.count >= 4 { out.append(loop) }
        }
        return out
    }

    /// Douglas-Peucker sur une boucle fermée.
    static func simplify(_ p: [CGPoint], _ tol: Double) -> [CGPoint] {
        guard p.count > 8 else { return p }
        // Coupe la boucle en deux au point le plus éloigné du premier.
        let far = p.indices.max { hypot(p[$0].x - p[0].x, p[$0].y - p[0].y) < hypot(p[$1].x - p[0].x, p[$1].y - p[0].y) }!
        func dp(_ a: [CGPoint]) -> [CGPoint] {
            guard a.count > 2 else { return a }
            let s = a.first!, e = a.last!, dx = e.x - s.x, dy = e.y - s.y, len = max(1e-9, hypot(dx, dy))
            var md = 0.0, mi = 0
            for i in 1..<(a.count - 1) { let d = abs(dy * a[i].x - dx * a[i].y + e.x * s.y - e.y * s.x) / len; if d > md { md = d; mi = i } }
            if md <= tol { return [s, e] }
            return Array(dp(Array(a[0...mi])).dropLast()) + dp(Array(a[mi...]))
        }
        let first = dp(Array(p[0...far])), second = dp(Array(p[far...]) + [p[0]])
        return Array(first.dropLast()) + Array(second.dropLast())
    }

    static func area(_ p: [CGPoint]) -> Double {
        var a = 0.0
        for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }
        return a / 2
    }

    static func contains(_ poly: [CGPoint], _ pt: CGPoint) -> Bool {
        var inside = false, j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > pt.y) != (b.y > pt.y), pt.x < (b.x - a.x) * (pt.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Boucles en unités de police (y vers le haut) → CGPath lissé. Extérieurs horaires, trous antihoraires.
    static func path(_ loops: [[CGPoint]], minArea: Double) -> CGPath {
        let kept = loops.filter { abs(area($0)) >= minArea }
        let p = CGMutablePath()
        for (n, l) in kept.enumerated() {
            let depth = kept.indices.filter { $0 != n && contains(kept[$0], l[0]) }.count
            let wantClockwise = depth % 2 == 0          // y vers le haut : horaire = aire négative
            let pts = (area(l) < 0) == wantClockwise ? l : l.reversed()
            let m = pts.count
            p.move(to: pts[0])
            for i in 0..<m {
                let p0 = pts[(i - 1 + m) % m], p1 = pts[i], p2 = pts[(i + 1) % m], p3 = pts[(i + 2) % m]
                p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                           control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
            }
            p.closeSubpath()
        }
        return p
    }
}
