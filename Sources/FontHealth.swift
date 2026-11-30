import CoreText
import Foundation

// Santé des polices : doublons des polices système, fichiers disparus, désactivations orphelines,
// processus qui gardent des polices supprimées. Le diagnostic ne modifie rien ; la réparation reste
// dans le domaine de l'utilisateur (aucun mot de passe administrateur, aucun fichier de police effacé).

public struct FontRecord: Hashable, Sendable {
    public let postScript, family, path: String
    public init(postScript: String, family: String, path: String) { self.postScript = postScript; self.family = family; self.path = path }
}

/// Familles dont un doublon casse l'affichage des courriels et des pages web.
public enum SystemFontProtection {
    public static let criticalFamilies = ["Arial", "Helvetica", "Helvetica Neue", "Tahoma", "Trebuchet MS", "Verdana", "Times",
                                          "Times New Roman", "Georgia", "Courier New", "Lucida Grande", "Menlo", "SF Pro"]

    public static func isCritical(family: String) -> Bool {
        let f = family.trimmingCharacters(in: .whitespaces).lowercased()
        // SF Pro est livrée en plusieurs familles (« SF Pro Text », « SF Pro Display »…).
        return criticalFamilies.contains { f == $0.lowercased() } || f.hasPrefix("sf pro ")
    }

    /// Tout ce qui vient de macOS (polices de base, polices téléchargées par le système, cadres privés).
    public static func isSystemPath(_ path: String) -> Bool { path.hasPrefix("/System/") }
    /// Les polices de référence : /System/Library/Fonts, Supplemental compris.
    public static func isReferencePath(_ path: String) -> Bool { path.hasPrefix("/System/Library/Fonts/") }
}

public enum FontHealth {
    public static let extensions: Set<String> = ["ttf", "otf", "ttc", "otc", "dfont"]
    public static let verifiedNames = ["Arial", "Tahoma", "Trebuchet MS", "Helvetica", "Verdana"]

    // MARK: Doublons

    public enum Place: String, Sendable {
        /// ~/Library/Fonts : l'utilisateur peut retirer le fichier.
        case userFolder
        /// /Library/Fonts : commun à tous les comptes, retrait avec un mot de passe administrateur.
        case sharedFolder
        /// Activée depuis un autre dossier : CoreText peut la désactiver.
        case registered
    }

    public struct Conflict: Identifiable, Hashable, Sendable {
        public var id: String { font.path + "#" + font.postScript }
        public let font: FontRecord
        public let systemPath: String
        /// Même nom PostScript (sinon : même famille seulement).
        public let sameName: Bool
        public let critical: Bool
        public let place: Place
    }

    public static func place(of path: String, home: URL) -> Place {
        if path.hasPrefix(home.appendingPathComponent("Library/Fonts").path + "/") { return .userFolder }
        if path.hasPrefix("/Library/Fonts/") { return .sharedFolder }
        return .registered
    }

    public static func conflicts(_ fonts: [FontRecord], home: URL) -> [Conflict] {
        var byName: [String: String] = [:], byFamily: [String: String] = [:]
        for f in fonts where SystemFontProtection.isReferencePath(f.path) {
            byName[f.postScript.lowercased()] = f.path
            byFamily[f.family.lowercased()] = f.path
        }
        var seen = Set<String>()
        return fonts.compactMap { f -> Conflict? in
            guard !SystemFontProtection.isSystemPath(f.path) else { return nil }
            let name = byName[f.postScript.lowercased()]
            guard let system = name ?? byFamily[f.family.lowercased()] else { return nil }
            let conflict = Conflict(font: f, systemPath: system, sameName: name != nil,
                                    critical: SystemFontProtection.isCritical(family: f.family), place: place(of: f.path, home: home))
            return seen.insert(conflict.id).inserted ? conflict : nil
        }
        .sorted { ($0.critical ? 0 : 1, $0.font.family, $0.font.postScript) < ($1.critical ? 0 : 1, $1.font.family, $1.font.postScript) }
    }

    // MARK: Fichiers disparus

    public enum Gone: String, Sendable { case deleted, trash, unmounted }

    public struct Missing: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let reason: Gone
        public init(path: String, reason: Gone) { self.path = path; self.reason = reason }
    }

    /// Faux seulement si le fichier n'existe vraiment pas : un refus d'accès ne prouve rien.
    public static func exists(_ path: String) -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 { return stat(path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR) }
        return errno != ENOENT && errno != ENOTDIR
    }

    /// Pourquoi ce chemin n'est plus utilisable, ou nil s'il va bien.
    public static func gone(_ path: String, volumesRoot: String = "/Volumes", exists: (String) -> Bool = exists) -> Gone? {
        if path.contains("/.Trash/") || path.contains("/.Trashes/") { return .trash }
        if exists(path) { return nil }
        if path.hasPrefix(volumesRoot + "/"), let name = path.dropFirst(volumesRoot.count + 1).split(separator: "/").first,
           !exists(volumesRoot + "/" + name) { return .unmounted }
        return .deleted
    }

    public static func missing(_ paths: [String], volumesRoot: String = "/Volumes", exists: (String) -> Bool = exists) -> [Missing] {
        Set(paths).sorted().compactMap { p in gone(p, volumesRoot: volumesRoot, exists: exists).map { Missing(path: p, reason: $0) } }
    }

    // MARK: Désactivations (com.apple.FontRegistry.user)

    /// Chemin d'une entrée `file://`. Toute autre forme est inconnue : elle ne sera jamais retirée.
    public static func filePath(ofEntry entry: Any) -> String? {
        guard let text = entry as? String, text.hasPrefix("file://"), let url = URL(string: text), url.isFileURL,
              url.host == nil || url.host == "" || url.host == "localhost", url.path.hasPrefix("/") else { return nil }
        return url.path
    }

    /// Entrées qui visent un fichier absent. Les désactivations de fichiers présents sont volontaires : on les garde.
    public static func orphans(_ entries: [Any], volumesRoot: String = "/Volumes", exists: (String) -> Bool = exists) -> [Missing] {
        var seen = Set<String>()
        return entries.compactMap { e -> Missing? in
            guard let p = filePath(ofEntry: e), !exists(p), seen.insert(p).inserted else { return nil }
            return Missing(path: p, reason: gone(p, volumesRoot: volumesRoot, exists: exists) ?? .deleted)
        }
    }

    /// La liste sans les chemins choisis, et seulement s'ils sont toujours absents au moment d'écrire.
    public static func pruned(_ entries: [Any], removing: Set<String>, exists: (String) -> Bool = exists) -> [Any] {
        entries.filter { e in
            guard let p = filePath(ofEntry: e), removing.contains(p) else { return true }
            return exists(p)
        }
    }

    // MARK: Processus touchés

    public struct Affected: Identifiable, Hashable, Sendable {
        public var id: Int32 { pid }
        public let pid: Int32
        public let command: String
        public var gonePaths: [String]
    }

    public static let lsofArguments = ["+c", "0", "-F", "pcn", "-c", "Mail", "-c", "com.apple.WebKit"]

    /// Processus qui gardent en mémoire une police dont le fichier n'existe plus (sortie de `lsof -F pcn`).
    /// LastResort.otf seule ne prouve rien : des processus sains la chargent aussi.
    public static func affected(lsof text: String, exists: (String) -> Bool = exists) -> [Affected] {
        var result: [Int32: Affected] = [:]
        var pid: Int32 = 0, command = ""
        for line in text.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0; command = ""
            case "c": command = value
            case "n":
                guard pid > 0, value.hasPrefix("/"), extensions.contains((value as NSString).pathExtension.lowercased()),
                      value.contains("/.Trash/") || !exists(value) else { continue }
                var a = result[pid] ?? Affected(pid: pid, command: command, gonePaths: [])
                if !a.gonePaths.contains(value) { a.gonePaths.append(value) }
                result[pid] = a
            default: break
            }
        }
        return result.values.sorted { $0.pid < $1.pid }
    }

    // MARK: Lecture du système

    public static func installedFonts() -> [FontRecord] {
        let all = CTFontCollectionCreateMatchingFontDescriptors(CTFontCollectionCreateFromAvailableFonts(nil)) as? [CTFontDescriptor] ?? []
        return all.compactMap { d in
            guard let url = CTFontDescriptorCopyAttribute(d, kCTFontURLAttribute) as? URL else { return nil }
            func text(_ key: CFString) -> String { CTFontDescriptorCopyAttribute(d, key) as? String ?? "" }
            return FontRecord(postScript: text(kCTFontNameAttribute), family: text(kCTFontFamilyNameAttribute), path: url.path)
        }
    }

    public static func availablePaths() -> [String] { (CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []).map(\.path) }

    public struct Resolution: Hashable, Sendable {
        public let name, postScript, path: String
        public var ok: Bool { SystemFontProtection.isReferencePath(path) }
        public init(name: String, postScript: String, path: String) { self.name = name; self.postScript = postScript; self.path = path }
        public var line: String { [name, postScript, path].joined(separator: "\t") }
        public init?(line: String) {
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 3 else { return nil }
            self.init(name: p[0], postScript: p[1], path: p[2])
        }
    }

    /// Fichier réellement utilisé quand une app demande ce nom. À appeler dans un processus neuf après réparation.
    public static func resolve(_ names: [String] = verifiedNames) -> [Resolution] {
        names.map { name in
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
            return Resolution(name: name, postScript: CTFontCopyPostScriptName(font) as String, path: url?.path ?? "")
        }
    }

    public struct Report: Sendable {
        public var scanned = 0
        public var conflicts: [Conflict] = []
        public var missing: [Missing] = []
        public var orphans: [Missing] = []
        public var affected: [Affected] = []
        public var resolutions: [Resolution] = []
        public init() {}
        public var isHealthy: Bool { conflicts.isEmpty && missing.isEmpty && orphans.isEmpty && affected.isEmpty && resolutions.allSatisfy(\.ok) }
    }
}

/// Diagnostic complet, en lecture seule. `lsof` vient de l'appli (nil : pas de contrôle des processus).
public struct FontHealthChecker: Sendable {
    public var home: URL
    public init(home: URL) { self.home = home }

    public func run(lsof: String? = nil) -> FontHealth.Report {
        var report = FontHealth.Report()
        let fonts = FontHealth.installedFonts()
        report.scanned = fonts.count
        report.conflicts = FontHealth.conflicts(fonts, home: home)
        report.missing = FontHealth.missing(fonts.map(\.path) + FontHealth.availablePaths())
        report.orphans = FontHealth.orphans(FontRegistryPreferences.disabled())
        if let lsof { report.affected = FontHealth.affected(lsof: lsof) }
        report.resolutions = FontHealth.resolve()
        return report
    }
}

/// La liste `DisabledFonts` de l'utilisateur.
public enum FontRegistryPreferences {
    static let domain = "com.apple.FontRegistry.user" as CFString
    static let key = "DisabledFonts" as CFString

    public static func disabled() -> [Any] {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [Any] ?? []
    }

    /// Liste vide : la clé est supprimée.
    public static func write(_ entries: [Any]) -> Bool {
        CFPreferencesSetValue(key, entries.isEmpty ? nil : entries as CFArray, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// Copie de la liste avant modification.
    public static func backup(_ entries: [Any], to folder: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("DisabledFonts-\(Int(date.timeIntervalSince1970)).plist")
        try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0).write(to: file)
        return file
    }
}

/// Désactivation CoreText, à faire avant qu'un fichier de police disparaisse.
public enum FontRelease {
    public enum Outcome: Equatable, Sendable { case released, notRegistered, failed(String) }

    public static func unregister(_ url: URL) -> Outcome {
        var failure: String?
        for scope in [CTFontManagerScope.persistent, .session] {
            var error: Unmanaged<CFError>?
            if CTFontManagerUnregisterFontsForURL(url as CFURL, scope, &error) { return .released }
            guard let e = error?.takeRetainedValue() else { continue }
            switch CTFontManagerError(rawValue: CFErrorGetCode(e)) {
            case .notRegistered, .fileNotFound: continue
            default: failure = CFErrorCopyDescription(e) as String? ?? "CoreText \(CFErrorGetCode(e))"
            }
        }
        return failure.map(Outcome.failed) ?? .notRegistered
    }

    /// Polices actives visées par un retrait : le fichier lui-même, ou celles que contient le dossier.
    /// La liste vient de CoreText : aucun parcours du disque, même pour un gros cache.
    public static func active(under url: URL, paths: [String] = FontHealth.availablePaths()) -> [URL] {
        let root = url.path
        return paths.filter { ($0 == root || $0.hasPrefix(root + "/")) && !SystemFontProtection.isSystemPath($0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func prepareRemoval(_ url: URL) {
        for file in active(under: url) { _ = unregister(file) }
    }

    /// Mise à la Corbeille qui désactive d'abord les polices concernées.
    public static func trash(_ url: URL) throws {
        prepareRemoval(url)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

/// Réparation, étape par étape et idempotente. Chaque action système est injectable pour les tests.
public struct FontRepairer {
    public enum Step: String, CaseIterable, Sendable { case unregister, preferences, cache, daemon }
    public struct Result: Hashable, Sendable {
        public let step: Step
        public let ok: Bool
        /// Nombre d'éléments traités (polices désactivées, entrées retirées).
        public let count: Int
        public let errors: [String]
    }

    public var unregister: (URL) -> FontRelease.Outcome = FontRelease.unregister
    public var readDisabled: () -> [Any] = FontRegistryPreferences.disabled
    public var writeDisabled: ([Any]) -> Bool = FontRegistryPreferences.write
    public var exists: (String) -> Bool = FontHealth.exists
    /// Lance une commande et rend son code de sortie et son texte.
    public var command: (String, [String]) -> (Int32, String) = FontRepairer.launch
    public var backupFolder: URL

    public init(backupFolder: URL) { self.backupFolder = backupFolder }

    /// `unregistering` : fichiers disparus ou en doublon à désactiver. `removing` : désactivations orphelines à effacer.
    public func repair(unregistering paths: [String], removing: Set<String>, progress: (Step) -> Void = { _ in },
                       done: (Result) -> Void = { _ in }) -> [Result] {
        var results: [Result] = []
        for step in Step.allCases {
            progress(step)
            let result: Result
            switch step {
            case .unregister:
                var count = 0, errors: [String] = []
                for path in Set(paths).sorted() where path.hasPrefix("/") && !SystemFontProtection.isSystemPath(path) {
                    switch unregister(URL(fileURLWithPath: path)) {
                    case .released: count += 1
                    case .notRegistered: break
                    case .failed(let why): errors.append("\(path) : \(why)")
                    }
                }
                result = Result(step: step, ok: errors.isEmpty, count: count, errors: errors)
            case .preferences:
                result = prune(removing)
            case .cache:
                result = shell(step, "/usr/bin/atsutil", ["databases", "-removeUser"])
            case .daemon:
                // launchd relance fontd ; « aucun processus » n'est pas une erreur.
                result = shell(step, "/usr/bin/killall", ["fontd"], accepting: "No matching processes")
            }
            results.append(result)
            done(result)
        }
        return results
    }

    private func prune(_ removing: Set<String>) -> Result {
        let before = readDisabled()
        let after = FontHealth.pruned(before, removing: removing, exists: exists)
        let count = before.count - after.count
        guard count > 0 else { return Result(step: .preferences, ok: true, count: 0, errors: []) }
        do { _ = try FontRegistryPreferences.backup(before, to: backupFolder) } catch {
            return Result(step: .preferences, ok: false, count: 0, errors: [error.localizedDescription])
        }
        let ok = writeDisabled(after)
        return Result(step: .preferences, ok: ok, count: ok ? count : 0, errors: ok ? [] : ["com.apple.FontRegistry.user"])
    }

    private func shell(_ step: Step, _ tool: String, _ arguments: [String], accepting: String? = nil) -> Result {
        let (status, output) = command(tool, arguments)
        let ok = status == 0 || accepting.map { output.contains($0) } == true
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(step: step, ok: ok, count: 0, errors: ok ? [] : ["\(tool) (\(status)) \(text)"])
    }

    public static func launch(_ tool: String, _ arguments: [String]) -> (Int32, String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["LANG": "C"]
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
