// mFONTS — essai de « Ma signature » (`--selftest-signature <dossier>`, avec MFONTS_DATA_DIR) : tracés calculés, exports, photo, réception.
import SwiftUI
import AppKit
import CoreText

enum SignSelfTest {
    /// Une boucle, des vagues et un soulignement, en mm (y vers le bas).
    static func strokes() -> [InkStroke] {
        func s(_ n: Int, _ f: (Double) -> (Double, Double)) -> InkStroke {
            (0...n).map { i in let t = Double(i) / Double(n), p = f(t); return [p.0, p.1, Double(i * 8), 0.3 + 0.4 * sin(t * .pi), 0] }
        }
        return [s(60) { t in let a = 0.5 + 5.4 * t; return (10 + 7 * cos(a), -9 - 9 * sin(a)) },
                s(200) { t in (18 + 45 * t + 1.8 * sin(t * 38), -3.5 + 3 * cos(t * 38) * (1 - t / 2)) },
                s(40) { t in (62 - 55 * t, 5 - 2 * t) }]
    }

    @MainActor static func run(_ dir: URL) {
        var ok = true
        func check(_ n: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + n); if !c { ok = false } }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var doc = SignDoc(); doc.versions[0] = SignVersion(strokes: strokes())
        let v = doc.versions[0]!

        if let d = SignArt.png(v, weight: 1, color: 1, width: 2000), let r = NSBitmapImageRep(data: d) {
            try? d.write(to: dir.appendingPathComponent("signature.png"))
            let corners = [(0, 0), (r.pixelsWide - 1, 0), (0, r.pixelsHigh - 1), (r.pixelsWide - 1, r.pixelsHigh - 1)]
            check("PNG \(r.pixelsWide) × \(r.pixelsHigh), coins transparents", r.pixelsWide == 2000 && corners.allSatisfy { r.colorAt(x: $0.0, y: $0.1)?.alphaComponent == 0 })
        } else { check("PNG", false) }
        if let d = SignArt.pdf(v, weight: 1, color: 1) {
            try? d.write(to: dir.appendingPathComponent("signature.pdf"))
            let text = String(decoding: d, as: UTF8.self)
            check("PDF sans image (\(d.count) octets)", !text.contains("/Subtype /Image") && CGPDFDocument(CGDataProvider(data: d as CFData)!) != nil)
        } else { check("PDF", false) }
        if let d = SignArt.ttf(doc.versions, weight: 1, family: "Signature essai") {
            let u = dir.appendingPathComponent("signature.ttf"); try? d.write(to: u)
            let fd = (CTFontManagerCreateFontDescriptorsFromData(d as CFData) as! [CTFontDescriptor]).first
            check("TTF lisible par CoreText (\(d.count) octets)", fd != nil)
            if let fd {
                let f = CTFontCreateWithFontDescriptor(fd, 200, nil)
                let u16 = Array("aAbc".utf16); var g = [CGGlyph](repeating: 0, count: 4); CTFontGetGlyphsForCharacters(f, u16, &g, 4)
                check("a = A, versions non écrites sans touche (\(g))", g[0] != 0 && g[0] == g[1] && g[2] == 0 && g[3] == 0)
                var box = CGRect.zero; var gl = g[0]; CTFontGetBoundingRectsForGlyphs(f, .default, &gl, &box, 1)
                let src = SignArt.path(v, weight: 1).boundingBoxOfPath
                check(String(format: "proportions gardées (%.3f pour %.3f)", box.width / box.height, src.width / src.height), abs(box.width / box.height - src.width / src.height) < 0.03)
            }
        } else { check("TTF", false) }

        // Photo : la signature dessinée en noir sur un papier gris, puis relue.
        if let p = SignArt.png(v, weight: 1, color: 0, width: 1400), let img = NSBitmapImageRep(data: p)?.cgImage,
           let g = CGContext(data: nil, width: img.width + 200, height: img.height + 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            g.setFillColor(CGColor(gray: 0.78, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: g.width, height: g.height))
            g.draw(img, in: CGRect(x: 100, y: 100, width: img.width, height: img.height))
            let read = g.makeImage().flatMap(SignArt.read)
            check("photo relue (\(read?.loops?.count ?? 0) contours)", (read?.loops?.count ?? 0) >= 3)
            if let read {
                let a = SignArt.path(read, weight: 1).boundingBoxOfPath, b = SignArt.path(v, weight: 1).boundingBoxOfPath
                check(String(format: "photo : mêmes proportions (%.3f pour %.3f)", a.width / a.height, b.width / b.height), abs(a.width / a.height - b.width / b.height) < 0.05)
                if let d = SignArt.png(read, weight: 1, color: 0, width: 1000) { try? d.write(to: dir.appendingPathComponent("photo.png")) }
            }
        } else { check("photo", false) }

        // Réception : un envoi qui ne porte qu'une signature.
        let plume: [String: Any] = ["format": "mplume", "version": 1, "glyphs": [] as [Any], "text": [] as [Any],
                                    "signature": ["weight": 1.5, "color": "#0B4FC4", "versions": [["strokes": strokes()], NSNull(), ["strokes": strokes()]]] as [String: Any]]
        let pf = dir.appendingPathComponent("envoi.mplume")
        try? JSONSerialization.data(withJSONObject: plume).write(to: pf)
        let got = SignArt.fromPlume(pf)
        check("signature reçue de mPLUME (épais, bleu, versions 1 et 3)", got?.weight == 2 && got?.color == 2 && got?.versions[0] != nil && got?.versions[1] == nil && got?.versions[2] != nil)

        // La feuille, rendue hors écran dans les deux thèmes.
        doc.versions[1] = SignVersion(strokes: [strokes()[0]])
        SignStore.shared.doc = doc
        func shot<V: View>(_ view: V, _ size: NSSize, _ name: String, _ dark: Bool) {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: size)
            let w = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentView = host; w.setFrameOrigin(NSPoint(x: -4000, y: -4000)); w.orderBack(nil); w.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
            }
            w.orderOut(nil)
        }
        for dark in [false, true] {
            shot(SignatureView(shown: .constant(true)), NSSize(width: 1120, height: 700), dark ? "feuille-sombre.png" : "feuille-claire.png", dark)
            shot(SignatureCard(open: .constant(false)).padding(14).background(Theme.card).frame(width: 1000), NSSize(width: 1000, height: 104), dark ? "carte-sombre.png" : "carte-claire.png", dark)
        }
        print(ok ? "SIGNATURE : tout passe" : "SIGNATURE : échecs")
    }
}
