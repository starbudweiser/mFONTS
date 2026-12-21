// Mémoire de corrections : retient les lettres et les textes que l'utilisateur a corrigés, pour mieux lire les images suivantes.
// Tout reste sur le Mac, dans le dossier de données de mFONTS.
import Foundation
import CoreGraphics

final class FMMemory: @unchecked Sendable {
    static let shared = FMMemory()

    struct Letter: Codable { var ch: String; var coefs: [Float]; var n: Int }
    struct Word: Codable { var read: String; var fixed: String; var n: Int }
    /// Police choisie par l'utilisateur : lettres de la ligne qui l'a fait choisir (moyenne par caractère).
    struct Pick: Codable { var ps: String; var coefs: [String: [Float]]; var n: Int }
    private struct Store: Codable { var letters: [Letter] = []; var words: [Word] = []; var picks: [Pick]? }
    /// Ce que la mémoire a appliqué à une ligne, pour pouvoir l'annuler.
    enum Used: Sendable { case word(String), letter(String, [Float]) }

    /// Écart relatif sous lequel deux formes sont jugées identiques.
    static let same: Float = 0.15
    /// Part minimale des lettres d'une ligne proches d'une forme apprise pour que la mémoire s'applique : même écriture, pas une autre police.
    static let gate = 0.35
    static let maxLetters = 1500, maxWords = 500

    private var store = Store()
    private let lock = NSLock()
    private var loaded = false
    private var saveWork: DispatchWorkItem?

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "fm.memory.on") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "fm.memory.on") }
    }

    /// Pour les essais : un autre fichier, afin de ne pas toucher à la vraie mémoire.
    var overrideFile: URL?
    private var file: URL { overrideFile ?? FMIndex.dir.appendingPathComponent("Mémoire.json") }

    /// Pour les essais : relit le fichier depuis le disque.
    func reloadForTest() { lock.lock(); loaded = false; store = Store(); load(); lock.unlock() }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Store.self, from: d) { store = s }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock(); let s = self.store; self.lock.unlock()
            if let d = try? JSONEncoder().encode(s) { try? d.write(to: self.file, options: .atomic) }
        }
        saveWork = w
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    var counts: (letters: Int, words: Int) { lock.lock(); defer { lock.unlock() }; load(); return (store.letters.count, store.words.count) }

    /// Écart relatif entre deux formes (sans la composante continue, trop sensible à l'épaisseur du trait).
    static func dist(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, a.count > 1 else { return .infinity }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for k in 1..<a.count { let x = a[k] - b[k]; d += x * x; na += a[k] * a[k]; nb += b[k] * b[k] }
        return d.squareRoot() / (na.squareRoot() + nb.squareRoot() + 1e-4)
    }

    func learn(letter ch: Character, coefs: [Float]) {
        guard Self.enabled, coefs.count == FM.nCoef else { return }
        lock.lock(); defer { lock.unlock() }
        load()
        let s = String(ch)
        if let i = store.letters.indices.filter({ store.letters[$0].ch == s }).min(by: { Self.dist(store.letters[$0].coefs, coefs) < Self.dist(store.letters[$1].coefs, coefs) }),
           Self.dist(store.letters[i].coefs, coefs) < 0.08 {
            let n = Float(store.letters[i].n)
            store.letters[i].coefs = zip(store.letters[i].coefs, coefs).map { ($0 * n + $1) / (n + 1) }
            store.letters[i].n += 1
        } else {
            store.letters.append(Letter(ch: s, coefs: coefs, n: 1))
            if store.letters.count > Self.maxLetters {
                if let j = store.letters.indices.min(by: { store.letters[$0].n < store.letters[$1].n }) { store.letters.remove(at: j) }
            }
        }
        // Une forme réétiquetée remplace les anciennes étiquettes quasi identiques.
        store.letters.removeAll { $0.ch != s && Self.dist($0.coefs, coefs) < Self.same }
        scheduleSave()
    }

    func learn(read: String, fixed: String) {
        let r = read.lowercased()
        guard Self.enabled, !r.isEmpty, !fixed.isEmpty, r != fixed.lowercased() else { return }
        lock.lock(); defer { lock.unlock() }
        load()
        if let i = store.words.firstIndex(where: { $0.read == r }) { store.words[i].fixed = fixed; store.words[i].n += 1 }
        else {
            store.words.append(Word(read: r, fixed: fixed, n: 1))
            if store.words.count > Self.maxWords { store.words.removeFirst() }
        }
        scheduleSave()
    }

    func clear() {
        lock.lock(); load(); store = Store(); lock.unlock()
        scheduleSave()
    }

    /// Oublie ce que la mémoire avait appliqué (l'utilisateur l'a annulé).
    func forget(_ used: [Used]) {
        lock.lock(); load()
        for u in used {
            switch u {
            case .word(let r): store.words.removeAll { $0.read == r }
            case .letter(let ch, let c): store.letters.removeAll { $0.ch == ch && Self.dist($0.coefs, c) < 0.04 }
            }
        }
        lock.unlock()
        scheduleSave()
    }

    /// Applique la mémoire à une ligne tout juste lue. Retourne la ligne, ce qui a servi, et vrai si elle a changé.
    func recall(_ line: FMLine) -> (line: FMLine, changed: Bool, used: [Used]) {
        guard Self.enabled else { return (line, false, []) }
        lock.lock(); load(); let s = store; lock.unlock()
        if let w = s.words.first(where: { $0.read == line.text.lowercased() }), w.fixed != line.text, let f = line.retexted(w.fixed, force: true) { return (f, true, [.word(w.read)]) }
        guard !line.connected, !s.letters.isEmpty, line.glyphs.count >= 3 else { return (line, false, []) }
        var map: [Int: Character] = [:], used: [Used] = [], near = 0
        for (i, g) in line.glyphs.enumerated() {
            var best: (Float, Letter?) = (.infinity, nil), other: Float = .infinity
            for t in s.letters {
                let d = Self.dist(t.coefs, g.coefs)
                if d < best.0 { if let b = best.1, t.ch != b.ch { other = best.0 }; best = (d, t) }
                else if let b = best.1, t.ch != b.ch, d < other { other = d }
            }
            guard best.0 < Self.same, let t = best.1 else { continue }
            near += 1
            // Nettement plus proche d'une forme apprise que de toute forme apprise d'une autre lettre.
            if other > best.0 * 1.3, let c = t.ch.first, c != g.char, FM.slotOf[c] != nil { map[i] = c; used.append(.letter(t.ch, t.coefs)) }
        }
        // Une ligne dont peu de lettres ressemblent à ce qui a été appris n'est pas de la même écriture : on n'y touche pas.
        // (Avec peu de leçons, le risque de faux rapprochement est faible : le filtre ne sert qu'à partir de 15 formes apprises.)
        guard !map.isEmpty, s.letters.count < 15 || Double(near) / Double(line.glyphs.count) >= Self.gate else { return (line, false, []) }
        return (line.relabeled(map), true, used)
    }

    // MARK: choix de la police

    private static func profile(_ line: FMLine) -> [String: [Float]] {
        var acc: [String: ([Float], Int)] = [:]
        for g in line.glyphs { let k = String(g.char); var a = acc[k] ?? ([Float](repeating: 0, count: g.coefs.count), 0)
            for j in g.coefs.indices { a.0[j] += g.coefs[j] }; a.1 += 1; acc[k] = a }
        return acc.mapValues { a in a.0.map { $0 / Float(a.1) } }
    }

    /// Retient la police que l'utilisateur a choisie pour cette ligne (lignes non liées, 4 lettres distinctes au moins).
    func learn(pick ps: String, line: FMLine) {
        guard Self.enabled, !line.connected else { return }
        let p = Self.profile(line)
        guard p.count >= 4 else { return }
        lock.lock(); defer { lock.unlock() }
        load()
        var picks = store.picks ?? []
        picks.removeAll { $0.ps == ps && Self.profileDist($0.coefs, p) < 0.1 }
        picks.append(Pick(ps: ps, coefs: p, n: 1))
        if picks.count > 300 { picks.removeFirst() }
        store.picks = picks
        scheduleSave()
    }

    private static func profileDist(_ a: [String: [Float]], _ b: [String: [Float]]) -> Float {
        var s: Float = 0, n = 0
        for (k, x) in a { if let y = b[k] { s += dist(x, y); n += 1 } }
        return n >= 3 ? s / Float(n) : .infinity
    }

    /// Facteur d'écart par police (< 1 : remontée) pour les polices choisies avant sur une écriture proche de cette ligne.
    func boosts(for line: FMLine) -> [String: Float] {
        guard Self.enabled, !line.connected else { return [:] }
        lock.lock(); load(); let picks = store.picks ?? []; lock.unlock()
        guard !picks.isEmpty else { return [:] }
        let p = Self.profile(line)
        var out: [String: Float] = [:]
        for k in picks where Self.profileDist(k.coefs, p) < 0.15 { out[k.ps] = 0.85 }
        return out
    }

    var pickCount: Int { lock.lock(); defer { lock.unlock() }; load(); return store.picks?.count ?? 0 }

}

extension FMLine {
    /// Change la lettre de plusieurs formes (même forme, autre caractère) et réécrit le texte.
    func relabeled(_ map: [Int: Character]) -> FMLine {
        var gl = glyphs
        var letters = Array(text.filter { !$0.isWhitespace })
        for (i, c) in map where gl.indices.contains(i) {
            guard let slot = FM.slotOf[c] else { continue }
            let g = gl[i]
            gl[i] = FMGlyph(char: c, slot: slot, rect: g.rect, coefs: g.coefs, metrics: g.metrics, li: g.li)
            if letters.indices.contains(g.li) { letters[g.li] = c }
        }
        var it = letters.makeIterator(), out = ""
        for c in text { out.append(c.isWhitespace ? c : (it.next() ?? c)) }
        var f = FMLine(text: out, glyphs: gl, unit: unit, capMode: capMode, baseStart: baseStart, baseDir: baseDir, darkOnLight: darkOnLight, box: box)
        f.connected = connected; f.word = word; f.wordCols = wordCols; f.band = band
        return f
    }
}
