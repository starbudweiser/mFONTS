// mFONTS — lecture d'une feuille remplie (scan, photo ou PDF) : repères d'angle, QR, redressement, encre de chaque case.
import AppKit
import Vision

/// Image en niveaux de luminance (0 noir … 255 blanc), plus la saturation pour écarter les guides bleu pâle.
struct Raster {
    let w: Int, h: Int
    var luma: [UInt8]
    var sat: [UInt8]

    init(w: Int, h: Int, luma: [UInt8], sat: [UInt8]) { self.w = w; self.h = h; self.luma = luma; self.sat = sat }

    /// Conversion par bandes de 256 lignes : la mémoire ne garde jamais l'image couleur entière.
    init?(_ img: CGImage, maxSide: Int? = nil) {
        var W = img.width, H = img.height
        if let m = maxSide, max(W, H) > m { let s = Double(m) / Double(max(W, H)); W = max(1, Int(Double(W) * s)); H = max(1, Int(Double(H) * s)) }
        guard W > 0, H > 0, W * H <= 60_000_000 else { return nil }
        let band = 256
        var px = [UInt8](repeating: 255, count: W * band * 4)
        var l = [UInt8](repeating: 0, count: W * H), s = [UInt8](repeating: 0, count: W * H)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var y0 = 0
        while y0 < H {
            let bh = min(band, H - y0)
            let ok: Bool = px.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: W, height: bh, bitsPerComponent: 8, bytesPerRow: W * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: W, height: bh))
                ctx.interpolationQuality = .high
                // La bande y0..y0+bh (origine en haut) : l'image est décalée vers le bas du contexte.
                ctx.draw(img, in: CGRect(x: 0, y: Double(bh + y0 - H), width: Double(W), height: Double(H)))
                return true
            }
            guard ok else { return nil }
            for j in 0..<bh {
                let row = (y0 + j) * W
                for i in 0..<W {
                    let k = (j * W + i) * 4
                    let r = Int(px[k]), g = Int(px[k + 1]), b = Int(px[k + 2])
                    l[row + i] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
                    let mx = max(r, g, b), mn = min(r, g, b)
                    s[row + i] = UInt8(mx == 0 ? 0 : (mx - mn) * 255 / mx)
                }
            }
            y0 += bh
        }
        w = W; h = H; luma = l; sat = s
    }

    /// Copie réduite (pour Vision et la recherche des repères).
    static func scaled(_ img: CGImage, maxSide: Int) -> CGImage? {
        let k = Double(maxSide) / Double(max(img.width, img.height))
        guard k < 1 else { return img }
        let W = max(1, Int(Double(img.width) * k)), H = max(1, Int(Double(img.height) * k))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        return ctx.makeImage()
    }

    /// Valeur bilinéaire (x, y en pixels, origine en haut à gauche).
    func sample(_ x: Double, _ y: Double, _ a: [UInt8], outside: Double) -> Double {
        guard x.isFinite, y.isFinite, abs(x) < 1e7, abs(y) < 1e7 else { return outside }   // homographie dégénérée
        let x0 = Int(floor(x)), y0 = Int(floor(y)), fx = x - Double(x0), fy = y - Double(y0)
        func v(_ i: Int, _ j: Int) -> Double { (i < 0 || j < 0 || i >= w || j >= h) ? outside : Double(a[j * w + i]) }
        return (v(x0, y0) * (1 - fx) + v(x0 + 1, y0) * fx) * (1 - fy) + (v(x0, y0 + 1) * (1 - fx) + v(x0 + 1, y0 + 1) * fx) * fy
    }
}

/// Homographie plan → plan (3 × 3), calculée sur 4 couples de points.
struct Homography {
    var m: [Double]   // ligne par ligne, m[8] = 1

    init?(from src: [CGPoint], to dst: [CGPoint]) {
        guard src.count == 4, dst.count == 4 else { return nil }
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let x = Double(src[i].x), y = Double(src[i].y), u = Double(dst[i].x), v = Double(dst[i].y)
            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        // Élimination de Gauss avec pivot partiel.
        for c in 0..<8 {
            guard let p = (c..<8).max(by: { abs(a[$0][c]) < abs(a[$1][c]) }), abs(a[p][c]) > 1e-12 else { return nil }
            a.swapAt(c, p)
            for r in 0..<8 where r != c {
                let f = a[r][c] / a[c][c]
                if f != 0 { for k in c...8 { a[r][k] -= f * a[c][k] } }
            }
        }
        m = (0..<8).map { a[$0][8] / a[$0][$0] } + [1]
    }

    func apply(_ x: Double, _ y: Double) -> (Double, Double) {
        let d = m[6] * x + m[7] * y + m[8]
        return ((m[0] * x + m[1] * y + m[2]) / d, (m[3] * x + m[4] * y + m[5]) / d)
    }
}

/// Encre d'une case, redressée, à `pxPerMM` pixels par millimètre. 1 = encre, 0 = papier (valeur continue pour des contours lisses).
struct InkCell {
    static let inset = 0.8, top = 4.0
    /// Zone lue dans la case, en mm sur la page.
    static func area(_ c: TypoCell) -> CGRect { CGRect(x: c.rect.minX + inset, y: c.rect.minY + top, width: c.rect.width - 2 * inset, height: c.rect.height - top - inset) }
    let cell: TypoCell
    let pxPerMM: Double
    let w: Int, h: Int
    var ink: [Float]          // 0…1
    var inkPixels: Int
}

enum SheetError: Error, CustomStringConvertible {
    case unreadable, fiducials(Int), noQR, badPage
    var description: String {
        switch self {
        case .unreadable: return L.t("ate.err.unreadable")
        case .fiducials(let n): return L.t("ate.err.fid", n)
        case .noQR: return L.t("ate.err.qr")
        case .badPage: return L.t("ate.err.page")
        }
    }
}

/// Encre d'une ligne de la feuille de texte (face 2), redressée. 1 = encre.
struct TextInk {
    let model: String?        // phrase recopiée ; nil = phrase libre
    let pxPerMM: Double
    let w: Int, h: Int
    var ink: [Float]
    let baselineRow: Double   // ligne de base, en pixels depuis le haut
    let xHeightPx: Double     // hauteur d'x des guides, en pixels
}

struct ReadSheet {
    let face: Int
    let lang: String
    let cells: [InkCell]
    let inkThreshold: Double
    var lines: [TextInk] = []
    var penMM: Double? = nil      // épaisseur du trait, mesurée sur l'encre des cases
}

enum SheetReader {
    static let pxPerMM = 12.0

    /// Pages d'un PDF rendues à 300 ppp (toutes en mémoire : réservé aux essais ; l'appli passe par `renderPage`).
    static func images(fromPDF url: URL, dpi: Double = 300, maxPages: Int = 12) -> [CGImage] {
        guard let doc = CGPDFDocument(url as CFURL), doc.numberOfPages > 0 else { return [] }
        return (1...min(doc.numberOfPages, maxPages)).compactMap { renderPage(doc, $0, dpi: dpi) }
    }

    /// Une page, avec son recadrage et sa rotation. Une page géante (PDF piégé) reste sous 7000 px.
    static func renderPage(_ doc: CGPDFDocument, _ n: Int, dpi: Double = 300) -> CGImage? {
        guard let page = doc.page(at: n) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 1, box.height > 1 else { return nil }
        let turned = page.rotationAngle % 180 != 0
        let pw = turned ? box.height : box.width, ph = turned ? box.width : box.height
        let s = min(dpi / 72, 7000 / max(pw, ph))
        let W = max(1, Int(pw * s)), H = max(1, Int(ph * s))
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.scaleBy(x: s, y: s)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: pw, height: ph), rotate: 0, preserveAspectRatio: true))
        ctx.clip(to: box)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// Lit une page : QR (face, langue), repères, redressement, encre des cases.
    static func read(_ img: CGImage, faceHint: Int? = nil, langHint: String = "fr") throws -> ReadSheet {
        guard let full = Raster(img) else { throw SheetError.unreadable }
        let paper = paperLevel(full)
        let threshold = paper * 0.62
        // 1. Repères d'angle, sur une image réduite.
        let small = Raster(img, maxSide: 1400)!
        let kx = Double(full.w) / Double(small.w), ky = Double(full.h) / Double(small.h)
        let marks = findFiducials(small).map { CGPoint(x: ($0.x + 0.5) * kx - 0.5, y: ($0.y + 0.5) * ky - 0.5) }
        guard marks.count == 4 else { throw SheetError.fiducials(marks.count) }
        let s = TypoTemplate.fiducialSize / 2
        let tpl = TypoTemplate.fiducials.map { CGPoint(x: $0.x + s, y: $0.y + s) }   // TL, TR, BL, BR
        // 2. Orientation et page par le code de la marge : on essaie les 4 rotations (sans Vision, peu de mémoire).
        let c = marks.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / 4, y: $0.y + $1.y / 4) }
        let cw = marks.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }   // sens horaire (y vers le bas)
        for r in 0..<4 {
            let q = (0..<4).map { cw[($0 + r) % 4] }                  // TL, TR, BR, BL
            guard let H = Homography(from: tpl, to: [q[0], q[1], q[3], q[2]]) else { continue }
            func dark(_ rect: CGRect) -> Bool {
                var sum = 0.0
                for (u, v) in [(0.3, 0.3), (0.5, 0.5), (0.7, 0.7), (0.3, 0.7), (0.7, 0.3)] {
                    let (x, y) = H.apply(rect.minX + rect.width * u, rect.minY + rect.height * v)
                    sum += full.sample(x, y, full.luma, outside: 255)
                }
                return sum / 5 < threshold
            }
            guard dark(TypoTemplate.orientMark), let code = TypoTemplate.parseCode(TypoTemplate.codeRects.map(dark)) else { continue }
            return sheet(face: code.face, lang: code.lang, full, H, paper: paper, fallback: threshold)
        }
        return try readWithQR(img, full: full, marks: marks, tpl: tpl, paper: paper, threshold: threshold, faceHint: faceHint, langHint: langHint)
    }

    /// Secours : code de marge illisible (tache, gribouillis) → QR par Vision, plus gourmand en mémoire.
    static func readWithQR(_ img: CGImage, full: Raster, marks: [CGPoint], tpl: [CGPoint], paper: Double, threshold: Double, faceHint: Int?, langHint: String) throws -> ReadSheet {
        var face = faceHint, lang = langHint, qrCenter: CGPoint?
        let req = VNDetectBarcodesRequest(); req.symbologies = [.qr]
        let lite = Raster.scaled(img, maxSide: 2000) ?? img
        try? VNImageRequestHandler(cgImage: lite).perform([req])
        if req.results?.contains(where: { $0.payloadStringValue.flatMap(TypoTemplate.parseQR) != nil }) != true, lite !== img {
            try? VNImageRequestHandler(cgImage: img).perform([req])     // QR trop petit : nouvel essai en pleine taille
        }
        for r in req.results ?? [] {
            if let s = r.payloadStringValue, let q = TypoTemplate.parseQR(s) {
                face = q.face; lang = q.lang
                let b = r.boundingBox   // normalisé, origine en bas à gauche
                qrCenter = CGPoint(x: b.midX * Double(full.w), y: (1 - b.midY) * Double(full.h))
            }
        }
        guard let f = face else { throw SheetError.noQR }
        // Orientation : le QR est près du repère haut-droit.
        let ordered = orderCorners(marks, qr: qrCenter, w: Double(full.w), h: Double(full.h))
        guard let H = Homography(from: tpl, to: ordered) else { throw SheetError.badPage }
        guard f < 3 else { throw SheetError.badPage }
        return sheet(face: f, lang: lang, full, H, paper: paper, fallback: threshold)
    }

    /// Page redressée : seuil d'encre réglé sur le stylo, encre des cases, lignes de texte.
    static func sheet(face: Int, lang: String, _ full: Raster, _ H: Homography, paper: Double, fallback: Double) -> ReadSheet {
        let tf = TypoTemplate.faces(lang: lang)[face]
        let threshold = inkThreshold(tf, full, H, paper: paper) ?? fallback
        let cells = tf.cells.map { sampleCell($0, full, H, threshold: threshold, paper: paper) }
        let k = 8.0
        let lines = tf.lines.map { l -> TextInk in
            let r = l.writeRect
            let (w, h, ink, _) = sampleRect(r, k, full, H, threshold: threshold)
            return TextInk(model: l.model, pxPerMM: k, w: w, h: h, ink: ink, baselineRow: (l.baseline - r.minY) * k, xHeightPx: TypoTextLine.xHeight * k)
        }
        let widths = cells.compactMap { $0.strokeWidthMM() }.sorted()
        return ReadSheet(face: face, lang: lang, cells: cells, inkThreshold: threshold, lines: lines, penMM: widths.isEmpty ? nil : widths[widths.count / 2])
    }

    /// Seuil entre papier et encre, d'après le test du stylo (recto) ou l'encre des cases (autres faces).
    /// Un stylo bille bleu clair ou un crayon passent ainsi aussi bien qu'un feutre noir.
    static func inkThreshold(_ f: TypoFace, _ r: Raster, _ H: Homography, paper: Double) -> Double? {
        func values(_ rects: [CGRect], _ k: Double) -> [Double] {
            var v: [Double] = []
            for a in rects {
                let W = Int(a.width * k), Hh = Int(a.height * k)
                guard W > 0, Hh > 0 else { continue }
                for j in 0..<Hh { for i in 0..<W {
                    let (x, y) = H.apply(a.minX + (Double(i) + 0.5) / k, a.minY + (Double(j) + 0.5) / k)
                    let l = r.sample(x, y, r.luma, outside: 255)
                    if l < paper * 0.72 { v.append(l) }     // plus sombre que les guides pâles (≈ 0,78 × papier)
                } }
            }
            return v
        }
        var dark: [Double] = []
        if f.index == 0 {
            let p = TypoTemplate.penTest
            dark = values([CGRect(x: p.minX + 0.8, y: p.minY + 2.8, width: p.width - 1.6, height: p.height - 3.4)], 8)
        }
        if dark.count < 40 { dark = values(f.cells.map(InkCell.area) + f.lines.map(\.writeRect), 4) }
        guard dark.count >= 40 else { return nil }
        dark.sort()
        let ink = dark[dark.count / 4]
        return min(paper * 0.75, max(paper * 0.45, paper - 0.42 * (paper - ink)))
    }

    static func paperLevel(_ r: Raster) -> Double {
        var hist = [Int](repeating: 0, count: 256)
        var i = 0; while i < r.luma.count { hist[Int(r.luma[i])] += 1; i += 7 }
        let peak = (128..<256).max { hist[$0] < hist[$1] } ?? 245
        return Double(peak)
    }

    /// Encre redressée d'une case. Les 4 mm du haut (étiquette) et une marge de 0,8 mm sont ignorés.
    static func sampleCell(_ c: TypoCell, _ r: Raster, _ H: Homography, threshold: Double, paper: Double) -> InkCell {
        let (W, Hh, ink, n) = sampleRect(InkCell.area(c), pxPerMM, r, H, threshold: threshold)
        var out = InkCell(cell: c, pxPerMM: pxPerMM, w: W, h: Hh, ink: ink, inkPixels: n)
        out.removeSpecks(minArea: Int(0.03 * pxPerMM * pxPerMM))
        return out
    }

    /// Encre d'un rectangle de la page (mm), rééchantillonné à `k` pixels par mm.
    static func sampleRect(_ area: CGRect, _ k: Double, _ r: Raster, _ H: Homography, threshold: Double) -> (Int, Int, [Float], Int) {
        let W = max(1, Int(area.width * k)), Hh = max(1, Int(area.height * k))
        var ink = [Float](repeating: 0, count: W * Hh), n = 0
        for j in 0..<Hh {
            for i in 0..<W {
                let (x, y) = H.apply(area.minX + (Double(i) + 0.5) / k, area.minY + (Double(j) + 0.5) / k)
                let l = r.sample(x, y, r.luma, outside: 255), s = r.sample(x, y, r.sat, outside: 0)
                // Les guides sont clairs et bleus ; l'encre est nettement plus sombre que le papier.
                var v = (threshold + 25 - l) / 50
                if s > 90 && l > threshold * 0.85 { v = 0 }
                v = max(0, min(1, v))
                ink[j * W + i] = Float(v)
                if v > 0.5 { n += 1 }
            }
        }
        return (W, Hh, ink, n)
    }

    // MARK: repères

    /// Centres des 4 repères (carré à anneau) : composantes sombres carrées, remplies aux 2/3, avec un point au centre.
    static func findFiducials(_ r: Raster) -> [CGPoint] {
        let W = r.w, H = r.h
        // La page peut n'occuper qu'une partie de la photo : taille admise de 6 mm entre 25 % et 100 % de l'image.
        let mmMax = Double(min(W, H)) / TypoTemplate.pageW, mmMin = mmMax * 0.25
        var dark = [Bool](repeating: false, count: W * H)
        for i in 0..<(W * H) { dark[i] = r.luma[i] < 110 }
        var seen = [Bool](repeating: false, count: W * H)
        var found: [(CGPoint, Double)] = []
        var stack: [Int] = []
        for start in 0..<(W * H) where dark[start] && !seen[start] {
            var minX = W, maxX = 0, minY = H, maxY = 0, count = 0, sx = 0.0, sy = 0.0
            stack.append(start); seen[start] = true
            while let p = stack.popLast() {
                let x = p % W, y = p / W
                count += 1; sx += Double(x); sy += Double(y)
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for q in [p - 1, p + 1, p - W, p + W] where q >= 0 && q < W * H && dark[q] && !seen[q] {
                    if (q == p - 1 && x == 0) || (q == p + 1 && x == W - 1) { continue }
                    seen[q] = true; stack.append(q)
                }
            }
            let bw = Double(maxX - minX + 1), bh = Double(maxY - minY + 1)
            guard bw > 4 * mmMin, bw < 9 * mmMax * 1.45, bh > 4 * mmMin, bh < 9 * mmMax * 1.45, bw / bh > 0.75, bw / bh < 1.33 else { continue }
            let fill = Double(count) / (bw * bh)
            guard fill > 0.55, fill < 0.85 else { continue }
            // Point central sombre, entouré d'un anneau clair.
            let cx = (Double(minX) + Double(maxX)) / 2, cy = (Double(minY) + Double(maxY)) / 2
            let ci = Int(cx), cj = Int(cy)
            guard ci >= 0, cj >= 0, ci < W, cj < H, dark[cj * W + ci] else { continue }
            let ringX = Int(cx - bw * 0.16), ringI = cj * W + max(0, ringX)
            guard !dark[ringI] else { continue }
            found.append((CGPoint(x: cx, y: cy), bw))
        }
        // Un repère par coin : le plus extrême dans chaque direction diagonale, puis tailles cohérentes entre elles.
        guard found.count >= 4 else { return found.map(\.0) }
        let dirs: [(Double, Double)] = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
        var out: [(CGPoint, Double)] = []
        for (dx, dy) in dirs {
            if let best = found.max(by: { $0.0.x * dx + $0.0.y * dy < $1.0.x * dx + $1.0.y * dy }), !out.contains(where: { $0.0 == best.0 }) { out.append(best) }
        }
        let med = out.map(\.1).sorted()[out.count / 2]
        return out.filter { $0.1 > med * 0.7 && $0.1 < med * 1.4 }.map(\.0)
    }

    /// Range les 4 repères en haut-gauche, haut-droit, bas-gauche, bas-droit de la page (même retournée).
    static func orderCorners(_ p: [CGPoint], qr: CGPoint?, w: Double, h: Double) -> [CGPoint] {
        // Par défaut : ordre de l'image.
        let byImage = [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)].map { c in p.min { hypot($0.x - c.x, $0.y - c.y) < hypot($1.x - c.x, $1.y - c.y) }! }
        guard let q = qr else { return byImage }
        let tr = p.min { hypot($0.x - q.x, $0.y - q.y) < hypot($1.x - q.x, $1.y - q.y) }!
        let bl = p.max { hypot($0.x - tr.x, $0.y - tr.y) < hypot($1.x - tr.x, $1.y - tr.y) }!
        let rest = p.filter { $0 != tr && $0 != bl }
        guard rest.count == 2 else { return byImage }
        // Le haut-gauche est le plus proche du haut-droit (largeur < hauteur de la page).
        let tl = hypot(rest[0].x - tr.x, rest[0].y - tr.y) < hypot(rest[1].x - tr.x, rest[1].y - tr.y) ? rest[0] : rest[1]
        let br = tl == rest[0] ? rest[1] : rest[0]
        return [tl, tr, bl, br]
    }
}

extension InkCell {
    /// Épaisseur moyenne du trait (mm) : 2 × surface / périmètre, corrigé du crénelage des pixels.
    func strokeWidthMM() -> Double? {
        guard inkPixels > 60 else { return nil }
        var edges = 0
        for j in 0..<h { for i in 0..<w where ink[j * w + i] > 0.5 {
            if i == 0 || ink[j * w + i - 1] <= 0.5 { edges += 1 }
            if i == w - 1 || ink[j * w + i + 1] <= 0.5 { edges += 1 }
            if j == 0 || ink[(j - 1) * w + i] <= 0.5 { edges += 1 }
            if j == h - 1 || ink[(j + 1) * w + i] <= 0.5 { edges += 1 }
        } }
        return edges == 0 ? nil : 2.54 * Double(inkPixels) / Double(edges) / pxPerMM
    }

    /// Retire les taches plus petites que `minArea` pixels (poussières du scan).
    mutating func removeSpecks(minArea: Int) {
        var seen = [Bool](repeating: false, count: w * h), stack: [Int] = [], comp: [Int] = []
        for s in 0..<(w * h) where ink[s] > 0.5 && !seen[s] {
            comp.removeAll(); stack.append(s); seen[s] = true
            while let p = stack.popLast() {
                comp.append(p)
                let x = p % w
                for q in [p - 1, p + 1, p - w, p + w] where q >= 0 && q < w * h && ink[q] > 0.5 && !seen[q] {
                    if (q == p - 1 && x == 0) || (q == p + 1 && x == w - 1) { continue }
                    seen[q] = true; stack.append(q)
                }
            }
            if comp.count < minArea {
                for p in comp {
                    ink[p] = 0
                    let x = p % w   // efface aussi le halo clair autour
                    for q in [p - 1, p + 1, p - w, p + w] where q >= 0 && q < w * h { if !((q == p - 1 && x == 0) || (q == p + 1 && x == w - 1)) && ink[q] <= 0.5 { ink[q] = 0 } }
                }
                inkPixels -= comp.count
            }
        }
    }
}
