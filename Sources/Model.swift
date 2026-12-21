// mFONTS — modèle de données et catalogue en mémoire (SQLite sous ~/Library/Application Support).
import Foundation
import SwiftUI
import CoreText

struct FontRec: Identifiable, Hashable, Sendable {
    let id: String
    var lib: String
    var family: String
    var style: String
    var full: String
    var ps: String
    var path: String
    var type: String
    var designer: String
    var weight: Int
    var italic: Bool
    var enabled: Bool
    var starred: Bool
    var lastUsed: Double
    var cls: String = ""
    var langs: String = ""
    /// Fichier absent au dernier contrôle.
    var missing = false
    var url: URL { URL(fileURLWithPath: path) }
}

struct FontExtra: Sendable {
    var license = "", licenseURL = "", langs = "", notes = "", version = "", copyright = ""
}

struct LibRec: Identifiable, Hashable, Sendable { let id: String; var name: String; var color: String }
struct CollRec: Identifiable, Hashable, Sendable { let id: String; var name: String }
struct TagRec: Identifiable, Hashable, Sendable { let id: String; var name: String }

struct Family: Identifiable {
    let id: String
    let fonts: [FontRec]
    var rep: FontRec { fonts.first { $0.style.lowercased() == "regular" } ?? fonts.first { !$0.italic } ?? fonts[0] }
    var enabledCount: Int { fonts.filter(\.enabled).count }
    var allEnabled: Bool { enabledCount == fonts.count }
    var starred: Bool { fonts.contains(where: \.starred) }
    var libs: [String] { Array(Set(fonts.map(\.lib))) }
}

enum Sidebar: Hashable {
    case all, favorites, active, inactive, duplicates, recent, auto, health, atelier
    case library(String), collection(String), tag(String)
}

enum SortKey: String, CaseIterable { case name, styles, recent }

@MainActor
final class Catalog: ObservableObject {
    static let shared = Catalog()

    @Published private(set) var fonts: [FontRec] = []
    @Published private(set) var libs: [LibRec] = []
    @Published private(set) var collections: [CollRec] = []
    @Published private(set) var tags: [TagRec] = []
    @Published private(set) var visible: [Family] = []
    @Published private(set) var counts: [String: Int] = [:]
    @Published var selection: Sidebar = .all { didSet {
        if !navigating, selection != oldValue { history = Array(history[0...hpos]) + [selection]; hpos = history.count - 1 }
        refresh() } }
    @Published var search = "" { didSet { refresh() } }
    @Published var selectedFamily: String?
    // Filtres (barre de puces)
    @Published var status = 0 { didSet { refresh() } }                 // 0 toutes, 1 activées, 2 désactivées
    @Published var clsFilter: Set<String> = [] { didSet { refresh() } }
    @Published var langFilter: String? { didSet { refresh() } }
    @Published var onlyFavorites = false { didSet { refresh() } }
    @Published var onlyItalic = false { didSet { refresh() } }
    @Published var sortKey: SortKey = .name { didSet { refresh() } }
    @Published var sortAsc = true { didSet { refresh() } }
    @Published var classifying = false
    private var history: [Sidebar] = [.all]
    private var hpos = 0
    private var navigating = false
    var canBack: Bool { hpos > 0 }
    var canForward: Bool { hpos < history.count - 1 }
    var filtersActive: Bool { status != 0 || !clsFilter.isEmpty || langFilter != nil || onlyFavorites || onlyItalic }
    func clearFilters() { status = 0; clsFilter = []; langFilter = nil; onlyFavorites = false; onlyItalic = false }
    func go(_ d: Int) {
        let n = hpos + d; guard n >= 0, n < history.count else { return }
        hpos = n; navigating = true; selection = history[n]; navigating = false
    }
    @Published var lastError: String?
    @Published var notice: String?

    private(set) var collFonts: [String: Set<String>] = [:]
    private(set) var tagFonts: [String: Set<String>] = [:]
    private var dupPS: Set<String> = []
    private(set) var autoFonts: [String: (doc: String, app: String, at: Double)] = [:]
    private(set) var db: DB!
    /// Copie des polices vers les dossiers des bibliothèques : (fichiers faits, total).
    @Published var relocating: (done: Int, total: Int)?
    @Published var relocDone: Int?
    /// Rangements en attente qu'un autre se termine.
    var relocQueued = 0
    var centralizeAgain = false
    /// Les essais automatiques ne copient rien, sauf celui des bibliothèques sur disque.
    nonisolated static let storeEnabled = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") } || CommandLine.arguments.contains("--selftest-store")

    nonisolated static var dataDir: URL {
        // Essais : un dossier de données jetable, pour ne jamais toucher aux vraies bibliothèques.
        if let t = ProcessInfo.processInfo.environment["MFONTS_DATA_DIR"], !t.isEmpty {
            let u = URL(fileURLWithPath: t, isDirectory: true)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        let name = (Bundle.main.infoDictionary?["CFBundleName"] as? String) ?? "mFONTS"
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private init() {
        do {
            db = try DB(path: Self.dataDir.appendingPathComponent("mfonts.db").path)
            try db.exec("PRAGMA journal_mode=WAL")
            for sql in [
                "CREATE TABLE IF NOT EXISTS library(id TEXT PRIMARY KEY, name TEXT, color TEXT)",
                """
                CREATE TABLE IF NOT EXISTS font(id TEXT PRIMARY KEY, lib TEXT, family TEXT, style TEXT, full TEXT, ps TEXT, path TEXT,
                  type TEXT, designer TEXT, weight INT, italic INT, enabled INT DEFAULT 0, starred INT DEFAULT 0, lastUsed REAL DEFAULT 0,
                  license TEXT, licenseURL TEXT, langs TEXT, notes TEXT, version TEXT, copyright TEXT)
                """,
                "CREATE TABLE IF NOT EXISTS collection(id TEXT PRIMARY KEY, name TEXT)",
                "CREATE TABLE IF NOT EXISTS fontCollection(font TEXT, coll TEXT, PRIMARY KEY(font, coll))",
                "CREATE TABLE IF NOT EXISTS tag(id TEXT PRIMARY KEY, name TEXT)",
                "CREATE TABLE IF NOT EXISTS fontTag(font TEXT, tag TEXT, PRIMARY KEY(font, tag))",
                "CREATE TABLE IF NOT EXISTS autoActive(font TEXT PRIMARY KEY, doc TEXT, app TEXT, at REAL)",
            ] { try db.exec(sql) }
            try? db.exec("ALTER TABLE font ADD COLUMN cls TEXT DEFAULT ''")
            try? db.exec("ALTER TABLE font ADD COLUMN missing INT DEFAULT 0")
            try? db.exec("ALTER TABLE library ADD COLUMN folder TEXT DEFAULT ''")
            if !UserDefaults.standard.bool(forKey: "clsV2") { try? db.exec("UPDATE font SET cls=''"); UserDefaults.standard.set(true, forKey: "clsV2") }
            expireAutoActive()
            reload()
            classify()
            // Au lancement : les polices pas encore rangées sont copiées dans le dossier de leur bibliothèque.
            if Self.storeEnabled { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.centralize() } }
        } catch { lastError = error.localizedDescription }
    }

    // MARK: chargement

    func reload() {
        var f: [FontRec] = []
        // Bibliothèque, famille, style, type, créateur, classe et langues se répètent d'une police à l'autre :
        // un seul exemplaire de chaque texte en mémoire pour tout le catalogue.
        var shared: [String: String] = [:]
        func one(_ s: String) -> String { if let k = shared[s] { return k }; shared[s] = s; return s }
        try? db.query("SELECT id,lib,family,style,full,ps,path,type,designer,weight,italic,enabled,starred,lastUsed,COALESCE(cls,''),COALESCE(langs,''),COALESCE(missing,0) FROM font") { r in
            f.append(FontRec(id: r.text(0), lib: one(r.text(1)), family: one(r.text(2)), style: one(r.text(3)), full: r.text(4), ps: r.text(5), path: r.text(6),
                             type: one(r.text(7)), designer: one(r.text(8)), weight: r.int(9), italic: r.int(10) != 0, enabled: r.int(11) != 0,
                             starred: r.int(12) != 0, lastUsed: r.double(13), cls: one(r.text(14)), langs: one(r.text(15)), missing: r.int(16) != 0))
        }
        fonts = f
        var l: [LibRec] = []; try? db.query("SELECT id,name,color FROM library ORDER BY name COLLATE NOCASE") { l.append(LibRec(id: $0.text(0), name: $0.text(1), color: $0.text(2))) }
        libs = l
        var c: [CollRec] = []; try? db.query("SELECT id,name FROM collection ORDER BY name COLLATE NOCASE") { c.append(CollRec(id: $0.text(0), name: $0.text(1))) }
        collections = c
        var t: [TagRec] = []; try? db.query("SELECT id,name FROM tag ORDER BY name COLLATE NOCASE") { t.append(TagRec(id: $0.text(0), name: $0.text(1))) }
        tags = t
        collFonts = [:]; try? db.query("SELECT font,coll FROM fontCollection") { collFonts[$0.text(1), default: []].insert($0.text(0)) }
        tagFonts = [:]; try? db.query("SELECT font,tag FROM fontTag") { tagFonts[$0.text(1), default: []].insert($0.text(0)) }
        autoFonts = [:]; try? db.query("SELECT font,doc,app,at FROM autoActive") { autoFonts[$0.text(0)] = ($0.text(1), $0.text(2), $0.double(3)) }
        var seen: [String: Int] = [:]; for x in f { seen[x.ps, default: 0] += 1 }
        dupPS = Set(seen.filter { $0.value > 1 }.keys)
        refresh()
    }

    private func matches(_ f: FontRec) -> Bool {
        switch selection {
        case .all: return true
        case .favorites: return f.starred
        case .active: return f.enabled
        case .inactive: return !f.enabled
        case .duplicates: return dupPS.contains(f.ps)
        case .recent: return f.lastUsed > 0
        case .auto: return autoFonts[f.id] != nil
        case .health, .atelier: return false
        case .library(let id): return f.lib == id
        case .collection(let id): return collFonts[id]?.contains(f.id) ?? false
        case .tag(let id): return tagFonts[id]?.contains(f.id) ?? false
        }
    }

    private func passes(_ f: FontRec) -> Bool {
        if status == 1 && !f.enabled { return false }
        if status == 2 && f.enabled { return false }
        if !clsFilter.isEmpty && !clsFilter.contains(f.cls) { return false }
        if onlyFavorites && !f.starred { return false }
        if onlyItalic && !f.italic { return false }
        if let l = langFilter { let t = "," + f.langs; if !(t.contains("," + l + ",") || t.contains("," + l + "-") || t.hasSuffix("," + l)) { return false } }
        return true
    }

    func refresh() {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var groups: [String: [FontRec]] = [:]
        for f in fonts where matches(f) && passes(f) {
            if !q.isEmpty, !(f.family.lowercased().contains(q) || f.full.lowercased().contains(q) || f.designer.lowercased().contains(q)) { continue }
            groups[f.family, default: []].append(f)
        }
        var fam = groups.map { Family(id: $0.key, fonts: $0.value.sorted { ($0.weight, $0.italic ? 1 : 0, $0.style) < ($1.weight, $1.italic ? 1 : 0, $1.style) }) }
        switch sortKey {
        case .name: fam.sort { ($0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending) == sortAsc }
        case .styles: fam.sort { sortAsc ? $0.fonts.count < $1.fonts.count : $0.fonts.count > $1.fonts.count }
        case .recent: fam.sort { (($0.fonts.map(\.lastUsed).max() ?? 0) > ($1.fonts.map(\.lastUsed).max() ?? 0)) == sortAsc }
        }
        visible = fam
        var n: [String: Int] = ["all": fonts.count, "fav": 0, "act": 0, "dup": 0, "rec": 0, "ina": 0, "aut": 0]
        for f in fonts {
            n["lib:" + f.lib, default: 0] += 1
            if f.starred { n["fav", default: 0] += 1 }
            if f.enabled { n["act", default: 0] += 1 } else { n["ina", default: 0] += 1 }
            if f.lastUsed > 0 { n["rec", default: 0] += 1 }
            if autoFonts[f.id] != nil { n["aut", default: 0] += 1 }
            if dupPS.contains(f.ps) { n["dup", default: 0] += 1 }
        }
        for (k, v) in collFonts { n["col:" + k] = v.count }
        for (k, v) in tagFonts { n["tag:" + k] = v.count }
        counts = n
    }

    /// Classe de chaque police (serif, sans, script…) d'après ses traits CoreText, calculée une fois en arrière-plan puis mémorisée.
    func classify() {
        let todo = fonts.filter { $0.cls.isEmpty }.map { ($0.id, $0.path, $0.ps) }
        guard !todo.isEmpty, !classifying else { return }
        classifying = true
        Task.detached(priority: .utility) {
            var out: [(String, String)] = []
            for (id, path, ps) in todo {
                var c = "other"
                if let ds = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: path) as CFURL) as? [CTFontDescriptor], !ds.isEmpty {
                    let d = ds.first { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == ps } ?? ds[0]
                    let font = CTFontCreateWithFontDescriptor(d, 12, nil)
                    var sym: UInt32 = 0
                    if let tr = CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any], let v = (tr[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value { sym = v }
                    let k = (sym & 0xF0000000) >> 28
                    // 1) chasse fixe, 2) PANOSE de la table OS/2, 3) classe CoreText, 4) mots du nom
                    if sym & (1 << 10) != 0 { c = "mono" }
                    if c == "other", let t = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []), CFDataGetLength(t) >= 42 {
                        let b = CFDataGetBytePtr(t)!
                        let kind = b[32], serif = b[33]
                        switch kind {
                        case 3: c = "script"
                        case 4: c = "display"
                        case 5: c = "symbol"
                        case 2: if (2...10).contains(serif) { c = "serif" } else if (11...15).contains(serif) { c = "sans" }
                        default: break
                        }
                    }
                    if c == "other" { switch k { case 1, 2, 3, 4, 5, 7: c = "serif"; case 8: c = "sans"; case 10: c = "script"; case 9: c = "display"; case 12: c = "symbol"; default: break } }
                    if c == "other" {
                        let n = ps.lowercased()
                        func has(_ w: [String]) -> Bool { w.contains { n.contains($0) } }
                        if has(["mono", "code", "courier", "typewriter"]) { c = "mono" }
                        else if has(["script", "hand", "brush", "callig", "marker", "cursive", "signature", "pen"]) { c = "script" }
                        else if has(["sans", "grotesk", "grotesque", "gothic", "arial", "helvet", "futura", "gotham"]) { c = "sans" }
                        else if has(["serif", "roman", "antiqua", "garamond", "didot", "bodoni", "slab", "times", "georgia", "caslon", "baskerv"]) { c = "serif" }
                        else if has(["display", "poster", "stencil", "grunge", "decor", "ornament", "outline", "shadow", "inline", "black"]) { c = "display" }
                    }
                }
                out.append((id, c))
            }
            let result = out
            await MainActor.run {
                try? self.db.transaction { for (id, c) in result { try? self.db.exec("UPDATE font SET cls=? WHERE id=?", [c, id]) } }
                self.classifying = false
                self.reload()
            }
        }
    }

    /// Enregistre le résultat courant (filtres compris) comme une collection.
    func saveVisibleAsCollection(_ name: String) { createCollection(name, adding: visible.flatMap(\.fonts)) }

    var familyCount: Int { Set(fonts.map(\.family)).count }
    var activeCount: Int { counts["act"] ?? 0 }
    var recents: [FontRec] { Array(fonts.filter { $0.lastUsed > 0 }.sorted { $0.lastUsed > $1.lastUsed }.prefix(8)) }

    func libName(_ id: String) -> String { libs.first { $0.id == id }?.name ?? "" }
    func extra(_ id: String) -> FontExtra {
        var e = FontExtra()
        try? db.query("SELECT license,licenseURL,langs,notes,version,copyright FROM font WHERE id=?", [id]) {
            e = FontExtra(license: $0.text(0), licenseURL: $0.text(1), langs: $0.text(2), notes: $0.text(3), version: $0.text(4), copyright: $0.text(5))
        }
        return e
    }

    // MARK: actions

    /// Progression d'une activation en lot : (faites, total, activation ?).
    @Published private(set) var activating: (done: Int, total: Int, on: Bool)?

    /// Polices refusées par la protection : une confirmation explicite peut les activer (`allowCritical`).
    struct Blocked { let fonts: [FontRec]; let others: Int; let session: Bool }
    @Published var blocked: Blocked?

    func setActive(_ list: [FontRec], on: Bool, session: Bool = false, auto: (doc: String, app: String)? = nil, allowCritical: Bool = false) {
        let todo = list.filter { $0.enabled != on }
        guard !todo.isEmpty else { return }
        if activating != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.setActive(list, on: on, session: session, auto: auto, allowCritical: allowCritical) }; return }
        let persistent = session ? false : Prefs.persistent
        // Petit lot (double-clic, famille) : immédiat. Gros lot (bibliothèque, collection) : en tâche de fond, avec progression.
        if todo.count <= 40 {
            finishActivation(todo.map { ($0, Activation.set($0, on: on, persistent: persistent, allowCritical: allowCritical)) }, on: on, session: session, auto: auto)
            return
        }
        activating = (0, todo.count, on)
        Task.detached(priority: .userInitiated) {
            var res: [(FontRec, Activation.Outcome)] = []
            res.reserveCapacity(todo.count)
            for (i, f) in todo.enumerated() {
                res.append((f, Activation.set(f, on: on, persistent: persistent, allowCritical: allowCritical)))
                if i % 25 == 24 { let n = i + 1; await MainActor.run { self.activating = (n, todo.count, on) } }
            }
            let result = res
            await MainActor.run { self.activating = nil; self.finishActivation(result, on: on, session: session, auto: auto) }
        }
    }

    private func finishActivation(_ outcomes: [(FontRec, Activation.Outcome)], on: Bool, session: Bool, auto: (doc: String, app: String)?) {
        let res = outcomes.map { ($0.0, $0.1 == .ok) }
        let refused = outcomes.filter { $0.1 == .protected }.map(\.0)
        let now = Date().timeIntervalSince1970
        try? db.transaction {
            for (f, ok) in res where ok { try? db.exec("UPDATE font SET enabled=?, lastUsed=? WHERE id=?", [on, on ? now : f.lastUsed, f.id]) }
        }
        if on, let auto { try? db.transaction { for (f, ok) in res where ok { try? db.exec("INSERT OR REPLACE INTO autoActive(font,doc,app,at) VALUES(?,?,?,?)", [f.id, auto.doc, auto.app, now]) } } }
        if !on { try? db.transaction { for (f, ok) in res where ok { try? db.exec("DELETE FROM autoActive WHERE font=?", [f.id]) } } }
        let failed = outcomes.filter { $0.1 == .failed }.count
        if failed > 0 { lastError = L.t("err.activation", failed) }
        // L'activation à la demande refuse en silence : aucune fenêtre ne surgit pendant l'ouverture d'un document.
        if !refused.isEmpty, auto == nil {
            blocked = Blocked(fonts: refused, others: res.filter(\.1).count, session: session)
        }
        reload()
    }

    // MARK: activation à la demande

    /// Au lancement : les polices activées automatiquement lors d'une session précédente (avant le dernier démarrage du Mac) sont oubliées.
    private func expireAutoActive() {
        var tv = timeval(); var size = MemoryLayout<timeval>.size; var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return }
        let boot = Double(tv.tv_sec)
        var old: [String] = []
        try? db.query("SELECT font FROM autoActive WHERE at < ?", [boot]) { old.append($0.text(0)) }
        guard !old.isEmpty else { return }
        try? db.transaction { for id in old { try? db.exec("DELETE FROM autoActive WHERE font=?", [id]); try? db.exec("UPDATE font SET enabled=0 WHERE id=?", [id]) } }
    }

    /// Analyse un document et active, pour la session, les polices du catalogue qu'il demande.
    /// - Returns: nombre de polices activées, noms introuvables.
    func activateFor(document url: URL, app: String, completion: @escaping (_ activated: Int, _ missing: [String]) -> Void) {
        let index = FontIndex(fonts)
        let sys = DocFonts.systemFontNames()
        Task.detached(priority: .userInitiated) {
            let r = DocFonts.resolve(url, index: index, systemNames: sys)
            await MainActor.run {
                let ids = Set(r.ids)
                let todo = self.fonts.filter { ids.contains($0.id) && !$0.enabled && !FontGuard.isProtected($0.url) }
                if !todo.isEmpty { self.setActive(todo, on: true, session: true, auto: (url.lastPathComponent, app)) }
                completion(todo.count, r.missing)
            }
        }
    }

    func deactivateAuto() {
        let ids = Set(autoFonts.keys)
        setActive(fonts.filter { ids.contains($0.id) && $0.enabled }, on: false)
        try? db.exec("DELETE FROM autoActive"); reload()
    }

    func deactivateAll() { setActive(fonts.filter(\.enabled), on: false) }

    func setStar(_ list: [FontRec], _ on: Bool) {
        try? db.transaction { for f in list { try? db.exec("UPDATE font SET starred=? WHERE id=?", [on, f.id]) } }
        reload()
    }

    // MARK: bibliothèques créées à la main
    /// Bibliothèque vide créée par l'utilisateur ; renvoie son identifiant.
    @discardableResult
    func createLibrary(_ name: String, adding list: [FontRec] = []) -> String {
        let id = "user-" + UUID().uuidString
        try? db.exec("INSERT INTO library(id,name,color) VALUES(?,?,?)", [id, name, "#2C9ED6"])
        if !list.isEmpty { moveFonts(list, toLibrary: id) } else { reload() }
        return id
    }
    /// Bibliothèque affichée dans la barre latérale : les polices ajoutées y sont rangées.
    var currentLibrary: LibRec? { if case .library(let id) = selection { return libs.first { $0.id == id } }; return nil }
    func renameLibrary(_ id: String, _ name: String) {
        try? db.exec("UPDATE library SET name=? WHERE id=?", [name, id]); reload()
        if Self.storeEnabled { renameFolder(id, name) }
    }
    /// Range les polices dans une autre bibliothèque (le fichier ne bouge pas, seul le classement change).
    func moveFonts(_ list: [FontRec], toLibrary id: String) {
        guard !list.isEmpty else { return }
        let plan = Self.storeEnabled ? planMove(list, to: id) : []
        try? db.exec("BEGIN")
        for f in list { try? db.exec("UPDATE font SET lib=? WHERE id=?", [id, f.id]) }
        try? db.exec("COMMIT")
        reload()
        // Le fichier suit la police dans le dossier de sa nouvelle bibliothèque.
        if Self.storeEnabled { relocate(plan) { self.centralize() } }
    }
    /// Supprime la bibliothèque ; ses polices restent au catalogue et passent dans « Ajoutées ».
    func deleteLibrary(_ id: String) {
        let members = fonts.filter { $0.lib == id }
        let plan = Self.storeEnabled && id != "local" ? planMove(members, to: "local") : []
        let oldFolder = folderName(id)
        if !members.isEmpty {
            guard id != "local" else { return }
            try? db.exec("INSERT OR IGNORE INTO library(id,name,color) VALUES(?,?,?)", ["local", L.t("lib.added"), "#2C9ED6"])
            try? db.exec("UPDATE font SET lib='local' WHERE lib=?", [id])
        }
        try? db.exec("DELETE FROM library WHERE id=?", [id])
        if selection == .library(id) { selection = .all }
        reload()
        // Ses fichiers passent dans le dossier d'« Ajoutées » ; le dossier vide disparaît.
        if Self.storeEnabled { relocate(plan) { self.removeFolderIfEmpty(oldFolder) } }
    }

    /// Retire des polices du catalogue. Les copies rangées par mFONTS dans les bibliothèques vont à la corbeille
    /// (sauf si une autre police s'en sert) ; un fichier hors des bibliothèques n'est jamais touché.
    func deleteFonts(_ list: [FontRec]) {
        guard !list.isEmpty else { return }
        for f in list where f.enabled { _ = Activation.set(f, on: false, persistent: true) }
        let ids = Set(list.map(\.id))
        try? db.transaction {
            for id in ids {
                for t in ["fontCollection", "fontTag", "autoActive"] { try? db.exec("DELETE FROM \(t) WHERE font=?", [id]) }
                try? db.exec("DELETE FROM font WHERE id=?", [id])
            }
        }
        let root = LibraryStore.root
        let kept = Set(fonts.filter { !ids.contains($0.id) }.map(\.path))
        for p in Set(list.map(\.path)) where LibraryStore.isInside(p, root) && !kept.contains(p) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
        }
        FontCache.reset()
        reload()
        if let s = selectedFamily, !fonts.contains(where: { $0.family == s }) { selectedFamily = nil }
    }

    func createCollection(_ name: String, adding list: [FontRec] = []) {
        let id = UUID().uuidString
        try? db.exec("INSERT INTO collection(id,name) VALUES(?,?)", [id, name])
        for f in list { try? db.exec("INSERT OR IGNORE INTO fontCollection(font,coll) VALUES(?,?)", [f.id, id]) }
        reload()
    }
    func renameCollection(_ id: String, _ name: String) { try? db.exec("UPDATE collection SET name=? WHERE id=?", [name, id]); reload() }
    func deleteCollection(_ id: String) {
        try? db.exec("DELETE FROM collection WHERE id=?", [id]); try? db.exec("DELETE FROM fontCollection WHERE coll=?", [id])
        if selection == .collection(id) { selection = .all }
        reload()
    }
    func add(_ list: [FontRec], toCollection id: String) {
        try? db.transaction { for f in list { try? db.exec("INSERT OR IGNORE INTO fontCollection(font,coll) VALUES(?,?)", [f.id, id]) } }
        reload()
    }
    func remove(_ list: [FontRec], fromCollection id: String) {
        try? db.transaction { for f in list { try? db.exec("DELETE FROM fontCollection WHERE font=? AND coll=?", [f.id, id]) } }
        reload()
    }
    func createTag(_ name: String, adding list: [FontRec] = []) {
        let id = tags.first { $0.name.lowercased() == name.lowercased() }?.id ?? UUID().uuidString
        try? db.exec("INSERT OR IGNORE INTO tag(id,name) VALUES(?,?)", [id, name])
        for f in list { try? db.exec("INSERT OR IGNORE INTO fontTag(font,tag) VALUES(?,?)", [f.id, id]) }
        reload()
    }
    func add(_ list: [FontRec], toTag id: String) {
        try? db.transaction { for f in list { try? db.exec("INSERT OR IGNORE INTO fontTag(font,tag) VALUES(?,?)", [f.id, id]) } }
        reload()
    }
    func remove(_ list: [FontRec], fromTag id: String) {
        try? db.transaction { for f in list { try? db.exec("DELETE FROM fontTag WHERE font=? AND tag=?", [f.id, id]) } }
        reload()
    }
    func fontTagsFor(_ f: FontRec) -> [TagRec] { tags.filter { tagFonts[$0.id]?.contains(f.id) ?? false } }
    func fontCollsFor(_ f: FontRec) -> [CollRec] { collections.filter { collFonts[$0.id]?.contains(f.id) ?? false } }

    // MARK: fichiers disparus

    /// Désactive par CoreText les polices en base dont le fichier est absent et les marque manquantes.
    /// Renvoie le nombre de polices manquantes.
    @discardableResult
    func reconcileFiles(includeUnmounted: Bool = true) async throws -> Int {
        let paths = try FontStore.paths(db)
        let gone = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: FontHealth.missing(paths).map { ($0.path, $0.reason) })
        }.value
        for path in try FontStore.apply(db, checked: Set(paths), gone: gone, includeUnmounted: includeUnmounted) {
            _ = FontRelease.unregister(URL(fileURLWithPath: path))
        }
        reload()
        return fonts.filter(\.missing).count
    }

    /// Au lancement. Un disque externe peut monter après l'ouverture de session : on lui laisse une minute.
    func checkFilesAtLaunch() {
        Task {
            do {
                try await reconcileFiles(includeUnmounted: false)
                try await Task.sleep(nanoseconds: 60_000_000_000)
                try await reconcileFiles()
            } catch { lastError = error.localizedDescription }
        }
    }

    func disable(paths: [String]) throws {
        try FontStore.disable(db, paths: paths)
        reload()
    }

    // MARK: import

    func apply(_ p: ImportPayload, options o: ImportOptions) -> ImportReport {
        var rep = ImportReport()
        do {
            try db.transaction {
                for l in p.libs { try db.exec("INSERT INTO library(id,name,color) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name", [l.id, l.name, l.color]) }
                for f in p.fonts {
                    let x = p.extras[f.id] ?? FontExtra()
                    try db.exec("""
                        INSERT INTO font(id,lib,family,style,full,ps,path,type,designer,weight,italic,starred,license,licenseURL,langs,notes,version,copyright)
                        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                        ON CONFLICT(id) DO UPDATE SET lib=excluded.lib,family=excluded.family,style=excluded.style,full=excluded.full,ps=excluded.ps,
                          path=excluded.path,type=excluded.type,designer=excluded.designer,weight=excluded.weight,italic=excluded.italic,
                          license=excluded.license,licenseURL=excluded.licenseURL,langs=excluded.langs,notes=excluded.notes,version=excluded.version,copyright=excluded.copyright
                        """, [f.id, f.lib, f.family, f.style, f.full, f.ps, f.path, f.type, f.designer, f.weight, f.italic, f.starred,
                              x.license, x.licenseURL, x.langs, x.notes, x.version, x.copyright])
                    if o.favorites && f.starred { try db.exec("UPDATE font SET starred=1 WHERE id=?", [f.id]) }
                }
                for c in p.collections { try db.exec("INSERT INTO collection(id,name) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name", [c.id, c.name]) }
                for (fid, cid) in p.fontCollections { try db.exec("INSERT OR IGNORE INTO fontCollection(font,coll) VALUES(?,?)", [fid, cid]) }
                for t in p.tags { try db.exec("INSERT INTO tag(id,name) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name", [t.id, t.name]) }
                for (fid, tid) in p.fontTags { try db.exec("INSERT OR IGNORE INTO fontTag(font,tag) VALUES(?,?)", [fid, tid]) }
            }
        } catch { rep.errors.append(error.localizedDescription) }
        rep.fonts = p.fonts.count; rep.collections = p.collections.count; rep.tags = p.tags.count
        rep.skipped = p.skipped; rep.errors += p.errors
        reload(); classify()
        if o.activate {
            let want = fonts.filter { p.activeIDs.contains($0.id) && !$0.enabled }
            let persistent = Prefs.persistent
            let outcomes = want.map { ($0, Activation.set($0, on: true, persistent: persistent)) }
            let ok = outcomes.filter { $0.1 == .ok }.map(\.0)
            let refused = outcomes.filter { $0.1 == .protected }.map(\.0)
            if !refused.isEmpty { blocked = Blocked(fonts: refused, others: ok.count, session: false); rep.errors.append(L.t("health.blocked", Set(refused.map(\.family)).sorted().joined(separator: ", "))) }
            try? db.transaction { for f in ok { try? db.exec("UPDATE font SET enabled=1 WHERE id=?", [f.id]) } }
            rep.activated = ok.count
            reload()
        }
        rep.duplicates = counts["dup"] ?? 0
        // Polices importées (RightFont…) : copiées dans le dossier de leur bibliothèque, les originaux restent en place.
        if Self.storeEnabled { centralize() }
        return rep
    }

    /// Ajoute des polices choisies à la main (fichiers ou dossiers).
    func addFiles(_ urls: [URL], library: LibRec? = nil, extra: FontExtra? = nil) -> Int {
        var files: [URL] = []
        let exts: Set<String> = ["otf", "ttf", "ttc", "otc"]
        for u in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                if let en = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil) {
                    for case let x as URL in en where exts.contains(x.pathExtension.lowercased()) { files.append(x) }
                }
            } else if exts.contains(u.pathExtension.lowercased()) { files.append(u) }
        }
        files = files.filter(SafeFiles.isFont)      // une police est copiée dans la bibliothèque seulement si c'en est une
        let lib = library ?? LibRec(id: "local", name: L.t("lib.added"), color: "#2C9ED6")
        let fixed = repairMissing(files)
        files = fixed.rest
        // Chaque police ajoutée est copiée dans le dossier de sa bibliothèque ; l'original ne bouge pas.
        if Self.storeEnabled { files = adopt(files, into: lib) }
        var recs: [FontRec] = []
        var extras: [String: FontExtra] = [:]
        for u in files {
            guard let ds = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor] else { continue }
            for d in ds {
                let g: (CFString) -> String = { (CTFontDescriptorCopyAttribute(d, $0) as? String) ?? "" }
                let ps = g(kCTFontNameAttribute), fam = g(kCTFontFamilyNameAttribute)
                guard !ps.isEmpty, !fam.isEmpty else { continue }
                var st = g(kCTFontStyleNameAttribute); if st.isEmpty { st = "Regular" }
                let traits = CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any]
                let w = (traits?[kCTFontWeightTrait] as? Double) ?? 0
                let sym = (traits?[kCTFontSymbolicTrait] as? UInt32) ?? 0
                if let extra { extras["local-" + ps] = extra }
                recs.append(FontRec(id: "local-" + ps, lib: lib.id, family: fam, style: st, full: g(kCTFontDisplayNameAttribute), ps: ps, path: u.path,
                                    type: u.pathExtension.uppercased(), designer: "", weight: Int(((w + 1) * 5).rounded()), italic: sym & UInt32(CTFontSymbolicTraits.traitItalic.rawValue) != 0,
                                    enabled: false, starred: false, lastUsed: 0))
            }
        }
        let payload = ImportPayload(libs: [lib], fonts: recs, extras: extras, collections: [], fontCollections: [], tags: [], fontTags: [], activeIDs: [], skipped: 0, errors: [])
        if !recs.isEmpty { _ = apply(payload, options: ImportOptions()) }
        return recs.count + fixed.repaired
    }
}

enum Prefs {
    static var persistent: Bool { UserDefaults.standard.object(forKey: "persistentActivation") as? Bool ?? true }
    static var previewText: String { UserDefaults.standard.string(forKey: "previewText") ?? L.t("prefs.sample") }
    static var previewScale: Double { UserDefaults.standard.object(forKey: "previewScale") as? Double ?? 100 }
}
