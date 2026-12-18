// mFONTS — dessin du PDF à remplir (2 feuilles, 3 faces) d'après TypoTemplate.
import AppKit
import CoreImage

enum TemplatePDF {
    static let pale = NSColor(srgbRed: 0x9C / 255, green: 0xC9 / 255, blue: 0xE2 / 255, alpha: 1)
    static let pale2 = NSColor(srgbRed: 0xC4 / 255, green: 0xE0 / 255, blue: 0xEF / 255, alpha: 1)
    static let label = NSColor(srgbRed: 0x6F / 255, green: 0xA9 / 255, blue: 0xC9 / 255, alpha: 1)
    static let strip = NSColor(srgbRed: 0xEE / 255, green: 0xF6 / 255, blue: 0xFB / 255, alpha: 1)
    static let text = NSColor(srgbRed: 0x2B / 255, green: 0x26 / 255, blue: 0x19 / 255, alpha: 1)
    static let muted = NSColor(srgbRed: 0x5C / 255, green: 0x53 / 255, blue: 0x3D / 255, alpha: 1)
    static let brand = NSColor(srgbRed: 0x2C / 255, green: 0x9E / 255, blue: 0xD6 / 255, alpha: 1)
    static let defaultInk = NSColor(srgbRed: 0x1D / 255, green: 0x2B / 255, blue: 0x4F / 255, alpha: 1)
    nonisolated(unsafe) static var ink = defaultInk   // encre des remplissages d'essai seulement
    static let k = 72.0 / 25.4

    /// Écrit le PDF. `sample` remplit les cases avec une police manuscrite (pour les essais du moteur).
    static func write(to url: URL, lang: String, sample: NSFont? = nil, inkColor: NSColor? = nil, textSample: NSFont? = nil) -> Bool {
        if let c = inkColor { ink = c } else { ink = defaultInk }
        var box = CGRect(x: 0, y: 0, width: TypoTemplate.pageW * k, height: TypoTemplate.pageH * k)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle as String: TypoText.table(lang)["title"]!, kCGPDFContextCreator as String: "mFONTS"] as CFDictionary) else { return false }
        for face in TypoTemplate.faces(lang: lang) {
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: box.height); ctx.scaleBy(x: k, y: -k)
            let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
            draw(face, lang: lang, ctx: ctx, sample: face.index == 2 ? (textSample ?? sample) : sample)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return true
    }

    // MARK: dessin d'une face

    static func draw(_ face: TypoFace, lang: String, ctx: CGContext, sample: NSFont?) {
        let t = TypoText.table(lang)
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: TypoTemplate.pageW, height: TypoTemplate.pageH))
        for p in TypoTemplate.fiducials { fiducial(ctx, p) }
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(TypoTemplate.orientMark)
        // Code de page (face, langue, version) : carré plein = 1, carré vide = 0.
        for (r, on) in zip(TypoTemplate.codeRects, TypoTemplate.codeBits(face: face.index, lang: lang)) {
            if on { ctx.fill(r) } else { ctx.setStrokeColor(NSColor.black.cgColor); ctx.setLineWidth(0.15); ctx.stroke(r.insetBy(dx: 0.3, dy: 0.3)) }
        }
        // En-tête
        let head = NSMutableAttributedString(string: "m", attributes: [.font: NSFont.systemFont(ofSize: 4.6, weight: .heavy), .foregroundColor: brand])
        head.append(NSAttributedString(string: "FONTS", attributes: [.font: NSFont.systemFont(ofSize: 4.6, weight: .heavy), .foregroundColor: text]))
        head.append(NSAttributedString(string: " · " + t["title"]!, attributes: [.font: NSFont.systemFont(ofSize: 4.6, weight: .medium), .foregroundColor: text]))
        put(head, x: TypoTemplate.x0, baseline: 12.6)
        say(t["face\(face.index)"]!, 2.9, muted, x: TypoTemplate.x0, baseline: 18)
        say(t["writer"]!, 2.7, muted, x: TypoTemplate.x0, baseline: 25)
        line(ctx, TypoTemplate.x0 + 15, 120, 25.4, pale, 0.3)
        qr(ctx, TypoTemplate.qrPayload(face: face.index, lang: lang))
        say("\(face.index + 1) / 3", 2.3, muted, x: TypoTemplate.qrRect.midX, baseline: 28.8, center: true)
        // Consignes
        ctx.setFillColor(strip.cgColor); ctx.addPath(CGPath(roundedRect: CGRect(x: TypoTemplate.x0, y: 29.5, width: TypoTemplate.x1 - TypoTemplate.x0, height: 9), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)); ctx.fillPath()
        if face.index == 2 {
            say(t["step2"]!, 2.45, text, x: TypoTemplate.x0 + 3, baseline: 34.8)
        } else {
            var x = TypoTemplate.x0 + 3
            for i in 1...3 {
                let s = t["step\(face.index).\(i)"]!
                ctx.setFillColor(pale.cgColor); ctx.fillEllipse(in: CGRect(x: x - 0.3, y: 32.1, width: 3.8, height: 3.8))
                say("\(i)", 2.4, .white, x: x + 1.6, baseline: 34.9, center: true, weight: .bold)
                let w = say(s, 2.35, text, x: x + 4.6, baseline: 34.8)
                x += 4.6 + w + 6
            }
            if face.index == 0 {
                let r = TypoTemplate.penTest
                ctx.setFillColor(NSColor.white.cgColor); ctx.setStrokeColor(pale.cgColor); ctx.setLineWidth(0.3)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)); ctx.drawPath(using: .fillStroke)
                say(t["pen"]!, 1.8, label, x: r.minX + 1.6, baseline: r.minY + 2.3)
                if sample != nil { scribble(ctx, in: r) }
            }
        }
        // Sections et cases
        for sec in face.sections {
            say(sec.title, 3.1, text, x: TypoTemplate.x0, baseline: sec.y + 3.6, weight: .bold)
            if !sec.note.isEmpty { say(sec.note, 2.3, muted, x: TypoTemplate.x1, baseline: sec.y + 3.6, right: true) }
            for c in sec.cells { cell(ctx, c, sample: sample) }
        }
        if let r = face.trialRect {
            say(t["trial"]!, 3.1, text, x: TypoTemplate.x0, baseline: r.minY - 2, weight: .bold)
            say(t["trial.note"]!, 2.3, muted, x: TypoTemplate.x1, baseline: r.minY - 2, right: true)
            ctx.setStrokeColor(pale2.cgColor); ctx.setLineWidth(0.3)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)); ctx.strokePath()
            if let f = sample { put(NSAttributedString(string: "Camille Martin", attributes: [.font: f.withSize(11), .foregroundColor: ink]), x: r.minX + 6, baseline: r.minY + 12) }
        }
        // Texte de liaison
        for l in face.lines {
            say(l.model ?? t["free"]!, 3.3, label, x: TypoTemplate.x0, baseline: l.top + 4)
            line(ctx, TypoTemplate.x0, TypoTemplate.x1, l.capLine, pale2, 0.22, dash: [0.4, 0.8])
            line(ctx, TypoTemplate.x0, TypoTemplate.x1, l.xLine, pale, 0.25, dash: [1.2, 0.8])
            line(ctx, TypoTemplate.x0, TypoTemplate.x1, l.baseline, pale, 0.38)
            line(ctx, TypoTemplate.x0, TypoTemplate.x1, l.descLine, pale2, 0.22, dash: [0.4, 0.8])
            if let f = sample {
                let s = NSAttributedString(string: l.model ?? "À bientôt, et merci pour tout !", attributes: [.font: f.withSize(9), .foregroundColor: ink])
                put(s, x: TypoTemplate.x0 + 1, baseline: l.baseline)
            }
        }
        say(t[face.index == 2 ? "foot2" : "foot"]!, 2.3, muted, x: TypoTemplate.x0, baseline: 281)
    }

    static func cell(_ ctx: CGContext, _ c: TypoCell, sample: NSFont?) {
        let r = c.rect
        ctx.setStrokeColor(pale2.cgColor); ctx.setLineWidth(0.3)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)); ctx.strokePath()
        let a = r.minX + 1, b = r.maxX - 1
        line(ctx, a, b, c.accentLine, pale2, 0.18, dash: [0.4, 0.8])
        line(ctx, a, b, c.capLine, pale2, 0.22, dash: [0.4, 0.8])
        line(ctx, a, b, c.xLine, pale, 0.25, dash: [1.2, 0.8])
        line(ctx, a, b, c.baseline, pale, 0.38)
        line(ctx, a, b, c.descLine, pale2, 0.22, dash: [0.4, 0.8])
        say(c.label, 2.5, label, x: r.minX + 1.4, baseline: r.minY + 3.1)
        if let f = sample {
            // Remplissage d'essai : centré, légèrement décalé, comme une vraie main.
            var g = SystemRandomNumberGenerator()
            let jx = Double.random(in: -0.7...0.7, using: &g), rot = Double.random(in: -3...3, using: &g) * .pi / 180
            let s = NSAttributedString(string: c.char, attributes: [.font: f.withSize(13.5), .foregroundColor: ink])
            ctx.saveGState()
            ctx.translateBy(x: r.midX + jx, y: c.baseline); ctx.rotate(by: rot)
            put(s, x: -s.size().width / 2, baseline: 0)
            ctx.restoreGState()
        }
    }

    // MARK: primitives (unités : mm, y vers le bas)

    static func fiducial(_ ctx: CGContext, _ p: CGPoint) {
        let s = TypoTemplate.fiducialSize
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: p.x, y: p.y, width: s, height: s))
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: p.x + 1.4, y: p.y + 1.4, width: 3.2, height: 3.2))
        ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(x: p.x + 2.3, y: p.y + 2.3, width: 1.4, height: 1.4))
    }

    static func qr(_ ctx: CGContext, _ payload: String) {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return }
        f.setValue(payload.data(using: .utf8), forKey: "inputMessage"); f.setValue("M", forKey: "inputCorrectionLevel")
        guard let img = f.outputImage, let cg = CIContext().createCGImage(img, from: img.extent) else { return }
        let r = TypoTemplate.qrRect
        ctx.saveGState(); ctx.interpolationQuality = .none
        ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    static func line(_ ctx: CGContext, _ x1: Double, _ x2: Double, _ y: Double, _ c: NSColor, _ w: Double, dash: [CGFloat] = []) {
        ctx.saveGState(); ctx.setStrokeColor(c.cgColor); ctx.setLineWidth(w); ctx.setLineDash(phase: 0, lengths: dash)
        ctx.move(to: CGPoint(x: x1, y: y)); ctx.addLine(to: CGPoint(x: x2, y: y)); ctx.strokePath(); ctx.restoreGState()
    }

    static func scribble(_ ctx: CGContext, in r: CGRect) {
        ctx.saveGState(); ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(0.55); ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: r.minX + 10, y: r.maxY - 1.5))
        for i in 0..<10 { ctx.addLine(to: CGPoint(x: r.minX + 11 + Double(i) * 2, y: r.maxY - (i % 2 == 0 ? 4.2 : 1.4))) }
        ctx.strokePath(); ctx.restoreGState()
    }

    @discardableResult
    static func say(_ s: String, _ size: Double, _ c: NSColor, x: Double, baseline: Double, center: Bool = false, right: Bool = false, weight: NSFont.Weight = .regular) -> Double {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: c])
        let w = a.size().width
        put(a, x: center ? x - w / 2 : right ? x - w : x, baseline: baseline)
        return w
    }

    /// Dessine une chaîne avec sa ligne de base à `baseline` (contexte retourné, y vers le bas).
    static func put(_ a: NSAttributedString, x: Double, baseline: Double) {
        let font = (a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? .systemFont(ofSize: 3)
        a.draw(at: NSPoint(x: x, y: baseline - font.ascender))
    }
}
