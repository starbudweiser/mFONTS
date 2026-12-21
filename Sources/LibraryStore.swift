// mFONTS — bibliothèques sur disque : un dossier par bibliothèque, sous Application Support (sauvegardé par Time Machine).
// Les polices venues d'ailleurs y sont copiées : le fichier d'origine n'est jamais modifié, déplacé ni effacé.
// Seuls les fichiers que mFONTS a lui-même créés (dossiers de mFONTS) sont déplacés plutôt que copiés.
import Foundation
import CoreText

enum LibraryStore {
    static let manifestName = "mfonts-library.json"
    static let fontExts: Set<String> = ["otf", "ttf", "ttc", "otc"]

    static var root: URL {
        let u = Catalog.dataDir.appendingPathComponent("Bibliothèques", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Nom de dossier ou de fichier sûr, tiré d'un nom saisi.
    static func clean(_ name: String, fallback: String = "Bibliothèque") -> String {
        var s = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(80)).trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        return s.isEmpty ? fallback : s
    }

    static func isInside(_ path: String, _ dir: URL) -> Bool { path.hasPrefix(dir.standardizedFileURL.path + "/") }

    /// Emplacement libre dans `dir` pour `name` (« Nom 2.ttf »…), en tenant compte des noms déjà promis (`taken`).
    static func free(_ dir: URL, _ name: String, taken: inout Set<String>) -> URL {
        let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
        var n = 1, cand = name
        while taken.contains(cand.lowercased()) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(cand).path) {
            n += 1; cand = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
        }
        taken.insert(cand.lowercased())
        return dir.appendingPathComponent(cand)
    }

    /// Un fichier à placer dans le dossier d'une bibliothèque.
    struct Move: Sendable {
        let from: String
        let to: URL
        let move: Bool          // fichier de mFONTS : déplacé ; sinon copié
        let ids: [String]
    }

    /// Opérations sur les fichiers, hors du fil principal. Rend, pour chaque élément, le nouveau chemin (nil : échec).
    static func perform(_ plan: [Move], progress: @Sendable (Int) -> Void) -> [String?] {
        let fm = FileManager.default
        var out: [String?] = []
        for (i, m) in plan.enumerated() {
            do {
                try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                if m.move { try fm.moveItem(atPath: m.from, toPath: m.to.path) } else { try fm.copyItem(atPath: m.from, toPath: m.to.path) }
                out.append(m.to.path)
            } catch { out.append(nil) }
            if i % 10 == 9 || i == plan.count - 1 { progress(i + 1) }
        }
        return out
    }

    /// Exécute un outil système (ditto) et attend sa fin.
    static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Fiche d'une bibliothèque exportée : de quoi la recréer avec ses favoris, collections et étiquettes.
    struct Manifest: Codable {
        struct Entry: Codable { var file: String; var ps: String; var family: String; var style: String; var starred: Bool; var collections: [String]; var tags: [String] }
        var format = "mfonts-library"
        var version = 1
        var name: String
        var color: String
        var fonts: [Entry]
    }
}

extension Catalog {
    /// En dessous, le rangement est trop court pour mériter le bandeau.
    nonisolated static let bannerMin = 20

    // MARK: dossiers

    /// Dossier de la bibliothèque (créé au besoin, nommé d'après elle, unique). La bibliothèque est créée si elle n'existe pas.
    func folder(for lib: LibRec) -> URL {
        try? db.exec("INSERT OR IGNORE INTO library(id,name,color) VALUES(?,?,?)", [lib.id, lib.name, lib.color])
        var f = ""
        try? db.query("SELECT COALESCE(folder,'') FROM library WHERE id=?", [lib.id]) { f = $0.text(0) }
        if f.isEmpty {
            var used = Set<String>()
            try? db.query("SELECT COALESCE(folder,'') FROM library") { used.insert($0.text(0).lowercased()) }
            var name = "", n = 1
            try? db.query("SELECT name FROM library WHERE id=?", [lib.id]) { name = $0.text(0) }
            let base = LibraryStore.clean(name.isEmpty ? lib.name : name)
            var cand = base
            while used.contains(cand.lowercased()) || FileManager.default.fileExists(atPath: LibraryStore.root.appendingPathComponent(cand).path) {
                n += 1; cand = "\(base) \(n)"
            }
            f = cand
            try? db.exec("UPDATE library SET folder=? WHERE id=?", [f, lib.id])
        }
        let u = LibraryStore.root.appendingPathComponent(f, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func folder(forLibrary id: String) -> URL {
        folder(for: libs.first { $0.id == id } ?? LibRec(id: id, name: id == "local" ? L.t("lib.added") : id, color: "#2C9ED6"))
    }

    /// Copie dans le dossier de la bibliothèque les fichiers qui n'y sont pas encore (fichiers de mFONTS : déplacés).
    /// Rend, pour chaque fichier donné, celui à inscrire au catalogue (l'original si la copie échoue).
    func adopt(_ files: [URL], into lib: LibRec) -> [URL] {
        let dir = folder(for: lib), fm = FileManager.default
        var taken = Set<String>()
        return files.map { u in
            let p = u.standardizedFileURL.path
            if LibraryStore.isInside(p, dir) { return u }
            // Même fichier déjà présent (police ajoutée une seconde fois) : on le réutilise.
            let same = dir.appendingPathComponent(u.lastPathComponent)
            if fm.fileExists(atPath: same.path), fm.contentsEqual(atPath: same.path, andPath: p) { return same }
            let dest = LibraryStore.free(dir, u.lastPathComponent, taken: &taken)
            let own = LibraryStore.isInside(p, Catalog.dataDir) && !LibraryStore.isInside(p, LibraryStore.root)
            do { if own { try fm.moveItem(at: u, to: dest) } else { try fm.copyItem(at: u, to: dest) }; return dest } catch { return u }
        }
    }

    /// Fichiers ajoutés qui correspondent à des polices manquantes (même nom PostScript) : ils réparent ces
    /// polices dans leur bibliothèque d'origine au lieu d'en créer des doublons. Renvoie les fichiers restants.
    func repairMissing(_ files: [URL]) -> (rest: [URL], repaired: Int) {
        let lost = Dictionary(grouping: fonts.filter(\.missing), by: \.ps)
        guard !lost.isEmpty else { return (files, 0) }
        var rest: [URL] = [], plan: [LibraryStore.Move] = [], taken: [String: Set<String>] = [:], n = 0
        for u in files {
            let ds = (CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor]) ?? []
            let names = ds.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            let hits = names.flatMap { lost[$0] ?? [] }
            guard !names.isEmpty, names.allSatisfy({ lost[$0] != nil }) else { rest.append(u); continue }
            n += hits.count
            for (lib, group) in Dictionary(grouping: hits, by: \.lib) {
                if Self.storeEnabled {
                    let dir = folder(forLibrary: lib)
                    var t = taken[dir.path] ?? []
                    plan.append(.init(from: u.path, to: LibraryStore.free(dir, u.lastPathComponent, taken: &t), move: false, ids: group.map(\.id)))
                    taken[dir.path] = t
                } else {
                    for f in group { try? db.exec("UPDATE font SET path=?, missing=0 WHERE id=?", [u.path, f.id]) }
                }
            }
        }
        if Self.storeEnabled { relocate(plan) } else if n > 0 { reload() }
        return (rest, n)
    }

    // MARK: regroupement

    /// Met chaque police dans le dossier de sa bibliothèque (copie ; fichiers de mFONTS déplacés), en tâche de fond.
    /// Fichiers absents, polices du système : laissés tels quels.
    func centralize() {
        if relocating != nil { centralizeAgain = true; return }
        let root = LibraryStore.root, data = Catalog.dataDir, fm = FileManager.default
        var groups: [String: [FontRec]] = [:]          // clé : bibliothèque + chemin
        for f in fonts where !f.missing && !LibraryStore.isInside(f.path, root) && !f.path.hasPrefix("/System/") {
            groups[f.lib + "\u{1}" + f.path, default: []].append(f)
        }
        guard !groups.isEmpty else { return }
        let libsByPath = Dictionary(grouping: groups.keys.map { $0.components(separatedBy: "\u{1}") }, by: { $0[1] }).mapValues(\.count)
        var plan: [LibraryStore.Move] = [], taken: [String: Set<String>] = [:]
        for (key, list) in groups.sorted(by: { $0.key < $1.key }) {
            let parts = key.components(separatedBy: "\u{1}"), lib = parts[0], path = parts[1]
            guard fm.fileExists(atPath: path) else { continue }
            let dir = folder(forLibrary: lib)
            var t = taken[dir.path] ?? []
            let dest = LibraryStore.free(dir, (path as NSString).lastPathComponent, taken: &t)
            taken[dir.path] = t
            let own = LibraryStore.isInside(path, data) && libsByPath[path] == 1
            plan.append(.init(from: path, to: dest, move: own, ids: list.map(\.id)))
        }
        relocate(plan)
    }

    /// Exécute un plan de fichiers et met le catalogue à jour. Les polices actives sont désactivées à l'ancien
    /// emplacement puis réactivées au nouveau (même portée : session pour l'activation à la demande).
    func relocate(_ plan: [LibraryStore.Move], then: (() -> Void)? = nil) {
        guard !plan.isEmpty else { then?(); return }
        if relocating != nil { relocQueued += 1; DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.relocQueued -= 1; self.relocate(plan, then: then) }; return }
        relocating = (0, plan.count)
        let byID = Dictionary(fonts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let active = plan.flatMap(\.ids).compactMap { byID[$0] }.filter(\.enabled)
        for f in active { _ = Activation.set(f, on: false, persistent: true) }
        let total = plan.count
        Task.detached(priority: .utility) {
            let result = LibraryStore.perform(plan) { n in Task { @MainActor in self.relocating = (n, total) } }
            await MainActor.run {
                try? self.db.transaction {
                    for (m, p) in zip(plan, result) { if let p { for id in m.ids { try? self.db.exec("UPDATE font SET path=?, missing=0 WHERE id=?", [p, id]) } } }
                }
                FontCache.reset()
                self.reload()
                let now = Dictionary(self.fonts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for old in active {
                    guard let f = now[old.id] else { continue }
                    _ = Activation.set(f, on: true, persistent: self.autoFonts[f.id] == nil && Prefs.persistent, allowCritical: true)
                }
                let failed = result.filter { $0 == nil }.count
                if failed > 0 { self.lastError = L.t("lib.copy.failed", failed) }
                self.relocating = nil
                if total >= Catalog.bannerMin {
                    let n = total - failed
                    self.relocDone = n
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self.relocDone == n { self.relocDone = nil } }
                }
                then?()
                if self.centralizeAgain { self.centralizeAgain = false; self.centralize() }
            }
        }
    }

    /// Fichiers d'une bibliothèque à placer dans une autre (rangement, suppression) : déplacés si aucune autre
    /// bibliothèque ne s'en sert, copiés sinon. Les fichiers encore hors des dossiers suivent au prochain regroupement.
    func planMove(_ list: [FontRec], to lib: String) -> [LibraryStore.Move] {
        let root = LibraryStore.root, dir = folder(forLibrary: lib)
        let ids = Set(list.map(\.id))
        var taken = Set<String>(), plan: [LibraryStore.Move] = []
        for (path, group) in Dictionary(grouping: list, by: \.path) where LibraryStore.isInside(path, root) && !LibraryStore.isInside(path, dir) {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let shared = fonts.contains { $0.path == path && !ids.contains($0.id) }
            plan.append(.init(from: path, to: LibraryStore.free(dir, (path as NSString).lastPathComponent, taken: &taken), move: !shared, ids: group.map(\.id)))
        }
        return plan
    }

    /// Renomme le dossier d'une bibliothèque renommée (les polices actives sont réenregistrées).
    func renameFolder(_ id: String, _ name: String) {
        var old = ""
        try? db.query("SELECT COALESCE(folder,'') FROM library WHERE id=?", [id]) { old = $0.text(0) }
        guard !old.isEmpty else { return }
        let root = LibraryStore.root, from = root.appendingPathComponent(old, isDirectory: true)
        var used = Set<String>()
        try? db.query("SELECT COALESCE(folder,'') FROM library WHERE id<>?", [id]) { used.insert($0.text(0).lowercased()) }
        let base = LibraryStore.clean(name)
        var cand = base, n = 1
        while cand.lowercased() != old.lowercased() && (used.contains(cand.lowercased()) || FileManager.default.fileExists(atPath: root.appendingPathComponent(cand).path)) {
            n += 1; cand = "\(base) \(n)"
        }
        guard cand != old else { return }
        let members = fonts.filter { $0.lib == id && LibraryStore.isInside($0.path, from) }
        let active = members.filter(\.enabled)
        for f in active { _ = Activation.set(f, on: false, persistent: true) }
        let to = root.appendingPathComponent(cand, isDirectory: true)
        // Changement de casse seule : passage par un nom intermédiaire (volume insensible à la casse).
        let tmp = root.appendingPathComponent(".renommage-" + UUID().uuidString)
        let moved = (try? FileManager.default.moveItem(at: from, to: tmp)) != nil && (try? FileManager.default.moveItem(at: tmp, to: to)) != nil
        if moved {
            try? db.exec("UPDATE library SET folder=? WHERE id=?", [cand, id])
            let a = from.path + "/", b = to.path + "/"
            try? db.transaction { for f in members { try? db.exec("UPDATE font SET path=? WHERE id=?", [b + f.path.dropFirst(a.count), f.id]) } }
        } else if FileManager.default.fileExists(atPath: tmp.path) { try? FileManager.default.moveItem(at: tmp, to: from) }
        FontCache.reset(); reload()
        let now = Dictionary(fonts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in active { if let f = now[old.id] { _ = Activation.set(f, on: true, persistent: autoFonts[f.id] == nil && Prefs.persistent, allowCritical: true) } }
    }

    /// Supprime le dossier d'une bibliothèque s'il est vide (fichiers cachés du Finder mis à part).
    func removeFolderIfEmpty(_ folderName: String) {
        guard !folderName.isEmpty else { return }
        let u = LibraryStore.root.appendingPathComponent(folderName, isDirectory: true), fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: u.path), items.allSatisfy({ $0.hasPrefix(".") }) else { return }
        try? fm.removeItem(at: u)
    }

    func folderName(_ id: String) -> String {
        var f = ""; try? db.query("SELECT COALESCE(folder,'') FROM library WHERE id=?", [id]) { f = $0.text(0) }; return f
    }

    // MARK: export et import

    /// Exporte une bibliothèque en .zip : un dossier à son nom avec ses polices et sa fiche (favoris, collections, étiquettes).
    func exportLibrary(_ id: String, to zip: URL) async throws -> Int {
        guard let lib = libs.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let members = fonts.filter { $0.lib == id && !$0.missing }
        let colls = Dictionary(collections.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let tagNames = Dictionary(tags.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let entries = members.map { f in
            (f.path, LibraryStore.Manifest.Entry(file: "", ps: f.ps, family: f.family, style: f.style, starred: f.starred,
                                                  collections: collFonts.filter { $0.value.contains(f.id) }.compactMap { colls[$0.key] }.sorted(),
                                                  tags: tagFonts.filter { $0.value.contains(f.id) }.compactMap { tagNames[$0.key] }.sorted()))
        }
        let name = LibraryStore.clean(lib.name), color = lib.color, title = lib.name
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("mfonts-export-" + UUID().uuidString)
            defer { try? fm.removeItem(at: work) }
            let dir = work.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var taken = Set<String>(), fileFor: [String: String] = [:], out: [LibraryStore.Manifest.Entry] = []
            for (path, e) in entries {
                if fileFor[path] == nil {
                    guard fm.fileExists(atPath: path) else { continue }
                    let dest = LibraryStore.free(dir, (path as NSString).lastPathComponent, taken: &taken)
                    try fm.copyItem(atPath: path, toPath: dest.path)
                    fileFor[path] = dest.lastPathComponent
                }
                var x = e; x.file = fileFor[path]!; out.append(x)
            }
            let m = LibraryStore.Manifest(name: title, color: color, fonts: out)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(m).write(to: dir.appendingPathComponent(LibraryStore.manifestName))
            try? fm.removeItem(at: zip)
            guard LibraryStore.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", dir.path, zip.path]) else { throw CocoaError(.fileWriteUnknown) }
            return fileFor.count
        }.value
    }

    /// Importe une archive .zip : bibliothèque exportée par mFONTS (recréée avec ses favoris, collections et étiquettes),
    /// sinon simple archive de polices (ajoutées à `fallback`). Rend le nombre de polices ajoutées.
    func importArchive(_ zip: URL, fallback: LibRec?) async -> Int {
        let unpacked: (URL, URL?, [URL])? = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("mfonts-import-" + UUID().uuidString)
            // Archive piégée : on refuse avant d'extraire si elle décompresse en plus de 4 Go ou si elle est illisible.
            guard let size = SafeFiles.uncompressedBytes(zip), size <= 4_000_000_000 else { return nil }
            guard (try? fm.createDirectory(at: work, withIntermediateDirectories: true)) != nil,
                  LibraryStore.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]) else { try? fm.removeItem(at: work); return nil }
            let rootPath = work.resolvingSymlinksInPath().path
            var manifest: URL?, files: [URL] = []
            let en = fm.enumerator(at: work, includingPropertiesForKeys: [.isRegularFileKey])
            while let u = en?.nextObject() as? URL {
                guard u.resolvingSymlinksInPath().path.hasPrefix(rootPath), !u.path.contains("/__MACOSX/") else { continue }
                if u.lastPathComponent == LibraryStore.manifestName, manifest == nil { manifest = u }
                else if LibraryStore.fontExts.contains(u.pathExtension.lowercased()) { files.append(u) }
            }
            return (work, manifest, files)
        }.value
        guard let (work, manifestURL, files) = unpacked else { lastError = L.t("lib.import.failed"); return 0 }
        defer { try? FileManager.default.removeItem(at: work) }
        guard let manifestURL, ((try? manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= SafeFiles.maxManifest,
              let data = try? Data(contentsOf: manifestURL),
              let m = try? JSONDecoder().decode(LibraryStore.Manifest.self, from: data), m.format == "mfonts-library" else {
            return files.isEmpty ? 0 : addFiles(files, library: fallback)
        }
        var name = String(m.name.prefix(80)), n = 1
        while libs.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { n += 1; name = "\(m.name.prefix(80)) \(n)" }
        let id = createLibrary(name)
        let rec = libs.first { $0.id == id } ?? LibRec(id: id, name: name, color: "#2C9ED6")
        let dir = manifestURL.deletingLastPathComponent()
        let listed = Set(m.fonts.prefix(20_000).map(\.file))
        let mine = files.filter { $0.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL && listed.contains($0.lastPathComponent) }
        let count = addFiles(mine.isEmpty ? files : mine, library: rec)
        // Favoris, collections et étiquettes, retrouvés par nom PostScript.
        let byPS = Dictionary(fonts.filter { $0.lib == id }.map { ($0.ps, $0) }, uniquingKeysWith: { a, _ in a })
        var collID: [String: String] = Dictionary(collections.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        var tagID: [String: String] = Dictionary(tags.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        try? db.transaction {
            for e in m.fonts.prefix(20_000) {
                guard let f = byPS[e.ps] else { continue }
                if e.starred { try? db.exec("UPDATE font SET starred=1 WHERE id=?", [f.id]) }
                for c in e.collections.prefix(50) {
                    let key = c.lowercased()
                    if collID[key] == nil { let cid = UUID().uuidString; try? db.exec("INSERT INTO collection(id,name) VALUES(?,?)", [cid, String(c.prefix(80))]); collID[key] = cid }
                    try? db.exec("INSERT OR IGNORE INTO fontCollection(font,coll) VALUES(?,?)", [f.id, collID[key]!])
                }
                for t in e.tags.prefix(50) {
                    let key = t.lowercased()
                    if tagID[key] == nil { let tid = UUID().uuidString; try? db.exec("INSERT INTO tag(id,name) VALUES(?,?)", [tid, String(t.prefix(80))]); tagID[key] = tid }
                    try? db.exec("INSERT OR IGNORE INTO fontTag(font,tag) VALUES(?,?)", [f.id, tagID[key]!])
                }
            }
        }
        reload()
        selection = .library(id)
        return count
    }

    /// Fichiers déposés ou choisis : archives .zip importées, polices et dossiers ajoutés à la bibliothèque affichée.
    func addAny(_ urls: [URL]) {
        let zips = urls.filter { $0.pathExtension.lowercased() == "zip" }
        let rest = urls.filter { $0.pathExtension.lowercased() != "zip" }
        if !rest.isEmpty { _ = addFiles(rest, library: currentLibrary) }
        let target = currentLibrary
        for z in zips { Task { _ = await importArchive(z, fallback: target) } }
    }
}
