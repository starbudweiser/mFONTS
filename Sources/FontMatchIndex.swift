// mFONTS — index des signatures (bibliothèque, système, Google Fonts) et recherche par image.
import Foundation
import CoreText
import CoreGraphics
import AppKit

struct FMFace: Sendable, Hashable {
    let key: String
    /// lib : bibliothèque mFONTS · sys : polices du Mac · gf : Google Fonts (Fontsource), non installée
    let src: String
    let name: String
    let family: String
    let style: String
    let ps: String
    /// Chemin du fichier (lib, sys) ou adresse du fichier d'aperçu (gf).
    let loc: String
    /// Identifiant de la fiche mFONTS (lib) ou de la famille distante (gf).
    let ref: String
}

extension FMFace {
    /// 1 : écriture manuscrite · -1 : autre catégorie connue · 0 : inconnue. Lu dans la classe de la police, sinon dans son nom.
    @MainActor static var kindCache: [String: Int] = [:]
    @MainActor var scriptKind: Int {
        if let k = Self.kindCache[key] { return k }
        var k = 0
        let n = (name + " " + family + " " + ps).lowercased()
        if ["script", "hand", "brush", "signature", "calligraph", "cursive", "zapfino", "snell", "savoye", "vibes", "allura", "pacifico", "lobster"].contains(where: n.contains) { k = 1 }
        else if ["sans", "serif", "condensed", "narrow", "gothic", "mono", "courier", "grotesk", "slab", "rounded", "didot", "bodoni", "garamond", "times"].contains(where: n.contains) { k = -1 }
        else if src != "gf", let ds = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: loc) as CFURL) as? [CTFontDescriptor], let d = ds.first {
            let t = (CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [String: Any])?[kCTFontSymbolicTrait as String] as? UInt32 ?? 0
            let cls = t & CTFontSymbolicTraits.classMaskTrait.rawValue
            if cls == CTFontStylisticClass.scriptsClass.rawValue { k = 1 }
            else if cls != 0 { k = -1 }
        }
        Self.kindCache[key] = k
        return k
    }
}

struct FMHit: Identifiable, Sendable {
    var id: String { face.key }
    let face: FMFace
    let distance: Float
    /// Ressemblance affichée, de 0 à 100.
    let similarity: Int
    /// Écart lettre par lettre (NaN si la police n'a pas la lettre).
    let perGlyph: [Float]
}

final class FMIndex: ObservableObject, @unchecked Sendable {
    static let shared = FMIndex()

    @MainActor @Published private(set) var count = 0
    @MainActor @Published private(set) var localProgress: (done: Int, total: Int)?
    @MainActor @Published private(set) var cloudProgress: (done: Int, total: Int)?
    @MainActor @Published private(set) var cloudCount = 0

    private let lock = NSLock()
    private var faces: [FMFace] = []
    private var sigs: [FMFaceSig] = []
    private var descriptors: [String: CTFontDescriptor] = [:]
    private var syncing = false, cloudSyncing = false

    static var dir: URL {
        let u = Catalog.dataDir.appendingPathComponent("Identification")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private lazy var db: DB? = {
        guard let d = try? DB(path: Self.dir.appendingPathComponent("signatures.db").path) else { return nil }
        try? d.exec("CREATE TABLE IF NOT EXISTS face(key TEXT PRIMARY KEY, src TEXT, name TEXT, fam TEXT, style TEXT, ps TEXT, loc TEXT, ref TEXT, stamp REAL, sig BLOB)")
        return d
    }()
    private let dbQueue = DispatchQueue(label: "mfonts.identify.db")

    // MARK: chargement

    /// Charge l'index enregistré (rapide), puis met à jour les polices locales en arrière-plan.
    func prepare() {
        dbQueue.async { [self] in
            if faces.isEmpty { loadAll() }
            Task { @MainActor in self.syncLocal() }
        }
    }

    private func loadAll() {
        var f: [FMFace] = [], s: [FMFaceSig] = []
        try? db?.query("SELECT key, src, name, fam, style, ps, loc, ref, sig FROM face") { r in
            guard let sig = FMFaceSig(blob: r.blob(8)) else { return }
            f.append(FMFace(key: r.text(0), src: r.text(1), name: r.text(2), family: r.text(3), style: r.text(4), ps: r.text(5), loc: r.text(6), ref: r.text(7)))
            s.append(sig)
        }
        lock.lock(); faces = f; sigs = s; lock.unlock()
        let n = f.count, c = f.filter { $0.src == "gf" }.count
        Task { @MainActor in self.count = n; self.cloudCount = c }
    }

    private func snapshot() -> ([FMFace], [FMFaceSig]) { lock.lock(); defer { lock.unlock() }; return (faces, sigs) }

    // MARK: polices locales (bibliothèque et Mac)

    @MainActor func syncLocal() {
        guard !syncing else { return }
        syncing = true
        // Bibliothèque : une entrée par fichier et par nom PostScript.
        var lib: [FMFace] = []
        for r in Catalog.shared.fonts where !r.missing {
            let name: String = r.full.isEmpty ? "\(r.family) \(r.style)" : r.full
            lib.append(FMFace(key: "lib:\(r.ps)|\(r.path)", src: "lib", name: name, family: r.family, style: r.style, ps: r.ps, loc: r.path, ref: r.id))
        }
        let store = Catalog.dataDir.path
        dbQueue.async { [self] in
            var wanted = lib
            let libPS = Set(lib.map(\.ps))
            // Polices du Mac (système, /Library/Fonts, ~/Library/Fonts), sans celles de la bibliothèque activées.
            let roots = ["/System/Library/Fonts", "/Library/Fonts", NSHomeDirectory() + "/Library/Fonts"]
            let urls = (CTFontManagerCopyAvailableFontURLs() as? [URL]) ?? []
            var seen = Set<String>()
            for u in urls where roots.contains(where: { u.path.hasPrefix($0) }) && !u.path.hasPrefix(store) {
                guard let ds = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor] else { continue }
                for d in ds {
                    guard let ps = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String, !ps.hasPrefix("."), !libPS.contains(ps), seen.insert(ps).inserted else { continue }
                    let fam = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String ?? ps
                    let sty = CTFontDescriptorCopyAttribute(d, kCTFontStyleNameAttribute) as? String ?? ""
                    let full = CTFontDescriptorCopyAttribute(d, kCTFontDisplayNameAttribute) as? String ?? fam
                    wanted.append(FMFace(key: "sys:" + ps + "|" + u.path, src: "sys", name: full, family: fam, style: sty, ps: ps, loc: u.path, ref: ""))
                }
            }
            var stamps: [String: Double] = [:]
            try? db?.query("SELECT key, stamp FROM face WHERE src IN ('lib','sys')") { stamps[$0.text(0)] = $0.double(1) }
            func mtime(_ p: String) -> Double { ((try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0 }
            let todo = wanted.filter { stamps[$0.key] != mtime($0.loc) }
            let wantedKeys = Set(wanted.map(\.key))
            let gone = stamps.keys.filter { !wantedKeys.contains($0) }
            if !todo.isEmpty { Task { @MainActor in self.localProgress = (0, todo.count) } }
            var made = [FMFaceSig?](repeating: nil, count: todo.count)
            let counter = NSLock(); var done = 0
            made.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: todo.count) { i in
                let f = todo[i]
                if let ds = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: f.loc) as CFURL) as? [CTFontDescriptor], !ds.isEmpty {
                    let d = ds.first { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == f.ps } ?? ds[0]
                    out[i] = FMFaceSig.make(CTFontCreateWithFontDescriptor(d, 100, nil))
                }
                counter.lock(); done += 1; let n = done; counter.unlock()
                if n % 200 == 0 { Task { @MainActor in self.localProgress = (n, todo.count) } }
            }
            }
            try? db?.transaction {
                for k in gone { try db?.exec("DELETE FROM face WHERE key=?", [k]) }
                for (i, f) in todo.enumerated() {
                    // Une police sans lettres latines lisibles est notée quand même (signature vide) pour ne pas la recalculer.
                    let blob = made[i]?.blob ?? Data()
                    try db?.exec("INSERT OR REPLACE INTO face VALUES(?,?,?,?,?,?,?,?,?,?)", [f.key, f.src, f.name, f.family, f.style, f.ps, f.loc, f.ref, mtime(f.loc), blob])
                }
            }
            if !todo.isEmpty || !gone.isEmpty || faces.isEmpty { loadAll() }
            Task { @MainActor in self.localProgress = nil; self.syncing = false }
        }
    }

    // MARK: Google Fonts (index construit sur le Mac, fichiers effacés)

    static let cloudKey = "identifyCloudSync"

    /// Télécharge une fois chaque famille non encore indexée, en garde la signature et efface le fichier.
    @MainActor func syncCloud(force: Bool = false, limit: Int? = nil) {
        guard !cloudSyncing else { return }
        let last = UserDefaults.standard.double(forKey: Self.cloudKey)
        let fams = RemoteCatalog.shared.families.filter { $0.source == "fontsource" && $0.preview != nil }
        guard !fams.isEmpty else { RemoteCatalog.shared.load(); return }
        cloudSyncing = true
        let stale = force || Date().timeIntervalSince1970 - last > 30 * 86400
        dbQueue.async { [self] in
            var have = Set<String>()
            try? db?.query("SELECT key FROM face WHERE src='gf'") { have.insert($0.text(0)) }
            let all = fams.filter { !have.contains("gf:" + $0.slug) }
            let todo = limit.map { Array(all.prefix($0)) } ?? all
            guard !todo.isEmpty else {
                if stale { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.cloudKey) }
                Task { @MainActor in self.cloudSyncing = false; self.cloudProgress = nil }
                return
            }
            Task { @MainActor in self.cloudProgress = (0, todo.count) }
            Task.detached(priority: .utility) { [self] in
                var done = 0
                // 8 téléchargements à la fois ; chaque fichier est lu en mémoire puis oublié.
                await withTaskGroup(of: (RemoteFamily, FMFaceSig?).self) { group in
                    var it = todo.makeIterator(), running = 0
                    func next() -> Bool {
                        guard let f = it.next() else { return false }
                        group.addTask { (f, await Self.cloudSig(f)) }
                        return true
                    }
                    while running < 8, next() { running += 1 }
                    var batch: [(RemoteFamily, FMFaceSig?)] = []
                    for await r in group {
                        batch.append(r); done += 1
                        if !next() { running -= 1 }
                        if batch.count >= 50 || running == 0 {
                            let b = batch; batch = []
                            dbQueue.sync {
                                try? db?.transaction {
                                    for (f, s) in b where s != nil {
                                        try db?.exec("INSERT OR REPLACE INTO face VALUES(?,?,?,?,?,?,?,?,?,?)",
                                                     ["gf:" + f.slug, "gf", f.name, f.name, "Regular", f.slug, f.preview!.absoluteString, f.id, Date().timeIntervalSince1970, s!.blob])
                                    }
                                }
                            }
                            let n = done
                            await MainActor.run { self.cloudProgress = (n, todo.count) }
                        }
                    }
                }
                dbQueue.sync { loadAll() }
                if limit == nil { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.cloudKey) }
                await MainActor.run { self.cloudProgress = nil; self.cloudSyncing = false }
            }
        }
    }

    private static func cloudSig(_ f: RemoteFamily) async -> FMFaceSig? {
        guard let u = f.preview, let (data, r) = try? await URLSession.shared.data(from: u),
              (r as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000,
              let d = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return nil }
        return FMFaceSig.make(CTFontCreateWithFontDescriptor(d, 100, nil))
    }

    // MARK: polices (pour dessiner et comparer)

    /// Police utilisable sans l'activer. Pour Google Fonts, le fichier d'aperçu est gardé en cache.
    func font(_ f: FMFace, size: CGFloat) async -> CTFont? {
        let cached = lock.withLock { descriptors[f.key] }
        if let d = cached { return CTFontCreateWithFontDescriptor(d, size, nil) }
        var d: CTFontDescriptor?
        if f.src == "gf" {
            let file = Self.dir.appendingPathComponent("cache", isDirectory: true).appendingPathComponent(f.ps + ".ttf")
            if !FileManager.default.fileExists(atPath: file.path), let u = URL(string: f.loc),
               let (data, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200 {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file)
                Self.trimCache()
            }
            if let data = try? Data(contentsOf: file) { d = CTFontManagerCreateFontDescriptorFromData(data as CFData) }
        } else {
            d = localDescriptor(f)
        }
        guard let d else { return nil }
        lock.withLock { descriptors[f.key] = d }
        return CTFontCreateWithFontDescriptor(d, size, nil)
    }

    private func localDescriptor(_ f: FMFace) -> CTFontDescriptor? {
        guard let ds = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: f.loc) as CFURL) as? [CTFontDescriptor], !ds.isEmpty else { return nil }
        return ds.first { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == f.ps } ?? ds[0]
    }

    /// Cache des aperçus Google Fonts : 120 fichiers au plus.
    private static func trimCache() {
        let dir = Self.dir.appendingPathComponent("cache", isDirectory: true)
        guard let fs = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentAccessDateKey]), fs.count > 120 else { return }
        let old = fs.sorted { ((try? $0.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate) ?? .distantPast) < ((try? $1.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate) ?? .distantPast) }
        for f in old.prefix(fs.count - 120) { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: recherche

    static let tauLetters: Float = 0.02, tauWord: Float = 0.8
    func tau(for l: FMLine) -> Float { l.connected && l.wordCols > 0 ? Self.tauWord : Self.tauLetters }

    /// Classe les polices pour une ligne lue. `sources` : lib, sys, gf.
    func rank(_ line: FMLine, sources: Set<String>, limit: Int = 40) -> (hits: [FMHit], compared: Int) {
        let (fs, ss) = snapshot()
        let idx = fs.indices.filter { sources.contains(fs[$0].src) && ss[$0].present != 0 }
        var dist = [Float](repeating: .infinity, count: idx.count)
        var per = [[Float]](repeating: [], count: idx.count)
        let useWord = line.connected && line.wordCols > 0
        if useWord {
            // Écriture liée : le mot entier, dans chaque police dont le fichier est sur le Mac.
            let qf = FMWord.features(line.word, line.wordCols)
            let local = idx.indices.filter { fs[idx[$0]].src != "gf" }
            dist.withUnsafeMutableBufferPointer { dist in
            DispatchQueue.concurrentPerform(iterations: local.count) { k in
                let j = local[k], f = fs[idx[j]]
                lock.lock(); var d = descriptors[f.key]; lock.unlock()
                if d == nil, let nd = localDescriptor(f) { d = nd; lock.lock(); descriptors[f.key] = nd; lock.unlock() }
                guard let d, let r = FMWord.score(line, qFeatures: qf, font: CTFontCreateWithFontDescriptor(d, 100, nil)) else { return }
                dist[j] = r
            }
            }
        } else {
            let q = FMMatch.slots(line)
            // Écart par lettre de la ligne (dans l'ordre des lettres lues) à partir des écarts par lettre distincte.
            let pos = line.glyphs.map { g in q.firstIndex { $0.slot == g.slot } ?? 0 }
            dist.withUnsafeMutableBufferPointer { dist in per.withUnsafeMutableBufferPointer { per in
            DispatchQueue.concurrentPerform(iterations: max(1, idx.count / 256 + 1)) { c in
                var j = c * 256
                while j < min(idx.count, (c + 1) * 256) {
                    if let r = FMMatch.score(q, ss[idx[j]], capMode: line.capMode) { dist[j] = r.0; per[j] = pos.map { r.1[$0] } }
                    j += 1
                }
            }
            } }
        }
        let tau = useWord ? Self.tauWord : Self.tauLetters
        var out: [FMHit] = [], seenPS = Set<String>()
        for j in dist.indices.sorted(by: { dist[$0] < dist[$1] }) {
            guard dist[j].isFinite else { break }
            let f = fs[idx[j]]
            guard seenPS.insert(f.ps).inserted else { continue }      // la même police dans deux bibliothèques
            out.append(FMHit(face: f, distance: dist[j], similarity: Int((100 * exp(-dist[j] / tau)).rounded()), perGlyph: per[j]))
            if out.count >= limit { break }
        }
        return (out, useWord ? idx.filter { fs[$0].src != "gf" }.count : idx.count)
    }

    /// Plusieurs lignes d'une même image sont dans la même police : la première ligne est la ligne affichée, les autres
    /// (comparées de la même façon) affinent le classement. Écart moyen pondéré par le nombre de lettres ; une police absente
    /// du classement d'une ligne y prend le pire écart de cette ligne.
    func rank(_ line: FMLine, with others: [FMLine], sources: Set<String>, limit: Int = 40) -> (hits: [FMHit], compared: Int) {
        let first = rank(line, sources: sources, limit: 5000)
        func word(_ l: FMLine) -> Bool { l.connected && l.wordCols > 0 }
        let same = others.filter { word($0) == word(line) }
        guard !same.isEmpty else { return (Array(first.hits.prefix(limit)), first.compared) }
        func weight(_ l: FMLine) -> Float { Float(max(1, l.text.filter { !$0.isWhitespace }.count)) }
        let more = same.map { l -> (w: Float, d: [String: Float], worst: Float) in
            let r = rank(l, sources: sources, limit: 5000).hits
            var d: [String: Float] = [:]
            for h in r where d[h.face.ps] == nil { d[h.face.ps] = h.distance }
            return (weight(l), d, r.last?.distance ?? 1)
        }
        let tau = word(line) ? Self.tauWord : Self.tauLetters
        let w0 = weight(line), total = w0 + more.reduce(0) { $0 + $1.w }
        let out = first.hits.map { h -> FMHit in
            let d = (w0 * h.distance + more.reduce(0) { $0 + $1.w * ($1.d[h.face.ps] ?? $1.worst) }) / total
            return FMHit(face: h.face, distance: d, similarity: Int((100 * exp(-d / tau)).rounded()), perGlyph: h.perGlyph)
        }.sorted { $0.distance < $1.distance }
        return (Array(out.prefix(limit)), first.compared)
    }

    /// Faces connues pour un nom (avis de l'IA) : correspondance sur le nom compact de la famille.
    func faces(named name: String) -> [FMFace] {
        let k = FontIndex.compact(name)
        let (fs, _) = snapshot()
        return fs.filter { FontIndex.compact($0.family) == k || FontIndex.compact($0.name) == k }
    }

    /// Distance d'une police précise (pour vérifier une proposition de l'IA).
    func check(_ line: FMLine, face: FMFace) -> FMHit? {
        let (fs, ss) = snapshot()
        guard let i = fs.firstIndex(of: face), let r = FMMatch.score(FMMatch.slots(line), ss[i], capMode: line.capMode) else { return nil }
        return FMHit(face: face, distance: r.0, similarity: Int((100 * exp(-r.0 / Self.tauLetters)).rounded()), perGlyph: [])
    }
}
