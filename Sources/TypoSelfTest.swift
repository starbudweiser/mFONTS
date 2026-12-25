// mFONTS — essais du moteur de création de typo (`--selftest-typo <dossier>`).
import AppKit
import SwiftUI
import Vision
import CryptoKit

enum TypoSelfTest {
    static func run(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ok = true
        func check(_ name: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + name); if !c { ok = false } }
        // 1. PDF vierge dans les 4 langues, et un PDF rempli avec une police manuscrite.
        for lang in ["fr", "en", "es", "it"] {
            let u = dir.appendingPathComponent("feuille_\(lang).pdf")
            check("PDF vierge \(lang)", TemplatePDF.write(to: u, lang: lang) && (CGPDFDocument(u as CFURL)?.numberOfPages ?? 0) == 3)
        }
        let hand = NSFont(name: "BradleyHandITCTT-Bold", size: 12) ?? NSFont(name: "Noteworthy-Bold", size: 12)!
        let filled = dir.appendingPathComponent("feuille_fr_remplie.pdf")
        check("PDF rempli", TemplatePDF.write(to: filled, lang: "fr", sample: hand))
        // Aperçus PNG des faces (pour contrôle visuel).
        if let doc = CGPDFDocument(filled as CFURL) { for p in 1...doc.numberOfPages { png(doc, p, 110, dir.appendingPathComponent("face\(p).png")) } }
        let faces = TypoTemplate.faces(lang: "fr")
        check("cases recto = 70", faces[0].cells.count == 70)
        check("cases verso = 80", faces[1].cells.count == 80)
        check("lignes texte = 8", faces[2].lines.count == 8)
        check("cases dans la page", faces.flatMap(\.cells).allSatisfy { $0.rect.maxY < 278 && $0.rect.maxX <= TypoTemplate.x1 + 0.01 })
        check("QR aller-retour", TypoTemplate.parseQR(TypoTemplate.qrPayload(face: 1, lang: "it"))! == (TypoTemplate.version, 1, "it"))
        // 2. Écriture TTF : contours d'une police connue → .ttf → relu par CoreText.
        let src = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, 1000, nil)
        var glyphs: [FontGlyph] = []
        for ch in TypoTemplate.lower + TypoTemplate.upper + TypoTemplate.digits + TypoTemplate.accented + TypoTemplate.punctuation {
            let u = Array(ch.utf16); var g = [CGGlyph](repeating: 0, count: u.count)
            guard CTFontGetGlyphsForCharacters(src, u, &g, u.count), let p = CTFontCreatePathForGlyph(src, g[0], nil) else { continue }
            var adv = CGSize.zero; CTFontGetAdvancesForGlyphs(src, .horizontal, g, &adv, 1)
            glyphs.append(FontGlyph(name: "u\(String(format: "%04X", ch.unicodeScalars.first!.value))", unicodes: ch.unicodeScalars.map(\.value), advance: Int(adv.width), path: p))
        }
        let ttf = FontWriter.ttf(FontSpec(family: "Essai mFONTS", glyphs: glyphs))
        let tu = dir.appendingPathComponent("essai.ttf"); try? ttf.write(to: tu)
        let descs = CTFontManagerCreateFontDescriptorsFromData(ttf as CFData) as? [CTFontDescriptor] ?? []
        check("TTF relu par CoreText (\(glyphs.count) glyphes, \(ttf.count) octets)", descs.count == 1)
        if let d = descs.first {
            let f = CTFontCreateWithFontDescriptor(d, 60, nil)
            check("nom de famille", (CTFontCopyFamilyName(f) as String) == "Essai mFONTS")
            let probe = Array("aé?Z9".utf16); var g = [CGGlyph](repeating: 0, count: probe.count)
            check("cmap : a é ? Z 9", CTFontGetGlyphsForCharacters(f, probe, &g, probe.count) && !g.contains(0))
            specimen(f, "Portez ce vieux whisky au juge blond qui fume. 0123456789 À bientôt !", dir.appendingPathComponent("essai_ttf.png"))
        }
        // 3. De bout en bout : PDF rempli → faux scan (tourné, réduit, bruité) → lecture → police.
        let t0 = Date()
        var sheets: [ReadSheet] = []
        for (i, page) in SheetReader.images(fromPDF: filled).enumerated() {
            guard let scan = fakeScan(page, angle: [1.2, -0.8, 0.5][i % 3], scale: 0.975, seed: i) else { check("faux scan \(i)", false); continue }
            if i == 0 { savePNG(scan, dir.appendingPathComponent("scan1.png")) }
            do {
                let s = try SheetReader.read(scan)
                check("face \(i + 1) reconnue (QR + repères)", s.face == i && s.lang == "fr")
                let filledCells = s.cells.filter { $0.inkPixels >= TypoBuilder.minInk }.count
                check("face \(i + 1) : encre dans \(filledCells)/\(s.cells.count) cases", s.cells.isEmpty || filledCells >= s.cells.count - 2)
                sheets.append(s)
            } catch { check("face \(i + 1) : \(error)", false) }
        }
        let (spec, rep) = TypoBuilder.build(family: "Mon écriture essai", sheets: sheets)
        let font = FontWriter.ttf(spec)
        try? font.write(to: dir.appendingPathComponent("mon_ecriture.ttf"))
        print("     \(rep.glyphs) glyphes, vides : \(rep.empty.joined(separator: " ")), \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        if let d = (CTFontManagerCreateFontDescriptorsFromData(font as CFData) as? [CTFontDescriptor])?.first {
            let f = CTFontCreateWithFontDescriptor(d, 70, nil)
            check("police manuscrite relue (\(rep.glyphs) glyphes)", rep.glyphs >= 140)
            specimen(f, "Portez ce vieux whisky au juge blond qui fume.", dir.appendingPathComponent("mon_ecriture_1.png"))
            specimen(f, "ÀÉÇŒ éèêàçù 0123456789 «Où ?» 12,50 € @ & %", dir.appendingPathComponent("mon_ecriture_2.png"))
        } else { check("police manuscrite relue", false) }
        step2(dir, spec: spec, rep: rep, sheets: sheets, hand: hand, check: check)
        // 4. Scans difficiles.
        let blue = dir.appendingPathComponent("rempli_bleu.pdf")
        _ = TemplatePDF.write(to: blue, lang: "fr", sample: hand, inkColor: NSColor(srgbRed: 0.27, green: 0.45, blue: 0.9, alpha: 1))
        let cases: [(String, URL, Double, Double, Bool, Double)] = [   // nom, pdf, ppp, angle, perspective, qualité JPEG
            ("150 ppp", filled, 150, 0.8, false, 0.9), ("stylo bille bleu clair", blue, 300, -1.5, false, 0.9),
            ("photo en perspective", filled, 300, 2.0, true, 0.85), ("JPEG très compressé", filled, 200, 0.4, false, 0.25)]
        for (label, pdf, dpi, angle, persp, q) in cases {
            guard let page = SheetReader.images(fromPDF: pdf, dpi: dpi).first, var scan = fakeScan(page, angle: angle, scale: 0.97, seed: 3) else { check(label, false); continue }
            if persp, let p = perspective(scan) { scan = p }
            if let j = jpeg(scan, q) { scan = j }
            do {
                let s = try SheetReader.read(scan)
                let g = TypoBuilder.glyphs(s)
                check("\(label) : \(g.glyphs.count)/66 lettres", s.face == 0 && g.glyphs.count >= 64)
                if label.hasPrefix("photo") { savePNG(scan, dir.appendingPathComponent("photo.png")) }
            } catch { check("\(label) : \(error)", false) }
        }
        // Page coupée : un repère manque → erreur claire, pas de plantage.
        if let page = SheetReader.images(fromPDF: filled).first, let crop = page.cropping(to: CGRect(x: 0, y: 0, width: page.width, height: page.height * 9 / 10)) {
            do { _ = try SheetReader.read(crop); check("page coupée refusée", false) } catch { check("page coupée refusée (\(error))", true) }
        }
        // 5. Non-régression de la relecture.
        if let page = SheetReader.images(fromPDF: filled).first {
            // Photo à l'horizontale : la page n'occupe que la moitié de la largeur.
            if let wide = place(page, canvas: CGSize(width: 4000, height: 3000), pageHeight: 2800, rotate: 0) {
                check("page au milieu d'une photo large", (try? SheetReader.read(wide))?.face == 0)
            }
            if let turned = place(page, canvas: CGSize(width: 3600, height: 2600), pageHeight: 2500, rotate: 90) {
                check("scan tourné de 90°", (try? SheetReader.read(turned))?.face == 0)
            }
            // Code de marge taché : la lecture passe par le QR.
            if let blot = place(page, canvas: CGSize(width: page.width, height: page.height), pageHeight: Double(page.height), rotate: 0, blotCode: true) {
                check("code de marge taché → secours QR", (try? SheetReader.read(blot))?.face == 0)
            }
            if let s = try? SheetReader.read(page) {
                let g = TypoBuilder.glyphs(s).glyphs
                func parts(_ c: String) -> Int { var n = 0; g.first { $0.0 == c }?.1.path.applyWithBlock { if $0.pointee.type == .moveToPoint { n += 1 } }; return n }
                check("points gardés : i (\(parts("i"))), j (\(parts("j")))", parts("i") >= 2 && parts("j") >= 2)
            }
        }
        let names = ["Zoé", "Zo", "zoé", "Почерк"].map(FontWriter.postScriptName)
        check("noms PostScript distincts et lisibles (\(names.joined(separator: " ")))", Set(names).count == 4 && names[3].hasPrefix("Pocerk"))
        check("autre version de gabarit refusée", TypoTemplate.parseQR("MFONTS-TYPO|v9|f1|fr") == nil
              && TypoTemplate.parseCode(TypoTemplate.codeBits(face: 1, lang: "fr").enumerated().map { $0.offset == 4 ? !$0.element : $0.element }) == nil)
        plumeLink(check)
        print(ok ? "TOUT OK" : "ÉCHECS")
    }

    /// Liaison mPLUME : l'en-tête et un fichier de plus de 64 Ko arrivent dans le même paquet réseau.
    static func plumeLink(_ check: (String, Bool) -> Void) {
        func frame(_ d: Data) -> Data { withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d }
        let key = SymmetricKey(size: .bits256)
        func seal(_ d: Data) -> Data { (try? AES.GCM.seal(d, using: key).combined) ?? Data() }
        // Contenu peu compressible : le fichier compressé dépasse largement 64 Ko.
        let noise = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let doc = (try? JSONSerialization.data(withJSONObject: ["format": "mplume", "version": 1, "pad": noise])) ?? Data()
        let packed = ((try? (doc as NSData).compressed(using: .zlib)) as Data?) ?? Data()
        let header = (try? JSONSerialization.data(withJSONObject: ["op": "send", "size": doc.count, "name": "Essai"])) ?? Data()
        var stored: Data?, replies: [Data] = []
        let conv = PlumeConversation(testKey: key, reply: { replies.append($0) }, store: { d, _ in stored = d; return URL(fileURLWithPath: "/tmp/essai.mplume") })
        var buf = frame(seal(header)) + frame(seal(packed))
        let payload = seal(packed).count
        let kept = conv.drain(&buf)
        let answer = replies.last.flatMap { try? AES.GCM.open(AES.GCM.SealedBox(combined: $0), using: key) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        check("mPLUME : en-tête + fichier de \(payload / 1024) Ko dans le même paquet, reçu entier", kept && payload > 64 * 1024 && stored == doc && answer?["op"] as? String == "ok")
        // Sans authentification, une trame de plus de 64 Ko coupe toujours la connexion.
        let stranger = PlumeConversation(reply: { _ in }, close: {}, store: { _, _ in nil })
        var big = frame(Data(count: 100_000))
        check("mPLUME : trame de 100 Ko refusée avant authentification", !stranger.drain(&big))
    }

    /// Page posée sur un fond plus grand, éventuellement tournée, code de marge éventuellement taché.
    static func place(_ page: CGImage, canvas: CGSize, pageHeight: Double, rotate: Double, blotCode: Bool = false) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.45, green: 0.4, blue: 0.36, alpha: 1)); ctx.fill(CGRect(origin: .zero, size: canvas))
        let ph = pageHeight, pw = ph * Double(page.width) / Double(page.height)
        ctx.translateBy(x: canvas.width / 2, y: canvas.height / 2); ctx.rotate(by: rotate * .pi / 180)
        ctx.draw(page, in: CGRect(x: -pw / 2, y: -ph / 2, width: pw, height: ph))
        if blotCode {   // tache d'encre sur la colonne de code (mm → points de l'image, origine en bas)
            let k = pw / TypoTemplate.pageW
            ctx.setFillColor(.black); ctx.fillEllipse(in: CGRect(x: -pw / 2 + 6 * k, y: ph / 2 - 30 * k, width: 6 * k, height: 12 * k))
        }
        return ctx.makeImage()
    }

    static func perspective(_ img: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: img), w = ci.extent.width, h = ci.extent.height
        guard let f = CIFilter(name: "CIPerspectiveTransform") else { return nil }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: w * 0.04, y: h * 0.97), forKey: "inputTopLeft"); f.setValue(CIVector(x: w * 0.95, y: h * 0.99), forKey: "inputTopRight")
        f.setValue(CIVector(x: 0, y: h * 0.02), forKey: "inputBottomLeft"); f.setValue(CIVector(x: w, y: 0), forKey: "inputBottomRight")
        guard let out = f.outputImage else { return nil }
        let bg = CIImage(color: CIColor(red: 0.55, green: 0.5, blue: 0.45)).cropped(to: ci.extent)
        return CIContext().createCGImage(out.composited(over: bg), from: ci.extent)
    }

    static func jpeg(_ img: CGImage, _ q: Double) -> CGImage? {
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary); CGImageDestinationFinalize(dst)
        guard let src = CGImageSourceCreateWithData(d, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Simule un scan : page tournée, réduite, papier gris, bruit.
    static func fakeScan(_ img: CGImage, angle: Double, scale: Double, seed: Int) -> CGImage? {
        let W = img.width, H = img.height
        var px = [UInt8](repeating: 0, count: W * H * 4)
        guard let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.translateBy(x: Double(W) / 2, y: Double(H) / 2); ctx.rotate(by: angle * .pi / 180); ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -Double(W) / 2 + 12, y: -Double(H) / 2 - 20)
        ctx.setBlendMode(.multiply); ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        var s = UInt64(seed + 7)
        for i in stride(from: 0, to: px.count, by: 4) {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            let n = Int((s >> 59) & 15) - 8
            for c in 0..<3 { px[i + c] = UInt8(max(0, min(255, Int(px[i + c]) + n))) }
        }
        return ctx.makeImage()
    }

    static func savePNG(_ img: CGImage, _ url: URL) {
        if let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
    }

    /// Image d'une ligne de texte dans la police donnée.
    static func specimen(_ f: CTFont, _ s: String, _ url: URL) {
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(a)
        let w = Int(CTLineGetTypographicBounds(line, nil, nil, nil)) + 40, h = Int(CTFontGetSize(f) * 1.8)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.textPosition = CGPoint(x: 20, y: CTFontGetDescent(f) + 20); CTLineDraw(line, ctx)
        if let img = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
    }

    /// Rend une page de PDF en PNG à `dpi`.
    @discardableResult
    static func png(_ doc: CGPDFDocument, _ n: Int, _ dpi: Double, _ url: URL) -> CGImage? {
        guard let page = doc.page(at: n) else { return nil }
        let box = page.getBoxRect(.mediaBox), s = dpi / 72
        guard let ctx = CGContext(data: nil, width: Int(box.width * s), height: Int(box.height * s), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: s, y: s); ctx.drawPDFPage(page)
        guard let img = ctx.makeImage() else { return nil }
        if let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d) }
        return img
    }
}

// MARK: étape 2 : variantes, composées, liaisons, crénage, OTF, WOFF2, mPLUME

extension TypoSelfTest {
    static func glyphIDs(_ f: CTFont, _ s: String) -> [CGGlyph] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f]))
        var out: [CGGlyph] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            var g = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &g); out += g
        }
        return out
    }
    static func width(_ f: CTFont, _ s: String) -> Double {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f])), nil, nil, nil)
    }
    static func font(_ d: Data, _ size: Double = 100) -> CTFont? {
        (CTFontManagerCreateFontDescriptorsFromData(d as CFData) as? [CTFontDescriptor])?.first.map { CTFontCreateWithFontDescriptor($0, size, nil) }
    }

    static func step2(_ dir: URL, spec: FontSpec, rep: TypoBuilder.Report, sheets: [ReadSheet], hand: NSFont, check: (String, Bool) -> Void) {
        check("variantes lues : \(rep.alternates) (e a s t)", rep.alternates == 4)
        check("lettres composées : \(rep.composed.count) (Á Ê Ñ Ü…)", ["Á", "Ê", "Ñ", "Ü", "Ÿ"].allSatisfy { k in rep.composed.contains { $0.0 == k } })
        check("crénage : \(rep.kerning) paires", rep.kerning > 50 && rep.kerning <= 10_000)
        if let t = rep.text {
            print(String(format: "     texte : %d lignes, %d lettres, %d morceaux, mots %.1f mm, lettres %.1f mm, liaison %.2f", t.lines, t.letters, t.parts,
                         t.wordGapMM ?? -1, t.letterGapMM ?? -1, t.liaison ?? -1))
            check("feuille de texte : 8 lignes, espace entre les mots mesuré", t.lines == 8 && t.wordGapMM != nil && !t.joined)
        } else { check("feuille de texte analysée", false) }
        let ttf = FontWriter.ttf(spec)
        guard let f = font(ttf) else { check("TTF étape 2 relu", false); return }
        func has(_ t: String) -> Bool { CTFontCopyTable(f, t.utf8.reduce(0) { $0 << 8 | UInt32($1) }, []) != nil }
        check("tables GSUB et kern présentes", has("GSUB") && has("kern"))
        let gid = Dictionary(spec.glyphs.enumerated().map { ($1.name, CGGlyph($0 + 1)) }, uniquingKeysWith: { a, _ in a })
        let ee = glyphIDs(f, "ee"), me = glyphIDs(f, "me"), le = glyphIDs(f, "le")
        check("« ee » : le 2ᵉ e prend la variante", ee.count == 2 && ee[1] == gid["uni0065.alt"])
        check("alternance : « me » variante, « le » forme normale", me.last == gid["uni0065.alt"] && le.last == gid["uni0065"])
        let kerned = width(f, "To"), plain = width(f, "T") + width(f, "o")
        check(String(format: "crénage appliqué : « To » %.0f < %.0f", kerned, plain), kerned < plain - 2)
        // OTF (CFF) et WOFF2.
        let otf = FontWriter.otf(spec); try? otf.write(to: dir.appendingPathComponent("mon_ecriture.otf"))
        if let o = font(otf) {
            check("OTF relu par CoreText (\(otf.count / 1024) Ko)", (CTFontCopyFamilyName(o) as String) == spec.family && CTFontGetGlyphCount(o) == spec.glyphs.count + 1)
            check("OTF : variantes et crénage aussi", glyphIDs(o, "ee").last == gid["uni0065.alt"] && width(o, "To") < width(o, "T") + width(o, "o") - 2)
            specimen(o, "Portez ce vieux whisky au juge blond qui fume. Élise à Évian.", dir.appendingPathComponent("mon_ecriture_otf.png"))
        } else { check("OTF relu par CoreText", false) }
        if let w = FontWriter.woff2(otf) {
            try? w.write(to: dir.appendingPathComponent("mon_ecriture.woff2"))
            check("WOFF2 : \(w.count / 1024) Ko (OTF \(otf.count / 1024) Ko)", w.count < otf.count && w.prefix(4) == Data("wOF2".utf8))
        } else { check("WOFF2 écrit", false) }
        // Liaisons forcées : formes d'attaque, de milieu et de fin.
        var o = TypoOptions(); o.joins = true
        let fg = sheets.map(TypoBuilder.glyphs)
        var t = Date(); _ = TypoBuilder.spec(family: "x", faces: fg)
        let t0 = Date().timeIntervalSince(t); t = Date()
        let (js, jr) = TypoBuilder.spec(family: "Mon écriture liée", faces: fg, options: o)
        print(String(format: "     calcul de la police : %.2f s détachée, %.2f s liée", t0, Date().timeIntervalSince(t)))
        let jid = Dictionary(js.glyphs.enumerated().map { ($1.name, CGGlyph($0 + 1)) }, uniquingKeysWith: { a, _ in a })
        if let jf = font(FontWriter.ttf(js)) {
            let g = glyphIDs(jf, "anne a")
            // Selon la sortie (haute ou basse) de la lettre d'avant : n ou n.medh, e.fina ou e.finh.
            func one(_ i: Int, _ names: String...) -> Bool { g.indices.contains(i) && names.contains { jid[$0] == g[i] } }
            check("liaisons : a de début, n et n reliés, e de fin, puis a isolé (\(jr.joinForms) formes)",
                  g.count == 6 && one(0, "uni0061.init") && one(1, "uni006E", "uni006E.medh") && one(2, "uni006E", "uni006E.medh")
                  && one(3, "uni0065.fina", "uni0065.finh") && one(4, "space") && one(5, "uni0061.isol"))
            check("liaisons : police marquée, refusée une deuxième fois", { do { _ = try LiaisonFont.link(FontWriter.ttf(js)) { $0 }; return false } catch { return error as? LiaisonFont.Bad == .linked } }())
            check("liaisons en solo : écriture détachée laissée telle quelle", { do { _ = try LiaisonFont.link(FontWriter.ttf(TypoBuilder.spec(family: "x", faces: fg).0)) { $0 }; return false } catch { return error as? LiaisonFont.Bad == .apart } }())
            specimen(jf, "Elles entrent tranquillement dans la maison.", dir.appendingPathComponent("mon_ecriture_liee.png"))
        } else { check("police liée relue", false) }
        // Écriture liée reconnue sur la feuille de texte (script attaché).
        if let snell = NSFont(name: "SnellRoundhand-Bold", size: 12) {
            let u = dir.appendingPathComponent("texte_lie.pdf")
            _ = TemplatePDF.write(to: u, lang: "fr", sample: hand, textSample: snell)
            if let page = SheetReader.images(fromPDF: u).last, let s = try? SheetReader.read(page) {
                let t = TypoBuilder.analyze(s.lines)
                print(String(format: "     texte lié : %d lettres, %d morceaux, liaison %.2f", t.letters, t.parts, t.liaison ?? -1))
                check("écriture liée reconnue (ratio \(String(format: "%.2f", t.joinRatio ?? -1)))", t.joined && t.liaison != nil)
            } else { check("feuille de texte liée lue", false) }
        }
        // mPLUME : fichier valide, puis fichiers piégés.
        do {
            let g = try PlumeImport.parse(syntheticPlume())
            check("mPLUME : \(g.glyphs.count) glyphes, \(g.alts.count) variantes, texte \(g.text?.lines ?? 0) lignes", g.glyphs.count >= 60 && g.alts.count >= 26 && g.text?.lines == 2)
            let (ps, _) = TypoBuilder.spec(family: "Tablette", faces: [g])
            if let pf = font(FontWriter.ttf(ps)) { specimen(pf, "Portez ce vieux whisky au juge blond qui fume.", dir.appendingPathComponent("mplume.png")) }
        } catch { check("mPLUME valide : \(error)", false) }
        func fails(_ j: String, _ label: String) {
            do { _ = try PlumeImport.parse(Data(j.utf8)); check("mPLUME refusé : \(label)", false) } catch { check("mPLUME refusé : \(label) (\(error))", true) }
        }
        fails("{}", "JSON sans format")
        fails(#"{"format":"autre","version":1,"glyphs":[]}"#, "autre format")
        fails(#"{"format":"mplume","version":2,"glyphs":[]}"#, "version future")
        fails(#"{"format":"mplume","version":1,"glyphs":[]}"#, "aucun tracé")
        fails(#"{"format":"mplume","version":1,"glyphs":[{"char":"a","traces":[{"strokes":[[[1e300,5,0,0.5,0]]]}]}]}"#, "coordonnées absurdes")
        let many = "[" + Array(repeating: "[[0,0,0,0.5,0]]", count: 400).joined(separator: ",") + "]"
        fails(#"{"format":"mplume","version":1,"glyphs":[{"char":"a","traces":[{"strokes":"# + many + "}]}]}", "trop de traits")
        let names = #"{"format":"mplume","version":1,"glyphs":[{"char":"ab","traces":[{"strokes":[[[0,0],[1,-3]]]}]},{"char":"\u0007","traces":[{"strokes":[[[0,0],[1,-3]]]}]},{"char":"x","traces":[{"strokes":[[[0,0,0,1],[2,-4,5,1]]]}]}]}"#
        if let g = try? PlumeImport.parse(Data(names.utf8)) { check("mPLUME : caractères invalides ignorés", g.glyphs.map(\.0) == ["x"]) } else { check("mPLUME : caractères invalides ignorés", false) }
        // Retours de la relecture : glyphe géant, é décomposé, U+FFFF, bombe de crochets, homographie dégénérée.
        let giant = #"{"format":"mplume","version":1,"metrics":{"xHeightMM":1.5},"glyphs":[{"char":"W","traces":[{"strokes":[[[-999,0,0,1],[999,-1,5,1]]]}]},{"char":"x","traces":[{"strokes":[[[0,0,0,1],[2,-4,5,1]]]}]}]}"#
        if let g = try? PlumeImport.parse(Data(giant.utf8)) {
            check("mPLUME : tracé géant écarté, le reste lu", g.glyphs.map(\.0) == ["x"] && g.empty == ["W"])
        } else { check("mPLUME : tracé géant écarté", false) }
        let deco = #"{"format":"mplume","version":1,"glyphs":[{"char":"e\u0301","traces":[{"strokes":[[[0,0,0,1],[2,-4,5,1]]]}]},{"char":"\uffff","traces":[{"strokes":[[[0,0,0,1],[2,-4,5,1]]]}]},{"char":"e","traces":[{"strokes":[[[0,0,0,1],[3,-3,5,1]]]}]}]}"#
        if let g = try? PlumeImport.parse(Data(deco.utf8)) {
            let map = Dictionary(g.glyphs.map { ($0.0, $0.1.unicodes) }, uniquingKeysWith: { a, _ in a })
            check("mPLUME : é décomposé → U+00E9 seul, U+FFFF refusé", map["é"] == [0xE9] && map["e"] == [0x65] && g.glyphs.count == 2)
        } else { check("mPLUME : é décomposé", false) }
        fails(String(repeating: "[", count: 1_600_000), "bombe de crochets")
        var huge = FontGlyph(name: "uni0057", unicodes: [0x57], advance: 160_000, path: CGPath(rect: CGRect(x: 0, y: 0, width: 160_000, height: 500), transform: nil))
        let bad = FontWriter.ttf(FontSpec(family: "Bornes", glyphs: [huge, FontGlyph(name: "uniFFFF", unicodes: [0xFFFF], advance: 300, path: CGPath(rect: CGRect(x: 0, y: 0, width: 200, height: 200), transform: nil))]))
        huge.advance = 0
        check("police aux glyphes hors bornes écrite sans planter, relue", font(bad) != nil)
        let r = Raster(w: 2, h: 2, luma: [0, 0, 0, 0], sat: [0, 0, 0, 0])
        check("homographie dégénérée : échantillon hors image", r.sample(.infinity, .nan, r.luma, outside: 255) == 255)
        // Encre claire (crayon gris, ≈ 0,7 × papier).
        let pencil = dir.appendingPathComponent("rempli_crayon.pdf")
        _ = TemplatePDF.write(to: pencil, lang: "fr", sample: hand, inkColor: NSColor(white: 0.66, alpha: 1))
        if let page = SheetReader.images(fromPDF: pencil).first, let scan = fakeScan(page, angle: 0.6, scale: 0.97, seed: 5), let sh = try? SheetReader.read(scan) {
            let g = TypoBuilder.glyphs(sh)
            check("crayon clair : \(g.glyphs.count)/66 lettres (seuil \(Int(sh.inkThreshold)))", g.glyphs.count >= 64)
        } else { check("crayon clair lu", false) }
    }

    /// Faux fichier mPLUME : contours d'une police manuscrite parcourus comme des traits (2 tracés par lettre), plus 2 phrases.
    static func syntheticPlume() -> Data {
        let base = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, 100, nil)
        let size = 100 * 6 / (CTFontGetXHeight(base) * 25.4 / 72)          // hauteur d'x de 6 mm
        func strokes(_ p: CGPath, dx: Double, k: Double) -> [[[Double]]] {
            var out: [[[Double]]] = [], cur: [[Double]] = []
            var t = 0.0
            let pts = TypoBuilder.points(p, step: 1.5)
            var last: CGPoint?
            for q in pts {
                if let l = last, hypot(q.x - l.x, q.y - l.y) > 4 { if cur.count > 1 { out.append(cur) }; cur = [] }
                t += 8; cur.append([(q.x * 25.4 / 72) * k + dx, -(q.y * 25.4 / 72) * k, t, 0.6, 40]); last = q
            }
            if cur.count > 1 { out.append(cur) }
            return out
        }
        let f = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, size, nil)
        var glyphs: [[String: Any]] = []
        for ch in TypoTemplate.lower + TypoTemplate.upper + TypoTemplate.digits {
            let u = Array(ch.utf16); var g = [CGGlyph](repeating: 0, count: u.count)
            guard CTFontGetGlyphsForCharacters(f, u, &g, u.count), let p = CTFontCreatePathForGlyph(f, g[0], nil) else { continue }
            glyphs.append(["char": ch, "traces": [["strokes": strokes(p, dx: 0, k: 1)], ["strokes": strokes(p, dx: 0.3, k: 1.06)]]])
        }
        var text: [[String: Any]] = []
        for m in ["Elles entrent dans la maison.", "Le chat noir dort sous la table."] {
            var all: [[[Double]]] = []
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: m, attributes: [.font: f]))
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                var g = [CGGlyph](repeating: 0, count: n), pos = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &g); CTRunGetPositions(run, CFRange(), &pos)
                for i in 0..<n { if let p = CTFontCreatePathForGlyph(f, g[i], nil) { all += strokes(p, dx: pos[i].x * 25.4 / 72, k: 1) } }
            }
            text.append(["model": m, "strokes": all])
        }
        let doc: [String: Any] = ["format": "mplume", "version": 1, "template": 1, "lang": "fr", "name": "Essai",
                                  "device": ["model": "Huion Note E", "dpi": 320], "pen": ["widthMM": 0.5, "pressureMean": 0.6, "xHeightMM": 6],
                                  "glyphs": glyphs, "text": text, "metrics": ["baselineMM": 0, "xHeightMM": 6, "capHeightMM": 9, "descenderMM": 4]]
        return (try? JSONSerialization.data(withJSONObject: doc)) ?? Data()
    }
}

// MARK: interface de l'Atelier, hors écran

extension TypoSelfTest {
    @MainActor
    static func runUI(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ok = true
        func check(_ name: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + name); if !c { ok = false } }
        let a = Atelier.shared
        func wait() { let t = Date(); while (a.busy || a.building) && Date().timeIntervalSince(t) < 60 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        func shot(_ name: String) {
            for dark in [true, false] {
                let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let host = NSHostingView(rootView: MainView()); win.contentView = host
                host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)_\(dark ? "sombre" : "clair").png"))
                }
                win.contentView = nil
            }
        }
        Catalog.shared.selection = .atelier
        a.step = 0; shot("1_vide")
        // Cas limites d'abord : fichier qui n'est pas une feuille, image vide, PDF vierge.
        let junk = dir.appendingPathComponent("pas_une_feuille.png")
        if let ctx = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600)); savePNG(ctx.makeImage()!, junk)
        }
        let text = dir.appendingPathComponent("pas_une_image.jpg"); try? Data("bonjour".utf8).write(to: text)
        a.importFiles([junk, text, dir.appendingPathComponent("absent.pdf")]); wait()
        check("3 erreurs signalées, aucun glyphe", a.sources.filter { $0.error != nil }.count == 3 && a.glyphs.isEmpty && a.preview == nil)
        let blank = dir.appendingPathComponent("vierge.pdf"); _ = TemplatePDF.write(to: blank, lang: "fr")
        a.importFiles([blank]); wait()
        print("     vierge : sources \(a.sources.map { "\($0.face ?? -1):\($0.read)" }) glyphes \(a.glyphs.count) vides \(a.empty.count) erreurs \(a.sources.compactMap(\.error))")
        check("PDF vierge : 3 faces, 0 glyphe, 146 cases à revoir", a.sources.filter { $0.face != nil }.count == 3 && a.glyphs.isEmpty && a.empty.count == 146)
        shot("1_erreurs")
        for s in a.sources { a.removeSource(s) }
        check("tout retiré", a.sources.isEmpty && a.glyphs.isEmpty)
        // Feuilles remplies, scannées de travers et la page 2 à l'envers.
        let hand = NSFont(name: "BradleyHandITCTT-Bold", size: 12)!
        let filled = dir.appendingPathComponent("rempli.pdf"); _ = TemplatePDF.write(to: filled, lang: "fr", sample: hand)
        var scans: [URL] = []
        for (i, page) in SheetReader.images(fromPDF: filled).enumerated() {
            let u = dir.appendingPathComponent("scan\(i + 1).jpg")
            if let s = fakeScan(page, angle: i == 1 ? 180.7 : 1.1, scale: 0.97, seed: i), let d = CGImageDestinationCreateWithURL(u as CFURL, "public.jpeg" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, s, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary); CGImageDestinationFinalize(d)
            }
            scans.append(u)
        }
        let t0 = Date()
        a.importFiles(scans); wait()
        print("     import de 3 JPEG : \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        check("3 faces lues, page à l'envers comprise", Set(a.sources.compactMap(\.face)) == [0, 1, 2] && a.sources.allSatisfy { $0.error == nil })
        check("glyphes ≥ 140, aperçu prêt", a.glyphs.count >= 140 && a.preview != nil)
        check("passage auto à « Vérifier »", a.step == 1)
        a.selected = "g"; shot("2_verifier")
        a.importFiles(scans); wait()
        check("réimport : pas de doublon de source", a.sources.count == 3)
        // Nom piégé : caractères interdits, très long, vide.
        a.name = "  ../Mon:écriture/<test>\n" + String(repeating: "x", count: 80); RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        check("nom nettoyé (≤ 48, sans / ni :)", a.familyName.count <= 48 && !a.installURL.lastPathComponent.contains("/") && !a.installURL.lastPathComponent.contains(":")
              && a.installURL.deletingLastPathComponent() == Atelier.folder)
        a.name = String(repeating: "a" + String(repeating: "\u{0301}", count: 230), count: 48); RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        check("nom à accents empilés : borné à 63 unités UTF-16, police relue", a.familyName.utf16.count <= 63 && a.preview != nil)
        a.name = "   "; RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        check("nom vide → nom par défaut", a.familyName == L.t("ate.default.name"))
        a.name = "Essai Atelier"; RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        a.step = 2; shot("3_generer")
        // Réglages : chaque changement relance le calcul, sans bloquer l'interface.
        let t1 = Date()
        a.options.joins = true
        let returned = Date().timeIntervalSince(t1); wait()
        check(String(format: "liaisons : calcul en tâche de fond (main rendu en %.0f ms, %d formes)", returned * 1000, a.report?.joinForms ?? 0), returned < 0.05 && (a.report?.joinForms ?? 0) > 50)
        shot("3_generer_liee")
        a.options.joins = nil; a.options.kerning = false; wait()
        check("crénage désactivable", a.report?.kerning == 0)
        a.options.kerning = true; wait()
        a.formats = ["ttf", "otf", "woff2"]
        let files = a.files()
        check("export : TTF, OTF et WOFF2 (\(files.map { "\($0.0) \($0.1.count / 1024) Ko" }.joined(separator: ", ")))", files.map(\.0) == ["ttf", "otf", "woff2"] && files.allSatisfy { !$0.1.isEmpty })
        for (ext, d) in files { try? d.write(to: dir.appendingPathComponent("export.\(ext)")) }
        // mPLUME : un fichier de tablette s'ajoute comme 4ᵉ source.
        let plume = dir.appendingPathComponent("essai.mplume")
        try? syntheticPlume().write(to: plume)
        a.importFiles([plume]); wait()
        check("fichier .mplume importé (\(a.faces[PlumeImport.face]?.glyphs.count ?? 0) glyphes)", a.sources.contains { $0.face == PlumeImport.face && $0.error == nil })
        a.step = 0; shot("1_avec_tablette")
        a.step = 2
        a.name = "Nom tapé juste avant"; a.install()   // clic dans les 400 ms qui suivent la frappe
        if let d = (CTFontManagerCreateFontDescriptorsFromURL(a.installURL as CFURL) as? [CTFontDescriptor])?.first {
            check("installe le nom affiché, pas l'ancien", (CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String) == "Nom tapé juste avant")
        } else { check("installe le nom affiché", false) }
        a.name = "Essai Atelier"
        a.install()
        check("installée dans la bibliothèque", Catalog.shared.fonts.contains { $0.family == "Essai Atelier" && $0.lib == "ecritures" })
        a.install()
        check("réinstaller ne double pas", Catalog.shared.fonts.filter { $0.path == a.installURL.path }.count == 1)
        print(ok ? "TOUT OK" : "ÉCHECS")
    }
}

extension TypoSelfTest {
    /// Mémoire réellement occupée par le processus (Mo).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    @MainActor
    static func measureImport(_ urls: [URL]) {
        if ProcessInfo.processInfo.environment["TYPO_STAGES"] != nil, let u = urls.first {
            func m(_ s: String) { print(String(format: "%-28@ %.0f Mo", s as NSString, footprintMB())) }
            m("départ")
            let img = Atelier.load(u).first!; m("image chargée")
            autoreleasepool { _ = Raster(img); m("raster plein (libéré ?)") }; m("après raster")
            autoreleasepool {
                let lite = Raster.scaled(img, maxSide: 2000)!
                let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
                let f = det?.features(in: CIImage(cgImage: lite)) as? [CIQRCodeFeature]
                m("cidetector : " + (f?.first?.messageString ?? "rien"))
            }; m("après cidetector")
            autoreleasepool { let req = VNDetectBarcodesRequest(); req.symbologies = [.qr]; try? VNImageRequestHandler(cgImage: Raster.scaled(img, maxSide: 2000)!).perform([req]); m("vision réduite") }; m("après vision")
            autoreleasepool { _ = try? SheetReader.read(img) }; m("après read")
            autoreleasepool { _ = try? SheetReader.read(img) }; m("après read ×2")
            return
        }
        let a = Atelier.shared
        let before = footprintMB(); var peak = before
        let t = Date()
        a.importFiles(urls)
        while a.busy { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); peak = max(peak, footprintMB()) }
        let after = footprintMB()
        print(String(format: "import : %.2f s · mémoire avant %.0f Mo, pic %.0f Mo, après %.0f Mo · %d glyphes", Date().timeIntervalSince(t), before, peak, after, a.glyphs.count))
    }
}

extension TypoSelfTest {
    /// Boîte d'enregistrement de la feuille, rendue hors écran en clair ou en sombre.
    @MainActor
    static func dialogs(dark: Bool, dir: URL) {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let win = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 230), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSApp.appearance
        let host = NSHostingView(rootView: SavePDFSheet(shown: .constant(true)).environment(\.colorScheme, dark ? .dark : .light))
        win.contentView = host; host.setFrameSize(host.fittingSize); host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("pdf_\(dark ? "sombre" : "clair").png"))
        }
    }
}

extension TypoSelfTest {
    /// `--selftest-harmonize <fichier.mplume> <dossier>` : harmonisation d'une vraie écriture (comparaison avant / après).
    static func harmonize(_ file: URL, dir: URL) {
        var ok = true
        func check(_ name: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + name); if !c { ok = false } }
        guard let data = try? Data(contentsOf: file), let face = try? PlumeImport.parse(data) else { print("ÉCHEC lecture"); return }
        // Traits de texte rangés dans la mauvaise ligne (fichiers d'avant le 19/12/2026).
        if let f = try? JSONDecoder().decode(MPlumeFile.self, from: data) {
            let moved = (f.text ?? []).reduce(0) { n, l in
                n + zip(PlumeImport.sanitize(l.strokes), Harmonize.rerow(PlumeImport.sanitize(l.strokes))).filter { $0.0.first?[1] != $0.1.0.first?[1] }.count }
            print("traits de texte remis dans leur ligne : \(moved)")
        }
        guard let h = face.harmonized else { check("harmonisation calculée", false); return }
        func spread(_ list: [(String, FontGlyph)], _ fam: String) -> (Double, Int) {
            // Lettres sans accent (comparaison par scalaires : en Swift, « à » == « a » + accent), sans i ni j ni jambage descendant
            // (le jambage est borné à 1,5 hauteur d'x, ce qui peut réduire la lettre entière).
            let hs = list.filter { Harmonize.family($0.0) == fam && $0.0.decomposedStringWithCanonicalMapping.unicodeScalars.count == 1
                                   && !["i", "j"].contains($0.0) && Double($0.1.path.boundingBoxOfPath.minY) > -0.25 * TypoBuilder.xU }
                .map { Double($0.1.path.boundingBoxOfPath.maxY) }
            guard hs.count > 2 else { return (0, hs.count) }
            let m = hs.reduce(0, +) / Double(hs.count), sd = (hs.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(hs.count)).squareRoot()
            return (sd / m * 100, hs.count)
        }
        if ProcessInfo.processInfo.environment["HARMO_DEBUG"] != nil {
            let raw = Dictionary(face.glyphs.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
            for (c, g) in h.glyphs where Harmonize.family(c) == "x" || Harmonize.family(c) == "cap" {
                print(c, Harmonize.family(c)!, Int(raw[c]?.path.boundingBoxOfPath.maxY ?? -1), Int(g.path.boundingBoxOfPath.maxY), Int(g.path.boundingBoxOfPath.minY))
            }
        }
        for fam in ["x", "asc", "cap", "dig"] {
            let a = spread(face.glyphs, fam), b = spread(h.glyphs, fam)
            print(String(format: "%-4@ hauteurs : %5.1f %% → %4.1f %%  (%d lettres)", fam as NSString, a.0, b.0, b.1))
            if fam == "x" || fam == "cap" { check("\(fam) : hauteurs égalisées (< 3 %)", b.0 < 3) }
        }
        check("approches mesurées : \(h.sides.count)", h.sides.count > 40)
        let space = h.spaceRatio.map { Int(($0 * 450).rounded()) }
        print("espace des mots : \(space.map(String.init) ?? "par défaut") / 450 (hauteur d'x)")
        let sample = "Portez ce vieux whisky au juge blond qui fume. 1234567890"
        for (name, on) in [("harmonisee", true), ("brute", false)] {
            var o = TypoOptions(); o.harmonize = on
            let (spec, rep) = TypoBuilder.spec(family: "Marie " + name, faces: [face], options: o)
            check("\(name) : police écrite (\(rep.glyphs) glyphes, harmonisée : \(rep.harmonized))", rep.harmonized == on)
            if let f = font(FontWriter.ttf(spec), 90) { specimen(f, sample, dir.appendingPathComponent("marie_\(name).png")) }
        }
        print(ok ? "TOUT OK" : "ÉCHECS")
    }
}
