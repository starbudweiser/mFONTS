// mFONTS — santé des polices : diagnostic, réparation étape par étape, Mail et vérification finale.
import AppKit
import Foundation

@MainActor
final class FontCare: ObservableObject {
    static let shared = FontCare()

    enum Phase { case idle, scanning, report, repairing, done }
    enum Stage: String, CaseIterable, Sendable { case unregister, preferences, cache, daemon, mail, catalog, verify }
    struct StageResult: Identifiable, Sendable {
        var id: Stage { stage }
        let stage: Stage
        let ok: Bool
        let count: Int
        var errors: [String] = []
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var report = FontHealth.Report()
    @Published private(set) var current: Stage?
    @Published private(set) var results: [StageResult] = []

    static var folder: URL { Catalog.dataDir.appendingPathComponent("Santé des polices", isDirectory: true) }
    static var journal: FontJournal { FontJournal(file: folder.appendingPathComponent("journal.log")) }
    var plan: FontRepairPlan { FontRepairPlan(report: report) }

    /// Diagnostic en lecture seule.
    func diagnose() async {
        guard phase != .scanning, phase != .repairing else { return }
        phase = .scanning
        report = await Self.check()
        phase = .report
    }

    nonisolated static func check() async -> FontHealth.Report {
        await Task.detached(priority: .userInitiated) {
            let lsof = FontRepairer.launch("/usr/sbin/lsof", FontHealth.lsofArguments).1
            var report = FontHealthChecker(home: FileManager.default.homeDirectoryForCurrentUser).run(lsof: lsof)
            // Après une réparation, seul un processus neuf voit ce que macOS résout vraiment.
            if let fresh = resolveInNewProcess() { report.resolutions = fresh }
            return report
        }.value
    }

    nonisolated static func resolveInNewProcess() -> [FontHealth.Resolution]? {
        guard let tool = Bundle.main.executableURL?.path else { return nil }
        let (status, output) = FontRepairer.launch(tool, [FontCLI.resolveFlag])
        let found = output.split(separator: "\n").compactMap { FontHealth.Resolution(line: String($0)) }
        return status == 0 && found.count == FontHealth.verifiedNames.count ? found : nil
    }

    /// À n'appeler qu'après confirmation. `orphans` : désactivations choisies ; `restartMail` : consentement donné.
    func repair(release: [String], orphans: Set<String>, restartMail: Bool) async {
        guard phase == .report || phase == .done else { return }
        phase = .repairing; results = []; current = .unregister
        log("Réparation : \(release.count) fichiers à désactiver, \(orphans.count) désactivations orphelines")
        for p in release { log("à désactiver : \(p)") }
        for p in orphans.sorted() { log("entrée à retirer : \(p)") }
        let backup = Self.folder.appendingPathComponent("Sauvegardes", isDirectory: true)
        let released = await Task.detached(priority: .userInitiated) { () -> [String] in
            var done: [String] = []
            var repairer = FontRepairer(backupFolder: backup)
            repairer.unregister = { url in
                let outcome = FontRelease.unregister(url)
                if case .failed = outcome {} else { done.append(url.path) }
                return outcome
            }
            _ = repairer.repair(unregistering: release, removing: orphans,
                                progress: { step in DispatchQueue.main.sync { self.current = Stage(rawValue: step.rawValue) } },
                                done: { r in DispatchQueue.main.sync { self.add(StageResult(stage: Stage(rawValue: r.step.rawValue)!, ok: r.ok, count: r.count, errors: r.errors)) } })
            return done
        }.value

        if restartMail {
            current = .mail
            add(await MailApp.restart())
        }

        current = .catalog
        do {
            try Catalog.shared.disable(paths: released)
            let missing = try await Catalog.shared.reconcileFiles()
            add(StageResult(stage: .catalog, ok: true, count: missing))
        } catch { add(StageResult(stage: .catalog, ok: false, count: 0, errors: [error.localizedDescription])) }

        current = .verify
        report = await Self.check()
        let wrong = report.resolutions.filter { !$0.ok }
        add(StageResult(stage: .verify, ok: wrong.isEmpty, count: report.resolutions.count - wrong.count, errors: wrong.map { "\($0.name) → \($0.path)" }))
        current = nil; phase = .done
    }

    private func add(_ r: StageResult) {
        results.append(r)
        log("\(r.stage.rawValue) : \(r.ok ? "ok" : "échec") (\(r.count))" + (r.errors.isEmpty ? "" : " — " + r.errors.joined(separator: " ; ")))
    }

    private func log(_ line: String) {
        do { try Self.journal.add(line) } catch { NSLog("mFONTS, journal : %@", error.localizedDescription) }
    }
}

/// Fermer puis rouvrir Mail, sans AppleScript ni prise de focus.
@MainActor
enum MailApp {
    static let id = "com.apple.mail"
    static var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

    static func restart() async -> FontCare.StageResult {
        let apps = running
        guard !apps.isEmpty else { return .init(stage: .mail, ok: true, count: 0) }
        apps.forEach { _ = $0.terminate() }
        for _ in 0..<40 where !apps.allSatisfy(\.isTerminated) { try? await Task.sleep(nanoseconds: 500_000_000) }
        // Mail peut refuser de quitter (brouillon ouvert) : on ne force jamais.
        guard apps.allSatisfy(\.isTerminated) else { return .init(stage: .mail, ok: false, count: 0, errors: [L.t("health.mail.open")]) }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return .init(stage: .mail, ok: false, count: 0, errors: [id]) }
        let config = NSWorkspace.OpenConfiguration(); config.activates = false
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config) } catch {
            return .init(stage: .mail, ok: false, count: 0, errors: [error.localizedDescription])
        }
        return .init(stage: .mail, ok: true, count: 1)
    }
}

/// Appels sans interface, traités avant le lancement de l'appli.
enum FontCLI {
    static let resolveFlag = "--font-resolve"
    static let checkFlag = "--font-check"

    static func run(_ arguments: [String]) -> Bool {
        if arguments.contains(resolveFlag) {
            for r in FontHealth.resolve() { print(r.line) }
            return true
        }
        if arguments.contains(checkFlag) {
            // Diagnostic en lecture seule, affiché sur la sortie standard.
            let lsof = FontRepairer.launch("/usr/sbin/lsof", FontHealth.lsofArguments).1
            let r = FontHealthChecker(home: FileManager.default.homeDirectoryForCurrentUser).run(lsof: lsof)
            print("polices \(r.scanned) · doublons \(r.conflicts.count) (critiques \(r.conflicts.filter(\.critical).count)) · disparues \(r.missing.count) · désactivations orphelines \(r.orphans.count) · processus touchés \(r.affected.count)")
            for c in r.conflicts { print("doublon\t\(c.font.postScript)\t\(c.place.rawValue)\t\(c.font.path)") }
            for m in r.missing { print("disparue\t\(m.reason.rawValue)\t\(m.path)") }
            for m in r.orphans { print("orpheline\t\(m.reason.rawValue)\t\(m.path)") }
            for a in r.affected { print("processus\t\(a.command) \(a.pid)\t\(a.gonePaths.joined(separator: ", "))") }
            for x in r.resolutions { print("résolution\t\(x.ok ? "ok" : "KO")\t\(x.line)") }
            return true
        }
        return false
    }
}
