// mFONTS — essais des bibliothèques sur disque (`--selftest-store [--migrate]`), sur le catalogue de la version dev.
import AppKit
import CoreText
import SwiftUI

@MainActor
enum StoreSelfTest {
    /// Captures du bandeau de rangement (en cours, terminé), en clair et en sombre.
    static func banner(to dir: URL) {
        let c = Catalog.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, scheme) in [("sombre", ColorScheme.dark), ("clair", .light)] {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            for (state, set) in [("encours", { c.relocDone = nil; c.relocating = (2380, 6649) }), ("fini", { c.relocating = nil; c.relocDone = 6642 })] as [(String, () -> Void)] {
                set()
                let v = RelocBanner().padding(30).background(Theme.bg).environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: v); host.frame = NSRect(x: 0, y: 0, width: 560, height: 140)
                let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.appearance = NSApp.appearance; w.contentView = host; w.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("banner_\(state)_\(name).png"))
                }
            }
        }
        c.relocating = nil; c.relocDone = nil
    }

    static func run(migrate: Bool) {
        let c = Catalog.shared, fm = FileManager.default
        var ok = true
        func check(_ name: String, _ cond: Bool) { print((cond ? "OK   " : "ÉCHEC ") + name); if !cond { ok = false } }
        func wait(_ limit: Double = 600) {
            let end = Date().addingTimeInterval(limit)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while (c.relocating != nil || c.centralizeAgain || c.relocQueued > 0) && Date() < end
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        func registered(_ path: String) -> Bool {
            ((CTFontManagerCopyAvailableFontURLs() as? [URL]) ?? []).contains { $0.standardizedFileURL.path == path }
        }

        if migrate {
            // Regroupement de tout le catalogue : originaux intacts, chaque police dans le dossier de sa bibliothèque.
            let before = c.fonts.filter { !$0.missing && !$0.path.hasPrefix("/System/") && !LibraryStore.isInside($0.path, LibraryStore.root) }
            let originals = Dictionary(Set(before.map(\.path)).compactMap { p in
                (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date).map { (p, $0) } }, uniquingKeysWith: { a, _ in a })
            let t0 = Date()
            c.centralize(); wait(1800)
            print(String(format: "regroupement : %d polices, %d fichiers, %.1f s", before.count, originals.count, Date().timeIntervalSince(t0)))
            let after = Dictionary(c.fonts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let filed = before.filter { f in after[f.id].map { LibraryStore.isInside($0.path, c.folder(forLibrary: $0.lib)) && fm.fileExists(atPath: $0.path) } ?? false }
            check("polices rangées dans leur dossier : \(filed.count) / \(before.count)", filed.count == before.count)
            check("originaux intacts (présents, non modifiés)", originals.allSatisfy { p, d in (try? fm.attributesOfItem(atPath: p)[.modificationDate] as? Date) == d })
            let stillActive = before.filter(\.enabled).allSatisfy { f in after[f.id].map { $0.enabled && registered($0.path) } ?? false }
            check("polices actives réenregistrées au nouvel emplacement (\(before.filter(\.enabled).count))", stillActive)
            print(ok ? "TOUT OK" : "ÉCHECS"); return
        }

        // Polices d'essai prises au système, copiées hors des bibliothèques.
        let src = fm.temporaryDirectory.appendingPathComponent("mfonts-store-test-" + UUID().uuidString)
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: src) }
        let sys = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental")
        let picks = ["Herculanum.ttf", "Papyrus.ttc", "Chalkduster.ttf"].map { sys.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
        let files = picks.map { src.appendingPathComponent($0.lastPathComponent) }
        for (a, b) in zip(picks, files) { try? fm.copyItem(at: a, to: b) }
        guard files.count >= 2 else { print("ÉCHEC polices d'essai introuvables"); return }

        // 1. Ajout : copie dans le dossier de la bibliothèque, original en place.
        let id1 = c.createLibrary("Essai disque")
        let lib1 = c.libs.first { $0.id == id1 }!
        let n = c.addFiles(files, library: lib1)
        let dir1 = c.folder(for: lib1)
        var mine = c.fonts.filter { $0.lib == id1 }
        check("ajout : \(n) polices copiées dans « \(dir1.lastPathComponent) »", n >= files.count && !mine.isEmpty && mine.allSatisfy { LibraryStore.isInside($0.path, dir1) && fm.fileExists(atPath: $0.path) })
        for f in mine { print("   · \(f.ps) → \(f.path) · dans le dossier \(LibraryStore.isInside(f.path, dir1)) · présent \(fm.fileExists(atPath: f.path))") }
        print("   dossier \(dir1.path) · contenu \((try? fm.contentsOfDirectory(atPath: dir1.path)) ?? [])")
        check("ajout : originaux en place", files.allSatisfy { fm.fileExists(atPath: $0.path) })
        // Le même fichier ajouté deux fois n'est pas dupliqué.
        _ = c.addFiles([files[0]], library: lib1)
        check("ajout répété : pas de copie en double", (try? fm.contentsOfDirectory(atPath: dir1.path).filter { !$0.hasPrefix(".") }.count) == files.count)

        // 2. Activation puis rangement dans une autre bibliothèque : le fichier suit, la police reste active.
        let first = mine.first { $0.path.hasSuffix(files[0].lastPathComponent) }!
        c.setActive([first], on: true, session: true)
        let id2 = c.createLibrary("Essai disque B")
        c.moveFonts(mine, toLibrary: id2); wait()
        let dir2 = c.folder(forLibrary: id2)
        mine = c.fonts.filter { $0.lib == id2 }
        check("rangement : fichiers déplacés dans « \(dir2.lastPathComponent) »", !mine.isEmpty && mine.allSatisfy { LibraryStore.isInside($0.path, dir2) && fm.fileExists(atPath: $0.path) })
        check("rangement : ancien dossier vidé", (try? fm.contentsOfDirectory(atPath: dir1.path).filter { !$0.hasPrefix(".") }.isEmpty) ?? true)
        let moved = c.fonts.first { $0.id == first.id }!
        check("rangement : police toujours active, au nouvel emplacement", moved.enabled && registered(moved.path) && !registered(first.path))

        // 3. Renommage : le dossier suit.
        c.renameLibrary(id2, "Essai renommée")
        let dir3 = c.folder(forLibrary: id2)
        mine = c.fonts.filter { $0.lib == id2 }
        check("renommage : dossier « \(dir3.lastPathComponent) »", dir3.lastPathComponent == "Essai renommée" && !fm.fileExists(atPath: dir2.path)
              && mine.allSatisfy { LibraryStore.isInside($0.path, dir3) && fm.fileExists(atPath: $0.path) })
        let renamed = c.fonts.first { $0.id == first.id }!
        check("renommage : police toujours active", renamed.enabled && registered(renamed.path))

        // 3 bis. Police manquante retrouvée : l'ajout du fichier la répare dans sa bibliothèque, sans doublon.
        if let g = mine.first(where: { $0.id != first.id && !$0.enabled && $0.path.hasSuffix(".ttf") }),
           let orig = files.first(where: { g.path.hasSuffix($0.lastPathComponent) }) {
            try? fm.moveItem(atPath: g.path, toPath: src.appendingPathComponent("parti.ttf").path)
            try? c.db.exec("UPDATE font SET missing=1 WHERE id=?", [g.id]); c.reload()
            let count = c.fonts.count
            let back = c.addFiles([orig], library: lib1); wait()
            let h = c.fonts.first { $0.id == g.id }
            check("police retrouvée : réparée dans sa bibliothèque, sans doublon", back == 1 && c.fonts.count == count
                  && h.map { !$0.missing && $0.lib == id2 && LibraryStore.isInside($0.path, dir3) && fm.fileExists(atPath: $0.path) } ?? false)
        } else { check("police retrouvée : police d'essai disponible", false) }

        // 4. Export (avec un favori et une collection), puis suppression, puis réimport.
        c.setStar([mine[0]], true)
        c.createCollection("Essai collection", adding: [mine[0]])
        let zip = src.appendingPathComponent("export.zip")
        var exported = 0
        Task { exported = (try? await c.exportLibrary(id2, to: zip)) ?? -1 }
        let end = Date().addingTimeInterval(60)
        while exported == 0 && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        check("export : \(exported) fichiers dans le zip", exported == files.count && fm.fileExists(atPath: zip.path))

        c.setActive(c.fonts.filter { $0.lib == id2 && $0.enabled }, on: false)
        let folderB = c.folderName(id2)
        c.deleteLibrary(id2); wait()
        check("suppression : dossier de la bibliothèque retiré", !fm.fileExists(atPath: LibraryStore.root.appendingPathComponent(folderB).path))
        let local = c.folder(forLibrary: "local")
        let kept = c.fonts.filter { f in mine.contains { $0.id == f.id } }
        check("suppression : polices gardées dans « Ajoutées », fichiers compris", kept.count == mine.count && kept.allSatisfy { $0.lib == "local" && LibraryStore.isInside($0.path, local) && fm.fileExists(atPath: $0.path) })

        var imported = -1
        Task { imported = await c.importArchive(zip, fallback: nil) }
        let end2 = Date().addingTimeInterval(60)
        while imported < 0 && Date() < end2 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        let back = c.libs.first { $0.name == "Essai renommée" }
        let backFonts = c.fonts.filter { $0.lib == back?.id }
        check("réimport : bibliothèque recréée avec \(backFonts.count) polices", back != nil && backFonts.count == mine.count
              && backFonts.allSatisfy { LibraryStore.isInside($0.path, c.folder(forLibrary: $0.lib)) })
        check("réimport : favori et collection retrouvés", backFonts.contains { $0.starred && c.fontCollsFor($0).contains { $0.name == "Essai collection" } })

        // 5. Suppression de polices : retirées du catalogue, copies à la corbeille, originaux intacts.
        let gone = backFonts.map(\.path)
        c.deleteFonts(backFonts + c.fonts.filter { f in kept.contains { $0.id == f.id } })
        check("suppression de polices : retirées du catalogue", !c.fonts.contains { f in backFonts.contains { $0.id == f.id } || kept.contains { $0.id == f.id } })
        check("suppression de polices : copies parties, originaux intacts", gone.allSatisfy { !fm.fileExists(atPath: $0) } && files.allSatisfy { fm.fileExists(atPath: $0.path) })

        // Nettoyage : bibliothèques et collection d'essai retirées (les fichiers restent dans « Ajoutées » de la version dev).
        if let back { c.deleteLibrary(back.id); wait() }
        if let coll = c.collections.first(where: { $0.name == "Essai collection" }) { c.deleteCollection(coll.id) }
        c.deleteLibrary(id1); wait()
        print(ok ? "TOUT OK" : "ÉCHECS")
    }
}
