// mFONTS — moteur de liaisons : les lettres s'enchaînent d'un trait continu, tiré des traits d'attaque et de sortie de la personne.
// Même calcul que mPLUME (Liaison.kt, 25/12/2026) ; prototype, critères et mesures : mPLUME/dev/tools/liaisons, mPLUME/dev/docs/liaisons.md.
import Foundation
import CoreGraphics

/// Passe après l'harmonisation (les lettres se rejoignent à une hauteur commune, qui n'a de sens qu'à la même échelle) et ne lit
/// que les contours : lie aussi une police déjà faite, sans les tracés.
///
/// 1. Bouts de trait : là où le contour fait demi-tour sur une largeur de plume ; l'axe et l'épaisseur du trait sont suivis jusqu'à la lettre.
/// 2. Mesures communes : épaisseur, hauteur et pente du raccord bas (sorties de a, c, e, n…), hauteur du raccord haut (bras de o, v, w, b).
/// 3. Chaque lettre reçoit une sortie (basse ou haute) et deux attaques (après une sortie basse, après une haute) : le trait réel est
///    coupé au raccord ou prolongé jusqu'à lui ; s'il manque, il est créé. Le reste ne change pas.
/// 4. La fonction calt choisit la forme d'après les voisines ; début et fin de mot, lettre seule : le tracé de la personne est gardé.
enum Liaison {
    /// Mesures communes à la police (unités de police).
    struct Style: Sendable {
        var x: Double, w = 0.0, low = 0.0, angle = 0.0, high = 0.0
        var exits = 0.0, entries = 0.0
        /// Écriture liée : la plupart des lettres ont un trait de sortie, et une bonne part un trait d'attaque.
        var cursive: Bool { exits >= 0.6 && entries >= 0.4 }
    }
    struct Shape { let path: CGPath, advance: Int }
    /// Formes d'une minuscule. `medial` (reliée des deux côtés) prend la place du caractère : une appli sans calt relie encore les lettres.
    struct Forms { let medial: Shape, initial: Shape, final: Shape, medialHigh: Shape, finalHigh: Shape; let high: Bool }

    static let suffixes = [".isol", ".init", ".fina", ".medh", ".finh"]
    static let highAngle = -4.0
    typealias P = CGPoint

    /// Contour fermé, encre à droite du sens de parcours, repéré par l'abscisse curviligne.
    final class Poly {
        let p: [P], s: [Double], len: Double, area: Double, minY: Double
        init(_ pts: [P]) {
            var acc = [0.0]; acc.reserveCapacity(pts.count + 1)
            for i in pts.indices { let b = pts[(i + 1) % pts.count]; acc.append(acc[i] + hypot(b.x - pts[i].x, b.y - pts[i].y)) }
            p = pts; s = acc; len = acc[pts.count]; area = Vectorizer.area(pts); minY = pts.map { Double($0.y) }.min() ?? 0
        }
        func at(_ t0: Double) -> P {
            let t = mod(t0, len); var lo = 0, hi = p.count - 1
            while lo < hi { let m = (lo + hi + 1) / 2; if s[m] <= t { lo = m } else { hi = m - 1 } }
            let a = p[lo], b = p[(lo + 1) % p.count], f = (t - s[lo]) / max(1e-9, s[lo + 1] - s[lo])
            return P(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
    }

    /// Bout de trait libre, de l'extrémité (indice 0) vers la lettre : axe m, épaisseur w, bords a et b (abscisses), distance d.
    final class Tip {
        let poly: Poly, li: Int, end: P, s: Double
        var m: [P] = [], w: [Double] = [], a: [Double] = [], b: [Double] = [], d: [Double] = [], out = P.zero, pt = P.zero
        init(_ poly: Poly, _ li: Int, _ s: Double) { self.poly = poly; self.li = li; self.s = s; end = poly.at(s) }
        var n: Int { m.count - 1 }
        func dir(_ i: Int) -> P { let k = min(n, i + 2), j = max(0, i - 2); return norm(m[k].x - m[j].x, m[k].y - m[j].y) }
        func nearest(_ dist: Double) -> Int { m.indices.min { abs(d[$0] - dist) < abs(d[$1] - dist) }! }
        /// Point le plus bas du départ : certaines attaques plongent avant de monter.
        func dip(_ x: Double) -> Int { m.indices.filter { d[$0] <= 0.6 * x }.min { m[$0].y < m[$1].y } ?? 0 }
    }
    struct Node { let p: P, d: P, w: Double }
    /// Coupe du contour entre les abscisses a et b, remplacée par un trait ou par le flanc `mid`.
    struct Cut { let li: Int, a: Double, b: Double; var ribbon: [Node]? = nil; var mid: [P] = [] }
    struct Join { let x: Double; var cut: Cut? = nil; var add: [Node]? = nil }
    final class Letter {
        let c: String, cs: [Poly], body: [Poly], x0: Double, x1: Double, tips: [Tip]
        var entry: Tip?, up: Tip?, exit: Tip?
        init(c: String, cs: [Poly], body: [Poly], x0: Double, x1: Double, tips: [Tip]) { self.c = c; self.cs = cs; self.body = body; self.x0 = x0; self.x1 = x1; self.tips = tips }
    }

    @inline(__always) static func mod(_ a: Double, _ b: Double) -> Double { let r = a.truncatingRemainder(dividingBy: b); return r < 0 ? r + b : r }
    static func norm(_ x: Double, _ y: Double) -> P { let l = max(1e-9, hypot(x, y)); return P(x: x / l, y: y / l) }
    static func neg(_ v: P) -> P { P(x: -v.x, y: -v.y) }
    static func rad(_ a: Double) -> Double { a * .pi / 180 }
    static func deg(_ a: Double) -> P { P(x: cos(rad(a)), y: sin(rad(a))) }
    static func angle(_ v: P) -> Double { atan2(v.y, v.x) * 180 / .pi }
    static func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
    static func clamp(_ v: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, v)) }
    static func base(_ c: String) -> String { c.decomposedStringWithCanonicalMapping.unicodeScalars.first.map { String($0) } ?? c }

    /// Intervalles d'encre [début, fin] sur une ligne horizontale (enroulement non nul).
    static func runs(_ cs: [Poly], _ y: Double) -> [(Double, Double)] {
        var ev: [(Double, Int)] = []
        for c in cs {
            for i in c.p.indices {
                let a = c.p[i], b = c.p[i + 1 == c.p.count ? 0 : i + 1]
                if (a.y <= y) != (b.y <= y) { ev.append((a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x), b.y > a.y ? 1 : -1)) }
            }
        }
        ev.sort { $0 < $1 }
        var out: [(Double, Double)] = [], n = 0, from = 0.0
        for (x, s) in ev { if n == 0 { from = x }; n += s; if n == 0 { out.append((from, x)) } }
        return out
    }

    // MARK: bouts de trait

    private static func tips(_ c: Poly, _ li: Int, _ w: Double) -> [Tip] {
        guard c.len >= 5 * w else { return [] }
        let st = w * 0.1, n = Int(c.len / st), r = 1.15 * w, q = 0.45 * w
        var hit = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let s = Double(i) * st, a = c.at(s - r), b = c.at(s + r), a0 = c.at(s - r - q), b0 = c.at(s + r + q)
            let da = norm(a.x - a0.x, a.y - a0.y), db = norm(b0.x - b.x, b0.y - b.y), ch = hypot(b.x - a.x, b.y - a.y)
            if da.x * db.x + da.y * db.y > -0.72 || ch <= 0.4 * w || ch >= 1.5 * w { continue }
            if da.x * (b.y - a.y) - da.y * (b.x - a.x) >= 0 { continue }          // l'encre est à droite
            let o = norm(da.x - db.x, da.y - db.y), p = c.at(s)
            hit[i] = (p.x - (a.x + b.x) / 2) * o.x + (p.y - (a.y + b.y) / 2) * o.y
        }
        let start = hit.firstIndex { $0 == nil } ?? 0
        var out: [Tip] = [], grp: [Int] = []
        for k in 0...n {
            let i = (start + k) % n
            if hit[i] != nil { grp.append(i); continue }
            if let best = grp.max(by: { hit[$0]! < hit[$1]! }) { if let t = trace(c, li, Double(best) * st, w) { out.append(t) }; grp = [] }
        }
        return out
    }

    /// Bouts cherchés à trois échelles : un bout effilé ou écrasé échappe à une seule.
    private static func allTips(_ c: Poly, _ li: Int, _ w: Double) -> [Tip] {
        var out: [Tip] = []
        for k in [1, 1.15, 0.87] {
            for t in tips(c, li, w * k) {
                if let near = out.firstIndex(where: { min(mod(t.s - $0.s, c.len), mod($0.s - t.s, c.len)) <= 1.5 * w }) {
                    if t.d.last! > 1.5 * out[near].d.last! + w { out[near] = t }      // le même bout, mieux suivi
                } else { out.append(t) }
            }
        }
        return out
    }

    /// Suit le trait depuis son bout : les deux bords avancent ensemble, au plus près l'un de l'autre, jusqu'à ce que le trait s'élargisse.
    private static func trace(_ c: Poly, _ li: Int, _ s: Double, _ w: Double) -> Tip? {
        let t = Tip(c, li, s), st = w * 0.1
        var sa = s - 0.8 * w, sb = s + 0.8 * w, d = 0.0, w0 = w
        while c.len - (sb - sa) > 2 * w && d < 12 * w {
            let a = c.at(sa), b = c.at(sb), ch = hypot(b.x - a.x, b.y - a.y), m = P(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            if t.w.count > 6 { w0 = max(w, median(Array(t.w.prefix(20)))) }
            if ch > 1.4 * w0 { break }
            if let l = t.m.last { d += hypot(m.x - l.x, m.y - l.y) }
            t.m.append(m); t.w.append(ch); t.a.append(sa); t.b.append(sb); t.d.append(d)
            var best = Double.infinity, step = (1.0, 1.0)
            for (da, db) in [(1.0, 1.0), (1.5, 0.5), (0.5, 1.5), (2.0, 0.0), (0.0, 2.0)] {
                let p = c.at(sa - da * st), q = c.at(sb + db * st), cost = hypot(p.x - q.x, p.y - q.y) + 0.15 * st * abs(da - db)
                if cost < best { best = cost; step = (da, db) }
            }
            sa -= step.0 * st; sb += step.1 * st
        }
        guard !t.w.isEmpty else { return nil }
        w0 = max(w, median(Array(t.w.prefix(20))))
        while t.w.count > 1 && t.w.last! > 1.25 * w0 { t.m.removeLast(); t.w.removeLast(); t.a.removeLast(); t.b.removeLast(); t.d.removeLast() }
        guard t.d.last! >= 0.3 * w else { return nil }
        let k = min(t.n, 5)
        t.out = norm(t.m[0].x - t.m[k].x, t.m[0].y - t.m[k].y)
        t.pt = P(x: t.end.x - t.out.x * t.w[0] / 2, y: t.end.y - t.out.y * t.w[0] / 2)
        return t
    }

    // MARK: lecture d'une lettre

    private static func analyse(_ cs: [Poly], _ x: Double, _ w: Double, _ c: String) -> Letter? {
        let idx = cs.indices.filter { cs[$0].minY < 0.95 * x }, body = idx.map { cs[$0] }
        let band = (0..<24).flatMap { runs(body, x * (-0.1 + 1.12 * Double($0) / 23)) }
        guard let x0 = band.map(\.0).min(), let x1 = band.map(\.1).max() else { return nil }
        let ts = idx.filter { cs[$0].area < 0 }.flatMap { allTips(cs[$0], $0, w) }
        let g = Letter(c: c, cs: cs, body: body, x0: x0, x1: x1, tips: ts)
        func attack(_ t: Tip) -> Bool {
            if t.pt.y <= -0.3 * x || t.pt.y >= 1.1 * x { return false }
            let q = t.m[t.nearest(0.35 * x)], c0 = norm(t.pt.x - q.x, t.pt.y - q.y)        // direction d'ensemble du départ, sans son petit crochet
            if t.pt.y < 0.3 * x && c0.x < -0.55 && c0.y > -0.85 && c0.y < 0.5 && t.pt.x < x0 + 0.15 * x { return true }
            if t.out.y < -0.6 && t.pt.y > 0.25 * x { return t.pt.x < x0 + 0.15 * x }      // crochet de m, n, v… : le bout pointe vers le bas
            return t.out.x < -0.2 && t.out.y > -0.85 && t.out.y < 0.45 && t.pt.x < x0 + 0.45 * x
        }
        // Rien à gauche du trait : la barre d'un e qui dépasse un peu de la panse n'est pas une attaque.
        func outside(_ t: Tip) -> Bool {
            !t.m.indices.contains { i in
                t.d[i] > 0.08 * x && t.d[i] < 0.35 * x && runs(body, t.m[i].y).contains { $0.1 < min(t.pt.x, t.m[i].x) - 0.3 * w }
            }
        }
        g.entry = ts.filter { attack($0) && outside($0) }.min { $0.pt.x + 0.4 * $0.pt.y < $1.pt.x + 0.4 * $1.pt.y }
        if g.entry == nil { g.up = ts.filter { $0.out.y > 0.75 && $0.pt.y > 0.65 * x && $0.pt.y < 1.2 * x && $0.pt.x < x0 + 0.35 * x }.min { $0.pt.x < $1.pt.x } }
        g.exit = ts.filter { t in
            if t === g.entry || t.pt.y <= -0.55 * x || t.pt.y >= 1.12 * x || t.pt.x < x1 - 0.25 * x { return false }
            if t.pt.y > 0.6 * x && t.out.y < -0.1 { return false }                         // retombée du haut d'un c ou d'un s
            return t.out.x > 0.35 && t.out.y > -0.4 || t.out.y > 0.6 && t.pt.y < 0.65 * x
        }.min { $0.pt.y - 0.3 * $0.pt.x < $1.pt.y - 0.3 * $1.pt.x }
        return g
    }

    /// Mesures de l'écriture d'après les minuscules sans accent (« a » à « z ») ; nil s'il n'y en a pas assez.
    static func style(_ letters: [String: CGPath]) -> Style? {
        measure(letters.filter { $0.key.count == 1 && ("a"..."z").contains($0.key) }.mapValues(polys).filter { !$0.value.isEmpty })
    }

    private static func measure(_ letters: [String: [Poly]]) -> Style? {
        func pick(_ set: String) -> [[Poly]] { letters.filter { set.contains($0.key) }.map(\.value) }
        let tops: [Double] = pick("acemnorsuvxz").map { cs in cs.flatMap { c in c.p.map { Double($0.y) } }.max() ?? 0 }, ref = pick("acdehilmnorstuv")
        guard tops.count >= 6, ref.count >= 6 else { return nil }
        var s = Style(x: median(tops)); let x = s.x
        guard x >= 50 else { return nil }
        s.w = median(ref.map { cs in 2 * abs(cs.reduce(0) { $0 + $1.area }) / cs.reduce(0) { $0 + $1.len } })
        guard s.w >= 2 else { return nil }
        let an = letters.sorted { $0.key < $1.key }.compactMap { c, cs in analyse(cs, x, s.w, c).map { (c, $0) } }
        let ws = an.flatMap { $0.1.tips.flatMap { $0.w.prefix(12) } }
        guard !ws.isEmpty else { return nil }
        s.w = median(ws)
        var low: [Double] = [], high: [Double] = [], sl: [Double] = [], reach: [Double] = [], free: [Double] = [], exits = 0, entries = 0
        for (c, g) in an {
            if let t = g.entry, t.d.last! > 0.12 * x { entries += 1; if t.pt.y < 0.2 * x { reach.append(t.m.map { Double($0.y) }.max()! / x) } }
            guard let t = g.exit, t.d.last! >= 0.12 * x else { continue }
            exits += 1
            if "acdehiklmntux".contains(c) { low.append(t.pt.y / x); free.append(t.m.map { Double($0.y) }.min()! / x); sl.append(angle(t.out)) }
            if "ovw".contains(c) { high.append(t.pt.y / x) }
        }
        s.exits = Double(exits) / Double(an.count); s.entries = Double(entries) / Double(an.count)
        // Raccord bas : là où presque toutes les attaques et toutes les sorties sont encore détachées de leur lettre.
        free.sort(); reach.sort()
        let lo = free.isEmpty ? 0.12 : free[min(free.count - 1, Int(Double(free.count) * 0.9))], hi = reach.isEmpty ? 0.3 : reach[reach.count / 10]
        s.low = clamp((lo + hi) / 2, 0.14, 0.24) * x
        s.angle = clamp((sl.isEmpty ? 38 : median(sl)) - 6, 26, 40)
        s.high = clamp((high.isEmpty ? 0.9 : median(high)) - 0.24, 0.62, 0.72) * x
        return s
    }

    // MARK: traits

    /// Courbe de p0 (direction d0) à p1 (direction d1), avec ses épaisseurs.
    private static func ribbon(_ p0: P, _ d0: P, _ w0: Double, _ p1: P, _ d1: P, _ w1: Double) -> [Node] {
        let l = hypot(p1.x - p0.x, p1.y - p0.y), h = 0.38 * l, n = max(6, Int(l / 9))
        let c0 = P(x: p0.x + d0.x * h, y: p0.y + d0.y * h), c1 = P(x: p1.x - d1.x * h, y: p1.y - d1.y * h)
        return (0...n).map { i in
            let t = Double(i) / Double(n), u = 1 - t
            func at(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d }
            func der(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { 3 * u * u * (b - a) + 6 * u * t * (c - b) + 3 * t * t * (d - c) }
            return Node(p: P(x: at(p0.x, c0.x, c1.x, p1.x), y: at(p0.y, c0.y, c1.y, p1.y)),
                        d: norm(der(p0.x, c0.x, c1.x, p1.x), der(p0.y, c0.y, c1.y, p1.y)), w: w0 + (w1 - w0) * t * t * (3 - 2 * t))
        }
    }
    private static func cap(_ p: P, _ d: P, _ w: Double) -> [P] {
        let a0 = atan2(d.x, -d.y)
        return (1...7).map { P(x: p.x + cos(a0 - .pi * Double($0) / 8) * w / 2, y: p.y + sin(a0 - .pi * Double($0) / 8) * w / 2) }
    }
    private static func left(_ r: [Node]) -> [P] { r.map { P(x: $0.p.x - $0.d.y * $0.w / 2, y: $0.p.y + $0.d.x * $0.w / 2) } }
    private static func right(_ r: [Node]) -> [P] { r.map { P(x: $0.p.x + $0.d.y * $0.w / 2, y: $0.p.y - $0.d.x * $0.w / 2) } }
    /// Trait fermé, arrondi aux deux bouts, encre à droite.
    private static func stroke(_ r: [Node]) -> [P] {
        let e = r[r.count - 1], s = r[0]
        return left(r) + cap(e.p, e.d, e.w) + right(r).reversed() + cap(s.p, neg(s.d), s.w)
    }

    // MARK: raccords

    /// Sortie haute (o, v, w, b…) : le trait ne redescend pas jusqu'au raccord bas, ou finit près de la hauteur d'x.
    private static func isHigh(_ g: Letter, _ s: Style) -> Bool {
        guard let t = g.exit else { return ["o", "v", "w", "ø"].contains(g.c) }
        let end = t.m[t.dip(s.x)].y
        return end > s.low + 0.22 * s.x || t.pt.y > 0.75 * s.x || climbs(t, s)
    }

    /// Le trait, suivi depuis son bout, remonte sans être vraiment descendu : c'est le bras d'un b, pas une sortie basse.
    private static func climbs(_ t: Tip, _ s: Style) -> Bool {
        if let hit = t.m.firstIndex(where: { $0.y <= s.low }), hit > 4 {
            // Le bras part à plat puis plonge dans la panse : une vraie sortie tourne dans l'autre sens.
            let a = t.dir(2), b = t.dir(hit)
            if atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y) > rad(38) && t.pt.y > s.low + 0.15 * s.x { return true }
        }
        var m = Double(t.pt.y)
        for p in t.m {
            if p.y < s.low + 0.10 * s.x || p.y < t.pt.y - 0.12 * s.x { return false }
            m = min(m, p.y)
            if p.y > m + 0.06 * s.x { return true }
        }
        return false
    }

    private static func exitJoin(_ g: Letter, _ s: Style, _ high: Bool) -> Join? {
        let x = s.x, w = s.w, low = s.low
        if let t = g.exit {
            let rest = rightOf(g, t, s), n = t.n
            if !high {
                let to = deg(s.angle), hit = t.m.firstIndex { $0.y <= low }, j = t.m.indices.min { t.m[$0].y < t.m[$1].y }!
                if hit == nil && t.pt.y > low && t.d[n] - t.d[j] > 0.12 * x {      // creux au-dessus du raccord (n) : on l'abaisse jusqu'à lui
                    let i = t.nearest(t.d[j] + 0.12 * x), p = t.m[i], jx = max(t.m[j].x + 0.22 * x, rest + 0.18 * x, p.x + 0.12 * x)
                    return Join(x: jx, cut: Cut(li: t.li, a: t.a[i], b: t.b[i], ribbon: ribbon(p, neg(t.dir(i)), t.w[i], P(x: jx, y: low), to, w)))
                }
                if hit == nil && t.pt.y > low {                                    // le bout libre commence au-dessus du raccord : trait neuf, parti de la lettre
                    let d = t.dir(n), e = t.m[n], q = P(x: e.x + d.x * 1.3 * w, y: e.y + d.y * 1.3 * w), jx = max(rest + 0.18 * x, q.x + 0.25 * x, e.x + 0.10 * x)
                    return Join(x: jx, cut: Cut(li: t.li, a: t.a[n], b: t.b[n]), add: ribbon(q, norm(-d.x, clamp(-d.y, -0.35, 0.1)), w, P(x: jx, y: low), to, w))
                }
                let i0 = hit ?? n, i = t.nearest(t.d[i0] + (i0 > 0 ? 0.14 * x : 0.10 * x)), p = t.m[i], d = neg(t.dir(i))
                let x0 = i0 > 0 ? Double(t.m[i0].x) : p.x + max(0.05 * x, (low - p.y) / tan(rad(clamp((angle(d) + s.angle) / 2, 16, 60))))
                let jx = max(x0, rest + 0.18 * x, p.x + 0.12 * x)
                if p.y < 0 && jx - p.x > x { g.exit = nil; return exitJoin(g, s, false) }     // bas d'un jambage, trop loin du raccord : trait neuf depuis la lettre
                return Join(x: jx, cut: Cut(li: t.li, a: t.a[i], b: t.b[i], ribbon: ribbon(p, d, t.w[i], P(x: jx, y: low), to, w)))
            }
            var k = 0; let d0 = t.dir(2)                                           // racine : le début du bras, avant qu'il ne tourne dans la lettre
            for q in t.m.indices { let d = t.dir(q); if t.d[q] > 0.45 * x || (q > 2 && d.x * d0.x + d.y * d0.y < 0.8) { break }; k = q }
            let i = t.nearest(max(0, t.d[k] - 0.05 * x)), p = t.m[i], jx = max(min(t.pt.x, rest + 0.4 * x), rest + 0.18 * x, p.x + 0.2 * x)
            return Join(x: jx, cut: Cut(li: t.li, a: t.a[i], b: t.b[i], ribbon: ribbon(p, neg(t.dir(i)), t.w[i], P(x: jx, y: s.high), deg(highAngle), w)))
        }
        if high {                                                                  // o, v, w sans bras : on le crée au bord droit
            guard let r = runs(g.body, 0.84 * x).last ?? runs(g.body, 0.7 * x).last else { return nil }
            let p = P(x: r.1 - 0.6 * w, y: 0.84 * x), jx = max(g.x1, p.x) + 0.16 * x
            return Join(x: jx, add: ribbon(p, deg(0), w, P(x: jx, y: s.high), deg(highAngle), w))
        }
        // Pas de trait de sortie : on le crée depuis le bas de la lettre, côté droit.
        guard let y = (0..<12).map({ 0.55 * w + 0.04 * x * Double($0) }).first(where: { v in runs(g.body, v).last.map { $0.1 > g.x1 - 0.35 * x } ?? false }),
              let r = runs(g.body, y).last else { return nil }
        let p = P(x: max(r.1 - w * 0.6, (r.0 + r.1) / 2), y: y)
        let xr = (0..<12).flatMap { runs(g.body, x * 0.6 * Double($0) / 11) }.map(\.1).reduce(r.1, max), jx = xr + 0.10 * x
        return Join(x: jx, add: ribbon(p, deg(4), w, P(x: jx, y: low), deg(s.angle), w))
    }

    private static func onAxis(_ t: Tip, _ r: (Double, Double), _ y: Double, _ x: Double) -> Bool {
        t.m.contains { abs($0.y - y) < 0.06 * x && $0.x >= r.0 - 2 && $0.x <= r.1 + 2 }
    }
    /// Bord droit de la lettre sans son trait de sortie, au-dessus du raccord bas.
    private static func rightOf(_ g: Letter, _ t: Tip, _ s: Style) -> Double {
        let x = s.x; var best = -1e9
        for k in 0..<16 {
            let y = s.low + 0.12 * x + (0.88 * x - s.low) * Double(k) / 15
            for r in runs(g.body, y) where r.1 > best && !onAxis(t, r, y, x) { best = r.1 }
        }
        return best
    }
    /// Bord gauche de la lettre sans son trait d'attaque.
    private static func leftOf(_ g: Letter, _ t: Tip, _ s: Style) -> Double {
        let x = s.x; var best = 1e9
        for k in 0..<20 {
            let y = x * (0.02 + 0.98 * Double(k) / 19)
            for r in runs(g.body, y) where r.0 < best && !onAxis(t, r, y, x) { best = r.0 }
        }
        return best
    }

    /// Creux du contour (l'attaque quitte la lettre) près de l'abscisse u0, dans le sens donné ; nil si le contour file droit.
    private static func notch(_ c: Poly, _ u0: Double, _ sign: Double, _ w: Double) -> Double? {
        var best: Double?, bt = rad(32)
        for k in -6...30 {
            let u = u0 + sign * Double(k) * 0.1 * w, p = c.at(u), a0 = c.at(u - 0.5 * w), b0 = c.at(u + 0.5 * w)
            let a = norm(p.x - a0.x, p.y - a0.y), b = norm(b0.x - p.x, b0.y - p.y), turn = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)   // à gauche = creux
            if turn > bt { bt = turn; best = u } else if best != nil && turn < bt - 0.35 { break }
        }
        return best
    }

    /// Flanc gauche de la lettre (hauteur, intervalle d'encre), à la hauteur la plus proche de y0 entre lo et hi (en hauteur d'x).
    private static func flank(_ g: Letter, _ s: Style, _ y0: Double, _ lo: Double, _ hi: Double) -> (Double, (Double, Double)) {
        let fl = (0...Int(((hi - lo) / 0.04).rounded())).map { s.x * (lo + 0.04 * Double($0)) }.sorted { abs($0 - y0) < abs($1 - y0) }
            .compactMap { v in runs(g.body, v).first.map { (v, $0) } }
        return fl.first { $0.1.0 < g.x0 + 0.3 * s.x } ?? fl.min { $0.1.0 < $1.1.0 } ?? (y0, (g.x0, g.x0 + s.w))
    }

    /// À appeler pour l'attaque basse d'abord : une « attaque » prise au milieu de la lettre est alors écartée, et l'on s'appuie sur le flanc.
    private static func entryJoin(_ g: Letter, _ s: Style, _ high: Bool) -> Join {
        let j = entryRaw(g, s, high)
        guard !high, j.cut != nil, let t = g.entry, j.x > leftOf(g, t, s) + 0.25 * s.x else { return j }
        g.entry = nil
        return entryRaw(g, s, false)
    }

    private static func entryRaw(_ g: Letter, _ s: Style, _ high: Bool) -> Join {
        let x = s.x, w = s.w, y = high ? s.high : s.low, to = deg(high ? highAngle : s.angle)
        if let t = g.entry {
            if high, let j = stemJoin(g, s, t) { return j }
            let i: Int, jx: Double, dip = t.dip(x)
            if !high {
                let below = min(t.pt.y, t.m[dip].y) < s.low
                if below, let i0 = (dip...t.n).first(where: { t.m[$0].y >= s.low }) {      // attaque venue de la base : coupée à la hauteur du raccord
                    i = t.nearest(t.d[i0] + 0.16 * x); jx = min(t.m[i0].x, t.m[i].x - 0.08 * x)
                } else if below {                                                          // l'attaque entre dans la lettre avant le raccord (e) : trait neuf jusque dans la lettre
                    let e = t.m[t.n], d = t.dir(t.n), q = P(x: e.x + d.x * 0.8 * w, y: max(e.y + d.y * 0.8 * w, s.low + 0.05 * x)), v = min(e.x - 0.10 * x, q.x - 0.24 * x)
                    return Join(x: v, cut: Cut(li: t.li, a: t.a[t.n], b: t.b[t.n]), add: ribbon(P(x: v, y: y), to, w, q, deg(28), 0.8 * w))
                } else {
                    i = t.nearest(0.08 * x)
                    let p = t.m[i], a = clamp((angle(t.dir(i)) + s.angle) / 2, clamp(30 + 45 * (p.y - s.low) / x, 30, 64), 66)
                    jx = p.x - max(0.10 * x, (p.y - s.low) / tan(rad(a)))
                }
            } else {
                let lo = t.pt.y < 0.3 * x ? dip : 0
                var k = lo, top = t.m[lo].y                                                // première montée, petites hésitations comprises
                for q in lo...t.n { let v = t.m[q].y; if v > 0.78 * x || v < top - 0.05 * x { break }; if v >= top { top = v; k = q } }
                while k > lo && t.dir(k).y <= 0.2 { k -= 1 }
                i = k == lo || t.m[k].y - t.m[lo].y < 0.08 * x ? t.nearest(t.d[lo] + 0.08 * x) : k
                jx = t.m[i].x - max(0.24 * x, 0.8 * (s.high - t.m[i].y))
            }
            return Join(x: jx, cut: Cut(li: t.li, a: t.a[i], b: t.b[i], ribbon: ribbon(t.m[i], neg(t.dir(i)), t.w[i], P(x: jx, y: y), neg(to), w)))
        }
        if let t = g.up {                                                                  // la lettre commence par un jambage : on monte jusqu'à son sommet
            let p = t.m[t.nearest(0.12 * x)], jx = p.x - max(0.24 * x, (p.y - y) / tan(rad((s.angle + 68) / 2)))
            return Join(x: jx, add: ribbon(P(x: jx, y: y), to, w, p, deg(high ? 40 : 68), w))
        }
        if !high && g.c == "x" {                                                           // x : le trait monte jusqu'au crochet du haut
            let (yp, r) = flank(g, s, 0.86 * x, 0.7, 0.98), p = P(x: r.0 + min(0.5 * w, (r.1 - r.0) / 2), y: yp), jx = p.x - (yp - s.low) / tan(rad(62))
            return Join(x: jx, add: ribbon(P(x: jx, y: y), to, w, p, deg(40), w))
        }
        if !high {                                                                         // panse : le trait monte s'appuyer sur son flanc
            let (yp, r) = flank(g, s, 0.45 * x, 0.24, 0.8), p = P(x: r.0 + min(0.5 * w, (r.1 - r.0) / 2), y: yp)
            let jx = p.x - max(0.14 * x, (yp - s.low) / tan(rad((s.angle + 62) / 2)))
            return Join(x: jx, add: ribbon(P(x: jx, y: y), to, w, p, deg(62), w))
        }
        let (yp, r) = flank(g, s, s.high, 0.06, 0.94), p = P(x: r.0 + min(0.55 * w, (r.1 - r.0) / 2), y: yp), jx = min(r.0 - 0.02 * x, g.x0 + 0.06 * x)
        return Join(x: jx, add: ribbon(P(x: jx, y: y), to, w, p, deg(12), w))
    }

    /// Après une sortie haute, i, u, j, p, t… : l'attaque depuis la base disparaît, le bras rejoint directement le haut du jambage.
    private static func stemJoin(_ g: Letter, _ s: Style, _ t: Tip) -> Join? {
        let x = s.x, w = s.w, n = t.n, c = t.poly
        guard t.pt.y <= 0.3 * x, t.m.map(\.y).max()! <= 0.80 * x, let r = runs(g.body, 0.82 * x).first, r.1 - r.0 <= 2.6 * w,
              let a = notch(c, t.a[n], -1, w) else { return nil }                          // a : dessous de l'attaque, contre le jambage ; b : dessus
        var b = notch(c, t.b[n], 1, w) ?? -1
        if b < 0 { b = t.b[n]; while c.at(b).y < 0.72 * x && b - t.b[n] < 8 * w { b += 0.1 * w } }     // pas de creux au-dessus : on remonte le flanc
        let pa = c.at(a), pb = c.at(b)
        guard pb.y >= pa.y, abs(pa.x - pb.x) <= 0.4 * x else { return nil }
        // Flanc gauche du jambage, caché par l'attaque : flanc droit moins l'épaisseur.
        func rightAt(_ y: Double, _ from: Double) -> Double { runs(g.body, y).first { $0.1 > from }?.1 ?? from + w }
        let wa = clamp(rightAt(pa.y, pa.x + 0.1 * w) - pa.x, 0.6 * w, 1.6 * w), wb = clamp(rightAt(pb.y, pb.x + 0.1 * w) - pb.x, 0.6 * w, 1.6 * w)
        let side = (1...5).map { k -> P in
            let f = Double(k) / 6, y = pa.y + (pb.y - pa.y) * f, v = pa.x + (pb.x - pa.x) * f
            return P(x: v - (v - clamp(rightAt(y, v) - wa - (wb - wa) * f, v - 0.9 * w, v)) * min(1, 3 * f, 3 - 3 * f), y: y)
        }
        let p = P(x: r.0 + 0.55 * w, y: 0.82 * x), jx = p.x - 0.36 * x
        return Join(x: jx, cut: Cut(li: t.li, a: a, b: b, mid: side), add: ribbon(P(x: jx, y: s.high), deg(highAngle), w, p, deg(42), w))
    }

    /// Contours de la lettre avec ses raccords : hors des coupes, les sommets d'origine sont gardés.
    private static func shape(_ cs: [Poly], _ joins: [Join]) -> [[P]] {
        let cuts = Dictionary(grouping: joins.compactMap(\.cut), by: \.li)
        let out = cs.indices.map { i -> [P] in
            let c = cs[i]
            guard let cc = cuts[i]?.sorted(by: { mod($0.a, c.len) < mod($1.a, c.len) }) else { return c.p }
            var pts: [P] = []
            for (n, k) in cc.enumerated() {
                let b = mod(k.b, c.len), next = mod(cc[(n + 1) % cc.count].a, c.len)
                if let r = k.ribbon { pts += left(r).dropFirst(); pts += cap(r[r.count - 1].p, r[r.count - 1].d, r[r.count - 1].w); pts += right(r).reversed().dropLast() }
                pts += k.mid
                var span = mod(next - b, c.len); if span == 0 { span = c.len }
                pts.append(c.at(b))
                pts += c.p.indices.map { (mod(c.s[$0] - b, c.len), c.p[$0]) }.filter { $0.0 > 1e-6 && $0.0 < span - 1e-6 }.sorted { $0.0 < $1.0 }.map(\.1)
                pts.append(c.at(next))
            }
            return pts
        }
        return out + joins.compactMap(\.add).map(stroke)
    }

    private static func overlap(_ a: Join, _ b: Join, _ cs: [Poly]) -> Bool {
        guard let p = a.cut, let q = b.cut, p.li == q.li else { return false }
        let l = cs[p.li].len
        return mod(q.a - p.a, l) < mod(p.b - p.a, l) || mod(p.a - q.a, l) < mod(q.b - q.a, l)
    }

    // MARK: glyphes

    /// Contours d'un glyphe, aplatis et orientés (extérieurs horaires, trous antihoraires).
    static func polys(_ path: CGPath) -> [Poly] {
        let loops = Harmonize.loops(path, step: 6).map { l -> [P] in
            var o: [P] = []
            for q in l where o.last.map({ hypot($0.x - q.x, $0.y - q.y) > 0.01 }) ?? true { o.append(q) }
            while o.count > 1, let f = o.first, let e = o.last, hypot(f.x - e.x, f.y - e.y) <= 0.01 { o.removeLast() }
            return o
        }.filter { $0.count > 2 && abs(Vectorizer.area($0)) > 8 }
        return loops.indices.map { n in
            let depth = loops.indices.filter { $0 != n && Vectorizer.contains(loops[$0], loops[n][0]) }.count
            return Poly((Vectorizer.area(loops[n]) < 0) == (depth % 2 == 0) ? loops[n] : loops[n].reversed())
        }
    }

    private static func shape(_ cs: [Poly], _ joins: [Join], dx: Double, advance: Double) -> Shape {
        let p = CGMutablePath()
        for c in shape(cs, joins) { p.addLines(between: c.map { P(x: $0.x + dx, y: $0.y) }); p.closeSubpath() }
        // Un seul tracé sans recouvrement, sommets gardés à une demi-unité près.
        let u = p.normalized(using: .winding), out = CGMutablePath()
        for l in (u.isEmpty ? p as CGPath : u).componentLoops() where abs(Vectorizer.area(l)) > 8 {
            let q = Vectorizer.simplify(l, 0.5)
            guard q.count > 2 else { continue }
            out.addLines(between: q); out.closeSubpath()
        }
        return Shape(path: out, advance: max(1, Int(advance.rounded())))
    }

    /// Formes liées d'une minuscule ; nil si elle ne se lit pas.
    static func forms(_ c: String, _ path: CGPath, advance: Int, _ s: Style) -> Forms? {
        let cs = polys(path)
        guard let l = analyse(cs, s.x, s.w, base(c)) else { return nil }
        let high = isHigh(l, s)
        guard var ex = exitJoin(l, s, high) else { return nil }
        let low = entryJoin(l, s, false), top = entryJoin(l, s, true), adv = Double(advance)
        if overlap(low, ex, cs) || overlap(top, ex, cs) { l.exit = nil; guard let e = exitJoin(l, s, high) else { return nil }; ex = e }
        return Forms(medial: shape(cs, [low, ex], dx: -low.x, advance: ex.x - low.x), initial: shape(cs, [ex], dx: 0, advance: ex.x),
                     final: shape(cs, [low], dx: -low.x, advance: adv - low.x), medialHigh: shape(cs, [top, ex], dx: -top.x, advance: ex.x - top.x),
                     finalHigh: shape(cs, [top], dx: -top.x, advance: adv - top.x), high: high)
    }

    /// Capitale liée à la minuscule qui suit, seulement si elle finit par un vrai trait de sortie, bas et tourné vers la droite.
    static func capital(_ c: String, _ path: CGPath, _ s: Style) -> Shape? {
        let cs = polys(path)
        guard let l = analyse(cs, s.x, s.w, base(c)), let t = l.exit, t.out.x >= 0.5, t.pt.y <= 0.6 * s.x, t.d.last! >= 0.2 * s.x, !isHigh(l, s),
              let j = exitJoin(l, s, false) else { return nil }
        return shape(cs, [j], dx: 0, advance: j.x)
    }

    // MARK: police

    /// Ce que la liaison a ajouté : nom de chaque glyphe lié, capitales liées, nombre de formes.
    struct Result { var letters = Set<String>(), caps = Set<String>(), forms = 0 }

    /// Lie les glyphes `letters` (nom, caractère) : la forme reliée des deux côtés remplace le glyphe, les autres s'ajoutent, et les règles
    /// de calt suivent celles déjà présentes (alternance des tracés).
    static func link(_ glyphs: inout [FontGlyph], _ gsub: inout GSUBSpec, letters: [(name: String, char: String)], _ s: Style) -> Result {
        var r = Result(), index: [String: Int] = [:], maps = [[String: String]](repeating: [:], count: 6), high = Set<String>()
        for (i, g) in glyphs.enumerated() where index[g.name] == nil { index[g.name] = i }
        func add(_ n: String, _ suf: String, _ sh: Shape, _ map: Int) {
            glyphs.append(FontGlyph(name: n + suf, unicodes: [], advance: sh.advance, path: sh.path)); maps[map][n] = n + suf; r.forms += 1
        }
        for (n, c) in letters {
            if Task.isCancelled { return r }
            guard let i = index[n], !glyphs[i].path.isEmpty, let sc = base(c).unicodeScalars.first, sc.properties.isAlphabetic else { continue }
            let g = glyphs[i], cat = c.unicodeScalars.first!.properties.generalCategory
            if cat == .uppercaseLetter {
                if let sh = capital(c, g.path, s) { add(n, ".init", sh, 5); r.caps.insert(n) }
            } else if cat == .lowercaseLetter, let f = forms(c, g.path, advance: g.advance, s) {
                glyphs[i].path = f.medial.path; glyphs[i].advance = f.medial.advance
                add(n, ".isol", Shape(path: g.path, advance: g.advance), 0); add(n, ".init", f.initial, 1); add(n, ".fina", f.final, 2)
                add(n, ".medh", f.medialHigh, 3); add(n, ".finh", f.finalHigh, 4)
                r.letters.insert(n); if f.high { high.insert(n) }
            }
        }
        guard !r.letters.isEmpty else { return r }
        // De gauche à droite, chaque minuscule prend la forme qui convient à la lettre d'avant (déjà traitée) et à celle d'après.
        let b = gsub.singles.count, m = r.letters
        gsub.singles += maps
        func after(_ set: Set<String>) -> Set<String> { set.union(set.map { maps[1][$0]! }).union(set.map { maps[3][$0]! }) }
        let up = after(high), low = after(m.subtracting(high)).union(maps[5].values)
        var rules: [ChainRule] = []
        if !high.isEmpty { rules += [ChainRule(backtrack: [up], input: m, lookahead: [m], lookup: b + 3), ChainRule(backtrack: [up], input: m, lookup: b + 4)] }
        rules += [ChainRule(backtrack: [low], input: m, lookahead: [m], lookup: nil), ChainRule(backtrack: [low], input: m, lookup: b + 2),
                  ChainRule(input: m, lookahead: [m], lookup: b + 1), ChainRule(input: m, lookup: b)]
        if !r.caps.isEmpty { rules.append(ChainRule(input: r.caps, lookahead: [m], lookup: b + 5)) }
        gsub.chains.append(rules)
        return r
    }
}

extension CGPath {
    /// Boucles d'un tracé fait de droites.
    func componentLoops() -> [[CGPoint]] {
        var out: [[CGPoint]] = []
        applyWithBlock { e in
            switch e.pointee.type {
            case .moveToPoint: out.append([e.pointee.points[0]])
            case .addLineToPoint: if !out.isEmpty { out[out.count - 1].append(e.pointee.points[0]) }
            default: break
            }
        }
        return out.map { l in var l = l; while l.count > 1, l.first == l.last { l.removeLast() }; return l }.filter { $0.count > 2 }
    }
}
