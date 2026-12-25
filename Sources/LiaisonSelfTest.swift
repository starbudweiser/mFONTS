// mFONTS — essai du moteur de liaisons : --selftest-liaison <police.ttf|.otf|écriture.mplume> <dossier>
import AppKit
import SwiftUI

enum LiaisonSelfTest {
    static func run(_ file: URL, dir: URL) {
        var ok = true
        func check(_ n: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + n); if !c { ok = false } }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = file.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: file) else { print("ÉCHEC lecture"); return }
        func save(_ s: FontSpec, _ suffix: String) {
            for (ext, d) in [("ttf", FontWriter.ttf(s)), ("otf", FontWriter.otf(s))] {
                try? d.write(to: dir.appendingPathComponent("\(base)\(suffix).\(ext)"))
                check("\(suffix.dropFirst()) \(ext) : \(d.count / 1024) Ko, relue par CoreText", CTFontManagerCreateFontDescriptorFromData(d as CFData) != nil)
                if s.linked { do { _ = try LiaisonFont.link(d) { $0 }; check("déjà liée : refusée (\(ext))", false) } catch { check("déjà liée : refusée (\(ext))", error as? LiaisonFont.Bad == .linked) } }
            }
        }
        if file.pathExtension.lowercased() == "mplume" {
            guard let face = try? PlumeImport.parse(data) else { print("ÉCHEC lecture"); return }
            var o = TypoOptions(); o.joins = false
            save(TypoBuilder.spec(family: base, faces: [face], options: o).0, "-libre")
            o.joins = nil
            let t = Date(), (s, r) = TypoBuilder.spec(family: base + " liée", faces: [face], options: o)
            print(String(format: "écriture liée : %@, %d formes, %d paires de crénage, %.2f s", r.cursive ? "oui" : "non", r.joinForms, r.kerning, Date().timeIntervalSince(t)))
            check("réglage automatique suit l'écriture", s.linked == r.cursive); save(s, "-liee")
        } else {
            do {
                let t = Date(), s = try LiaisonFont.link(data) { $0 + " liée" }
                print(String(format: "%d glyphes, %d paires de crénage, %.2f s", s.glyphs.count, s.kern.count, Date().timeIntervalSince(t))); save(s, "-solo")
            } catch { print("refusée : \(error)") }
            // Le parcours du bouton : nouvelle police dans « Mes écritures » (dossier d'essai), ou message clair.
            var done = false
            Task { @MainActor in
                await Atelier.shared.linkFont(file)
                print("message : \(Atelier.shared.message ?? "-")"); done = true
            }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            MainActor.assumeIsolated { print("Mes écritures : \(((try? FileManager.default.contentsOfDirectory(atPath: Atelier.folder.path)) ?? []).sorted())") }
        }
        // Export vers un dossier choisi : deux fois de suite, rien n'est remplacé.
        if (try? LiaisonFont.link(data) { $0 + " liée" }) != nil {
            let out = dir.appendingPathComponent("export-\(UUID().uuidString.prefix(6))")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            var done = false
            Task { @MainActor in await Atelier.shared.linkFont(file, to: out); await Atelier.shared.linkFont(file, to: out); done = true }
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let n = (try? FileManager.default.contentsOfDirectory(atPath: out.path))?.count ?? 0
            check("export dans le dossier choisi, sans rien remplacer (\(n) fichiers)", n == 2)
        }
        MainActor.assumeIsolated {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            IdentifySelfTest.shotView(AnyView(LiaisonSaveSheet(source: file, cancel: {}, save: { _ in })), 440, 190, dir.appendingPathComponent("boite.png"), .dark)
        }
        // La carte de l'Atelier dans la langue du lancement, en clair et en sombre.
        MainActor.assumeIsolated {
            for dark in [false, true] {
                let v = NSHostingView(rootView: LiaisonCard(a: Atelier.shared).padding(14).frame(width: 640).background(Theme.card))
                v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = NSRect(origin: .zero, size: v.fittingSize); v.layoutSubtreeIfNeeded()
                guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("carte-\(L.lang)-\(dark ? "sombre" : "clair").png"))
            }
        }
        check("fichier d'origine intact", (try? Data(contentsOf: file)) == data)
        print(ok ? "Liaisons : tout est bon" : "Liaisons : des essais ont échoué")
    }
}
