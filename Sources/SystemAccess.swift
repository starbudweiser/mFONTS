// Autorisation de contrôler le Mac (API d'accessibilité), commune aux applis Swift du toolkit.
//
// FICHIER COMMUN : la source est /Volumes/OWC 6To/TAF/DEV/_TOOLS/shared/SystemAccess.swift, recopiée dans chaque appli
// par sync_shared.sh. Ne pas le modifier dans une appli. Contrôle : SystemAccess.problems() (essais des applis).
//
// Depuis macOS 27.3, les applis ordinaires ne sont plus dans « Accessibilité », réservé aux applis d'assistance, mais dans
// « Ignorer les protections du système et des apps » :
// - macOS n'affiche plus de demande : l'appel inscrit seulement l'appli sous « + » (« Demande récente »), l'utilisateur
//   l'ajoute lui-même. Un petit panneau garde donc la marche à suivre à l'écran, à côté de Réglages Système ;
// - il peut n'accorder que certaines apps. `AXIsProcessTrusted` répond alors vrai, sans qu'aucun évènement n'arrive :
//   une appli qui écoute le clavier ou la souris exige `isFull` ; une appli qui n'en lit que quelques-unes demande
//   `allows(_:)` et `ask(.apps(…))`.
//   Le droit « com.apple.developer.assistive-technology », qui rétablit la demande de macOS, est réservé aux applis d'assistance.
// Avant 27.3, rien ne change : demande de macOS, volet « Accessibilité ».
//
// Utilisation : SystemAccess.setUp(lang: { L.lang }, why: [fr, en, es, it]) au démarrage ; SystemAccess.isFull pour l'état ;
// ask() au démarrage sans autorisation ; request() sur un clic.
// Essais : MTK_ACCESS=none | partial | full | old simule un état (old : avant 27.3) sans rien demander à macOS ni ouvrir
// Réglages Système ; le panneau reste alors derrière les autres fenêtres. MTK_ACCESS_SHOW=1 le montre dès le démarrage.
import AppKit
import ApplicationServices
import SwiftUI

enum SystemAccess {
    enum State { case none, partial, full }
    /// Ce que l'appli demande : tout le Mac, ou seulement certaines apps (nom affiché, identifiant).
    enum Scope { case all, apps([(name: String, id: String)]) }

    // MARK: Réglé par l'appli au démarrage

    static let codes = ["fr", "en", "es", "it"]
    nonisolated(unsafe) static var name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
    nonisolated(unsafe) static var lang: () -> String = { "en" }
    /// À quoi sert l'accès, en une phrase : [fr, en, es, it], ou [texte déjà traduit].
    nonisolated(unsafe) static var why: [String] = []
    /// Police de l'appli (taille du texte et police très lisible comprises).
    @MainActor static var font: @MainActor (CGFloat, Font.Weight) -> Font = { .system(size: $0, weight: $1) }
    /// Agrandissement déjà compris dans `font` : le panneau s'élargit d'autant.
    @MainActor static var textScale: @MainActor () -> CGFloat = { 1 }

    /// Vrai pour une appli qui marche sans l'autorisation, et en profite même limitée à quelques apps (mHAZE).
    nonisolated(unsafe) static var isOptional = false

    @MainActor static func setUp(lang: @escaping () -> String, why: [String], font: (@MainActor (CGFloat, Font.Weight) -> Font)? = nil, textScale: (@MainActor () -> CGFloat)? = nil) {
        self.lang = lang; self.why = why
        if let font { self.font = font }
        if let textScale { self.textScale = textScale }
        if simulated != nil, ProcessInfo.processInfo.environment["MTK_ACCESS_SHOW"] != nil { DispatchQueue.main.async { request() } }
    }

    // MARK: État

    fileprivate static let simulated = ProcessInfo.processInfo.environment["MTK_ACCESS"]

    /// Nouveau volet : l'utilisateur ajoute l'appli lui-même (macOS 27.3 et plus).
    static var byHand: Bool {
        if simulated == "old" { return false }
        if #available(macOS 27.3, *) { return true }
        return false
    }
    static var state: State {
        switch simulated {
        case "full": return .full
        case "partial": return .partial
        case .some: return .none
        case nil: break
        }
        guard AXIsProcessTrusted() else { return .none }
        if #available(macOS 27.3, *) {
            return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications] as CFDictionary) ? .full : .partial
        }
        return .full
    }
    static var isFull: Bool { state == .full }

    /// Accès à ces apps, donné une par une ou pour tout le Mac.
    static func allows(_ ids: [String]) -> Bool {
        if simulated != nil { return simulated == "full" }
        let ids = ids.filter { !$0.isEmpty }
        if #available(macOS 27.3, *), !ids.isEmpty {
            return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: ids as CFArray] as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    // MARK: Demande

    /// Volet de l'autorisation. L'ancienne adresse reste celle des versions d'avant 27.3.
    static var pane: URL {
        URL(string: byHand ? "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
                           : "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    }

    /// Au démarrage ou quand une action échoue faute d'accès : demande de macOS ; depuis 27.3, marche à suivre, sans ouvrir
    /// Réglages Système.
    @MainActor static func ask(_ scope: Scope = .all) {
        if byHand { SystemAccessGuide.shared.show(scope) } else { prompt(scope) }
    }
    /// Sur un clic. Depuis 27.3 : inscrit l'appli sous « + », ouvre le volet et montre la marche à suivre.
    /// Avant : demande de macOS, suivie du volet si `opensPane` (ce que l'appli faisait déjà).
    @MainActor static func request(_ scope: Scope = .all, opensPane: Bool = false) {
        prompt(scope)
        if byHand { SystemAccessGuide.shared.show(scope) }
        if byHand || opensPane { openPane() }
    }

    fileprivate static func prompt(_ scope: Scope) {
        guard simulated == nil else { return }
        var options: [CFString: Any] = ["AXTrustedCheckOptionPrompt" as CFString: true]
        if #available(macOS 27.3, *) {
            switch scope {
            case .all: options[kAXTrustedCheckOptionTargetBundleIdentifier] = kAXTrustedCheckTargetAllApplications
            case .apps(let apps): options[kAXTrustedCheckOptionTargetBundleIdentifier] = apps.map(\.id) as CFArray
            }
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    @MainActor fileprivate static func openPane() { if simulated == nil { NSWorkspace.shared.open(pane) } }

    // MARK: Textes

    /// Libellés de macOS, lus dans la langue du Mac (celle de Réglages Système, pas celle de l'appli). Repli : ceux de macOS 27.3.
    static let labels: [String: [String]] = [   // clé du volet : [fr, en, es, it]
        "ACCESSIBILITY_ADD_MENU_RECENTLY_REQUESTED": ["Demande récente", "Recently Requested", "Solicitudes recientes", "Richieste recenti"],
        "ACCESSIBILITY_ADD_BYPASS": ["Ignorer les protections système", "Override System Protections", "Anular protecciones del sistema", "Ignora protezioni di sistema"],
        "ACCESSIBILITY_BYPASS_ALLOW": ["Permettre d'ignorer les protections du système et des apps", "Allow System & App Protection Override", "Permitir anular las protecciones del sistema y las apps", "Consenti di ignorare le protezioni di sistema e app"],
        "ACCESSIBILITY_ADD_CHOOSE_APPS": ["Choisir des apps", "Choose Apps", "Seleccionar apps", "Scegli app"],
    ]
    private static let paneFile = "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable"
    private static let paneTexts: [String: [String: String]] = {      // langue : libellés utiles
        guard byHand, let d = FileManager.default.contents(atPath: paneFile),
              let all = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { return [:] }
        return all.compactMapValues { table in
            let own = (table as? [String: Any])?.filter { labels[$0.key] != nil }.compactMapValues { $0 as? String }
            return own?.isEmpty == false ? own : nil
        }
    }()
    static func label(_ key: String, languages: [String] = Locale.preferredLanguages) -> String {
        // « en » en tête : c'est la langue rendue quand aucune ne convient.
        if let code = Bundle.preferredLocalizations(from: ["en"] + paneTexts.keys.filter { $0 != "en" }.sorted(), forPreferences: languages).first,
           let own = paneTexts[code]?[key] { return own.replacingOccurrences(of: "’", with: "'") }
        return labels[key]![codes.firstIndex(of: String((languages.first ?? "en").prefix(2))) ?? 1]
    }

    private static let texts: [String: [String]] = [
        "title": ["%@ a besoin de votre autorisation", "%@ needs your permission", "%@ necesita un permiso", "%@ ha bisogno di un permesso"],
        "title.optional": ["%@ demande une autorisation facultative", "%@ asks for an optional permission", "%@ pide un permiso opcional", "%@ chiede un permesso facoltativo"],
        "all": ["macOS demande pour cela un contrôle total du Mac, avec des avertissements en rouge.", "For this, macOS asks for full control of the Mac, with red warnings.", "Para ello, macOS pide el control total del Mac, con advertencias en rojo.", "Per questo macOS chiede il controllo completo del Mac, con avvisi in rosso."],
        "apps": ["Un accès limité à %@ suffit.", "Access limited to %@ is enough.", "Basta un acceso limitado a %@.", "Basta un accesso limitato a %@."],
        "partial": ["macOS n'a donné à %@ qu'un accès à certaines apps, ce qui ne suffit pas. Retirez-le de la liste, puis recommencez.", "macOS gave %@ access to some apps only, which is not enough. Remove it from the list, then start again.", "macOS solo ha dado a %@ acceso a algunas apps, y no basta. Hay que quitarlo de la lista y volver a empezar.", "macOS ha dato a %@ accesso solo ad alcune app, e non basta. Occorre toglierlo dall'elenco e ricominciare."],
        "step.add": ["Cliquez sur +, puis sur %1$@ sous « %2$@ ».", "Click +, then %1$@ under “%2$@”.", "Hacer clic en + y luego en %1$@, en «%2$@».", "Fare clic su +, poi su %1$@ in «%2$@»."],
        "step.choose": ["Choisissez « %@ ».", "Choose “%@”.", "Elegir «%@».", "Scegliere «%@»."],
        "step.accept": ["Validez chaque avertissement rouge, puis cliquez sur « %@ ».", "Accept each red warning, then click “%@”.", "Aceptar cada advertencia roja y hacer clic en «%@».", "Accettare ogni avviso rosso, poi fare clic su «%@»."],
        "step.apps": ["Ajoutez %@.", "Add %@.", "Añadir %@.", "Aggiungere %@."],
        "step.password": ["Entrez votre mot de passe si macOS le demande.", "Enter your password if macOS asks for it.", "Introducir la contraseña si macOS la pide.", "Inserire la password se macOS la chiede."],
        "open": ["Ouvrir Réglages Système", "Open System Settings", "Abrir Ajustes del Sistema", "Apri Impostazioni di Sistema"],
        "done": ["Autorisation accordée", "Permission granted", "Permiso concedido", "Permesso concesso"],
        "done.text": ["%@ est prêt.", "%@ is ready.", "%@ está listo.", "%@ è pronto."],
    ]
    /// « Pages, Word et Excel », dans la langue de l'appli.
    static func list(_ names: [String]) -> String {
        let f = ListFormatter(); f.locale = Locale(identifier: codes[index])
        return f.string(from: names) ?? names.joined(separator: ", ")
    }
    static func text(_ key: String, _ args: CVarArg...) -> String {
        String(format: texts[key]![index], arguments: args)
    }
    private static var index: Int { codes.firstIndex(of: lang()) ?? 1 }
    static var purpose: String { why.count == 1 ? why[0] : why.indices.contains(index) ? why[index] : "" }

    static func steps(_ scope: Scope = .all) -> [String] {
        let add = text("step.add", name, label("ACCESSIBILITY_ADD_MENU_RECENTLY_REQUESTED"))
        switch scope {
        case .all: return [add, text("step.choose", label("ACCESSIBILITY_ADD_BYPASS")), text("step.accept", label("ACCESSIBILITY_BYPASS_ALLOW")), text("step.password")]
        case .apps(let apps): return [add, text("step.choose", label("ACCESSIBILITY_ADD_CHOOSE_APPS")), text("step.apps", list(apps.map(\.name))), text("step.password")]
        }
    }

    /// Défauts relevés par les essais : texte manquant, ou libellé que ce Mac n'affiche plus (volet renommé par Apple).
    static func problems() -> [String] {
        var out = texts.filter { $0.value.count != codes.count || $0.value.contains("") }.map { "texte \($0.key)" }
        if ![1, codes.count].contains(why.count) || why.contains("") { out.append("why") }
        guard !paneTexts.isEmpty else { return out.sorted() }
        for (key, row) in labels { for (code, ours) in zip(codes, row) where label(key, languages: [code]) != ours { out.append("\(key) \(code)") } }
        return out.sorted()
    }
}

// MARK: - Panneau

/// Marche à suivre, au-dessus des autres fenêtres et sans prendre le focus : elle reste lisible à côté de Réglages Système.
/// Se ferme seule une fois l'accès donné.
@MainActor
final class SystemAccessGuide: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = SystemAccessGuide()
    @Published fileprivate(set) var scope = SystemAccess.Scope.all
    @Published fileprivate(set) var state = SystemAccess.State.none
    private var panel: NSPanel?
    private var watch: Timer?
    var isShown: Bool { panel?.isVisible == true }

    func show(_ scope: SystemAccess.Scope) {
        self.scope = scope; refresh()
        guard state != .full else { return }
        let p = panel ?? make()
        panel = p
        fit(p)
        if !p.isVisible, let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            p.setFrameTopLeftPoint(NSPoint(x: area.maxX - p.frame.width - 20, y: area.maxY - 20))
        }
        if SystemAccess.simulated == nil { p.orderFrontRegardless() } else { p.level = .normal; p.orderBack(nil) }
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { SystemAccessGuide.shared.tick() } }
    }
    func close() { panel?.close() }
    func windowWillClose(_ n: Notification) { watch?.invalidate(); watch = nil }

    private func refresh() {
        let now: SystemAccess.State = switch scope {
        case .all: SystemAccess.isOptional && SystemAccess.state == .partial ? .full : SystemAccess.state
        case .apps(let apps): SystemAccess.allows(apps.map(\.id)) ? .full : .none      // un accès partiel est ici l'accès voulu
        }
        if now != state { state = now }
    }
    private func tick() {
        let before = state
        refresh()
        guard state != before else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { if let p = self.panel { self.fit(p) } } }
        guard state == .full else { return }
        watch?.invalidate(); watch = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { SystemAccessGuide.shared.close() } }
    }
    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = SystemAccess.name; p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true; p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isReleasedWhenClosed = false; p.hidesOnDeactivate = false; p.becomesKeyOnlyIfNeeded = true
        p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true; p.backgroundColor = SystemAccessGuideView.surface
        let content = NSHostingView(rootView: SystemAccessGuideView(guide: self))
        content.safeAreaRegions = []        // la marge du haut est dans la vue : sinon la barre de titre s'ajoute en bas
        p.contentView = content
        p.delegate = self
        return p
    }
    /// Hauteur du contenu ; le coin supérieur gauche ne bouge pas.
    private func fit(_ p: NSPanel) {
        guard let v = p.contentView else { return }
        let top = p.frame.maxY, size = v.fittingSize
        p.setContentSize(size)
        p.setFrameOrigin(NSPoint(x: p.frame.minX, y: top - p.frame.height))
    }
}

struct SystemAccessGuideView: View {
    @ObservedObject var guide: SystemAccessGuide
    @State private var hovering = false

    // Couleurs de Socle, écrites ici : certaines applis n'embarquent pas Socle.swift.
    private static func dynamic(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
    }
    static let surface = dynamic(0x1C1C1F, 0xF7F1E3)
    private static let strong = Color(nsColor: dynamic(0xF3EAD8, 0x1C180E)), body = Color(nsColor: dynamic(0xE4DCCB, 0x2B2619))
    private static let muted = Color(nsColor: dynamic(0xA29C90, 0x5C533D)), green = Color(nsColor: dynamic(0x30D158, 0x276038))
    private static let fill = Color(nsColor: dynamic(0x0369A1, 0x0369A1)), fillHover = Color(nsColor: dynamic(0x0B78B5, 0x025985))

    var body: some View {
        let ui = SystemAccess.font, scale = SystemAccess.textScale()
        VStack(alignment: .leading, spacing: 14) {
            if guide.state == .full { done(ui) } else { ask(ui, scale) }
        }
        .padding(EdgeInsets(top: 34, leading: 22, bottom: 20, trailing: 22))
        .frame(width: 400 * max(1, scale), alignment: .leading)
        .font(ui(13, .regular)).foregroundStyle(Self.body)
        .background(Color(nsColor: Self.surface))
    }

    private var icon: some View { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44).accessibilityHidden(true) }

    @ViewBuilder private func done(_ ui: @escaping @MainActor (CGFloat, Font.Weight) -> Font) -> some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text("✓ " + SystemAccess.text("done")).font(ui(15, .bold)).foregroundStyle(Self.green)
                Text(SystemAccess.text("done.text", SystemAccess.name)).foregroundStyle(Self.muted)
            }
        }
    }

    @ViewBuilder private func ask(_ ui: @escaping @MainActor (CGFloat, Font.Weight) -> Font, _ scale: CGFloat) -> some View {
        HStack(spacing: 12) {
            icon
            Text(SystemAccess.text(SystemAccess.isOptional ? "title.optional" : "title", SystemAccess.name)).font(ui(15, .bold)).foregroundStyle(Self.strong).fixedSize(horizontal: false, vertical: true)
        }
        Text(explanation).foregroundStyle(Self.muted).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(SystemAccess.steps(guide.scope).enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("\(i + 1)").font(ui(13, .bold)).foregroundStyle(Self.strong).frame(width: 12 * max(1, scale), alignment: .trailing)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Button { SystemAccess.prompt(guide.scope); SystemAccess.openPane() } label: {
            Text(SystemAccess.text("open")).font(ui(13, .semibold)).foregroundStyle(.white).padding(.vertical, 7).frame(maxWidth: .infinity)
                .background(hovering ? Self.fillHover : Self.fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }.padding(.top, 2)
    }

    private var explanation: String {
        if guide.state == .partial { return SystemAccess.text("partial", SystemAccess.name) }
        let second = switch guide.scope {
        case .all: SystemAccess.text("all")
        case .apps(let apps): SystemAccess.text("apps", SystemAccess.list(apps.map(\.name)))
        }
        return [SystemAccess.purpose, second].filter { !$0.isEmpty }.joined(separator: " ")
    }
}
