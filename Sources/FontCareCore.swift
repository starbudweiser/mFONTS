// mFONTS — santé des polices, partie propre à mFONTS sans interface : protection avant activation,
// plan de réparation, journal et mise à jour de la base.
import CoreText
import Foundation

/// Barrière avant activation : une police tierce qui double une police critique de macOS.
public enum FontGuard {
    /// Noms PostScript des polices critiques livrées avec macOS (calculés une fois).
    public static let criticalSystemNames: Set<String> = Set(FontHealth.installedFonts()
        .filter { SystemFontProtection.isReferencePath($0.path) && SystemFontProtection.isCritical(family: $0.family) }
        .map { $0.postScript.lowercased() })

    public static func isCriticalDuplicate(_ face: FontRecord, systemNames: Set<String> = criticalSystemNames) -> Bool {
        !SystemFontProtection.isSystemPath(face.path)
            && (SystemFontProtection.isCritical(family: face.family) || systemNames.contains(face.postScript.lowercased()))
    }

    /// Toutes les fontes d'un fichier : activer une collection .ttc les active toutes.
    public static func faces(of url: URL) -> [FontRecord] {
        (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []).map { d in
            func text(_ key: CFString) -> String { CTFontDescriptorCopyAttribute(d, key) as? String ?? "" }
            return FontRecord(postScript: text(kCTFontNameAttribute), family: text(kCTFontFamilyNameAttribute), path: url.path)
        }
    }

    public static func isProtected(_ url: URL) -> Bool { faces(of: url).contains { isCriticalDuplicate($0) } }
}

/// Ce qu'une réparation fera, d'après un diagnostic. Rien n'est exécuté ici.
public struct FontRepairPlan: Sendable {
    /// Fichiers à désactiver par CoreText : disparus, ou en doublon hors des dossiers Fonts.
    public var release: [String] = []
    /// Désactivations orphelines retirées par défaut.
    public var orphans: [String] = []
    /// Volume non monté : listées, décochées par défaut (le disque peut revenir).
    public var optionalOrphans: [String] = []
    /// Doublons de ~/Library/Fonts et /Library/Fonts : retrait à la main.
    public var manual: [FontHealth.Conflict] = []
    /// Mail garde en mémoire des polices disparues.
    public var mailAffected = false

    public init(report: FontHealth.Report) {
        release = Set(report.missing.map(\.path) + report.conflicts.filter { $0.place == .registered }.map(\.font.path)).sorted()
        orphans = report.orphans.filter { $0.reason != .unmounted }.map(\.path)
        optionalOrphans = report.orphans.filter { $0.reason == .unmounted }.map(\.path)
        manual = report.conflicts.filter { $0.place != .registered }
        mailAffected = report.affected.contains { $0.command == "Mail" }
    }
}

/// Journal des réparations (texte, une ligne par fait).
public struct FontJournal: Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }

    public func add(_ line: String, date: Date = Date()) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(ISO8601DateFormatter().string(from: date))  \(line)\n".utf8))
    }
}

/// Fichiers absents dans la base de mFONTS.
enum FontStore {
    static func paths(_ db: DB) throws -> [String] {
        var out: [String] = []
        try db.query("SELECT DISTINCT path FROM font") { out.append($0.text(0)) }
        return out
    }

    /// Marque manquantes et désactive les polices des fichiers disparus ; démarque les fichiers revenus.
    /// `checked` : chemins réellement contrôlés. Renvoie les fichiers qui étaient actifs et sont à désactiver.
    @discardableResult
    static func apply(_ db: DB, checked: Set<String>, gone: [String: FontHealth.Gone], includeUnmounted: Bool = true) throws -> [String] {
        var rows: [(id: String, path: String, enabled: Bool, missing: Bool)] = []
        try db.query("SELECT id,path,enabled,missing FROM font") { rows.append(($0.text(0), $0.text(1), $0.int(2) != 0, $0.int(3) != 0)) }
        var active = Set<String>()
        try db.transaction {
            for r in rows where checked.contains(r.path) {
                if let reason = gone[r.path] {
                    guard includeUnmounted || reason != .unmounted, r.enabled || !r.missing else { continue }
                    if r.enabled { active.insert(r.path) }
                    try db.exec("UPDATE font SET missing=1, enabled=0 WHERE id=?", [r.id])
                    try db.exec("DELETE FROM autoActive WHERE font=?", [r.id])
                } else if r.missing {
                    try db.exec("UPDATE font SET missing=0 WHERE id=?", [r.id])
                }
            }
        }
        return active.sorted()
    }

    /// Polices désactivées par une réparation ou avant le remplacement de leur dossier.
    static func disable(_ db: DB, paths: [String]) throws {
        try db.transaction {
            for p in paths {
                try db.exec("DELETE FROM autoActive WHERE font IN (SELECT id FROM font WHERE path=?)", [p])
                try db.exec("UPDATE font SET enabled=0 WHERE path=?", [p])
            }
        }
    }
}
