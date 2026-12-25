// mFONTS — écriture d'une police TrueType (.ttf), en Swift pur.
// Contours reçus en cubiques (unités de la police, y vers le haut), convertis en quadratiques pour glyf.
import Foundation
import CoreGraphics
import Compression

struct FontGlyph {
    var name: String
    var unicodes: [UInt32]
    var advance: Int
    var path: CGPath          // unités de la police, y vers le haut, remplissage non nul
}

struct FontSpec {
    var family: String
    var style = "Regular"
    var version = "1.000"
    var upm = 1000
    var ascender = 850, descender = -250, lineGap = 100
    var xHeight = 450, capHeight = 680
    var italicAngle = 0.0
    var glyphs: [FontGlyph]     // sans .notdef : ajouté en tête par l'écrivain
    var gsub = GSUBSpec()
    var linked = false          // lettres liées par le moteur de liaisons : noté dans le numéro de version, pour ne pas lier deux fois
    var kern: [(String, String, Int)] = []   // glyphe gauche, glyphe droit, valeur (unités)
}

/// Règle contextuelle (GSUB 6, format 3) : un glyphe d'entrée, entouré de classes avant / après, remplacé par la table simple `lookup`
/// (nil : la règle arrête la recherche sans rien changer).
struct ChainRule {
    var backtrack: [Set<String>] = []   // [0] = glyphe juste avant
    var input: Set<String>
    var lookahead: [Set<String>] = []   // [0] = glyphe juste après
    var lookup: Int?
}

/// Substitutions par noms de glyphes : tables simples (référencées), puis tables contextuelles de la fonction `calt`.
struct GSUBSpec {
    var singles: [[String: String]] = []
    var chains: [[ChainRule]] = []
}

enum FontWriter {
    /// Même marque que mPLUME (FontFile.kt).
    static let linkedMark = "; liaisons"

    // MARK: entrée

    /// Un glyphe hors des bornes du format (coordonnées int16, 65 535 points) est vidé plutôt que d'écrire une police invalide.
    static func sane(_ g: FontGlyph) -> FontGlyph {
        let b = g.path.boundingBoxOfPath
        var n = 0; g.path.applyWithBlock { _ in n += 1 }
        let ok = b.isNull || (b.minX > -16_000 && b.minY > -16_000 && b.maxX < 16_000 && b.maxY < 16_000 && n < 20_000)
        var out = g
        if !ok { out.path = CGMutablePath(); out.advance = 500 }
        out.advance = max(0, min(30_000, out.advance))
        return out
    }

    static func prepared(_ spec: FontSpec) -> [FontGlyph] {
        var glyphs = [notdef(spec)] + spec.glyphs.map(sane)
        if !glyphs.contains(where: { $0.unicodes.contains(32) }) {
            glyphs.insert(FontGlyph(name: "space", unicodes: [32], advance: spec.upm / 4, path: CGMutablePath()), at: 1)
        }
        return glyphs
    }

    static func ttf(_ spec: FontSpec) -> Data {
        let glyphs = prepared(spec)
        let outlines = glyphs.map { quadContours($0.path) }
        var tables: [(String, Data)] = []
        let (glyf, loca, boxes) = glyfLoca(outlines)
        let fontBox = boxes.reduce(nil as Box?) { acc, b in b.empty ? acc : (acc.map { $0.union(b) } ?? b) } ?? Box()
        tables.append(("OS/2", os2(spec, glyphs, fontBox)))
        tables.append(("cmap", cmap(glyphs)))
        tables.append(("glyf", glyf))
        tables.append(("head", head(spec, fontBox)))
        tables.append(("hhea", hhea(spec, glyphs, boxes, fontBox)))
        tables.append(("hmtx", hmtx(glyphs, boxes)))
        tables.append(("loca", loca))
        tables.append(("maxp", maxp(glyphs.count, outlines)))
        tables.append(("name", name(spec)))
        tables.append(("post", post(spec)))
        return assemble(tables + layout(spec, glyphs))
    }

    /// OpenType à contours PostScript (table CFF) : les cubiques sont gardées telles quelles.
    static func otf(_ spec: FontSpec) -> Data {
        let glyphs = prepared(spec)
        let boxes = glyphs.map { box($0.path) }
        let fontBox = boxes.reduce(nil as Box?) { acc, b in b.empty ? acc : (acc.map { $0.union(b) } ?? b) } ?? Box()
        var tables: [(String, Data)] = []
        tables.append(("CFF ", cff(spec, glyphs, fontBox)))
        tables.append(("OS/2", os2(spec, glyphs, fontBox)))
        tables.append(("cmap", cmap(glyphs)))
        tables.append(("head", head(spec, fontBox)))
        tables.append(("hhea", hhea(spec, glyphs, boxes, fontBox)))
        tables.append(("hmtx", hmtx(glyphs, boxes)))
        var maxp = Data(); maxp.u32(0x0000_5000); maxp.u16(UInt16(glyphs.count))
        tables.append(("maxp", maxp))
        tables.append(("name", name(spec)))
        tables.append(("post", post(spec)))
        return assemble(tables + layout(spec, glyphs), version: 0x4F54_544F)
    }

    static func box(_ p: CGPath) -> Box {
        let b = p.boundingBoxOfPath
        guard !b.isNull, !b.isInfinite, b.width > 0 || b.height > 0 else { return Box() }
        return Box(xMin: Int(floor(b.minX)), yMin: Int(floor(b.minY)), xMax: Int(ceil(b.maxX)), yMax: Int(ceil(b.maxY)), empty: false)
    }

    /// Tables de mise en forme : substitutions contextuelles (GSUB) et crénage (kern).
    static func layout(_ spec: FontSpec, _ glyphs: [FontGlyph]) -> [(String, Data)] {
        var gid: [String: Int] = [:]
        for (i, g) in glyphs.enumerated() where gid[g.name] == nil { gid[g.name] = i }
        var t: [(String, Data)] = []
        if let g = gsub(spec.gsub, gid) { t.append(("GSUB", g)) }
        if let k = kern(spec.kern, gid) { t.append(("kern", k)) }
        return t
    }

    // MARK: contours

    struct QPoint { var x: Int; var y: Int; var on: Bool }
    struct Box { var xMin = 0, yMin = 0, xMax = 0, yMax = 0, empty = true
        func union(_ b: Box) -> Box { Box(xMin: min(xMin, b.xMin), yMin: min(yMin, b.yMin), xMax: max(xMax, b.xMax), yMax: max(yMax, b.yMax), empty: false) } }

    /// CGPath (lignes, quadratiques, cubiques) → contours TrueType (points sur / hors courbe).
    static func quadContours(_ path: CGPath, tolerance: Double = 1.0) -> [[QPoint]] {
        var contours: [[QPoint]] = [], cur: [QPoint] = [], start = CGPoint.zero, last = CGPoint.zero
        func on(_ p: CGPoint) { cur.append(QPoint(x: Int(p.x.rounded()), y: Int(p.y.rounded()), on: true)) }
        func off(_ p: CGPoint) { cur.append(QPoint(x: Int(p.x.rounded()), y: Int(p.y.rounded()), on: false)) }
        func finish() {
            // Retire le dernier point s'il double le premier (contour fermé).
            if cur.count > 1, let f = cur.first, let l = cur.last, f.on, l.on, f.x == l.x, f.y == l.y { cur.removeLast() }
            if cur.count >= 3 { contours.append(cur) }
            cur = []
        }
        path.applyWithBlock { el in
            let p = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint: finish(); start = p[0]; last = p[0]; on(p[0])
            case .addLineToPoint: on(p[0]); last = p[0]
            case .addQuadCurveToPoint: off(p[0]); on(p[1]); last = p[1]
            case .addCurveToPoint:
                for (c, e) in cubicToQuads(last, p[0], p[1], p[2], tolerance) { off(c); on(e) }
                last = p[2]
            case .closeSubpath: if last != start { on(start) }; last = start; finish()
            @unknown default: break
            }
        }
        finish()
        return contours
    }

    /// Une cubique approchée par n quadratiques, n choisi pour rester sous `tol` unités.
    static func cubicToQuads(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, _ tol: Double) -> [(CGPoint, CGPoint)] {
        let dx = p3.x - 3 * c2.x + 3 * c1.x - p0.x, dy = p3.y - 3 * c2.y + 3 * c1.y - p0.y
        let err = (dx * dx + dy * dy).squareRoot() * 3.squareRoot() / 36
        let n = max(1, min(16, Int(ceil(pow(err / tol, 1.0 / 3.0)))))
        var out: [(CGPoint, CGPoint)] = []
        func pt(_ t: Double) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u * u * u * p0.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p3.x,
                           y: u * u * u * p0.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p3.y)
        }
        func d(_ t: Double) -> CGPoint {   // dérivée
            let u = 1 - t
            return CGPoint(x: 3 * u * u * (c1.x - p0.x) + 6 * u * t * (c2.x - c1.x) + 3 * t * t * (p3.x - c2.x),
                           y: 3 * u * u * (c1.y - p0.y) + 6 * u * t * (c2.y - c1.y) + 3 * t * t * (p3.y - c2.y))
        }
        for i in 0..<n {
            let t0 = Double(i) / Double(n), t1 = Double(i + 1) / Double(n), h = t1 - t0
            let a = pt(t0), b = pt(t1), da = d(t0), db = d(t1)
            // Point de contrôle : moyenne des deux prolongements des tangentes (sous-cubique de longueur h).
            let qa = CGPoint(x: a.x + da.x * h * 0.5, y: a.y + da.y * h * 0.5)
            let qb = CGPoint(x: b.x - db.x * h * 0.5, y: b.y - db.y * h * 0.5)
            out.append((CGPoint(x: (qa.x + qb.x) / 2, y: (qa.y + qb.y) / 2), b))
        }
        return out
    }

    static func notdef(_ s: FontSpec) -> FontGlyph {
        // Boîte vide : contour extérieur horaire, trou antihoraire (convention TrueType, y vers le haut).
        let w = s.upm / 2, t = s.upm / 20, p = CGMutablePath()
        func rect(_ r: CGRect, clockwise: Bool) {
            let a = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY)]
            let q = clockwise ? a : a.reversed()
            p.move(to: q[0]); q.dropFirst().forEach { p.addLine(to: $0) }; p.closeSubpath()
        }
        rect(CGRect(x: t, y: 0, width: w - 2 * t, height: s.capHeight), clockwise: true)
        rect(CGRect(x: 2 * t, y: t, width: w - 4 * t, height: s.capHeight - 2 * t), clockwise: false)
        return FontGlyph(name: ".notdef", unicodes: [], advance: w, path: p)
    }

    // MARK: tables

    static func glyfLoca(_ outlines: [[[QPoint]]]) -> (Data, Data, [Box]) {
        var glyf = Data(), loca = Data(), boxes: [Box] = []
        for contours in outlines {
            loca.u32(UInt32(glyf.count))
            let pts = contours.flatMap { $0 }
            guard !pts.isEmpty else { boxes.append(Box()); continue }
            let b = Box(xMin: pts.map(\.x).min()!, yMin: pts.map(\.y).min()!, xMax: pts.map(\.x).max()!, yMax: pts.map(\.y).max()!, empty: false)
            boxes.append(b)
            var g = Data()
            g.i16(Int16(contours.count)); g.i16(Int16(clamping: b.xMin)); g.i16(Int16(clamping: b.yMin)); g.i16(Int16(clamping: b.xMax)); g.i16(Int16(clamping: b.yMax))
            var end = -1
            for c in contours { end += c.count; g.u16(UInt16(clamping: end)) }
            g.u16(0)                                   // pas d'instructions
            // Écarts courts sur un octet et drapeaux répétés, comme le prévoit le format.
            var flags: [UInt8] = [], xs = Data(), ys = Data(), px = 0, py = 0
            func put(_ d: Int, _ o: inout Data, _ short: UInt8, _ same: UInt8) -> UInt8 {
                if d == 0 { return same }
                if abs(d) < 256 { o.append(UInt8(abs(d))); return short | (d > 0 ? same : 0) }
                o.i16(Int16(clamping: d)); return 0
            }
            for p in pts { flags.append((p.on ? 1 : 0) | put(p.x - px, &xs, 2, 16) | put(p.y - py, &ys, 4, 32)); px = p.x; py = p.y }
            var i = 0
            while i < flags.count {
                var r = 0
                while r < 255, i + r + 1 < flags.count, flags[i + r + 1] == flags[i] { r += 1 }
                if r > 1 { g.append(flags[i] | 8); g.append(UInt8(r)) } else { r = 0; g.append(flags[i]) }
                i += r + 1
            }
            g.append(xs); g.append(ys)
            while g.count % 4 != 0 { g.append(0) }
            glyf.append(g)
        }
        loca.u32(UInt32(glyf.count))
        return (glyf, loca, boxes)
    }

    static func head(_ s: FontSpec, _ b: Box) -> Data {
        var d = Data()
        d.u32(0x0001_0000)
        let rev = Double(s.version) ?? 1; d.u32(UInt32(rev * 65536))
        d.u32(0)                         // checkSumAdjustment, calculé à l'assemblage
        d.u32(0x5F0F_3CF5)
        d.u16(0x000B)                    // ligne de base y=0, approche gauche x=0, ppem entiers
        d.u16(UInt16(s.upm))
        let now = Int64(Date().timeIntervalSince1970) + 2_082_844_800
        d.i64(now); d.i64(now)
        d.i16(Int16(clamping: b.xMin)); d.i16(Int16(clamping: b.yMin)); d.i16(Int16(clamping: b.xMax)); d.i16(Int16(clamping: b.yMax))
        d.u16(0); d.u16(8); d.i16(2); d.i16(1); d.i16(0)
        return d
    }

    static func hhea(_ s: FontSpec, _ g: [FontGlyph], _ boxes: [Box], _ fb: Box) -> Data {
        var d = Data()
        d.u32(0x0001_0000); d.i16(Int16(s.ascender)); d.i16(Int16(s.descender)); d.i16(Int16(s.lineGap))
        d.u16(UInt16(clamping: g.map(\.advance).max() ?? 0))
        let real = zip(g, boxes).filter { !$0.1.empty }
        d.i16(Int16(clamping: real.map { $0.1.xMin }.min() ?? 0))
        d.i16(Int16(clamping: real.map { $0.0.advance - $0.1.xMax }.min() ?? 0))
        d.i16(Int16(clamping: real.map { $0.1.xMax }.max() ?? 0))
        d.i16(1); d.i16(0); d.i16(0); d.i16(0); d.i16(0); d.i16(0); d.i16(0); d.i16(0)
        d.u16(UInt16(g.count))
        return d
    }

    static func hmtx(_ g: [FontGlyph], _ boxes: [Box]) -> Data {
        var d = Data()
        for (gl, b) in zip(g, boxes) { d.u16(UInt16(clamping: max(0, gl.advance))); d.i16(Int16(clamping: b.empty ? 0 : b.xMin)) }
        return d
    }

    static func maxp(_ n: Int, _ outlines: [[[QPoint]]]) -> Data {
        var d = Data()
        d.u32(0x0001_0000); d.u16(UInt16(n))
        d.u16(UInt16(outlines.map { $0.reduce(0) { $0 + $1.count } }.max() ?? 0))
        d.u16(UInt16(outlines.map(\.count).max() ?? 0))
        d.u16(0); d.u16(0); d.u16(2); d.u16(0); d.u16(0); d.u16(0); d.u16(0); d.u16(0); d.u16(0); d.u16(0); d.u16(0)
        return d
    }

    static func cmap(_ g: [FontGlyph]) -> Data {
        var map: [UInt32: Int] = [:]
        for (i, gl) in g.enumerated() {
            for u in gl.unicodes where map[u] == nil && u & 0xFFFE != 0xFFFE && !(0xFDD0...0xFDEF).contains(u) && !(0xD800...0xDFFF).contains(u) && u <= 0x10FFFF { map[u] = i }
        }
        let bmp = map.keys.filter { $0 <= 0xFFFF }.sorted()
        // Format 4 : un segment par suite de codes consécutifs dont les indices se suivent aussi.
        var segs: [(UInt16, UInt16, Int)] = []   // début, fin, delta
        for u in bmp {
            let delta = map[u]! - Int(u)
            if let l = segs.last, Int(l.1) + 1 == Int(u), l.2 == delta { segs[segs.count - 1].1 = UInt16(u) }
            else { segs.append((UInt16(u), UInt16(u), delta)) }
        }
        segs.append((0xFFFF, 0xFFFF, 1))
        let n = segs.count
        var f4 = Data()
        let len = 16 + n * 8
        f4.u16(4); f4.u16(UInt16(len)); f4.u16(0); f4.u16(UInt16(n * 2))
        var sr = 1, es = 0; while sr * 2 <= n { sr *= 2; es += 1 }
        f4.u16(UInt16(sr * 2)); f4.u16(UInt16(es)); f4.u16(UInt16(n * 2 - sr * 2))
        for s in segs { f4.u16(s.1) }
        f4.u16(0)
        for s in segs { f4.u16(s.0) }
        for s in segs { f4.u16(UInt16(truncatingIfNeeded: s.2)) }
        for _ in segs { f4.u16(0) }
        // Format 12 : toutes les correspondances (codes hors BMP compris).
        var f12 = Data(), groups: [(UInt32, UInt32, UInt32)] = []
        for u in map.keys.sorted() {
            let gid = UInt32(map[u]!)
            if let l = groups.last, l.1 + 1 == u, l.2 + (u - l.0) == gid { groups[groups.count - 1].1 = u }
            else { groups.append((u, u, gid)) }
        }
        f12.u16(12); f12.u16(0); f12.u32(UInt32(16 + groups.count * 12)); f12.u32(0); f12.u32(UInt32(groups.count))
        for g in groups { f12.u32(g.0); f12.u32(g.1); f12.u32(g.2) }
        var d = Data()
        d.u16(0); d.u16(3)
        let o4 = 4 + 3 * 8, o12 = o4 + f4.count
        d.u16(0); d.u16(3); d.u32(UInt32(o4))      // Unicode BMP
        d.u16(0); d.u16(4); d.u32(UInt32(o12))     // Unicode complet
        d.u16(3); d.u16(1); d.u32(UInt32(o4))      // Windows BMP
        d.append(f4); d.append(f12)
        return d
    }

    static func name(_ s: FontSpec) -> Data {
        let recs: [(UInt16, String)] = [(1, s.family), (2, s.style), (3, "mFONTS: \(s.family) \(s.style) \(s.version)"), (4, "\(s.family) \(s.style)"),
                                         (5, "Version \(s.version)" + (s.linked ? linkedMark : "")), (6, postScriptName(s.family) + "-" + s.style.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })]
        var strings = Data(), d = Data()
        d.u16(0); d.u16(UInt16(recs.count)); d.u16(UInt16(6 + recs.count * 12))
        for (id, str) in recs {
            let b = String(str.utf16.prefix(200)).flatMap { $0.data(using: .utf16BigEndian) } ?? Data()
            d.u16(3); d.u16(1); d.u16(0x0409); d.u16(id); d.u16(UInt16(b.count)); d.u16(UInt16(strings.count))
            strings.append(b)
        }
        d.append(strings)
        return d
    }

    /// Nom PostScript : lettres latines sans accents + empreinte du nom complet, pour que « Zoé », « Zo » et « zoé » restent distincts.
    static func postScriptName(_ family: String) -> String {
        let latin = (family.applyingTransform(.toLatin, reverse: false) ?? family).applyingTransform(.stripDiacritics, reverse: false) ?? family
        let base = String(latin.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(20))
        return (base.isEmpty ? "MonEcriture" : base) + fingerprint(family)
    }
    static func fingerprint(_ s: String) -> String {
        var h: UInt32 = 2_166_136_261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return String(format: "%06X", h & 0xFFFFFF)
    }

    static func post(_ s: FontSpec) -> Data {
        var d = Data()
        d.u32(0x0003_0000); d.i32(Int32(s.italicAngle * 65536)); d.i16(Int16(-s.upm / 10)); d.i16(Int16(s.upm / 20))
        d.u32(0); d.u32(0); d.u32(0); d.u32(0); d.u32(0)
        return d
    }

    static func os2(_ s: FontSpec, _ g: [FontGlyph], _ fb: Box) -> Data {
        var d = Data()
        let adv = g.filter { $0.advance > 0 }.map(\.advance)
        let codes = g.flatMap(\.unicodes).filter { $0 <= 0xFFFF }
        d.u16(4); d.i16(Int16(adv.isEmpty ? 0 : adv.reduce(0, +) / adv.count)); d.u16(400); d.u16(5); d.u16(0)
        let u = s.upm
        for v in [u * 65 / 100, u * 60 / 100, 0, u * 7 / 100, u * 65 / 100, u * 60 / 100, 0, u * 48 / 100, u * 5 / 100, u * 26 / 100] { d.i16(Int16(v)) }
        d.i16(0)                                   // sFamilyClass
        d.append(Data(count: 10))                  // PANOSE
        d.u32(0b11); d.u32(0); d.u32(0); d.u32(0)  // Basic Latin + Latin-1
        d.append("MFNT".data(using: .ascii)!)
        d.u16(0x40 | 0x80)                         // REGULAR, USE_TYPO_METRICS
        d.u16(UInt16(codes.min() ?? 32)); d.u16(UInt16(codes.max() ?? 32))
        d.i16(Int16(s.ascender)); d.i16(Int16(s.descender)); d.i16(Int16(s.lineGap))
        d.u16(UInt16(max(s.ascender, fb.yMax))); d.u16(UInt16(max(-s.descender, -fb.yMin)))
        d.u32(1); d.u32(0)                         // page de code Latin 1
        d.i16(Int16(s.xHeight)); d.i16(Int16(s.capHeight)); d.u16(0); d.u16(32); d.u16(s.gsub.chains.isEmpty ? 0 : s.linked ? 3 : 2)   // usMaxContext : glyphe + contexte de calt
        return d
    }

    // MARK: assemblage

    static func checksum(_ d: Data) -> UInt32 {
        var sum: UInt32 = 0, i = 0
        let b = [UInt8](d)
        while i < b.count {
            var w: UInt32 = 0
            for k in 0..<4 { w = (w << 8) | UInt32(i + k < b.count ? b[i + k] : 0) }
            sum &+= w; i += 4
        }
        return sum
    }

    static func assemble(_ tables: [(String, Data)], version: UInt32 = 0x0001_0000) -> Data {
        let sorted = tables.sorted { $0.0 < $1.0 }, n = sorted.count
        var d = Data()
        d.u32(version); d.u16(UInt16(n))
        var sr = 1, es = 0; while sr * 2 <= n { sr *= 2; es += 1 }
        d.u16(UInt16(sr * 16)); d.u16(UInt16(es)); d.u16(UInt16(n * 16 - sr * 16))
        var offset = 12 + n * 16, body = Data(), headOffset = 0
        for (tag, t) in sorted {
            d.append(tag.data(using: .ascii)!); d.u32(checksum(t)); d.u32(UInt32(offset)); d.u32(UInt32(t.count))
            if tag == "head" { headOffset = offset }
            var p = t; while p.count % 4 != 0 { p.append(0) }
            body.append(p); offset += p.count
        }
        d.append(body)
        let adj = 0xB1B0_AFBA &- checksum(d)
        d.replaceSubrange(headOffset + 8..<headOffset + 12, with: withUnsafeBytes(of: adj.bigEndian) { Data($0) })
        return d
    }
}

// MARK: - GSUB, kern

extension FontWriter {
    static func coverage(_ g: [Int]) -> Data {
        var d = Data(); d.u16(1); d.u16(UInt16(g.count)); for x in g { d.u16(UInt16(x)) }
        return d
    }

    static func lookup(_ type: UInt16, _ subs: [Data]) -> Data {
        var d = Data(); d.u16(type); d.u16(0); d.u16(UInt16(subs.count))
        var o = 6 + 2 * subs.count
        for s in subs { d.u16(UInt16(o)); o += s.count }
        for s in subs { d.append(s) }
        return d
    }

    static func gsub(_ s: GSUBSpec, _ gid: [String: Int]) -> Data? {
        guard !s.chains.isEmpty else { return nil }
        var lookups: [Data] = [], chainIdx: [Int] = []
        for m in s.singles {
            var pairs: [Int: Int] = [:]
            for (k, v) in m { if let a = gid[k], let b = gid[v] { pairs[a] = b } }
            let keys = pairs.keys.sorted()
            var st = Data(); st.u16(2); st.u16(UInt16(6 + 2 * keys.count)); st.u16(UInt16(keys.count))
            for k in keys { st.u16(UInt16(pairs[k]!)) }
            st.append(coverage(keys))
            lookups.append(lookup(1, [st]))
        }
        for rules in s.chains {
            let subs: [Data] = rules.compactMap { r in
                func ids(_ set: Set<String>) -> [Int] { Array(Set(set.compactMap { gid[$0] })).sorted() }
                let back = r.backtrack.map(ids), inp = ids(r.input), ahead = r.lookahead.map(ids)
                guard !inp.isEmpty, (r.lookup ?? 0) < s.singles.count, !back.contains(where: \.isEmpty), !ahead.contains(where: \.isEmpty) else { return nil }
                let covs = back + [inp] + ahead
                var o = 2 + 2 + 2 * back.count + 2 + 2 + 2 + 2 * ahead.count + 2 + (r.lookup == nil ? 0 : 4), offs: [Int] = [], body = Data()
                for c in covs { offs.append(o); let cd = coverage(c); body.append(cd); o += cd.count }
                var st = Data(); st.u16(3)
                st.u16(UInt16(back.count)); for i in 0..<back.count { st.u16(UInt16(offs[i])) }
                st.u16(1); st.u16(UInt16(offs[back.count]))
                st.u16(UInt16(ahead.count)); for i in 0..<ahead.count { st.u16(UInt16(offs[back.count + 1 + i])) }
                if let l = r.lookup { st.u16(1); st.u16(0); st.u16(UInt16(l)) } else { st.u16(0) }
                st.append(body)
                return st
            }
            if !subs.isEmpty { chainIdx.append(lookups.count); lookups.append(lookup(6, subs)) }
        }
        guard !chainIdx.isEmpty else { return nil }
        guard lookups.allSatisfy({ $0.count < 60_000 }), lookups.reduce(0, { $0 + $1.count }) < 60_000 else { return nil }   // offsets sur 16 bits
        var ll = Data(); ll.u16(UInt16(lookups.count))
        var off = 2 + 2 * lookups.count
        for l in lookups { ll.u16(UInt16(off)); off += l.count }
        for l in lookups { ll.append(l) }
        var fl = Data(); fl.u16(1); fl.append("calt".data(using: .ascii)!); fl.u16(8)
        fl.u16(0); fl.u16(UInt16(chainIdx.count)); for i in chainIdx { fl.u16(UInt16(i)) }
        var script = Data(); script.u16(4); script.u16(0)                       // LangSys par défaut, juste après
        script.u16(0); script.u16(0xFFFF); script.u16(1); script.u16(0)        // une fonction : calt
        var sl = Data(); sl.u16(2)
        sl.append("DFLT".data(using: .ascii)!); sl.u16(14)
        sl.append("latn".data(using: .ascii)!); sl.u16(UInt16(14 + script.count))
        sl.append(script); sl.append(script)
        var d = Data(); d.u16(1); d.u16(0)
        d.u16(10); d.u16(UInt16(10 + sl.count)); d.u16(UInt16(10 + sl.count + fl.count))
        d.append(sl); d.append(fl); d.append(ll)
        return d
    }

    static func kern(_ pairs: [(String, String, Int)], _ gid: [String: Int]) -> Data? {
        var map: [UInt32: Int] = [:]
        for (a, b, v) in pairs { if let x = gid[a], let y = gid[b], v != 0 { map[UInt32(x) << 16 | UInt32(y)] = v } }
        let keys = Array(map.keys.sorted().prefix(10_000))
        guard !keys.isEmpty else { return nil }
        let n = keys.count
        var d = Data(); d.u16(0); d.u16(1)
        d.u16(0); d.u16(UInt16(14 + 6 * n)); d.u16(0x0001)
        var sr = 1, es = 0; while sr * 2 <= n { sr *= 2; es += 1 }
        d.u16(UInt16(n)); d.u16(UInt16(sr * 6)); d.u16(UInt16(es)); d.u16(UInt16(n * 6 - sr * 6))
        for k in keys { d.u32(k); d.i16(Int16(clamping: map[k]!)) }
        return d
    }
}

// MARK: - CFF (contours PostScript)

extension FontWriter {
    static func cffIndex(_ items: [Data]) -> Data {
        var d = Data(); d.u16(UInt16(items.count))
        guard !items.isEmpty else { return d }
        let total = items.reduce(0) { $0 + $1.count } + 1
        let os = total <= 0xFF ? 1 : total <= 0xFFFF ? 2 : total <= 0xFF_FFFF ? 3 : 4
        d.append(UInt8(os))
        func put(_ v: Int) { for k in stride(from: os - 1, through: 0, by: -1) { d.append(UInt8((v >> (8 * k)) & 0xFF)) } }
        var o = 1; put(o)
        for it in items { o += it.count; put(o) }
        for it in items { d.append(it) }
        return d
    }

    /// Entier codé comme dans les dictionnaires et les charstrings (1, 2 ou 3 octets).
    static func num(_ v: Int) -> [UInt8] {
        if v >= -107 && v <= 107 { return [UInt8(v + 139)] }
        if v >= 108 && v <= 1131 { let w = v - 108; return [UInt8((w >> 8) + 247), UInt8(w & 0xFF)] }
        if v >= -1131 && v <= -108 { let w = -v - 108; return [UInt8((w >> 8) + 251), UInt8(w & 0xFF)] }
        let c = UInt16(bitPattern: Int16(clamping: v)); return [28, UInt8(c >> 8), UInt8(c & 0xFF)]
    }
    /// Réel de dictionnaire CFF (quartets BCD).
    static func real(_ v: Double) -> [UInt8] {
        var q: [UInt8] = []
        for c in String(format: "%.10g", v) {
            switch c {
            case "0"..."9": q.append(UInt8(String(c))!)
            case ".": q.append(0xA)
            case "-": q.append(0xE)
            case "e", "E": q.append(0xB)
            default: break
            }
        }
        // « e- » → quartet 0xC
        var r: [UInt8] = []; var i = 0
        while i < q.count { if q[i] == 0xB, i + 1 < q.count, q[i + 1] == 0xE { r.append(0xC); i += 2 } else { r.append(q[i]); i += 1 } }
        r.append(0xF); if r.count % 2 == 1 { r.append(0xF) }
        var out: [UInt8] = [30]
        for k in stride(from: 0, to: r.count, by: 2) { out.append(r[k] << 4 | r[k + 1]) }
        return out
    }
    static func num5(_ v: Int) -> [UInt8] { let u = UInt32(bitPattern: Int32(v)); return [29, UInt8(u >> 24), UInt8((u >> 16) & 0xFF), UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)] }

    /// Charstring Type 2 : chasse en tête, rmoveto / rlineto / rrcurveto, fin par endchar.
    static func charstring(_ g: FontGlyph) -> Data {
        var out: [UInt8] = [], cx = 0, cy = 0, widthDone = false
        var last = CGPoint.zero, start = CGPoint.zero
        func r(_ v: CGFloat) -> Int { Int(v.rounded()) }
        func width() { if !widthDone { out += num(g.advance); widthDone = true } }
        func curve(_ c1: CGPoint, _ c2: CGPoint, _ e: CGPoint) {
            let x1 = r(c1.x), y1 = r(c1.y), x2 = r(c2.x), y2 = r(c2.y), x3 = r(e.x), y3 = r(e.y)
            for v in [x1 - cx, y1 - cy, x2 - x1, y2 - y1, x3 - x2, y3 - y2] { out += num(v) }
            out.append(8); cx = x3; cy = y3
        }
        g.path.applyWithBlock { el in
            let p = el.pointee.points
            switch el.pointee.type {
            case .moveToPoint:
                width()
                let x = r(p[0].x), y = r(p[0].y)
                out += num(x - cx); out += num(y - cy); out.append(21)
                cx = x; cy = y; last = p[0]; start = p[0]
            case .addLineToPoint:
                let x = r(p[0].x), y = r(p[0].y)
                if x != cx || y != cy { out += num(x - cx); out += num(y - cy); out.append(5); cx = x; cy = y }
                last = p[0]
            case .addQuadCurveToPoint:
                let c = p[0], e = p[1]
                curve(CGPoint(x: last.x + (c.x - last.x) * 2 / 3, y: last.y + (c.y - last.y) * 2 / 3),
                      CGPoint(x: e.x + (c.x - e.x) * 2 / 3, y: e.y + (c.y - e.y) * 2 / 3), e)
                last = e
            case .addCurveToPoint: curve(p[0], p[1], p[2]); last = p[2]
            case .closeSubpath: last = start      // fermeture implicite en CFF ; le point courant reste le dernier émis
            @unknown default: break
            }
        }
        width()
        out.append(14)
        return Data(out)
    }

    static func cff(_ spec: FontSpec, _ glyphs: [FontGlyph], _ fb: Box) -> Data {
        let ps = postScriptName(spec.family) + "-" + spec.style.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let names = glyphs.dropFirst().map { Data(String($0.name.filter { $0.isASCII }.prefix(63)).utf8) }
        let strings = cffIndex(names)
        let gsubrs = cffIndex([])
        var charset = Data([0]); for i in 0..<names.count { charset.u16(UInt16(391 + i)) }
        let chars = cffIndex(glyphs.map(charstring))
        let priv = Data(num(0) + [20] + num(0) + [21])
        func top(_ cs: Int, _ ch: Int, _ pv: Int) -> Data {
            var t: [UInt8] = []
            for v in [fb.xMin, fb.yMin, fb.xMax, fb.yMax] { t += num(v) }
            t.append(5)
            t += num5(cs); t.append(15)
            t += num5(ch); t.append(17)
            t += num5(priv.count) + num5(pv); t.append(18)
            if spec.upm != 1000 {   // matrice par défaut = 1/1000
                for v in [1.0 / Double(spec.upm), 0, 0, 1.0 / Double(spec.upm), 0, 0] { t += real(v) }
                t += [12, 7]
            }
            return Data(t)
        }
        let header = Data([1, 0, 4, 4])
        let nameIdx = cffIndex([Data(ps.utf8)])
        let topLen = cffIndex([top(0, 0, 0)]).count
        let base = header.count + nameIdx.count + topLen + strings.count + gsubrs.count
        let csOff = base, chOff = csOff + charset.count, pvOff = chOff + chars.count
        var d = header; d.append(nameIdx); d.append(cffIndex([top(csOff, chOff, pvOff)])); d.append(strings); d.append(gsubrs)
        d.append(charset); d.append(chars); d.append(priv)
        return d
    }
}

// MARK: - WOFF2

extension FontWriter {
    /// WOFF2 d'une police OpenType/CFF assemblée (sans transformation de tables, compression Brotli).
    static func woff2(_ sfnt: Data) -> Data? {
        let b = [UInt8](sfnt)
        guard b.count >= 12 else { return nil }
        func u16(_ o: Int) -> Int { Int(b[o]) << 8 | Int(b[o + 1]) }
        func u32(_ o: Int) -> Int { u16(o) << 16 | u16(o + 2) }
        let n = u16(4)
        guard b.count >= 12 + 16 * n else { return nil }
        var tables: [(String, Data)] = []
        for i in 0..<n {
            let r = 12 + 16 * i, off = u32(r + 8), len = u32(r + 12)
            guard off + len <= b.count, let tag = String(bytes: b[r..<r + 4], encoding: .ascii) else { return nil }
            tables.append((tag, sfnt.subdata(in: off..<off + len)))
        }
        guard !tables.contains(where: { $0.0 == "glyf" }) else { return nil }
        let known = ["cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post", "cvt ", "fpgm", "glyf", "loca", "prep", "CFF ", "VORG", "EBDT",
                     "EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea", "vmtx", "BASE", "GDEF", "GPOS", "GSUB"]
        func base128(_ v: Int) -> [UInt8] {
            var g: [UInt8] = [UInt8(v & 0x7F)], x = v >> 7
            while x > 0 { g.insert(UInt8(x & 0x7F) | 0x80, at: 0); x >>= 7 }
            return g
        }
        var dir = Data(), stream = Data(), total = 12 + 16 * n
        for (tag, t) in tables {
            if let k = known.firstIndex(of: tag) { dir.append(UInt8(k)) } else { dir.append(63); dir.append(tag.data(using: .ascii)!) }
            dir.append(contentsOf: base128(t.count))
            stream.append(t); total += (t.count + 3) & ~3
        }
        guard let comp = brotli(stream) else { return nil }
        var h = Data()
        h.u32(0x774F_4632); h.u32(UInt32(u32(0))); h.u32(0); h.u16(UInt16(n)); h.u16(0)
        h.u32(UInt32(total)); h.u32(UInt32(comp.count)); h.u16(1); h.u16(0)
        for _ in 0..<5 { h.u32(0) }
        var out = h; out.append(dir); out.append(comp)
        while out.count % 4 != 0 { out.append(0) }
        out.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(out.count).bigEndian) { Data($0) })
        return out
    }

    static func brotli(_ d: Data) -> Data? {
        let cap = d.count + d.count / 2 + 4096
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { o in
            d.withUnsafeBytes { i in
                compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, cap, i.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_BROTLI)
            }
        }
        return n > 0 ? out.prefix(n) : nil
    }
}

extension Data {
    mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func i16(_ v: Int16) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func i32(_ v: Int32) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func i64(_ v: Int64) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
}
