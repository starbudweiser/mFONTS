// mFONTS — des cases lues à la police : contours, variantes, accents composés, liaisons, crénage.
import Foundation
import CoreGraphics

/// Réglages de la police générée (onglet « Générer » de l'Atelier).
struct TypoOptions: Equatable, Sendable {
    var alternates = true      // 2ᵉ tracé de certaines lettres, alterné dans le texte
    var joins: Bool? = nil     // lettres attachées ; nil = d'après la feuille de texte
    var kerning = true
    var compose = true         // majuscules accentuées construites avec les accents seuls
    var harmonize = true       // tracés de mPLUME : tailles égalisées et approches d'après le blanc réel (comme mPLUME)
}

/// Ce que la feuille de texte apprend de l'écriture courante (mesures ramenées à l'échelle des cases : hauteur d'x 6 mm).
struct TextStats: Sendable, Equatable {
    var lines = 0
    var letters = 0, parts = 0     // lettres recopiées, morceaux d'encre séparés
    var wordGapMM: Double?
    var letterGapMM: Double?
    var liaison: Double?           // hauteur des liaisons, en fraction de la hauteur d'x
    var joinRatio: Double? { letters >= 12 ? Double(parts) / Double(letters) : nil }
    var joined: Bool { (joinRatio ?? 1) < 0.6 }
}

enum TypoBuilder {
    /// Échelle commune : la hauteur d'x du gabarit (6 mm) vaut 480 unités.
    static let unitsPerMM = 80.0
    static let side = 50.0                 // approche gauche et droite par défaut, en unités
    static let minInk = 8                  // pixels d'encre en dessous desquels la case est vide (un point fin en fait ~15)
    static var xU: Double { TypoCell.xHeight * unitsPerMM }

    struct Report: Sendable {
        var glyphs = 0; var empty: [String] = []; var faces: [Int] = []
        var alternates = 0, kerning = 0, joinForms = 0
        var composed: [(String, FontGlyph)] = []
        var joined = false
        var harmonized = false
        var text: TextStats?
    }

    // MARK: glyphes bruts

    /// Glyphe brut d'une case : bord gauche de l'encre à x = 0, chasse = largeur de l'encre (approches ajoutées à l'assemblage).
    static func glyph(_ c: InkCell) -> FontGlyph? {
        guard c.inkPixels >= minInk else { return nil }
        return outline(c, origin: InkCell.area(c.cell).origin, baseline: c.cell.baseline, scale: 1, char: c.cell.char, alt: c.cell.variant > 1)
    }

    /// Contours d'une encre rastérisée. `origin` : coin haut-gauche du raster (mm) ; `baseline` : ligne de base (mm, y vers le bas) ;
    /// `scale` ramène l'écriture à l'échelle des cases.
    static func outline(_ c: InkCell, origin o: CGPoint, baseline base: Double, scale: Double, char: String, alt: Bool) -> FontGlyph? {
        let k = 1 / c.pxPerMM, u = unitsPerMM * scale
        var loops: [[CGPoint]] = []
        for loop in Vectorizer.loops(c) {
            loops.append(Vectorizer.simplify(loop, 0.6).map { p -> CGPoint in
                let x: Double = (o.x + p.x * k) * u, y: Double = (base - (o.y + p.y * k)) * u
                return CGPoint(x: x, y: y)
            })
        }
        let raw = Vectorizer.path(loops, minArea: 0.02 * unitsPerMM * unitsPerMM)
        let b = raw.boundingBoxOfPath
        guard !b.isNull, b.width > 0 else { return nil }
        var t = CGAffineTransform(translationX: -b.minX, y: 0)
        let scalars = char.unicodeScalars.map(\.value)
        return FontGlyph(name: name(char) + (alt ? ".alt" : ""), unicodes: alt ? [] : scalars, advance: Int(b.width.rounded()), path: raw.copy(using: &t) ?? raw)
    }

    static func name(_ char: String) -> String { "uni" + char.unicodeScalars.map { String(format: "%04X", $0.value) }.joined() }

    /// Glyphes d'une face lue, calculés une fois. Le résultat ne garde pas l'encre des cases.
    struct FaceGlyphs: Sendable {
        let face: Int, lang: String
        var glyphs: [(String, FontGlyph)] = []
        var alts: [(String, FontGlyph)] = []
        var empty: [String] = []
        var read = 0, total = 0
        var penMM: Double?
        var text: TextStats?
        var harmonized: Harmonized?      // tracés de mPLUME seulement
    }

    /// Glyphes d'un .mplume aux tailles harmonisées, approches de chaque lettre et espace des mots (fraction de la hauteur d'x).
    struct Harmonized: Sendable {
        var glyphs: [(String, FontGlyph)] = []
        var alts: [(String, FontGlyph)] = []
        var sides: [String: Harmonize.Side] = [:]
        var spaceRatio: Double?
    }

    static func glyphs(_ s: ReadSheet) -> FaceGlyphs {
        var f = FaceGlyphs(face: s.face, lang: s.lang)
        f.penMM = s.penMM
        if s.face == 2 {
            f.total = s.lines.count
            f.read = s.lines.filter { $0.ink.contains { $0 > 0.5 } }.count
            f.text = analyze(s.lines)
            return f
        }
        f.total = s.cells.count
        f.read = s.cells.filter { $0.inkPixels >= minInk }.count
        for c in s.cells {
            let g = glyph(c)
            if c.cell.variant == 1 {
                if let g { f.glyphs.append((c.cell.char, g)) } else { f.empty.append(c.cell.char) }
            } else if let g { f.alts.append((c.cell.char, g)) }
        }
        return f
    }

    // MARK: feuille de texte

    /// Écriture liée ou non, espace entre les mots et entre les lettres, hauteur des liaisons.
    static func analyze(_ lines: [TextInk]) -> TextStats { analyze(count: lines.count) { lines[$0] } }

    /// Lignes produites une à une (`line(i)`), pour ne jamais garder toutes les images en mémoire.
    static func analyze(count: Int, _ line: (Int) -> TextInk?) -> TextStats {
        var st = TextStats(), words: [Double] = [], gaps: [Double] = [], liaisons: [Double] = []
        for li in 0..<count {
            guard let l = line(li) else { continue }
            let w = l.w, h = l.h, ink = l.ink
            guard w > 0, h > 0, ink.contains(where: { $0 > 0.5 }) else { continue }
            st.lines += 1
            let toCell = TypoCell.xHeight / (l.xHeightPx / l.pxPerMM)    // mm de la ligne → mm des cases
            // Morceaux d'encre (8-connexité) ; les points et accents, petits, ne comptent pas.
            var label = [Int32](repeating: -1, count: w * h), areas: [Int] = [], stack: [Int] = []
            for s in 0..<(w * h) where ink[s] > 0.5 && label[s] < 0 {
                let id = Int32(areas.count); var n = 0
                label[s] = id; stack.append(s)
                while let p = stack.popLast() {
                    n += 1
                    let x = p % w, y = p / w
                    for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                        let q = ny * w + nx
                        if ink[q] > 0.5 && label[q] < 0 { label[q] = id; stack.append(q) }
                    } }
                }
                areas.append(n)
            }
            let sortedAreas = areas.sorted()
            let med = sortedAreas.isEmpty ? 0 : sortedAreas[sortedAreas.count / 2]
            let big = Set(areas.indices.filter { areas[$0] >= max(6, med / 5) })
            // Colonnes d'encre (gros morceaux seulement) → intervalles entre les mots et les lettres.
            var col = [Bool](repeating: false, count: w)
            for j in 0..<h { for i in 0..<w where label[j * w + i] >= 0 && big.contains(Int(label[j * w + i])) { col[i] = true } }
            var lineGaps: [Int] = [], run = 0, started = false
            for i in 0..<w {
                if col[i] { if started && run > 0 { lineGaps.append(run) }; started = true; run = 0 } else if started { run += 1 }
            }
            if let m = l.model {
                let letters = m.filter { $0.isLetter || $0.isNumber }.count
                st.letters += letters; st.parts += big.count
                let nWords = m.split(separator: " ").count
                if nWords > 1, lineGaps.count >= nWords - 1 {
                    let g = lineGaps.sorted(by: >)
                    words += g.prefix(nWords - 1).map { Double($0) / l.pxPerMM * toCell }
                    gaps += g.dropFirst(nWords - 1).map { Double($0) / l.pxPerMM * toCell }
                }
                // Liaisons : colonnes où l'encre n'est qu'un trait fin, entre la ligne de base et la hauteur d'x.
                if letters > 0 && Double(big.count) / Double(letters) < 0.6 {
                    let thin = max(3.0, l.xHeightPx * 0.22)
                    for i in 0..<w where col[i] {
                        var runs: [(Int, Int)] = [], start = -1
                        for j in 0..<h { let on = ink[j * w + i] > 0.5; if on && start < 0 { start = j }; if !on && start >= 0 { runs.append((start, j)); start = -1 } }
                        if start >= 0 { runs.append((start, h)) }
                        guard runs.count == 1, Double(runs[0].1 - runs[0].0) <= thin else { continue }
                        let f = (l.baselineRow - Double(runs[0].0 + runs[0].1) / 2) / l.xHeightPx
                        if f > 0.02 && f < 0.95 { liaisons.append(f) }
                    }
                }
            }
        }
        func median(_ a: [Double]) -> Double? { a.isEmpty ? nil : a.sorted()[a.count / 2] }
        st.wordGapMM = median(words); st.letterGapMM = median(gaps); st.liaison = median(liaisons)
        return st
    }

    // MARK: assemblage

    /// Accents seuls de la feuille, par signe combinant Unicode.
    static let markFor: [UInt32: String] = [0x301: "\u{00B4}", 0x300: "`", 0x302: "^", 0x308: "\u{00A8}", 0x303: "~", 0x327: "\u{00B8}", 0x30A: "\u{02DA}"]
    static let composable = "ÁÀÂÄÃÅÉÈÊËÍÌÎÏÓÒÔÖÕÚÙÛÜÝŸÑÇáàâäãåéèêëóòôöõúùûüýÿñçŃńŚśŹźĆć".map(String.init)

    static func spec(family: String, faces: [FaceGlyphs], options o: TypoOptions = TypoOptions()) -> (FontSpec, Report) {
        var rep = Report()
        let sorted = faces.sorted { $0.face < $1.face }
        rep.faces = sorted.map(\.face)
        var raw: [String: FontGlyph] = [:], order: [String] = []
        // Tracés de mPLUME harmonisés : leurs glyphes remplacent les bruts, chacun avec ses approches.
        // Une approche mesurée ne vaut que pour le glyphe retenu de la face qui l'a mesurée.
        var sides: [String: Harmonize.Side] = [:], spaceRatio: Double?, harmonized = false
        for f in sorted {
            let h = o.harmonize ? f.harmonized : nil
            if let h { harmonized = true; if spaceRatio == nil { spaceRatio = h.spaceRatio } }
            for (k, g) in h?.glyphs ?? f.glyphs where raw[k] == nil { raw[k] = g; order.append(k); if let s = h?.sides[g.name] { sides[g.name] = s } }
        }
        var alts: [String: FontGlyph] = [:]
        if o.alternates {
            for f in sorted {
                let h = o.harmonize ? f.harmonized : nil
                for (k, g) in h?.alts ?? f.alts where alts[k] == nil && raw[k] != nil { alts[k] = g; if let s = h?.sides[g.name] { sides[g.name] = s } }
            }
        }
        let rU = xU / 450
        rep.harmonized = harmonized
        let text = sorted.compactMap(\.text).first
        rep.text = text
        let pen = max(0.2, min(2.0, sorted.compactMap(\.penMM).first ?? 0.55)) * unitsPerMM

        // 1. Accents composés : majuscules (et minuscules manquantes) = lettre + accent seul.
        if o.compose {
            for t in composable where raw[t] == nil {
                let d = Array(t.decomposedStringWithCanonicalMapping.unicodeScalars)
                guard d.count == 2, let m = markFor[d[1].value], let b = raw[String(d[0])], let mk = raw[m] else { continue }
                // Harmonisé (comme mPLUME) : accent 60 u au-dessus de la lettre, cédille 20 u sous la ligne de base ; approches de la lettre.
                let hs = harmonized ? sides[b.name] : nil
                let g = compose(b, mk, below: d[1].value == 0x327, char: t, gap: hs != nil ? (above: 60 * rU, below: 20 * rU) : nil)
                if let hs { sides[g.name] = hs }
                raw[t] = g; order.append(t); rep.composed.append((t, g))
            }
        }
        rep.empty = sorted.flatMap(\.empty).filter { raw[$0] == nil }

        // 2. Approches : mesurées sur la feuille de texte quand l'écriture n'est pas liée.
        let joined = o.joins ?? (text?.joined ?? false)
        rep.joined = joined
        let sb = joined ? 40.0 : (text?.letterGapMM).map { max(20, min(110, $0 * unitsPerMM / 2)) } ?? side
        let measured = { (n: String) in sides[n] != nil }
        func finish(_ g: FontGlyph) -> FontGlyph {
            let (l, r) = measured(g.name) ? (Double(sides[g.name]!.left), Double(sides[g.name]!.right)) : (sb, sb)
            var t = CGAffineTransform(translationX: l, y: 0)
            return FontGlyph(name: g.name, unicodes: g.unicodes, advance: max(1, Int((Double(g.advance) + l + r).rounded())), path: g.path.copy(using: &t) ?? g.path)
        }
        var glyphs = order.map { finish(raw[$0]!) }
        let altList = order.compactMap { k in alts[k].map { (k, finish($0)) } }
        glyphs += altList.map(\.1)
        rep.alternates = altList.count
        // Harmonisé : l'espace garde son rapport à la taille de l'écriture des phrases (200 à 500 pour une hauteur d'x de 450).
        let spaceW = harmonized ? min(500 * rU, max(200 * rU, (spaceRatio.map { $0 * 450 } ?? 300) * rU))
            : (text?.wordGapMM).map { max(0.2 * xU, min(1.2 * xU, $0 * unitsPerMM - 2 * sb)) } ?? 0.55 * xU
        glyphs.insert(FontGlyph(name: "space", unicodes: [32, 0xA0], advance: Int(spaceW), path: CGMutablePath()), at: 0)

        var gsub = GSUBSpec()
        // 3. Variantes : la 2ᵉ forme suit une lettre identique, ou une lettre de code impair (alternance pseudo-aléatoire stable).
        let lowerKeys = order.filter { k in k.count == 1 && k.first!.isLowercase }
        if !altList.isEmpty {
            let baseNames = Set(altList.map { name($0.0) })
            gsub.singles.append(Dictionary(uniqueKeysWithValues: altList.map { (name($0.0), $0.1.name) }))
            var rules = altList.map { ChainRule(backtrack: [[name($0.0)]], input: [name($0.0)], lookup: 0) }
            let odd = Set(order.filter { k in k.first!.isLetter && (k.unicodeScalars.first!.value & 1) == 1 }.map(name)).subtracting(baseNames)
            if !odd.isEmpty { rules.append(ChainRule(backtrack: [odd], input: baseNames, lookup: 0)) }
            gsub.chains.append(rules)
        }
        // 4. Liaisons : chaque minuscule reçoit une forme d'attaque, de milieu et de fin, reliées à la hauteur mesurée.
        if joined {
            let hy = max(0.08, min(0.85, text?.liaison ?? 0.3)) * xU
            let byName = Dictionary(glyphs.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let family = lowerKeys.compactMap { k in byName[name(k)].map { (name(k), $0) } } + altList.filter { lowerKeys.contains($0.0) }.map { ($0.1.name, $0.1) }
            var maps: [[String: String]] = [[:], [:], [:]]
            for (n, g) in family {
                for (i, suf, entry, exit) in [(0, ".init", false, true), (1, ".medi", true, true), (2, ".fina", true, false)] {
                    let f = FontGlyph(name: n + suf, unicodes: [], advance: g.advance, path: connect(g, entry: entry, exit: exit, hy: hy, pen: pen))
                    glyphs.append(f); maps[i][n] = f.name
                }
            }
            rep.joinForms = family.count * 3
            let base = gsub.singles.count
            gsub.singles += maps
            let F = Set(family.map(\.0)), all = F.union(maps.flatMap(\.values))
            gsub.chains.append([ChainRule(backtrack: [all], input: F, lookahead: [F], lookup: base + 1),
                                ChainRule(backtrack: [all], input: F, lookup: base + 2),
                                ChainRule(input: F, lookahead: [F], lookup: base)])
        }
        // 5. Crénage par profils.
        var kern: [(String, String, Int)] = []
        if o.kerning {
            let lowerNames = Set(lowerKeys.map(name)).union(altList.filter { lowerKeys.contains($0.0) }.map(\.1.name))
            let punct = Set(".,;:!?'\u{2019}\"«»()-/\u{2026}".map { name(String($0)) })
            let kernable = glyphs.filter { g in
                guard !g.name.hasSuffix(".medi"), g.name != "space" else { return false }
                if let u = g.unicodes.first, let s = Unicode.Scalar(u) { let c = Character(s); return c.isLetter || c.isNumber || punct.contains(g.name) }
                return g.name.hasSuffix(".alt") || g.name.hasSuffix(".init") || g.name.hasSuffix(".fina")
            }
            let lowerish = { (n: String) in lowerNames.contains(n) || n.hasSuffix(".init") || n.hasSuffix(".fina") }
            // Au plus 400 glyphes crénés (le calcul croît au carré) : les formes de liaison passent en dernier.
            let capped = Array((kernable.filter { !$0.name.contains(".init") && !$0.name.contains(".fina") } + kernable.filter { $0.name.contains(".init") || $0.name.contains(".fina") }).prefix(400))
            // Deux lettres aux approches mesurées sont déjà espacées d'après leur blanc réel : pas de crénage entre elles.
            let base = { (n: String) -> String in n.components(separatedBy: ".init").first!.components(separatedBy: ".fina").first! }
            kern = kerning(capped, gap: 2 * sb, skip: { a, b in (joined && lowerish(a) && lowerish(b)) || (measured(base(a)) && measured(base(b))) })
            rep.kerning = kern.count
        }
        let ascender = Int((TypoCell.capHeight + TypoCell.accentZone) * unitsPerMM)
        var spec = FontSpec(family: family, ascender: ascender, descender: -Int(TypoCell.descender * unitsPerMM),
                            lineGap: Int(xU * 0.25), xHeight: Int(xU), capHeight: Int(TypoCell.capHeight * unitsPerMM), glyphs: glyphs)
        spec.gsub = gsub; spec.kern = kern
        rep.glyphs = glyphs.count
        return (spec, rep)
    }

    static func build(family: String, sheets: [ReadSheet], options: TypoOptions = TypoOptions()) -> (FontSpec, Report) {
        spec(family: family, faces: sheets.map(glyphs), options: options)
    }

    // MARK: pièces

    /// Lettre + accent : l'accent est centré sur la lettre, au-dessus (ou dessous pour la cédille).
    static func compose(_ b: FontGlyph, _ m: FontGlyph, below: Bool, char: String, gap: (above: Double, below: Double)? = nil) -> FontGlyph {
        let bb = b.path.boundingBoxOfPath, mb = m.path.boundingBoxOfPath
        let dy: Double
        if let gap { dy = below ? -gap.below - mb.maxY : bb.maxY + gap.above - mb.minY }
        else { dy = below ? (bb.minY + 0.08 * xU) - mb.maxY : (bb.maxY + 0.1 * xU) - mb.minY }
        var t = CGAffineTransform(translationX: bb.midX - mb.midX, y: dy)
        let mark = m.path.copy(using: &t) ?? m.path
        var p = b.path.union(mark, using: .winding)
        if p.isEmpty { let q = CGMutablePath(); q.addPath(b.path); q.addPath(mark); p = q }
        let r = p.boundingBoxOfPath
        var back = CGAffineTransform(translationX: -r.minX, y: 0)
        return FontGlyph(name: name(char), unicodes: char.unicodeScalars.map(\.value), advance: Int(r.width.rounded()), path: p.copy(using: &back) ?? p)
    }

    /// Ajoute un trait d'attaque (depuis le bord gauche) et/ou de sortie (jusqu'au bord droit), à la hauteur `hy`.
    static func connect(_ g: FontGlyph, entry: Bool, exit: Bool, hy: Double, pen: Double) -> CGPath {
        let pts = points(g.path), A = Double(g.advance), win = 0.4 * xU
        guard !pts.isEmpty else { return g.path }
        let near = pts.filter { abs($0.y - hy) < win }, pool = near.isEmpty ? pts : near
        let add = CGMutablePath()
        func stroke(_ s: CGPoint, _ e: CGPoint) {
            let d = e.x - s.x, c = CGMutablePath()
            c.move(to: s)
            c.addCurve(to: e, control1: CGPoint(x: s.x + d * 0.45, y: s.y + (e.y - s.y) * 0.1), control2: CGPoint(x: e.x - d * 0.45, y: e.y - (e.y - s.y) * 0.1))
            add.addPath(c.copy(strokingWithWidth: pen, lineCap: .round, lineJoin: .round, miterLimit: 4))
        }
        if exit, let p = pool.max(by: { $0.x - 0.5 * abs($0.y - hy) < $1.x - 0.5 * abs($1.y - hy) }) {
            stroke(CGPoint(x: p.x - pen * 0.4, y: p.y), CGPoint(x: A + pen * 0.15, y: hy))
        }
        if entry, let q = pool.min(by: { $0.x + 0.5 * abs($0.y - hy) < $1.x + 0.5 * abs($1.y - hy) }) {
            stroke(CGPoint(x: -pen * 0.15, y: hy), CGPoint(x: q.x + pen * 0.4, y: q.y))
        }
        let u = g.path.union(add, using: .winding)
        return u.isEmpty ? g.path : u
    }

    /// Points le long d'un contour (pas de `step` unités environ), courbes comprises.
    static func points(_ p: CGPath, step: Double = 12) -> [CGPoint] {
        var out: [CGPoint] = [], cur = CGPoint.zero, start = CGPoint.zero
        func line(_ a: CGPoint, _ b: CGPoint) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / step))
            for i in 1...n { let t = Double(i) / Double(n); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
        }
        p.applyWithBlock { el in
            let q = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint: cur = q[0]; start = cur; out.append(cur)
            case .addLineToPoint: line(cur, q[0]); cur = q[0]
            case .addQuadCurveToPoint:
                let n = max(4, Int((hypot(q[0].x - cur.x, q[0].y - cur.y) + hypot(q[1].x - q[0].x, q[1].y - q[0].y)) / step))
                for i in 1...n { let t = Double(i) / Double(n), u = 1 - t
                    out.append(CGPoint(x: u * u * cur.x + 2 * u * t * q[0].x + t * t * q[1].x, y: u * u * cur.y + 2 * u * t * q[0].y + t * t * q[1].y)) }
                cur = q[1]
            case .addCurveToPoint:
                let n = max(4, Int((hypot(q[0].x - cur.x, q[0].y - cur.y) + hypot(q[1].x - q[0].x, q[1].y - q[0].y) + hypot(q[2].x - q[1].x, q[2].y - q[1].y)) / step))
                for i in 1...n { let t = Double(i) / Double(n), u = 1 - t
                    out.append(CGPoint(x: u * u * u * cur.x + 3 * u * u * t * q[0].x + 3 * u * t * t * q[1].x + t * t * t * q[2].x,
                                       y: u * u * u * cur.y + 3 * u * u * t * q[0].y + 3 * u * t * t * q[1].y + t * t * t * q[2].y)) }
                cur = q[2]
            case .closeSubpath: line(cur, start); cur = start
            @unknown default: break
            }
        }
        return out
    }

    /// Crénage par profils : par bandes horizontales, l'écart entre le bord droit de l'une et le bord gauche de l'autre.
    /// Les paires dont l'écart le plus serré dépasse l'écart normal (`gap`) sont rapprochées.
    static func kerning(_ glyphs: [FontGlyph], gap: Double, skip: (String, String) -> Bool) -> [(String, String, Int)] {
        let lo = -TypoCell.descender * unitsPerMM, band = 60.0
        let n = Int(((TypoCell.capHeight + TypoCell.accentZone) * unitsPerMM - lo) / band) + 1
        struct Prof { let name: String; let adv: Double; var l: [Double]; var r: [Double] }
        let profs: [Prof] = glyphs.map { g in
            var l = [Double](repeating: .infinity, count: n), r = [Double](repeating: -.infinity, count: n)
            for p in points(g.path, step: 15) {
                let b = Int((p.y - lo) / band)
                guard b >= 0, b < n else { continue }
                l[b] = min(l[b], p.x); r[b] = max(r[b], p.x)
            }
            return Prof(name: g.name, adv: Double(g.advance), l: l, r: r)
        }
        var out: [(String, String, Int)] = []
        let floor = -0.35 * xU
        for a in profs {
            if Task.isCancelled { return [] }
            for b in profs where !skip(a.name, b.name) {
                var g = Double.infinity
                for i in 0..<n where a.r[i] > -.infinity {
                    for j in max(0, i - 1)...min(n - 1, i + 1) where b.l[j] < .infinity { g = min(g, a.adv - a.r[i] + b.l[j]) }
                }
                guard g < .infinity, g > gap + 25 else { continue }
                let v = Int(max(floor, -(g - gap) * 0.6).rounded())
                if v <= -15 { out.append((a.name, b.name, v)) }
            }
        }
        if out.count > 10_000 { out = Array(out.sorted { $0.2 < $1.2 }.prefix(10_000)) }
        return out
    }
}
