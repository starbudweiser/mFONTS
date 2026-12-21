// mFONTS — moteur maison d'identification de police à partir d'une image.
// 1. Vision lit le texte et donne les lignes et les boîtes des caractères.
// 2. Chaque ligne est redressée, seuillée (Otsu), découpée en composantes connexes rattachées aux caractères lus.
// 3. Chaque lettre devient une signature : forme (TCD 8 × 8 d'une image 32 × 32 ajustée à la boîte) + mesures
//    rapportées à la hauteur de x (largeur, hauteur, haut, bas).
// 4. La même signature est calculée pour chaque police à partir de ses contours (index), puis comparée lettre à lettre.
// Aucune dépendance au catalogue : ce fichier sert aussi au banc d'essai en ligne de commande.
import Foundation
import CoreGraphics
import CoreText
import Vision
import Accelerate
import AppKit
import ImageIO

enum FM {
    static let chars: [Character] = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    static let nSlots = 62
    static let slotOf: [Character: Int] = { var d = [Character: Int](); for (i, c) in chars.enumerated() { d[c] = i }; return d }()
    /// Lettres de hauteur de x, capitales sans jambage, lettres posées sur la ligne de base.
    static let xhSet = Set("acemnorsuvwxz")
    static let capSet = Set("ABCDEFGHIKLMNOPRSTUVWXYZ")
    static let onBase = Set("abcdefhiklmnorstuvwxzABCDEFGHIKLMNOPRSTUVWXYZ")
    static let G = 32, K = 8, nCoef = 64, nMet = 4
    static let glyphBytes = nCoef + nMet
    static let faceBytes = nSlots * glyphBytes
    static let coefScale: Float = 250, dcShift: Float = 0.25, metScale: Float = 40

    static func quant(_ v: Float, _ s: Float) -> Int8 { Int8(max(-127, min(127, (v * s).rounded()))) }

    // MARK: TCD 2D (32 × 32 → 8 × 8 basses fréquences)

    private static let dct = vDSP.DCT(count: G, transformType: .II)!
    static func coefs(_ img: [Float]) -> [Float] {
        var rows = [Float](repeating: 0, count: G * G)
        img.withUnsafeBufferPointer { src in
            for r in 0..<G {
                let out = dct.transform(Array(src[(r * G)..<(r * G + G)]))
                for c in 0..<G { rows[c * G + r] = out[c] }          // transposé
            }
        }
        var res = [Float](repeating: 0, count: nCoef)
        for c in 0..<K {
            let out = dct.transform(Array(rows[(c * G)..<(c * G + G)]))   // colonne c de l'image
            for r in 0..<K { res[r * K + c] = out[r] / Float(G * G) }
        }
        return res
    }

    /// Image 64 × 64 (encre 0…1) → 32 × 32 par moyenne 2 × 2.
    static func half(_ b: UnsafePointer<UInt8>, _ bpr: Int) -> [Float] {
        var o = [Float](repeating: 0, count: G * G)
        for y in 0..<G { for x in 0..<G {
            let a = Int(b[(2 * y) * bpr + 2 * x]) + Int(b[(2 * y) * bpr + 2 * x + 1]) + Int(b[(2 * y + 1) * bpr + 2 * x]) + Int(b[(2 * y + 1) * bpr + 2 * x + 1])
            o[y * G + x] = Float(a) / 1020
        } }
        return o
    }

    /// Flou gaussien séparable (σ en pixels), bords répétés. Rien sous 0,3 pixel.
    static func gauss(_ a: inout [Float], _ w: Int, _ h: Int, _ sigma: CGFloat) {
        guard sigma >= 0.3, w > 0, h > 0 else { return }
        let r = max(1, Int((2.5 * sigma).rounded(.up)))
        let kern = (-r...r).map { Float(exp(-Double($0 * $0) / (2 * Double(sigma * sigma)))) }
        let ks = kern.reduce(0, +)
        var tmp = a
        for y in 0..<h { for x in 0..<w {
            var v: Float = 0
            for k in -r...r { v += kern[k + r] * a[y * w + min(w - 1, max(0, x + k))] }
            tmp[y * w + x] = v / ks
        } }
        for y in 0..<h { for x in 0..<w {
            var v: Float = 0
            for k in -r...r { v += kern[k + r] * tmp[min(h - 1, max(0, y + k)) * w + x] }
            a[y * w + x] = v / ks
        } }
    }

    /// Coefficients d'une lettre : image (encre 0…255, boîte w × h plus une marge d'un pixel) ajustée dans 56 px d'une toile 64 × 64.
    static func glyphCoefs(_ bytes: [UInt8], cw: Int, chh: Int, w: Int, h: Int, canvas g64: CGContext) -> [Float]? {
        guard let gb = g64.data?.assumingMemoryBound(to: UInt8.self), let prov = CGDataProvider(data: Data(bytes) as CFData),
              let gi = CGImage(width: cw, height: chh, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: cw, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        g64.interpolationQuality = .high
        g64.setFillColor(gray: 0, alpha: 1); g64.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let sc = 56 / CGFloat(max(w, h))
        // La boîte réelle (w × h) est centrée ; la marge d'un pixel de l'image grossit d'autant.
        g64.draw(gi, in: CGRect(x: 32 - CGFloat(cw) * sc / 2, y: 32 - CGFloat(chh) * sc / 2, width: CGFloat(cw) * sc, height: CGFloat(chh) * sc))
        return coefs(half(gb, g64.bytesPerRow))
    }

    static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: (w + 15) & ~15,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    }
}

// MARK: - Signature d'une police (index)

struct FMFaceSig: Sendable {
    var present: UInt64 = 0
    var capRatio: Float = 1.4
    var data = [Int8](repeating: 0, count: FM.faceBytes)
    func has(_ s: Int) -> Bool { present & (1 << UInt64(s)) != 0 }

    var blob: Data {
        var d = Data(capacity: 12 + data.count)
        withUnsafeBytes(of: present.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: capRatio.bitPattern.littleEndian) { d.append(contentsOf: $0) }
        data.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
    init() {}
    init?(blob: Data) {
        guard blob.count == 12 + FM.faceBytes else { return nil }
        present = blob.prefix(8).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        capRatio = Float(bitPattern: blob.subdata(in: 8..<12).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        data = blob.subdata(in: 12..<blob.count).withUnsafeBytes { Array($0.bindMemory(to: Int8.self)) }
    }

    /// Signature calculée sur les contours de la police (rien n'est activé).
    static func make(_ font: CTFont) -> FMFaceSig? {
        var boxes = [CGRect?](repeating: nil, count: FM.nSlots)
        var paths = [CGPath?](repeating: nil, count: FM.nSlots)
        for (s, ch) in FM.chars.enumerated() {
            var u = Array(String(ch).utf16), g = [CGGlyph](repeating: 0, count: u.count)
            guard CTFontGetGlyphsForCharacters(font, &u, &g, u.count), g[0] != 0, let p = CTFontCreatePathForGlyph(font, g[0], nil) else { continue }
            let b = p.boundingBoxOfPath
            guard !b.isNull, b.width > 0, b.height > 0 else { continue }
            boxes[s] = b; paths[s] = p
        }
        func median(_ set: Set<Character>) -> CGFloat? {
            let hs = FM.chars.enumerated().compactMap { set.contains($0.element) ? boxes[$0.offset]?.height : nil }.sorted()
            return hs.isEmpty ? nil : hs[hs.count / 2]
        }
        let cap = median(FM.capSet)
        guard let xh = median(FM.xhSet) ?? cap.map({ $0 / 1.4 }), xh > 0 else { return nil }
        var sig = FMFaceSig()
        sig.capRatio = Float((cap ?? xh * 1.4) / xh)
        guard let ctx = FM.grayContext(64, 64), let buf = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let bpr = ctx.bytesPerRow
        for s in 0..<FM.nSlots {
            guard let b = boxes[s], let p = paths[s] else { continue }
            ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            let sc = 56 / max(b.width, b.height)
            ctx.saveGState()
            ctx.translateBy(x: 32, y: 32); ctx.scaleBy(x: sc, y: sc); ctx.translateBy(x: -b.midX, y: -b.midY)
            ctx.addPath(p); ctx.setFillColor(gray: 1, alpha: 1); ctx.fillPath()
            ctx.restoreGState()
            let c = FM.coefs(FM.half(buf, bpr))
            let m: [CGFloat] = [b.width / xh, b.height / xh, b.maxY / xh, b.minY / xh]
            sig.store(s, c, m.map { Float($0) })
        }
        return sig.present == 0 ? nil : sig
    }

    mutating func store(_ s: Int, _ c: [Float], _ m: [Float]) {
        let o = s * FM.glyphBytes
        data[o] = FM.quant(c[0] - FM.dcShift, FM.coefScale)
        for k in 1..<FM.nCoef { data[o + k] = FM.quant(c[k], FM.coefScale) }
        for k in 0..<FM.nMet { data[o + FM.nCoef + k] = FM.quant(m[k], FM.metScale) }
        present |= 1 << UInt64(s)
    }
}

// MARK: - Lecture de l'image

struct FMGlyph: Sendable {
    let char: Character
    let slot: Int
    /// Boîte de la lettre dans l'image d'origine (pixels, origine en haut à gauche).
    let rect: CGRect
    let coefs: [Float]
    let metrics: [Float]
    /// Rang de la lettre dans le texte lu (espaces exclus), pour réécrire le texte après correction.
    let li: Int
}

struct FMLine: Sendable {
    let text: String
    var glyphs: [FMGlyph]
    /// Unité de mesure (hauteur de x, ou de capitale si la ligne n'a que des capitales), en pixels de l'image d'origine.
    let unit: CGFloat
    let capMode: Bool
    /// Ligne de base dans l'image d'origine : point de départ, direction (unitaire), en pixels origine en haut à gauche.
    let baseStart: CGPoint
    let baseDir: CGVector
    let darkOnLight: Bool
    let box: CGRect
    /// Lettres liées (écriture, lettres soudées) : la découpe est peu sûre, on compare plutôt le mot entier.
    var connected = false
    /// Ligne entière à l'échelle commune : unité = 20 px, 64 rangs (ligne de base au rang 44), colonne par colonne.
    var word: [Float] = []
    var wordCols = 0
    /// Cadre de la ligne lu par Vision (un peu élargi), origine en haut à gauche : borne l'affichage des lettres quand deux lignes se chevauchent.
    var band = CGRect.null
}

extension FMLine {
    /// Même ligne avec un autre texte : permis si le nombre de lettres est le même, ou pour une écriture liée (comparée en mot entier).
    /// `force` : le texte fait foi (saisi à la main ou lu par l'IA) ; si le nombre de lettres change, la ligne est comparée en mot entier.
    func retexted(_ t: String, force: Bool = false) -> FMLine? {
        let new = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return nil }
        let a = Array(text.filter { !$0.isWhitespace }), b = Array(new.filter { !$0.isWhitespace })
        guard connected || force || a.count == b.count else { return nil }
        var gl = glyphs
        if a.count == b.count {
            for i in gl.indices where b.indices.contains(gl[i].li) {
                if let slot = FM.slotOf[b[gl[i].li]] { let g = gl[i]; gl[i] = FMGlyph(char: b[g.li], slot: slot, rect: g.rect, coefs: g.coefs, metrics: g.metrics, li: g.li) }
            }
        }
        var l = FMLine(text: new, glyphs: gl, unit: unit, capMode: capMode, baseStart: baseStart, baseDir: baseDir, darkOnLight: darkOnLight, box: box)
        l.connected = connected || a.count != b.count; l.word = word; l.wordCols = wordCols; l.band = band
        return l
    }

    /// Boîte d'une lettre pour l'affichage : rognée à la bande de la ligne (sinon l'encre de la ligne voisine l'étire).
    func displayRect(_ g: FMGlyph) -> CGRect {
        guard !band.isNull else { return g.rect }
        let r = g.rect.intersection(band)
        return r.isNull || r.width < 2 || r.height < 2 ? g.rect : r
    }

    /// Même ligne, géométrie ramenée à une autre échelle d'image.
    func scaled(_ f: CGFloat) -> FMLine {
        func r(_ x: CGRect) -> CGRect { CGRect(x: x.minX * f, y: x.minY * f, width: x.width * f, height: x.height * f) }
        var l = FMLine(text: text, glyphs: glyphs.map { FMGlyph(char: $0.char, slot: $0.slot, rect: r($0.rect), coefs: $0.coefs, metrics: $0.metrics, li: $0.li) },
                       unit: unit * f, capMode: capMode, baseStart: CGPoint(x: baseStart.x * f, y: baseStart.y * f), baseDir: baseDir, darkOnLight: darkOnLight, box: r(box))
        l.connected = connected; l.word = word; l.wordCols = wordCols; l.band = band.isNull ? band : r(band)
        return l
    }
}

enum FMReader {
    nonisolated(unsafe) static var multiThreshold = true
    nonisolated(unsafe) static var contrastRetry = true
    /// Centile de la classe d'encre pris comme couleur de l'encre (plus petit = plus proche de la vraie couleur).
    nonisolated(unsafe) static var inkPct: Double = 0.05
    nonisolated(unsafe) static var thresholds: [Float] = [0.62, 0.38]
    nonisolated(unsafe) static var denoise: CGFloat = 0.6
    #if FMBENCH
    /// Compteurs de mise au point (banc d'essai seulement).
    nonisolated(unsafe) static var stats: [String: Int] = [:]
    nonisolated(unsafe) static var lastBranch = ""
    #endif
    /// Largeur médiane de chaque lettre, en hauteurs de x (mesurée sur 7 000 polices).
    static let widthPrior: [Float] = [0.98, 1.00, 0.88, 1.05, 0.93, 0.77, 1.02, 0.98, 0.43, 0.75, 0.98, 0.47, 1.50, 0.98, 0.95, 1.05, 1.00, 0.77, 0.85, 0.65, 0.98, 0.95, 1.42, 1.02, 1.02, 0.95, 1.30, 1.12, 1.17, 1.23, 1.10, 1.10, 1.23, 1.25, 0.52, 0.95, 1.23, 0.98, 1.58, 1.30, 1.25, 1.12, 1.30, 1.17, 1.08, 1.12, 1.23, 1.25, 1.80, 1.35, 1.20, 1.23, 1.05, 0.52, 1.02, 1.00, 1.02, 1.02, 1.00, 0.98, 1.00, 1.00]
    /// Lit toutes les lignes de texte de l'image. Si Vision ne trouve rien (texte petit ou flou), l'image est agrandie puis relue.
    static func read(_ image: CGImage, languages: [String] = ["fr-FR", "en-US", "es-ES", "it-IT", "de-DE"]) -> [FMLine] {
        let first = readOnce(image, languages: languages)
        if !first.isEmpty { return first }
        // Photo terne ou colorée : niveaux de gris étirés (1 % – 99 %) puis nouvelle lecture.
        if FMReader.contrastRetry, let boosted = stretched(image) {
            let ls = readOnce(boosted, languages: languages)
            if !ls.isEmpty { return ls }
        }
        if max(image.width, image.height) > 2400 { return [] }
        for f in [2, 3] as [CGFloat] {
            let w = Int(CGFloat(image.width) * f), h = Int(CGFloat(image.height) * f)
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { break }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let big = c.makeImage() else { break }
            let ls = readOnce(big, languages: languages)
            if !ls.isEmpty { return ls.map { $0.scaled(1 / f) } }
        }
        return []
    }

    /// Image en niveaux de gris, contraste étiré entre le 1er et le 99e centile.
    static func stretched(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w * h < 30_000_000, let c = FM.grayContext(w, h), let b = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bpr = c.bytesPerRow
        var hist = [Int](repeating: 0, count: 256)
        for y in 0..<h { for x in 0..<w { hist[Int(b[y * bpr + x])] += 1 } }
        let n = w * h
        var lo = 0, hi = 255, acc = 0
        for i in 0..<256 { acc += hist[i]; if acc >= n / 100 { lo = i; break } }
        acc = 0
        for i in stride(from: 255, through: 0, by: -1) { acc += hist[i]; if acc >= n / 100 { hi = i; break } }
        guard hi - lo > 8, hi - lo < 230 else { return nil }
        let k = 255 / Float(hi - lo)
        for y in 0..<h { for x in 0..<w { b[y * bpr + x] = UInt8(max(0, min(255, (Float(b[y * bpr + x]) - Float(lo)) * k))) } }
        return c.makeImage()
    }

    static func readOnce(_ image: CGImage, languages: [String]) -> [FMLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = languages
        let det = VNDetectTextRectanglesRequest()
        det.reportCharacterBoxes = true
        let h = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? h.perform([req, det])) != nil, let obs = req.results else { return [] }
        let W = CGFloat(image.width), H = CGFloat(image.height)
        // Boîtes des lettres (la lecture précise ne les donne pas, la détection oui).
        let quads: [[CGPoint]] = (det.results ?? []).flatMap { $0.characterBoxes ?? [] }.map { c in
            [c.bottomLeft, c.bottomRight, c.topRight, c.topLeft].map { CGPoint(x: $0.x * W, y: $0.y * H) } }
        let fill = backgroundGuess(image)
        var lines: [FMLine] = []
        for o in obs {
            let cands = o.topCandidates(5)
            guard let cand = cands.first else { continue }
            let str = bestSpelled(cands)
            guard str.contains(where: { !$0.isWhitespace }) else { continue }
            let bl = CGPoint(x: o.bottomLeft.x * W, y: o.bottomLeft.y * H), br = CGPoint(x: o.bottomRight.x * W, y: o.bottomRight.y * H)
            let tl = CGPoint(x: o.topLeft.x * W, y: o.topLeft.y * H)
            if let l = analyse(image, text: str, bl: bl, br: br, tl: tl, quads: quads, fill: fill) { lines.append(l) }
        }
        return lines
    }

    /// Vision se trompe surtout sur les écritures (« Cuiginiers » pour « Cuisiniers ») : entre ses meilleures lectures,
    /// on garde celle qui a le moins de mots inconnus, à confiance comparable.
    static func bestSpelled(_ cands: [VNRecognizedText]) -> String {
        guard let top = cands.first else { return "" }
        let base = unknownWords(top.string)
        // Une lecture sûre (confiance 1) n'est jamais retouchée : noms propres et marques restent tels quels.
        guard base > 0, top.confidence < 0.9 else { return top.string }
        var best = (top.string, base)
        for c in cands.dropFirst() where c.confidence >= top.confidence * 0.4 {
            let n = unknownWords(c.string)
            if n < best.1 { best = (c.string, n) }
        }
        return fixOneLetter(best.0)
    }

    /// Un mot inconnu à une seule lettre d'un mot du dictionnaire (« Cuiginiers » → « Cuisiniers ») : la lettre est remplacée.
    /// Seules les substitutions sont permises, le nombre de lettres (et donc les boîtes de Vision) ne change pas.
    static func fixOneLetter(_ s: String) -> String {
        let sc = NSSpellChecker.shared
        var out = ""
        var word = ""
        func flush() {
            defer { word = "" }
            guard word.count >= 5 else { out += word; return }
            let langs = ["fr", "en", "es", "it", "de"]
            if langs.contains(where: { sc.checkSpelling(of: word, startingAt: 0, language: $0, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound }) { out += word; return }
            let w = Array(word)
            for l in ["fr", "en"] {
                let g = sc.guesses(forWordRange: NSRange(location: 0, length: word.utf16.count), in: word, language: l, inSpellDocumentWithTag: 0) ?? []
                if let hit = g.first(where: { c in
                    let a = Array(c)
                    return a.count == w.count && zip(a, w).filter { $0.lowercased() != $1.lowercased() }.count == 1
                }) {
                    // Garde la casse d'origine : seule la lettre qui change vient du dictionnaire.
                    let a = Array(hit)
                    out += String(zip(a, w).map { $0.lowercased() == $1.lowercased() ? $1 : ($1.isUppercase ? Character($0.uppercased()) : Character($0.lowercased())) })
                    return
                }
            }
            out += word
        }
        for ch in s { if ch.isLetter { word.append(ch) } else { flush(); out.append(ch) } }
        flush()
        return out
    }

    static func unknownWords(_ s: String) -> Int {
        let sc = NSSpellChecker.shared
        var n = 0
        for w in s.split(whereSeparator: { !$0.isLetter }) where w.count > 2 {
            let word = String(w)
            let known = ["fr", "en", "es", "it", "de"].contains { sc.checkSpelling(of: word, startingAt: 0, language: $0, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound }
            if !known { n += 1 }
        }
        return n
    }

    static func backgroundGuess(_ img: CGImage) -> CGFloat {
        guard let c = FM.grayContext(32, 32), let b = c.data?.assumingMemoryBound(to: UInt8.self) else { return 1 }
        c.interpolationQuality = .medium
        c.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        var v: [UInt8] = []; for y in 0..<32 { for x in 0..<32 { v.append(b[y * c.bytesPerRow + x]) } }
        v.sort(); return CGFloat(v[v.count / 2]) / 255
    }

    /// Redresse la ligne, la seuille et la découpe en lettres.
    static func analyse(_ img: CGImage, text: String, bl: CGPoint, br: CGPoint, tl: CGPoint, quads: [[CGPoint]], fill: CGFloat) -> FMLine? {
        let dx = br.x - bl.x, dy = br.y - bl.y
        let L = hypot(dx, dy), Hh = hypot(tl.x - bl.x, tl.y - bl.y)
        guard L > 4, Hh > 4 else { return nil }
        let th = atan2(dy, dx)
        let s = min(4, max(0.25, Hh < 64 ? 64 / Hh : (Hh > 160 ? 160 / Hh : 1)))
        // Vision cadre parfois la seule hauteur des minuscules : marge large au-dessus (hampes) et dessous (jambages).
        let padX = 0.6 * s * Hh, padY = 1.2 * s * Hh, padTop = 2.0 * s * Hh
        let Wo = Int((s * L + 2 * padX).rounded(.up)), Ho = Int((s * Hh + padY + padTop).rounded(.up))
        guard Wo * Ho < 12_000_000, let ctx = FM.grayContext(Wo, Ho), let buf = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let t = CGAffineTransform.identity.translatedBy(x: padX, y: padY).scaledBy(x: s, y: s).rotated(by: -th).translatedBy(x: -bl.x, y: -bl.y)
        ctx.setFillColor(gray: fill, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: Wo, height: Ho))
        ctx.interpolationQuality = .high
        ctx.saveGState(); ctx.concatenate(t); ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height)); ctx.restoreGState()
        let bpr = ctx.bytesPerRow

        // Seuil d'Otsu et sens du texte (l'encre est minoritaire).
        var hist = [Int](repeating: 0, count: 256)
        for y in 0..<Ho { for x in 0..<Wo { hist[Int(buf[y * bpr + x])] += 1 } }
        let n = Wo * Ho
        var sumAll = 0.0; for i in 0..<256 { sumAll += Double(i * hist[i]) }
        var wB = 0, sumB = 0.0, best = -1.0, thr = 128
        for i in 0..<256 {
            wB += hist[i]; if wB == 0 { continue }
            let wF = n - wB; if wF == 0 { break }
            sumB += Double(i * hist[i])
            let mB = sumB / Double(wB), mF = (sumAll - sumB) / Double(wF)
            let v = Double(wB) * Double(wF) * (mB - mF) * (mB - mF)
            if v > best { best = v; thr = i }
        }
        var c0 = 0.0, n0 = 0, c1 = 0.0, n1 = 0
        for i in 0..<256 { if i <= thr { c0 += Double(i * hist[i]); n0 += hist[i] } else { c1 += Double(i * hist[i]); n1 += hist[i] } }
        guard n0 > 0, n1 > 0 else { return nil }
        guard c1 / Double(n1) - c0 / Double(n0) > 18 else { return nil }
        let darkText = n0 < n1
        // Niveaux d'encre et de fond robustes : la moyenne d'Otsu inclut les bords lissés et grossit les traits.
        func pct(_ from: Int, _ to: Int, _ q: Double) -> Float {
            let tot = hist[from...to].reduce(0, +); var acc = 0
            for i in from...to { acc += hist[i]; if Double(acc) >= q * Double(tot) { return Float(i) } }
            return Float(to)
        }
        let m0 = darkText ? pct(0, thr, FMReader.inkPct) : pct(0, thr, 0.5)
        let m1 = darkText ? pct(thr + 1, 255, 0.5) : pct(thr + 1, 255, 1 - FMReader.inkPct)
        guard m1 - m0 > 18 else { return nil }
        var ink = [Float](repeating: 0, count: n)
        for y in 0..<Ho { for x in 0..<Wo {
            let v = Float(buf[y * bpr + x])
            ink[y * Wo + x] = max(0, min(1, darkText ? (m1 - v) / (m1 - m0) : (v - m0) / (m1 - m0)))
        } }
        // Lissage gaussien léger (≈ 0,6 pixel de l’image d’origine).
        // La découpe garde l'encre d'origine ; les signatures prennent une encre lissée (le bruit et les blocs JPEG pèsent moins).
        let segInk = ink
        FM.gauss(&ink, Wo, Ho, FMReader.denoise * s)

        struct Comp { var x0: Int, x1: Int, y0: Int, y1: Int, area: Int, px: [Int32] }
        let lineH = s * Hh
        let minArea = max(3, Int(lineH * lineH * 0.0012))
        // Bande de la ligne lue par Vision (lignes de pixels, y vers le bas).
        let bandTop = CGFloat(Ho) - padY - lineH, bandBot = CGFloat(Ho) - padY   // padY = marge du bas

        /// Composantes connexes (8 voisins) au seuil donné, filtrées, puis points, accents et morceaux d'une même lettre regroupés.
        func segment(_ thr: Float) -> [Comp] {
            var label = [Int32](repeating: -1, count: n)
            var comps: [Comp] = []
            var stack: [Int32] = []
            for p in 0..<n where segInk[p] > thr && label[p] < 0 {
                let id = Int32(comps.count)
                var c = Comp(x0: Int.max, x1: 0, y0: Int.max, y1: 0, area: 0, px: [])
                label[p] = id; stack.append(Int32(p))
                while let q = stack.popLast() {
                    let qi = Int(q), x = qi % Wo, y = qi / Wo
                    c.px.append(q); c.area += 1
                    c.x0 = min(c.x0, x); c.x1 = max(c.x1, x); c.y0 = min(c.y0, y); c.y1 = max(c.y1, y)
                    for yy in max(0, y - 1)...min(Ho - 1, y + 1) { for xx in max(0, x - 1)...min(Wo - 1, x + 1) {
                        let k = yy * Wo + xx
                        if label[k] < 0 && segInk[k] > thr { label[k] = id; stack.append(Int32(k)) }
                    } }
                }
                // Les miettes (moins que `minArea`) seraient écartées plus bas : on ne les garde pas, et une image qui en produit des milliers est du bruit.
                if c.area >= minArea { comps.append(c); if comps.count > 6000 { return [] } }
            }
            comps = comps.filter { c in
                let ch = CGFloat(c.y1 - c.y0 + 1), cw = CGFloat(c.x1 - c.x0 + 1)
                if c.area < minArea || ch > 3.6 * lineH || cw > 0.9 * CGFloat(Wo) { return false }      // bruit, cadre, filet
                if cw > 4 * lineH && ch < 0.15 * lineH { return false }                                  // trait horizontal
                let cy = CGFloat(c.y0 + c.y1) / 2, cx = CGFloat(c.x0 + c.x1) / 2
                return cy > bandTop - 0.45 * lineH && cy < bandBot + 0.45 * lineH && cx > padX - 0.3 * lineH && cx < CGFloat(Wo) - padX + 0.3 * lineH
            }
            // Points, accents et morceaux d'une même lettre : même colonne, l'un petit ou au-dessus de l'autre.
            var parent = Array(0..<comps.count)
            func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
            for a in 0..<comps.count { for b in (a + 1)..<max(a + 1, comps.count) {
                let A = comps[a], B = comps[b]
                let ov = min(A.x1, B.x1) - max(A.x0, B.x0) + 1
                guard ov > 0 else { continue }
                let mw = min(A.x1 - A.x0, B.x1 - B.x0) + 1
                let small = min(A.area, B.area) * 10 < max(A.area, B.area) * 3
                let stacked = A.y1 < B.y0 || B.y1 < A.y0
                if CGFloat(ov) >= 0.5 * CGFloat(mw) && (small || stacked) { parent[root(a)] = root(b) }
            } }
            var groups: [Int: Comp] = [:]
            for (i, c) in comps.enumerated() {
                let r = root(i)
                if var g = groups[r] { g.x0 = min(g.x0, c.x0); g.x1 = max(g.x1, c.x1); g.y0 = min(g.y0, c.y0); g.y1 = max(g.y1, c.y1); g.area += c.area; g.px += c.px; groups[r] = g }
                else { groups[r] = c }
            }
            return groups.values.sorted { ($0.x0 + $0.x1) < ($1.x0 + $1.x1) }
        }

        let letters = text.filter { !$0.isWhitespace }.map { $0 }
        guard !letters.isEmpty else { return nil }
        // Image floue ou très petite : des lettres se soudent ou se cassent au seuil moyen. On essaie un seuil plus haut puis
        // plus bas, et l'on garde celui qui donne autant de morceaux que de lettres lues.
        var grouped = segment(0.5)
        if FMReader.multiThreshold && grouped.count != letters.count {
            for thr: Float in FMReader.thresholds where grouped.count != letters.count {
                let g = segment(thr)
                if abs(g.count - letters.count) < abs(grouped.count - letters.count) { grouped = g }
            }
        }
        guard !grouped.isEmpty else { return nil }
        // Boîtes de lettres de la détection, ramenées dans la ligne redressée.
        struct Box { let x0: CGFloat, x1: CGFloat }
        let bxs: [Box] = quads.compactMap { q in
            let p = q.map { $0.applying(t) }
            let xs = p.map(\.x), ys = p.map { CGFloat(Ho) - $0.y }
            let cx = (xs.min()! + xs.max()!) / 2, cy = (ys.min()! + ys.max()!) / 2
            guard cy > bandTop - 0.3 * lineH, cy < bandBot + 0.3 * lineH, cx > padX - 0.3 * lineH, cx < CGFloat(Wo) - padX + 0.3 * lineH else { return nil }
            return Box(x0: xs.min()!, x1: xs.max()!)
        }.sorted { $0.x0 < $1.x0 }
        let empty = Comp(x0: Int.max, x1: 0, y0: Int.max, y1: 0, area: 0, px: [])
        func add(_ g: inout Comp, _ q: Int32) {
            let x = Int(q) % Wo, y = Int(q) / Wo
            g.px.append(q); g.area += 1; g.x0 = min(g.x0, x); g.x1 = max(g.x1, x); g.y0 = min(g.y0, y); g.y1 = max(g.y1, y)
        }
        // Alignement optimal morceaux ↔ lettres (programmation dynamique) quand Vision ne donne pas une boîte par lettre.
        // Un morceau peut être une lettre, une partie de lettre (lettre cassée) ou plusieurs lettres soudées.
        func align(_ gs: [Comp], _ ls: [Character], Wo: Int, empty: Comp) -> [Comp] {
            let n = gs.count, m = ls.count
            guard n > 0, m > 0 else { return [] }
            let pri: [CGFloat] = ls.map { ch in
                if let sl = FM.slotOf[ch] { return CGFloat(FMReader.widthPrior[sl]) }
                return ".,'’:;!|".contains(ch) ? 0.3 : 0.8
            }
            let ws = gs.map { CGFloat($0.x1 - $0.x0 + 1) }
            let c = ws.reduce(0, +) / pri.reduce(0, +)
            let e = pri.map { $0 * c }
            func err(_ w: CGFloat, _ x: CGFloat) -> CGFloat { let d = (w - x) / (0.35 * x + 2); return d * d }
            let INF = CGFloat.infinity
            var cost = [[CGFloat]](repeating: [CGFloat](repeating: INF, count: m + 1), count: n + 1)
            var from = [[(Int, Int)]](repeating: [(Int, Int)](repeating: (-1, -1), count: m + 1), count: n + 1)
            cost[0][0] = 0
            for i in 0...n { for j in 0...m where cost[i][j] < INF {
                let base = cost[i][j]
                func relax(_ a: Int, _ b: Int, _ v: CGFloat) { if a <= n, b <= m, base + v < cost[a][b] { cost[a][b] = base + v; from[a][b] = (i, j) } }
                if i < n && j < m {
                    relax(i + 1, j + 1, err(ws[i], e[j]))
                    for k in 2...3 where i + k <= n {
                        let span = CGFloat(gs[i + k - 1].x1 - gs[i].x0 + 1)
                        let overlap = (i..<(i + k - 1)).allSatisfy { gs[$0 + 1].x0 <= gs[$0].x1 + 1 }
                        relax(i + k, j + 1, err(span, e[j]) + (overlap ? 0.3 : 1.0) * CGFloat(k - 1))
                    }
                    for k in 2...max(2, min(16, m - j)) where j + k <= m {
                        let tot = e[j..<(j + k)].reduce(0, +)
                        relax(i + 1, j + k, err(ws[i], tot) + 1.5 * CGFloat(k - 1))
                    }
                }
                if i < n && gs[i].area * 6 < (gs.map(\.area).max() ?? 1) { relax(i + 1, j, 2) }   // tache
                if j < m { relax(i, j + 1, 3) }                                                       // lettre sans encre lue
            } }
            guard cost[n][m] < INF else { return [] }
            // Remontée.
            var out = [Comp](repeating: empty, count: m)
            var i = n, j = m
            while i > 0 || j > 0 {
                let (pi, pj) = from[i][j]
                guard pi >= 0 else { break }
                let ng = i - pi, nl = j - pj
                if nl == 1 && ng >= 1 {
                    var g = gs[pi]
                    for k in (pi + 1)..<i { let h2 = gs[k]; g.x0 = min(g.x0, h2.x0); g.x1 = max(g.x1, h2.x1); g.y0 = min(g.y0, h2.y0); g.y1 = max(g.y1, h2.y1); g.area += h2.area; g.px += h2.px }
                    out[pj] = g
                } else if ng == 1 && nl >= 2 {
                    // Partage aux colonnes les plus maigres, près des positions attendues.
                    let g = gs[pi], w = g.x1 - g.x0 + 1
                    var col = [Int](repeating: 0, count: w)
                    for q in g.px { col[Int(q) % Wo - g.x0] += 1 }
                    let tot = e[pj..<j].reduce(0, +)
                    var cuts: [Int] = [], acc: CGFloat = 0
                    for t in pj..<(j - 1) {
                        acc += e[t]
                        let target = Int(CGFloat(w) * acc / tot), r = max(1, Int(0.2 * e[t]))
                        let lo = max(1, target - r), hi = min(w - 1, target + r)
                        cuts.append(lo < hi ? (lo..<hi).min(by: { col[$0] < col[$1] })! : target)
                    }
                    for q in g.px {
                        let x = Int(q) % Wo - g.x0
                        let k = cuts.firstIndex(where: { x < $0 }) ?? cuts.count
                        add(&out[pj + k], q)
                    }
                }
                i = pi; j = pj
            }
            return out
        }
        var clusters: [Comp]
        #if FMBENCH
        lastBranch = bxs.count == letters.count ? "boîtes" : (bxs.count < letters.count ? "moins de boîtes" : "plus de boîtes")
        stats[lastBranch, default: 0] += 1
        #endif
        if bxs.count == letters.count {
            // Une boîte par lettre : chaque morceau va à la boîte qu'il recouvre le plus ; un morceau à cheval sur plusieurs est partagé.
            clusters = [Comp](repeating: empty, count: bxs.count)
            for c in grouped {
                var hits: [(Int, CGFloat)] = []
                for (k, b) in bxs.enumerated() {
                    let ov = min(CGFloat(c.x1) + 1, b.x1) - max(CGFloat(c.x0), b.x0)
                    if ov > 0 { hits.append((k, ov)) }
                }
                if hits.isEmpty {
                    let cx = CGFloat(c.x0 + c.x1 + 1) / 2
                    if let k = bxs.indices.min(by: { abs((bxs[$0].x0 + bxs[$0].x1) / 2 - cx) < abs((bxs[$1].x0 + bxs[$1].x1) / 2 - cx) }) { hits = [(k, 1)] }
                }
                let cw = CGFloat(c.x1 - c.x0 + 1)
                let strong = hits.filter { $0.1 > 0.4 * (bxs[$0.0].x1 - bxs[$0.0].x0) }
                if strong.count >= 2 && cw > 1.25 * strong.map({ bxs[$0.0].x1 - bxs[$0.0].x0 }).max()! {
                    let ks = strong.map(\.0).sorted()
                    for q in c.px {
                        let x = CGFloat(Int(q) % Wo)
                        var pick = ks[0]
                        for a in 1..<ks.count where x >= (bxs[ks[a - 1]].x1 + bxs[ks[a]].x0) / 2 { pick = ks[a] }
                        add(&clusters[pick], q)
                    }
                } else if let k = hits.max(by: { $0.1 < $1.1 })?.0 {
                    for q in c.px { add(&clusters[k], q) }
                }
            }
        } else {
            #if FMBENCH
            lastBranch += " g\(grouped.count)/l\(letters.count)/b\(bxs.count)"
            #endif
            clusters = align(grouped, letters, Wo: Wo, empty: empty)
        }
        guard clusters.count == letters.count, clusters.contains(where: { $0.area > 0 }) else { return nil }

        // Mesures de la ligne.
        struct Raw { let ch: Character; let slot: Int; let x0, x1, y0, y1: Int; let px: [Int32]; let li: Int }
        var raws: [Raw] = []
        for (k, c) in clusters.enumerated() {
            guard c.area > 0, let slot = FM.slotOf[letters[k]], c.y1 - c.y0 >= 5 else { continue }
            raws.append(Raw(ch: letters[k], slot: slot, x0: c.x0, x1: c.x1, y0: c.y0, y1: c.y1, px: c.px, li: k))
        }
        func med(_ v: [CGFloat]) -> CGFloat? { v.isEmpty ? nil : v.sorted()[v.count / 2] }
        // Casse corrigée par la hauteur : Vision lit parfois « E » pour « e » (ou l'inverse) dans les polices fantaisie.
        if let xh0 = med(raws.filter { FM.xhSet.contains($0.ch) }.map { CGFloat($0.y1 - $0.y0 + 1) }) {
            raws = raws.map { r in
                let h = CGFloat(r.y1 - r.y0 + 1)
                let lo = Character(r.ch.lowercased()), up = Character(r.ch.uppercased())
                if r.ch.isUppercase, FM.xhSet.contains(lo), h < 1.15 * xh0, let sl = FM.slotOf[lo] { return Raw(ch: lo, slot: sl, x0: r.x0, x1: r.x1, y0: r.y0, y1: r.y1, px: r.px, li: r.li) }
                if r.ch.isLowercase, FM.xhSet.contains(r.ch), h > 1.3 * xh0, let sl = FM.slotOf[up] { return Raw(ch: up, slot: sl, x0: r.x0, x1: r.x1, y0: r.y0, y1: r.y1, px: r.px, li: r.li) }
                return r
            }
        }
        guard let base = med(raws.filter { FM.onBase.contains($0.ch) }.map { CGFloat($0.y1) + 1 }) else { return nil }
        let xh = med(raws.filter { FM.xhSet.contains($0.ch) }.map { CGFloat($0.y1 - $0.y0 + 1) })
        let cap = med(raws.filter { FM.capSet.contains($0.ch) }.map { CGFloat($0.y1 - $0.y0 + 1) })
        guard let U = xh ?? cap, U >= 5 else { return nil }
        let capMode = xh == nil

        // Signatures.
        guard let g64 = FM.grayContext(64, 64) else { return nil }
        let inv = t.inverted()
        var glyphs: [FMGlyph] = []
        for r in raws {
            let w = r.x1 - r.x0 + 1, h = r.y1 - r.y0 + 1
            // Masque de la lettre dilaté d'un pixel, pour garder le lissage des bords.
            var gate = [Bool](repeating: false, count: (w + 2) * (h + 2))
            for q in r.px {
                let x = Int(q) % Wo - r.x0 + 1, y = Int(q) / Wo - r.y0 + 1
                for yy in (y - 1)...(y + 1) { for xx in (x - 1)...(x + 1) { gate[yy * (w + 2) + xx] = true } }
            }
            let cw = w + 2, chh = h + 2
            var bytes = [UInt8](repeating: 0, count: cw * chh)
            for y in 0..<chh { for x in 0..<cw where gate[y * cw + x] {
                let X = r.x0 - 1 + x, Y = r.y0 - 1 + y
                if X >= 0, X < Wo, Y >= 0, Y < Ho { bytes[y * cw + x] = UInt8(ink[Y * Wo + X] * 255) }
            } }
            guard let c = FM.glyphCoefs(bytes, cw: cw, chh: chh, w: w, h: h, canvas: g64) else { continue }
            let m: [Float] = [Float(CGFloat(w) / U), Float(CGFloat(h) / U), Float((base - CGFloat(r.y0)) / U), Float((base - CGFloat(r.y1) - 1) / U)]
            // Boîte dans l'image d'origine.
            let corners = [CGPoint(x: r.x0, y: Ho - r.y1 - 1), CGPoint(x: r.x1 + 1, y: Ho - r.y1 - 1), CGPoint(x: r.x0, y: Ho - r.y0), CGPoint(x: r.x1 + 1, y: Ho - r.y0)]
                .map { $0.applying(inv) }
            let ox = corners.map(\.x), oy = corners.map { CGFloat(img.height) - $0.y }
            glyphs.append(FMGlyph(char: r.ch, slot: r.slot, rect: CGRect(x: ox.min()!, y: oy.min()!, width: ox.max()! - ox.min()!, height: oy.max()! - oy.min()!), coefs: c, metrics: m, li: r.li))
        }
        guard !glyphs.isEmpty else { return nil }
        let b0 = CGPoint(x: 0, y: Ho - Int(base)).applying(inv), b1 = CGPoint(x: 100, y: Ho - Int(base)).applying(inv)
        let dir = CGVector(dx: (b1.x - b0.x) / hypot(b1.x - b0.x, b1.y - b0.y), dy: -(b1.y - b0.y) / hypot(b1.x - b0.x, b1.y - b0.y))
        let allX = glyphs.flatMap { [$0.rect.minX, $0.rect.maxX] }, allY = glyphs.flatMap { [$0.rect.minY, $0.rect.maxY] }
        // Image du mot entier (toutes les composantes de la bande), pour la comparaison par mot.
        var wx0 = Int.max, wx1 = 0
        for c in grouped { wx0 = min(wx0, c.x0); wx1 = max(wx1, c.x1) }
        var wordImg: [Float] = [], wcols = 0
        if wx1 > wx0 {
            // Pixels des composantes retenues, élargis d'un pixel pour garder le lissage des bords.
            var inBand = [Bool](repeating: false, count: n)
            for c in grouped { for q in c.px {
                let x = Int(q) % Wo, y = Int(q) / Wo
                for yy in max(0, y - 1)...min(Ho - 1, y + 1) { for xx in max(0, x - 1)...min(Wo - 1, x + 1) { inBand[yy * Wo + xx] = true } }
            } }
            let (img, cols) = FMWord.normalize(w: Wo, h: Ho, x0: wx0, x1: wx1) { x, y in inBand[y * Wo + x] ? ink[y * Wo + x] : 0 }
            wordImg = img; wcols = cols
        }
        let connectedLine = grouped.count * 10 < letters.count * 7
        let tr = CGPoint(x: br.x + tl.x - bl.x, y: br.y + tl.y - bl.y)
        let qx = [bl.x, br.x, tl.x, tr.x], qy = [bl.y, br.y, tl.y, tr.y].map { CGFloat(img.height) - $0 }
        let bandRect = CGRect(x: qx.min()!, y: qy.min()!, width: qx.max()! - qx.min()!, height: qy.max()! - qy.min()!).insetBy(dx: -0.15 * Hh, dy: -0.15 * Hh)
        var line = FMLine(text: text, glyphs: glyphs, unit: U / s, capMode: capMode,
                      baseStart: CGPoint(x: b0.x, y: CGFloat(img.height) - b0.y), baseDir: dir, darkOnLight: darkText,
                      box: CGRect(x: allX.min()!, y: allY.min()!, width: allX.max()! - allX.min()!, height: allY.max()! - allY.min()!),
                      connected: connectedLine, word: wordImg, wordCols: wcols)
        line.band = bandRect
        return line
    }
}

// MARK: - Comparaison

struct FMQuerySlot: Sendable { let slot: Int; let coefs: [Float]; let metrics: [Float] }

enum FMMatch {
    static var lambda: Float = 0.05
    static var wDC: Float = 0
    static var trim: Float = 0.65

    /// Moyenne des lettres identiques de la ligne (deux « e » donnent un seul « e » plus fiable).
    static func slots(_ line: FMLine) -> [FMQuerySlot] {
        var acc: [Int: ([Float], [Float], Int)] = [:]
        for g in line.glyphs {
            var a = acc[g.slot] ?? ([Float](repeating: 0, count: FM.nCoef), [Float](repeating: 0, count: FM.nMet), 0)
            for k in 0..<FM.nCoef { a.0[k] += g.coefs[k] }
            for k in 0..<FM.nMet { a.1[k] += g.metrics[k] }
            a.2 += 1; acc[g.slot] = a
        }
        return acc.keys.sorted().map { s in let a = acc[s]!; return FMQuerySlot(slot: s, coefs: a.0.map { $0 / Float(a.2) }, metrics: a.1.map { $0 / Float(a.2) }) }
    }

    /// Distance par lettre entre la requête et une police ; nil si la police n'a pas la lettre.
    @inline(__always)
    static func distance(_ q: FMQuerySlot, _ sig: UnsafePointer<Int8>, capRatio: Float, capMode: Bool) -> Float {
        var ds: Float = 0
        let dc = Float(sig[0]) / FM.coefScale + FM.dcShift - q.coefs[0]
        ds += wDC * dc * dc
        for k in 1..<FM.nCoef { let d = Float(sig[k]) / FM.coefScale - q.coefs[k]; ds += d * d }
        var dm: Float = 0
        let div: Float = capMode ? capRatio : 1
        for k in 0..<FM.nMet { let d = Float(sig[FM.nCoef + k]) / FM.metScale / div - q.metrics[k]; dm += d * d }
        return ds + lambda * dm
    }

    /// Distance globale : moyenne des meilleures lettres (une lettre mal découpée ne fait pas tout rater).
    static func score(_ q: [FMQuerySlot], _ sig: FMFaceSig, capMode: Bool) -> (Float, [Float])? {
        var per = [Float](repeating: .nan, count: q.count)
        var vals: [Float] = []
        sig.data.withUnsafeBufferPointer { b in
            for (i, s) in q.enumerated() where sig.has(s.slot) {
                let d = distance(s, b.baseAddress! + s.slot * FM.glyphBytes, capRatio: sig.capRatio, capMode: capMode)
                per[i] = d; vals.append(d)
            }
        }
        guard !vals.isEmpty, vals.count * 10 >= q.count * 6 else { return nil }
        vals.sort()
        let keep = max(1, Int((Float(vals.count) * trim).rounded(.up)))
        let m = vals.prefix(keep).reduce(0, +) / Float(keep) + Float(q.count - vals.count) * 0.02
        return (m, per)
    }
}

// MARK: - Comparaison par mot entier (écritures liées)

enum FMWord {
    static let H = 64, baseRow = 44
    nonisolated(unsafe) static var bins = 16
    nonisolated(unsafe) static var widthPenalty: Float = 1.2
    nonisolated(unsafe) static var stepPenalty: Float = 0.02
    static let extentPx: CGFloat = 44, extentTop = 10
    nonisolated(unsafe) static var bandFrac: Float = 0.25

    /// Mise à l'échelle commune, sans s'appuyer sur la découpe en lettres : la hauteur totale de l'encre (hampes et
    /// jambages compris) prend extentPx et son haut va au rang extentTop. Même texte des deux côtés, donc même étendue ;
    /// le flou ne l'allonge que de quelques pour cent.
    static func normalize(w: Int, h: Int, x0: Int, x1: Int, _ at: (Int, Int) -> Float) -> ([Float], Int) {
        var prof = [Float](repeating: 0, count: h)
        for y in 0..<h { var a: Float = 0; for x in x0...x1 { a += at(x, y) }; prof[y] = a }
        guard let mx = prof.max(), mx > 0,
              let top = prof.firstIndex(where: { $0 > 0.05 * mx }), let bot = prof.lastIndex(where: { $0 > 0.05 * mx }), bot - top >= 3 else { return ([], 0) }
        let k = extentPx / CGFloat(bot - top + 1)
        let base = CGFloat(top) + CGFloat(baseRow - extentTop) / k
        let cols = max(4, Int((CGFloat(x1 - x0 + 1) * k).rounded()) + 4)
        guard cols < 6000 else { return ([], 0) }
        var out = [Float](repeating: 0, count: cols * H)
        for c in 0..<cols { for r in 0..<H {
            var acc: Float = 0
            for (ox, oy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] as [(CGFloat, CGFloat)] {
                let X = Int(CGFloat(x0) + (CGFloat(c - 2) + ox) / k), Y = Int(base + (CGFloat(r) + oy - CGFloat(baseRow)) / k)
                if X >= 0, X < w, Y >= 0, Y < h { acc += at(X, Y) }
            }
            out[c * H + r] = acc / 4
        } }
        return (out, cols)
    }

    /// Le mot rendu dans la police puis mis à l'échelle commune comme la requête.
    static func render(_ line: FMLine, font: CTFont) -> ([Float], Int)? {
        let size: CGFloat = 48
        let f2 = CTFontCreateCopyWithAttributes(font, size, nil, nil)
        let attr = NSAttributedString(string: line.text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f2, kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 1, alpha: 1)])
        let ln = CTLineCreateWithAttributedString(attr)
        let w = Int(CTLineGetTypographicBounds(ln, nil, nil, nil).rounded(.up)) + Int(size), h = Int(size * 3)
        guard w > 0, w < 8000, let ctx = FM.grayContext(w, h), let b = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setShouldSmoothFonts(false)
        ctx.textPosition = CGPoint(x: size / 2, y: size)
        CTLineDraw(ln, ctx)
        let bpr = ctx.bytesPerRow
        var x0 = w, x1 = -1
        for x in 0..<w { for y in 0..<h where b[y * bpr + x] > 60 { x0 = min(x0, x); x1 = max(x1, x); break } }
        guard x1 > x0 else { return nil }
        var px = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { px[y * w + x] = Float(b[y * bpr + x]) / 255 } }
        let r = normalize(w: w, h: h, x0: x0, x1: x1) { x, y in px[y * w + x] }
        return r.1 > 0 ? r : nil
    }

    static func features(_ img: [Float], _ cols: Int) -> [Float] {
        let per = H / bins
        var f = [Float](repeating: 0, count: cols * bins)
        for c in 0..<cols { for k in 0..<bins { var a: Float = 0; for r in 0..<per { a += img[c * H + k * per + r] }; f[c * bins + k] = a / Float(per) } }
        return f
    }

    /// Alignement élastique des colonnes (DTW à bande) + écart de largeur.
    static func distance(_ q: [Float], _ qc: Int, _ r: [Float], _ rc: Int) -> Float {
        let band = max(6, Int(bandFrac * Float(max(qc, rc))))
        let INF = Float.infinity
        var prev = [Float](repeating: INF, count: rc + 1), cur = prev
        prev[0] = 0
        for i in 1...qc {
            cur = [Float](repeating: INF, count: rc + 1)
            let center = Int(Float(i) * Float(rc) / Float(qc))
            let lo = max(1, center - band), hi = min(rc, center + band)
            if lo > hi { prev = cur; continue }
            for j in lo...hi {
                var d: Float = 0
                let a = (i - 1) * bins, b = (j - 1) * bins
                for k in 0..<bins { let t = q[a + k] - r[b + k]; d += t * t }
                cur[j] = d + min(prev[j - 1], min(prev[j] + stepPenalty, cur[j - 1] + stepPenalty))
            }
            prev = cur
        }
        let raw = prev[rc] / Float(qc + rc)
        let lr = log(Float(rc) / Float(qc))
        return raw + widthPenalty * lr * lr
    }

    static func score(_ line: FMLine, qFeatures: [Float], font: CTFont) -> Float? {
        guard line.wordCols > 0, let (img, cols) = render(line, font: font) else { return nil }
        return distance(qFeatures, line.wordCols, features(img, cols), cols)
    }
}
