// mFONTS — essai du panneau « Identifier une police » : recherche réelle et captures des vues, clair et sombre.
import SwiftUI
import AppKit
import CoreText

@MainActor
enum IdentifySelfTest {
    static func sign(_ text: String, font: String, size: CGFloat, angle: CGFloat) -> CGImage? {
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let ln = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f,
                                                                                                kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 0.94, green: 0.89, blue: 0.78, alpha: 1)]))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let w = CTLineGetTypographicBounds(ln, &a, &d, &l)
        let W = Int(w + size * 1.6), H = Int(a + d + size * 1.4)
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(red: 0.12, green: 0.23, blue: 0.18, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2); c.rotate(by: angle); c.translateBy(x: -w / 2, y: -(a - d) / 2)
        c.textPosition = .zero; CTLineDraw(ln, c)
        return c.makeImage()
    }

    static func signCT(_ text: String, font: CTFont, angle: CGFloat) -> CGImage? {
        let ln = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                                                                kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 0.1, alpha: 1)]))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let w = CTLineGetTypographicBounds(ln, &a, &d, &l), size = CTFontGetSize(font)
        let W = Int(w + size * 1.6), H = Int(a + d + size * 1.4)
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 0.97, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.textPosition = CGPoint(x: size * 0.8, y: size * 0.7 + d); CTLineDraw(ln, c)
        return c.makeImage()
    }

    /// Affiche ce que le moteur lit dans une image (mise au point de la lecture).
    static func readImage(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("image illisible"); return }
        if let pv = ProcessInfo.processInfo.environment["FM_FLOW"], let p = FMProvider(rawValue: pv) {
            // Parcours complet de l'appli : lecture, classement, transcription par l'IA, nouveau classement.
            FMAI.provider = p
            let m = IdentifyModel.shared
            m.aiOn = true
            m.load(img, remember: false)
            let end = Date().addingTimeInterval(240)
            func wait(_ c: () -> Bool) { while !c() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
            wait { m.phase == .done }
            print("avant l'IA :", m.lines.map(\.text), "→", m.hits.prefix(4).map(\.face.name))
            wait { m.aiState == .done || { if case .failed = m.aiState { return true }; return false }() }
            RunLoop.main.run(until: Date().addingTimeInterval(8))
            wait { m.webState != .loading }
            print("web :", m.webState, m.web.map { "\($0.similarity) \($0.name) \($0.url?.host ?? "—")" })
            print("après l'IA :", m.lines.map(\.text), "→", m.hits.prefix(6).map { String(format: "%.2f %@", $0.distance, $0.face.name) })
            print("IA :", m.ai.prefix(4).map { "\($0.confidence) % \($0.name)" }, m.aiState)
            print("catégorie IA :", m.aiCategory ?? "nil", m.ai.map(\.category), "classes :", m.hits.prefix(8).map { "\($0.face.name)=\($0.face.scriptKind)" })
            for (i, l) in m.lines.enumerated() { print("ligne \(i + 1)", Int(l.band.minY), "–", Int(l.band.maxY), "liée", l.connected, "lettres", l.glyphs.map { "\($0.char)\(Int(l.displayRect($0).height))" }.joined(separator: " ")) }
            if let out = ProcessInfo.processInfo.environment["FM_SHOT"] {
                _ = NSApplication.shared; NSApp.appearance = NSAppearance(named: .darkAqua)
                let env = ProcessInfo.processInfo.environment
                if let pk = env["FM_PICK"], let h = m.hits.first(where: { $0.face.name.localizedCaseInsensitiveContains(pk) }) { m.pick(h.id) }
                if let li = env["FM_LINE"].flatMap(Int.init), m.lines.indices.contains(li) { m.lineIndex = li; wait { m.phase == .done } }
                if env["FM_WAIT"] != nil { m.aiState = .loading; m.webState = .loading }   // capture de l'attente
                if let u = env["FM_PAGE"] { m.page = Portal(id: "web", name: "Mrs Saint Delafield", url: u, kind: "web", license: "mixed") }
                if env["FM_WEBALL"] != nil {   // chaque résultat web réel : l'aperçu se charge-t-il, sans rien installer ?
                    RemoteCatalog.shared.load(); wait { !RemoteCatalog.shared.families.isEmpty }
                    let before = Catalog.shared.fonts.count
                    for f in m.web { m.showWeb(f.name); let t = Date().addingTimeInterval(20); while m.webShownFont == nil && m.webShown != nil && Date() < t { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
                        print("aperçu", f.name, ":", m.webShownFont != nil ? "oui" : "non") }
                    if let f = m.web.first { m.showWeb(f.name); wait { m.webShownFont != nil } }
                    print("rien installé :", Catalog.shared.fonts.count == before)
                }
                if let n = env["FM_WEBSHOW"] {
                    RemoteCatalog.shared.load()
                    wait { !RemoteCatalog.shared.families.isEmpty }
                    m.webState = .done; m.web = [FMWebFont(name: n, foundry: "Sudtipos", url: URL(string: "https://fonts.google.com"), free: true, similarity: 78, why: "Signature fine")]
                    m.showWeb(n); wait { m.webShownFont != nil }; print("aperçu web :", m.webShownFont != nil)
                }
                shot(URL(fileURLWithPath: out), .dark, w: CGFloat(env["FM_W"].flatMap(Double.init) ?? 1010), h: CGFloat(env["FM_H"].flatMap(Double.init) ?? 740))
            }
            return
        }
        let t0 = Date()
        let ls = FMReader.read(img)
        print("image \(img.width)×\(img.height) · \(ls.count) ligne(s) · \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        for l in ls { print("  « \(l.text) » glyphes \(l.glyphs.count) liée \(l.connected) unité \(Int(l.unit)) boîte \(Int(l.box.minX)),\(Int(l.box.minY)) \(Int(l.box.width))×\(Int(l.box.height))") }
        let idx = FMIndex.shared
        idx.prepare()
        let end = Date().addingTimeInterval(300)
        while !(idx.count > 0 && idx.localProgress == nil) && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let want = ProcessInfo.processInfo.environment["FM_TEXT"]
        for l in ls.sorted(by: { $0.glyphs.count > $1.glyphs.count }).prefix(1) {
            let r = idx.rank(l, sources: ["lib", "sys"])
            print("  classement sur « \(l.text) » (\(r.compared) comparées) :")
            for h in r.hits.prefix(8) { print(String(format: "    %.3f  %@", h.distance, h.face.name)) }
            _ = want
        }
        if let pv = ProcessInfo.processInfo.environment["FM_AI"], let p = FMProvider(rawValue: pv) {
            FMAI.provider = p
            var res: Result<FMAnswer, Error>?
            Task { do { res = .success(try await FMAI.suggest(img)) } catch { res = .failure(error) } }
            let t = Date()
            while res == nil && Date().timeIntervalSince(t) < 150 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            switch res {
            case .success(let r): print("  IA \(pv) (\(Int(Date().timeIntervalSince(t))) s) : lignes \(r.lines)"); for x in r.fonts { print("    \(x.confidence) % \(x.name) · \(x.note)") }
            case .failure(let e): print("  IA \(pv) : \(e.localizedDescription)")
            case nil: print("  IA \(pv) : délai dépassé")
            }
        }
    }

    /// Calibre le seuil de la mémoire de lettres : taux de bons et de faux rapprochements, sur des lettres rendues dans plusieurs
    /// polices, tailles, inclinaisons et flous. « même police » imite le cas réel (la même écriture sur une autre image).
    static func calibrateMemory() {
        let fonts = ["Didot", "Futura", "Baskerville", "Avenir Next", "Georgia", "Helvetica Neue", "Optima", "Gill Sans"]
        let texts = ["Hamburgefonstiv", "Quickbrownjumpsvexlazydog", "WXYZKCDLPQ"]
        let variants: [(CGFloat, CGFloat, Double)] = [(80, 0, 0), (48, 0.03, 1.2), (110, -0.03, 2.2), (70, 0.02, 0.6), (56, -0.02, 1.6)]
        func blur(_ img: CGImage, _ r: Double) -> CGImage {
            guard r > 0, let f = CIFilter(name: "CIGaussianBlur") else { return img }
            let ci = CIImage(cgImage: img).clampedToExtent()
            f.setValue(ci, forKey: kCIInputImageKey); f.setValue(r, forKey: kCIInputRadiusKey)
            guard let o = f.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: img.width, height: img.height)) else { return img }
            return CIContext().createCGImage(o, from: o.extent) ?? img
        }
        typealias G = (ch: Character, c: [Float])
        var set: [[[G]]] = []   // [police][variante] -> lettres
        for f in fonts {
            var per: [[G]] = []
            for v in variants {
                var gs: [G] = []
                for t in texts {
                    guard let img = sign(t, font: f, size: v.0, angle: v.1), let l = FMReader.read(blur(img, v.2)).first, !l.connected,
                          l.text.filter({ !$0.isWhitespace }) == t else { continue }
                    for g in l.glyphs { gs.append((g.char, g.coefs)) }
                }
                per.append(gs)
            }
            set.append(per)
            print("  \(f) : " + per.map { String($0.count) }.joined(separator: " / ") + " lettres lues")
        }
        func tpl(_ fi: Int) -> [G] { set[fi][0] }
        print("seuil | même police : bon / faux (sur lues) | autres polices : faux / neutre")
        for thr: Float in [0.08, 0.1, 0.12, 0.15, 0.18, 0.22, 0.3] {
            var sg = 0, sw = 0, sn = 0, og = 0, ow = 0, on = 0
            for fi in fonts.indices {
                let t = tpl(fi)
                for fj in fonts.indices { for vi in 1..<variants.count { for chunk in stride(from: 0, to: set[fj][vi].count, by: 12).map({ Array(set[fj][vi][$0..<min($0 + 12, set[fj][vi].count)]) }) {
                  // Filtre de ligne : la mémoire ne s'applique que si assez de lettres de la ligne ressemblent à une forme apprise.
                  let nearN = chunk.filter { p in t.contains { FMMemory.dist($0.c, p.c) < thr } }.count
                  let gateOK = chunk.count >= 3 && Double(nearN) / Double(chunk.count) >= FMMemory.gate
                  for p in chunk {
                    var best: (Float, Character)? = nil, other: Float = .infinity
                    for x in t { let d = FMMemory.dist(x.c, p.c)
                        if best == nil || d < best!.0 { if let b = best, b.1 != x.ch { other = min(other, b.0) }; best = (d, x.ch) }
                        else if x.ch != best!.1 { other = min(other, d) } }
                    let applied = gateOK && best != nil && best!.0 < thr && other > best!.0 * 1.3
                    if fi == fj { sn += 1; if applied { if best!.1 == p.ch { sg += 1 } else { sw += 1 } } }
                    else { on += 1; if applied { if best!.1 == p.ch { og += 1 } else { ow += 1 } } }
                } } } }
            }
            print(String(format: "%.2f  | %4.1f %% / %4.1f %% (%d) | %4.1f %% / %4.1f %% (%d)", thr, 100 * Double(sg) / Double(max(sn, 1)), 100 * Double(sw) / Double(max(sn, 1)), sn,
                         100 * Double(ow) / Double(max(on, 1)), 100 * Double(og) / Double(max(on, 1)), on))
        }
    }

    static func run(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var ok = true
        func check(_ n: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + n); if !c { ok = false } }
        func wait(_ cond: () -> Bool, _ limit: Double = 120) {
            let end = Date().addingTimeInterval(limit)
            while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        let idx = FMIndex.shared, m = IdentifyModel.shared
        FMMemory.shared.overrideFile = dir.appendingPathComponent("memoire-test.json"); FMMemory.shared.clear()
        idx.prepare()
        wait({ idx.count > 0 && idx.localProgress == nil }, 300)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        check("index prêt (\(idx.count) polices)", idx.count > 100)
        m.sources = ["lib", "sys"]
        if let warm = sign("Essai", font: "Helvetica", size: 60, angle: 0) {
            var t = Date(); _ = FMReader.read(warm); print(String(format: "  1re lecture Vision : %.2f s", Date().timeIntervalSince(t)))
            t = Date(); _ = FMReader.read(warm); print(String(format: "  2e lecture Vision : %.2f s", Date().timeIntervalSince(t)))
        }
        let cases: [(String, String)] = [("Boulangerie", "Didot"), ("Hamburgefonstiv", "Futura"), ("Brasserie du Port", "Baskerville"), ("Typographie", "Avenir Next")]
        for (text, font) in cases {
            guard let img = sign(text, font: font, size: 90, angle: -0.04) else { check("image \(font)", false); continue }
            let t0 = Date()
            m.load(img, remember: false)
            wait({ m.phase == .done || m.phase == .noText }, 60)
            let top = m.hits.prefix(5).map { $0.face.family }
            let rank = m.hits.firstIndex { $0.face.family.hasPrefix(font) }
            print("  « \(text) » en \(font) : lu « \(m.line?.text ?? "—") », \(String(format: "%.2f", Date().timeIntervalSince(t0))) s, 5 premières : \(top)")
            check("\(font) parmi les 3 premières", (rank ?? 99) < 3)
        }
        // Correction d'une lettre et lettre écartée : la recherche se refait.
        if let img = sign("Boulangerie", font: "Didot", size: 90, angle: -0.04) {
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            let n = m.hits.count
            m.toggleExcluded(3); wait({ m.phase == .done }, 10); RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            check("lettre écartée, nouvelle recherche", m.hits.count == n && m.excluded.contains(3))
            m.toggleExcluded(3); RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            m.correct(0, to: "D"); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            check("lettre corrigée (B → D)", m.line?.text.hasPrefix("D") == true)
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            // Mémoire : la lettre corrigée est reconnue à la lecture suivante, même sur une autre taille.
            check("mémoire : lettre retrouvée (même image)", m.line?.text.hasPrefix("D") == true)
            if let img2 = sign("Boulangerie", font: "Didot", size: 64, angle: 0.03) {
                m.load(img2, remember: false); wait({ m.phase == .done }, 60)
                check("mémoire : lettre retrouvée (autre taille, autre inclinaison)", m.line?.text.hasPrefix("D") == true)
            }
            if let img3 = sign("Brasserie", font: "Didot", size: 90, angle: 0) {
                m.load(img3, remember: false); wait({ m.phase == .done }, 60)
                print("  « Brasserie » avec B→D appris : lu « \(m.line?.text ?? "—") »")
            }
        }
        if let img = sign("Typographie", font: "Futura", size: 90, angle: 0) {
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            let orig = m.line?.text ?? ""
            m.setText("Typographic"); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            check("mémoire : texte corrigé retrouvé", m.line?.text == "Typographic")
            FMMemory.shared.clear(); m.load(img, remember: false); wait({ m.phase == .done }, 60)
            check("mémoire effacée : lecture d'origine", m.line?.text == orig)
        }
        // Annuler la mémoire : la lecture d'origine revient et la leçon est oubliée.
        if let img = sign("Boulangerie", font: "Didot", size: 90, angle: -0.04) {
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            m.correct(0, to: "D"); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            check("mémoire appliquée signalée", m.memoryApplied && m.line?.text.hasPrefix("D") == true)
            m.undoMemory(); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            check("annuler : lecture d'origine", !m.memoryApplied && m.line?.text.hasPrefix("B") == true)
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            check("annuler : leçon oubliée", !m.memoryApplied && m.line?.text.hasPrefix("B") == true)
        }
        // Parcours au clavier et choix de l'utilisateur : ↓ passe à la suivante, ↑ revient, la liste ne reprend pas la main.
        if let img = sign("Hamburgefonstiv", font: "Futura", size: 90, angle: 0) {
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            let first = m.current?.id
            m.step(1); let second = m.current?.id
            check("↓ passe à la police suivante", second != nil && second != first)
            m.step(-1)
            check("↑ revient à la précédente", m.current?.id == first)
            m.step(-1)
            check("↑ au début de la liste : reste sur la première", m.current?.id == first)
            m.step(2); let third = m.current?.id
            m.setText(m.line?.text ?? ""); m.toggleExcluded(2); wait({ m.phase == .done }, 10); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            check("choix de l'utilisateur gardé après un nouveau classement", m.current?.id == third)
            m.toggleExcluded(2); RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            m.lineIndex = 0
        }
        // Choix de la police : elle remonte pour une écriture proche.
        if let img = sign("Hamburgefonstiv", font: "Futura", size: 90, angle: 0) {
            m.load(img, remember: false); wait({ m.phase == .done }, 60)
            if m.hits.count > 6, !(m.line?.connected ?? true) {
                let pick = m.hits[5].face
                m.confirmFont(pick)
                m.load(img, remember: false); wait({ m.phase == .done }, 60)
                let r = m.hits.firstIndex { $0.face.ps == pick.ps } ?? 99
                check("police choisie remontée (5e → mieux)", r < 5)
            } else { print("  (choix de police : ligne ignorée)") }
        }
        // Google Fonts : 30 familles téléchargées, signées, puis retrouvées.
        if CommandLine.arguments.contains("--cloud") {
            RemoteCatalog.shared.load()
            wait({ !RemoteCatalog.shared.families.isEmpty }, 60)
            let before = idx.cloudCount
            idx.syncCloud(limit: 30)
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            wait({ idx.cloudProgress == nil }, 300)
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            check("Google Fonts : \(idx.cloudCount - before) familles indexées", idx.cloudCount - before >= 20)
            let gfFam = RemoteCatalog.shared.families.filter { $0.source == "fontsource" && $0.preview != nil }.prefix(30)
            if let fam = gfFam.first(where: { f in FMIndex.shared.faces(named: f.name).contains { $0.src == "gf" } }) {
                let face = FMIndex.shared.faces(named: fam.name).first { $0.src == "gf" }!
                var font: CTFont?
                let sem = DispatchSemaphore(value: 0)
                Task { font = await FMIndex.shared.font(face, size: 90); sem.signal() }
                while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                if let font, let img = signCT("Hamburgefonstiv", font: font, angle: 0) {
                    m.sources = ["lib", "sys", "gf"]
                    m.load(img, remember: false); wait({ m.phase == .done }, 60)
                    let r = m.hits.firstIndex { $0.face.key == face.key }
                    print("  \(fam.name) (Google Fonts) : rang \((r ?? 98) + 1), 1re \(m.hits.first?.face.name ?? "—")")
                    check("police Google Fonts retrouvée parmi les 3 premières", (r ?? 99) < 3)
                    m.sources = ["lib", "sys"]
                }
            }
        }
        // Captures.
        for (name, scheme) in [("sombre", ColorScheme.dark), ("clair", .light)] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            shot(dir.appendingPathComponent("idf_vue_\(name).png"), scheme)
            shotView(IdfPreview.settings(), 470, 620, dir.appendingPathComponent("idf_reglages_\(name).png"), scheme)
            shotView(IdfPreview.detail(), 860, 600, dir.appendingPathComponent("idf_detail_\(name).png"), scheme)
            let keep = m.image
            m.reset(); shot(dir.appendingPathComponent("idf_vide_\(name).png"), scheme)
            if let keep { m.load(keep, remember: false); wait({ m.phase == .done }, 60) }
        }
        print(ok ? "TOUT OK" : "DES ÉCHECS")
    }

    /// Capture d'une vue seule (réglages, détail).
    static func shotView(_ view: AnyView, _ w: CGFloat, _ h: CGFloat, _ url: URL, _ scheme: ColorScheme) {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)); host.frame = NSRect(x: 0, y: 0, width: w, height: h)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSApp.appearance; win.contentView = host; win.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    static func shot(_ url: URL, _ scheme: ColorScheme, w W: CGFloat = 1010, h H: CGFloat = 740) {
        let v = IdentifyDrawer(isPresented: .constant(true)).frame(width: W, height: H).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: v); host.frame = NSRect(x: 0, y: 0, width: W, height: H)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSApp.appearance; w.contentView = host; w.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
