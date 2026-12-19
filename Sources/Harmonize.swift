// mFONTS — harmonisation des tailles et de l'espacement des lettres d'un .mplume.
// Même calcul que mPLUME (Harmonize.kt et FontBuilder.kt, 19/12/2026), pour que les deux applis donnent la même police.
import Foundation
import CoreGraphics

/// Chaque tracé est agrandi ou réduit d'un seul facteur (le même en largeur et en hauteur), autour de la ligne de base :
/// la lettre garde ses proportions et son épaisseur (qui vient de la pression, pas des coordonnées).
/// Coordonnées des tracés : mm du gabarit, y vers le bas, 0 sur la ligne de base ; points [x, y, t, pression, inclinaison].
enum Harmonize {
    typealias Stroke = [[Double]]
    typealias Trace = [Stroke]

    static let xClass = Set("acemnorsuvwxzæœijgpqy".map(String.init))
    static let asc = Set("bdfhklß".map(String.init))
    static let brack = Set("()[]{}".map(String.init))
    static let excl = Set("!?".map(String.init))
    static let capMM = 9.0, capX = 1.5

    private static func base(_ c: String) -> String { c.decomposedStringWithCanonicalMapping.unicodeScalars.first.map { String($0) } ?? c }

    /// Famille de taille : hauteur d'x, jambage montant, t, capitale, chiffre, parenthèse ou crochet, ! ou ?. nil : échelle commune seule.
    static func family(_ c: String) -> String? {
        let b = base(c)
        guard let s = b.unicodeScalars.first else { return nil }
        if s.properties.numericType == .decimal { return "dig" }
        if s.properties.isUppercase || c == "Æ" || c == "Œ" { return "cap" }
        if xClass.contains(b) { return "x" }
        if asc.contains(b) { return "asc" }
        if b == "t" { return "t" }
        if brack.contains(c) { return "brack" }
        if excl.contains(c) { return "excl" }
        return nil
    }

    private static func minY(_ s: Stroke) -> Double { s.map { $0[1] }.min() ?? 0 }
    private static func maxY(_ s: Stroke) -> Double { s.map { $0[1] }.max() ?? 0 }
    private static func lo(_ s: Stroke) -> Double { -maxY(s) }      // point le plus bas, en mm au-dessus de la ligne de base
    private static func hi(_ s: Stroke) -> Double { -minY(s) }      // point le plus haut

    /// Point le plus haut, sans les traits entièrement au-dessus de `skip` (les signes : accent, point du i).
    private static func top(_ t: Trace, _ skip: Double?) -> Double? { t.filter { skip == nil || lo($0) <= skip! }.map(hi).max() }
    private static func median(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }

    private static func scaled(_ t: Trace, _ k: Double) -> Trace { t.map { $0.map { p in var q = p; q[0] *= k; q[1] *= k; return q } } }

    /// Tracés harmonisés, à l'échelle du gabarit (capitales 9 mm, hauteur d'x 6 mm). nil si l'écriture ne se mesure pas
    /// (pas de minuscules ou pas de capitales). Les points doivent être nettoyés (au moins x et y, finis).
    static func apply(_ pools: [(String, [Trace])]) -> [String: [Trace]]? {
        // 1er passage : médianes sur les lettres sans accent (ni i ni j, à cause du point).
        var pre: [String: [Double]] = [:]
        for (c, ts) in pools {
            guard let f = family(c), base(c) == c, c != "i", c != "j" else { continue }
            for t in ts { if let h = top(t, nil) { pre[f, default: []].append(h) } }
        }
        let m0 = pre.compactMapValues(median)
        guard let x0 = m0["x"] else { return nil }
        // 2e passage : mesure sans les signes.
        var meas: [String: [Double?]] = [:], fam: [String: [Double]] = [:]
        for (c, ts) in pools {
            guard let f = family(c) else { continue }
            let skip = 0.6 * (m0[f] ?? x0)
            meas[c] = ts.map { t in let h = top(t, skip); if let h { fam[f, default: []].append(h) }; return h }
        }
        let m = fam.compactMapValues(median)
        guard let x = m["x"], let cap = m["cap"], x >= 0.3, cap >= 0.3 else { return nil }
        let xt = cap / capX
        var target: [String: Double] = ["x": xt, "cap": cap]
        if let a = m["asc"] { target["asc"] = xt * min(1.8, max(1.45, a / x)) }
        if let a = m["t"] { target["t"] = xt * min(1.5, max(1.2, a / x)) }
        if let a = m["dig"] { target["dig"] = cap * min(1, max(0.8, a / cap)) }
        if m["brack"] != nil { target["brack"] = cap }
        if m["excl"] != nil { target["excl"] = cap }
        let g = capMM / cap

        var out: [String: [Trace]] = [:]
        for (c, ts) in pools {
            let f = family(c)
            out[c] = ts.enumerated().map { i, t -> Trace in
                guard let f, let mt = meas[c]?[i] ?? nil, mt >= 0.2, let tf = target[f], let mf = m[f] else { return scaled(t, g) }
                var k = min(3, max(1.0 / 3, tf / mt))
                if f == "x" {
                    let depth = t.map(maxY).max() ?? 0
                    if depth > 0.3 { k = min(k, 1.5 * xt / depth) }
                }
                let skip = 0.6 * (m0[f] ?? x0), km = tf / mf
                return t.map { s -> Stroke in
                    guard lo(s) > skip else { return s.map { p in var q = p; q[0] *= k * g; q[1] *= k * g; return q } }
                    // Signe : taille de la famille, même écart au-dessus de la lettre qu'à l'écriture.
                    let xs = s.map { $0[0] }, cx = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, l = lo(s), gap = l - mt
                    return s.map { p in
                        var q = p
                        q[0] = ((p[0] - cx) * km + cx * k) * g
                        q[1] = ((p[1] + l) * km - (mt * k + gap)) * g
                        return q
                    }
                }
            }
        }
        return out
    }

    // MARK: espacement

    struct Side: Sendable, Equatable { let left: Int, right: Int }

    /// Approches gauche et droite d'une lettre harmonisée (unités mFONTS, contour déjà calé à x = 0), d'après le blanc réel :
    /// sur 30 lignes horizontales de la hauteur d'x (minuscules) ou des capitales (capitales, chiffres), distance entre le bord
    /// de la boîte et l'encre, plafonnée à 35 % de la bande. Approche = blanc visé − blanc moyen. nil pour les autres signes.
    static func sides(_ c: String, _ path: CGPath, xU: Double) -> Side? {
        guard let f = family(c) else { return nil }
        let low = f == "x" || f == "asc" || f == "t"
        guard low || f == "cap" || f == "dig" else { return nil }
        let r = xU / 450                                   // mPLUME : hauteur d'x 450 sur 1000 ; mFONTS : xU
        let top = low ? 450 * r : 675 * r
        let target = low ? 0.11 * 450 * r : 0.12 * 675 * r
        let minSide = low ? -75 * r : 8 * r
        let dmax = 0.35 * top
        let polys = loops(path)
        let all = polys.flatMap { $0 }
        guard let xMin = all.map(\.x).min(), let xMax = all.map(\.x).max() else { return nil }
        var sumL = 0.0, sumR = 0.0
        let n = 30
        for i in 0..<n {
            let y = top * (0.05 + 0.9 * Double(i) / Double(n - 1))
            var l = Double.infinity, rr = -Double.infinity
            for k in polys where k.count > 1 {
                for a in 0..<k.count {
                    let pa = k[a], pb = k[(a + 1) % k.count]
                    if (pa.y <= y) != (pb.y <= y) {
                        let x = pa.x + (y - pa.y) / (pb.y - pa.y) * (pb.x - pa.x)
                        l = min(l, x); rr = max(rr, x)
                    }
                }
            }
            if l == .infinity { sumL += dmax; sumR += dmax } else { sumL += min(l - xMin, dmax); sumR += min(xMax - rr, dmax) }
        }
        let left = max(minSide, target - sumL / Double(n)), right = max(minSide, target - sumR / Double(n))
        return Side(left: Int(left.rounded()), right: Int(right.rounded()))
    }

    /// Contours aplatis (une liste de points par contour fermé).
    static func loops(_ p: CGPath, step: Double = 8) -> [[CGPoint]] {
        var out: [[CGPoint]] = [], cur = CGPoint.zero, start = CGPoint.zero, loop: [CGPoint] = []
        func flush() { if loop.count > 1 { out.append(loop) }; loop = [] }
        func seg(_ n: Int, _ f: (Double) -> CGPoint) { for i in 1...max(1, n) { loop.append(f(Double(i) / Double(max(1, n)))) } }
        p.applyWithBlock { el in
            let q = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint: flush(); cur = q[0]; start = cur; loop = [cur]
            case .addLineToPoint: loop.append(q[0]); cur = q[0]
            case .addQuadCurveToPoint:
                let a = cur, n = Int((hypot(q[0].x - a.x, q[0].y - a.y) + hypot(q[1].x - q[0].x, q[1].y - q[0].y)) / step) + 1
                let c0 = q[0], c1 = q[1]
                seg(n) { t in let u = 1 - t; return CGPoint(x: u * u * a.x + 2 * u * t * c0.x + t * t * c1.x, y: u * u * a.y + 2 * u * t * c0.y + t * t * c1.y) }
                cur = c1
            case .addCurveToPoint:
                let a = cur, c0 = q[0], c1 = q[1], e = q[2]
                let n = Int((hypot(c0.x - a.x, c0.y - a.y) + hypot(c1.x - c0.x, c1.y - c0.y) + hypot(e.x - c1.x, e.y - c1.y)) / step) + 1
                seg(n) { t in let u = 1 - t
                    return CGPoint(x: u * u * u * a.x + 3 * u * u * t * c0.x + 3 * u * t * t * c1.x + t * t * t * e.x,
                                   y: u * u * u * a.y + 3 * u * u * t * c0.y + 3 * u * t * t * c1.y + t * t * t * e.y) }
                cur = e
            case .closeSubpath: cur = start; flush()
            @unknown default: break
            }
        }
        flush()
        return out
    }

    // MARK: texte de liaison

    /// Largeur d'une ligne de guides (mm) : les trois lignes d'une phrase sont mises bout à bout en x.
    static let rowMM = 524.0 / 9, rowDY = 115.0 / 9

    /// Range chaque trait dans sa ligne : les versions de mPLUME d'avant le 19/12/2026 rangeaient dans la ligne du dessus
    /// un trait commencé dans sa bande (boucle de l, point, accent). Un trait tout entier à plus de 2,5 mm sous la ligne
    /// de base appartient à la ligne suivante. Rend les traits corrigés et la ligne de chacun.
    static func rerow(_ strokes: [Stroke]) -> [(Stroke, Int)] {
        strokes.map { s in
            guard let first = s.first else { return (s, 0) }
            let z0 = min(2, max(0, Int(floor(first[0] / rowMM))))
            var z = z0, top = minY(s)
            while z < 2 && top > 2.5 { z += 1; top -= rowDY }
            guard z != z0 else { return (s, z0) }
            let dx = Double(z - z0) * rowMM, dy = Double(z0 - z) * rowDY
            return (s.map { p in var q = p; q[0] += dx; q[1] += dy; return q }, z)
        }
    }

    /// Hauteur médiane des traits de plus de 0,8 mm : la taille réelle de l'écriture, où qu'elle soit posée sur les lignes.
    static func strokeHeight(_ list: [Stroke]) -> Double? {
        let h = list.map { maxY($0) - minY($0) }.filter { $0 > 0.8 }.sorted()
        return h.count < 3 ? nil : h[h.count / 2]
    }

    /// Écarts entre les mots d'une phrase (mm) : écarts horizontaux nets entre groupes de traits, ligne par ligne.
    static func wordGaps(_ rowed: [(Stroke, Int)]) -> [Double] {
        let gapMin = strokeHeight(rowed.map(\.0)).map { min(2.4, max(0.4, 0.4 * $0)) } ?? 1.6
        var gaps: [Double] = []
        for (_, idx) in Dictionary(grouping: rowed.indices, by: { rowed[$0].1 }) {
            let spans = idx.map { i -> (Double, Double) in let xs = rowed[i].0.map { $0[0] }; return (xs.min() ?? 0, xs.max() ?? 0) }.sorted { $0.0 < $1.0 }
            var end = Double.nan
            for (a, b) in spans {
                if !end.isNaN && a - end > gapMin { gaps.append(a - end) }
                end = end.isNaN ? b : max(end, b)
            }
        }
        return gaps
    }

    /// Espace des mots en fraction de la hauteur d'x : écart médian entre les mots ÷ hauteur médiane des traits.
    static func spaceRatio(_ lines: [[(Stroke, Int)]]) -> Double? {
        let gaps = lines.flatMap(wordGaps).sorted()
        guard !gaps.isEmpty, let h = strokeHeight(lines.flatMap { $0.map(\.0) }), h > 0 else { return nil }
        return gaps[gaps.count / 2] / h
    }
}
