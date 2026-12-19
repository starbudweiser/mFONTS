// mFONTS — import d'un fichier .mplume (tracés au stylet envoyés par l'appli mPLUME).
// Format : JSON UTF-8, coordonnées en mm, y vers le bas, y = 0 sur la ligne de base ; points [x, y, t, pression, inclinaison].
import Foundation
import CoreGraphics

struct MPlumeFile: Decodable {
    struct Pen: Decodable { var widthMM: Double?; var pressureMean: Double?; var xHeightMM: Double? }
    struct Trace: Decodable { var strokes: [[[Double]]] }
    struct Glyph: Decodable { var char: String; var traces: [Trace] }
    struct Line: Decodable { var model: String?; var strokes: [[[Double]]] }
    struct Metrics: Decodable { var xHeightMM: Double?; var capHeightMM: Double?; var descenderMM: Double? }
    var format: String
    var version: Int
    var lang: String?
    var name: String?
    var pen: Pen?
    var glyphs: [Glyph]
    var text: [Line]?
    var metrics: Metrics?
}

enum PlumeError: Error, CustomStringConvertible {
    case tooBig, badFormat, newer, empty
    var description: String {
        switch self {
        case .tooBig: return L.t("ate.err.plume.big")
        case .badFormat: return L.t("ate.err.plume.format")
        case .newer: return L.t("ate.err.plume.version")
        case .empty: return L.t("ate.err.plume.empty")
        }
    }
}

enum PlumeImport {
    static let face = 3                       // rang de la tablette parmi les sources (après les feuilles scannées)
    static let maxBytes = 16 << 20
    static let maxGlyphs = 300, maxStrokes = 300, maxPoints = 5000, maxTotalPoints = 1_000_000, maxLines = 16
    /// Budgets contre un fichier piégé : taille d'un tracé (mm), longueur d'encre (mm), pixels d'un raster.
    static let maxGlyphMM = 40.0, maxLineMM = 400.0, maxLineHeightMM = 60.0
    static let maxTraceInk = 1500.0, maxLineInk = 15_000.0, maxTotalInk = 150_000.0
    static let maxGlyphPixels = 1_000_000, maxLinePixels = 3_000_000

    /// Lit un .mplume et calcule ses glyphes (hors du fil principal).
    static func read(_ url: URL) throws -> TypoBuilder.FaceGlyphs {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= maxBytes else { throw size == 0 ? PlumeError.badFormat : PlumeError.tooBig }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> TypoBuilder.FaceGlyphs {
        guard data.count <= maxBytes else { throw PlumeError.tooBig }
        // Avant le décodage : un fichier fait de crochets vides coûterait des Go une fois en mémoire.
        let brackets = data.withUnsafeBytes { b in b.reduce(0) { $0 + ($1 == 0x5B ? 1 : 0) } }
        guard brackets <= 1_500_000 else { throw PlumeError.tooBig }
        guard let f = try? JSONDecoder().decode(MPlumeFile.self, from: data), f.format == "mplume" else { throw PlumeError.badFormat }
        guard f.version <= 1 else { throw PlumeError.newer }
        guard f.glyphs.count <= maxGlyphs, (f.text?.count ?? 0) <= maxLines else { throw PlumeError.tooBig }
        var total = 0
        for g in f.glyphs { for t in g.traces.prefix(3) { guard t.strokes.count <= maxStrokes else { throw PlumeError.tooBig }; for s in t.strokes { total += s.count } } }
        for l in f.text ?? [] { guard l.strokes.count <= maxStrokes * 4 else { throw PlumeError.tooBig }; for s in l.strokes { total += s.count } }
        guard total <= maxTotalPoints else { throw PlumeError.tooBig }

        let xh = clean(f.metrics?.xHeightMM ?? f.pen?.xHeightMM, 3, 20) ?? TypoCell.xHeight
        let scale = TypoCell.xHeight / xh                          // ramène l'écriture à la hauteur d'x des cases
        let width = clean(f.pen?.widthMM, 0.1, 5) ?? 0.6
        let lang = TypoTemplate.langs.contains(f.lang ?? "") ? f.lang! : "fr"
        var out = TypoBuilder.FaceGlyphs(face: face, lang: lang)
        out.penMM = width * scale
        out.total = f.glyphs.count
        var seen = Set<String>(), ink = 0.0
        // Pour l'harmonisation : tous les tracés d'un caractère (les cases « e · 2 »… comprises), trois au plus, comme mPLUME.
        var pools: [(String, [Harmonize.Trace])] = [], poolIndex: [String: Int] = [:]
        for g in f.glyphs {
            // Un seul caractère composé (NFC), imprimable, du plan de base : un « é » décomposé ne doit pas remplacer le « e ».
            let ch = g.char.precomposedStringWithCanonicalMapping
            guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first, s.value >= 0x21, s.value <= 0xFFFF, !(0x7F...0x9F).contains(s.value),
                  !(0xFDD0...0xFDEF).contains(s.value), s.value & 0xFFFE != 0xFFFE, !(0xFE00...0xFE0F).contains(s.value), s.value != 0x200D,
                  !s.properties.isWhitespace, s.properties.generalCategory != .nonspacingMark else { continue }
            let clean = g.traces.prefix(3).map(sanitize).filter { !$0.isEmpty }
            if let i = poolIndex[ch] { pools[i].1 = Array((pools[i].1 + clean).prefix(3)) }
            else if !clean.isEmpty { poolIndex[ch] = pools.count; pools.append((ch, clean)) }
            guard seen.insert(ch).inserted else { continue }
            let traces = g.traces.prefix(3).compactMap { t -> FontGlyph? in
                guard let r = raster(t.strokes, width: width, k: 12, maxMM: maxGlyphMM, maxHeightMM: maxGlyphMM, maxInk: maxTraceInk, maxPixels: maxGlyphPixels) else { return nil }
                ink += r.length
                guard ink <= maxTotalInk else { return nil }
                return TypoBuilder.outline(r.cell(ch), origin: r.origin, baseline: 0, scale: scale, char: ch, alt: false)
            }
            guard ink <= maxTotalInk else { throw PlumeError.tooBig }
            guard let first = traces.first else { out.empty.append(ch); continue }
            out.glyphs.append((ch, first)); out.read += 1
            if traces.count > 1 {
                var alt = traces[1]; alt.name += ".alt"; alt.unicodes = []
                out.alts.append((ch, alt))
            }
        }
        var rowed: [[(Harmonize.Stroke, Int)]] = []
        if let lines = f.text, !lines.isEmpty {
            // Traits rangés dans leur ligne (fichiers des versions de mPLUME d'avant le 19/12/2026).
            rowed = lines.map { Harmonize.rerow($0.strokes.prefix(maxStrokes * 4).map { sanitize([$0]).first ?? [] }.filter { !$0.isEmpty }) }
            // Une ligne à la fois : rastérisée, analysée, libérée. Guides du texte : hauteur d'x de 4 mm.
            out.text = TypoBuilder.analyze(count: lines.count) { i in
                guard let r = raster(rowed[i].map(\.0), width: width, k: 8, maxMM: maxLineMM, maxHeightMM: maxLineHeightMM, maxInk: maxLineInk, maxPixels: maxLinePixels) else { return nil }
                ink += r.length
                guard ink <= maxTotalInk else { return nil }
                return TextInk(model: lines[i].model.map { String($0.prefix(300)) }, pxPerMM: r.k, w: r.w, h: r.h, ink: r.ink, baselineRow: -r.origin.y * r.k, xHeightPx: textXHeight * r.k)
            }
        }
        guard !out.glyphs.isEmpty || out.text != nil else { throw PlumeError.empty }

        // Tailles harmonisées (capitales 9 mm, hauteur d'x 6 mm) et approches d'après le blanc réel de chaque lettre.
        if let h = Harmonize.apply(pools) {
            var hz = TypoBuilder.Harmonized()
            let hScale = TypoCell.xHeight / (Harmonize.capMM / Harmonize.capX)
            var hInk = 0.0                          // budget d'encre à part : ces tracés doublent les bruts
            for (ch, _) in pools {
                let traces = (h[ch] ?? []).prefix(2).compactMap { t -> FontGlyph? in
                    guard let r = raster(t, width: width, k: 12, maxMM: maxGlyphMM, maxHeightMM: maxGlyphMM, maxInk: maxTraceInk, maxPixels: maxGlyphPixels) else { return nil }
                    hInk += r.length
                    guard hInk <= maxTotalInk else { return nil }
                    return TypoBuilder.outline(r.cell(ch), origin: r.origin, baseline: 0, scale: hScale, char: ch, alt: false)
                }
                guard hInk <= maxTotalInk else { throw PlumeError.tooBig }
                guard let first = traces.first else { continue }
                hz.glyphs.append((ch, first))
                if let s = Harmonize.sides(ch, first.path, xU: TypoBuilder.xU) { hz.sides[first.name] = s }
                if traces.count > 1 {
                    var alt = traces[1]; alt.name += ".alt"; alt.unicodes = []
                    hz.alts.append((ch, alt))
                    if let s = Harmonize.sides(ch, alt.path, xU: TypoBuilder.xU) { hz.sides[alt.name] = s }
                }
            }
            hz.spaceRatio = Harmonize.spaceRatio(rowed)
            if !hz.glyphs.isEmpty { out.harmonized = hz }
        }
        return out
    }

    /// Hauteur d'x des guides du texte de liaison (format .mplume) ; celle des caractères est dans `metrics`.
    static let textXHeight = TypoTextLine.xHeight

    /// Points gardés : au moins x et y, finis et raisonnables ; les traits vides sont retirés.
    static func sanitize(_ t: MPlumeFile.Trace) -> Harmonize.Trace { sanitize(t.strokes) }
    static func sanitize(_ strokes: [[[Double]]]) -> Harmonize.Trace {
        strokes.prefix(maxStrokes * 4).map { s in s.prefix(maxPoints).filter { $0.count >= 2 && $0[0].isFinite && $0[1].isFinite && abs($0[0]) < 1000 && abs($0[1]) < 1000 } }
            .filter { !$0.isEmpty }
    }

    static func clean(_ v: Double?, _ lo: Double, _ hi: Double) -> Double? {
        guard let v, v.isFinite else { return nil }
        return min(hi, max(lo, v))
    }

    struct Ink {
        let w: Int, h: Int, ink: [Float], n: Int, origin: CGPoint, k: Double, length: Double
        func cell(_ c: String) -> InkCell {
            InkCell(cell: TypoCell(face: PlumeImport.face, rect: .zero, char: c, variant: 1), pxPerMM: k, w: w, h: h, ink: ink, inkPixels: n)
        }
    }

    /// Tracés → encre (épaisseur selon la pression), à `k` pixels par mm au plus. Origine : coin haut-gauche du raster, en mm.
    /// Refusé (nil) si le tracé est trop grand ou trop long ; la résolution baisse pour tenir dans `maxPixels`.
    static func raster(_ strokes: [[[Double]]], width: Double, k k0: Double, maxMM: Double, maxHeightMM: Double, maxInk: Double, maxPixels: Int) -> Ink? {
        var pts: [[(CGPoint, Double)]] = []
        for s in strokes.prefix(maxStrokes * 4) {
            let p = s.prefix(maxPoints).compactMap { a -> (CGPoint, Double)? in
                guard a.count >= 2, a[0].isFinite, a[1].isFinite, abs(a[0]) < 1000, abs(a[1]) < 1000 else { return nil }
                let pr = a.count >= 4 && a[3].isFinite ? min(1, max(0, a[3])) : 0.5
                return (CGPoint(x: a[0], y: a[1]), pr)
            }
            if !p.isEmpty { pts.append(p) }
        }
        let all = pts.flatMap { $0.map(\.0) }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let minY = all.map(\.y).min(), let maxY = all.map(\.y).max(),
              maxX - minX <= maxMM, maxY - minY <= maxHeightMM else { return nil }
        var length = 0.0
        for s in pts where s.count > 1 { for i in 1..<s.count { length += hypot(s[i].0.x - s[i - 1].0.x, s[i].0.y - s[i - 1].0.y) } }
        guard length <= maxInk else { return nil }
        let m = width + 1
        let ox = minX - m, oy = minY - m
        let wmm = (maxX - minX) + 2 * m, hmm = (maxY - minY) + 2 * m
        let k = min(k0, (Double(maxPixels) / (wmm * hmm)).squareRoot())
        let W = Int(wmm * k), H = Int(hmm * k)
        guard W > 0, H > 0, W * H <= maxPixels,
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.translateBy(x: 0, y: Double(H)); ctx.scaleBy(x: k, y: -k); ctx.translateBy(x: -ox, y: -oy)
        ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for s in pts {
            if s.count == 1 {
                let r = width * (0.45 + 0.75 * s[0].1) / 2
                ctx.fillEllipse(in: CGRect(x: s[0].0.x - r, y: s[0].0.y - r, width: 2 * r, height: 2 * r)); continue
            }
            for i in 1..<s.count {
                ctx.setLineWidth(width * (0.45 + 0.75 * (s[i - 1].1 + s[i].1) / 2))
                ctx.move(to: s[i - 1].0); ctx.addLine(to: s[i].0); ctx.strokePath()
            }
        }
        guard let data = ctx.data else { return nil }
        let b = data.bindMemory(to: UInt8.self, capacity: W * H)
        var ink = [Float](repeating: 0, count: W * H), n = 0
        for i in 0..<(W * H) { let v = 1 - Float(b[i]) / 255; ink[i] = v; if v > 0.5 { n += 1 } }
        return Ink(w: W, h: H, ink: ink, n: n, origin: CGPoint(x: ox, y: oy), k: k, length: length)
    }
}
