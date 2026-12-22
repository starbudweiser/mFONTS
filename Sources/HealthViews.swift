// mFONTS — écran « Santé des polices » (maquette maquettes/sante_polices.html, validée le 30/11/2026).
import SwiftUI
import AppKit

/// Texte au singulier, au pluriel ou, s'il existe, à zéro.
private func count(_ key: String, _ n: Int, _ more: CVarArg...) -> String {
    let special = key + (n == 1 ? ".1" : n == 0 ? ".0" : "")
    if special != key, L.tables["fr"]?[special] != nil { return more.isEmpty ? L.t(special) : String(format: L.t(special), locale: L.locale, arguments: more) }
    return String(format: L.t(key), locale: L.locale, arguments: [n] + more)
}

private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
private func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }
private func clock(_ date: Date?) -> String { date?.formatted(.dateTime.hour().minute().locale(L.locale)) ?? "" }

extension FontHealth.Report {
    /// Ce que la pastille de la barre latérale compte : les doublons anodins à retirer à la main n'y sont pas.
    var problems: Int { conflicts.filter { $0.critical || $0.place == .registered }.count + missing.count + orphans.count + affected.count }
    var needsRepair: Bool { !FontRepairPlan(report: self).release.isEmpty || !orphans.isEmpty || !affected.isEmpty || !resolutions.allSatisfy(\.ok) }
}

@MainActor
private func confirmTrash(_ paths: [String]) {
    let alert = NSAlert()
    alert.messageText = L.t("health.trash.title")
    alert.informativeText = paths.map(short).joined(separator: "\n")
    alert.addButton(withTitle: L.t("health.trash.ok")); alert.addButton(withTitle: L.t("btn.cancel"))
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    Task { await FontCare.shared.trash(paths) }
}

// MARK: éléments

private struct HealthButton: ButtonStyle {
    var primary = false, red = false, small = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: small ? 12 : 13, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(primary ? Theme.onAcc : red ? Theme.bad : Theme.text)
            .padding(.horizontal, small ? 10 : 12).frame(height: small ? 24 : 28)
            .background(primary ? Theme.acc : Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
            .opacity(enabled ? (c.isPressed ? 0.75 : 1) : 0.4)
    }
}

private struct Tag: View {
    let text: String
    var color: Color?
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(color ?? Theme.t2).padding(.horizontal, 9).frame(height: 20)
            .background(color?.opacity(0.16) ?? Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
    }
}

private struct Check: View {
    let on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 4).fill(on ? Theme.acc : .clear)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? Theme.acc : Theme.t2, lineWidth: 1))
            .overlay { if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAcc) } }
            .frame(width: 16, height: 16)
    }
}

private struct HRow<Trailing: View>: View {
    let title: String
    var detail = ""
    var tag = ""
    var color: Color?
    var check: Bool?
    var minHeight: CGFloat = 40
    var line = true
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 10) {
            if let check { Check(on: check) }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(Theme.t2).lineLimit(1).truncationMode(.middle).help(detail) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !tag.isEmpty { Tag(text: tag, color: color) }
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 4).frame(minHeight: minHeight)
        .overlay(alignment: .bottom) { if line { Rectangle().fill(Theme.line).frame(height: 1) } }
        .contentShape(Rectangle())
    }
}

extension HRow where Trailing == EmptyView {
    init(title: String, detail: String = "", tag: String = "", color: Color? = nil, check: Bool? = nil, minHeight: CGFloat = 40, line: Bool = true) {
        self.init(title: title, detail: detail, tag: tag, color: color, check: check, minHeight: minHeight, line: line) { EmptyView() }
    }
}

private struct Panel<Content: View>: View {
    let title: String, sub: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1)
                Spacer()
                Text(sub).font(.system(size: 12)).foregroundStyle(Theme.t2).lineLimit(1)
            }.padding(.horizontal, 14).frame(height: 34)
            Rectangle().fill(Theme.line).frame(height: 1)
            content()
        }
        .background(Theme.card).clipShape(RoundedRectangle(cornerRadius: Theme.r))
        .overlay(RoundedRectangle(cornerRadius: Theme.r).strokeBorder(Theme.line, lineWidth: 0.5))
    }
}

// MARK: barre latérale

struct HealthSidebarRow: View {
    @ObservedObject var cat = Catalog.shared
    @ObservedObject var care = FontCare.shared
    var body: some View {
        let on = cat.selection == .health
        let problems = care.scannedAt == nil ? 0 : care.report.problems
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            Button { cat.selection = .health } label: {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Image(systemName: "cross.case").font(.system(size: 15)).frame(width: 20)
                Text(L.t("health.title")).lineLimit(1)
                Spacer(minLength: 0)
                if problems > 0 {
                    Text(problems.formatted()).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(on ? Theme.selText : Theme.warn).padding(.horizontal, 7).frame(height: 18)
                        .background(on ? Theme.selText.opacity(0.18) : Theme.warn.opacity(0.18), in: RoundedRectangle(cornerRadius: Theme.r))
                }
            }
            .padding(.horizontal, 9).frame(height: 34)
            .foregroundStyle(on ? Theme.selText : Color.primary)
            .background(on ? Theme.selFill : Color.clear, in: RoundedRectangle(cornerRadius: Theme.r))
            .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .padding(.top, 8)
        }.padding(.horizontal, 10).padding(.bottom, 10)
    }
}

// MARK: écran

struct HealthView: View {
    @ObservedObject var care = FontCare.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L.t("health.title")).font(.system(size: 16, weight: .bold)).lineLimit(1)
                Spacer()
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.t2).lineLimit(1)
                Button { NotificationCenter.default.post(name: .toggleFinder, object: nil) } label: {
                    Image(systemName: "globe").font(.system(size: 14)).frame(width: 28, height: 28).foregroundStyle(Theme.t2)
                }.buttonStyle(.plain).help(L.t("tb.find"))
                Button(L.t("health.scan")) { Task { await care.diagnose() } }.buttonStyle(HealthButton())
                    .disabled(care.phase == .scanning || care.phase == .repairing)
            }.padding(.horizontal, 14).frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch care.phase {
                    case .idle, .scanning: note
                    case .report: reportBody
                    case .repairing: steps(title: L.t("health.run.title"), sub: L.t("health.run.sub"), numbered: true)
                    case .done: steps(title: L.t("health.res.title"), sub: summary, numbered: false); resolved
                    }
                }.padding([.horizontal, .bottom], 14).frame(maxWidth: .infinity, alignment: .leading)
            }
            if care.phase != .idle && care.phase != .scanning { bottom }
        }
        .foregroundStyle(Theme.text)
        .onAppear { if care.phase == .idle { Task { await care.diagnose() } } }
    }

    private var subtitle: String {
        switch care.phase {
        case .idle: return ""
        case .scanning: return L.t("health.scanning")
        case .report: return L.t("health.scanned", care.report.scanned, clock(care.scannedAt))
        case .repairing: return L.t("health.run.step", (care.current.flatMap { care.stages.firstIndex(of: $0) } ?? 0) + 1, care.stages.count)
        case .done: return L.t("health.res.at", clock(care.repairedAt))
        }
    }

    private var summary: String {
        let ok = care.results.filter(\.ok).count, ko = care.results.count - ok
        return ko == 0 ? L.t("health.res.ok", ok) : L.t("health.res.mixed", ok, ko)
    }

    private var note: some View { Text(L.t("health.note")).font(.system(size: 12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }

    private func stat(_ n: Int, _ key: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n.formatted()).font(.system(size: 22, weight: .bold)).monospacedDigit().foregroundStyle(color)
            Text(L.t(key)).font(.system(size: 12)).foregroundStyle(Theme.t2).lineLimit(2)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.r))
        .overlay(RoundedRectangle(cornerRadius: Theme.r).strokeBorder(Theme.line, lineWidth: 0.5))
    }

    @ViewBuilder private var reportBody: some View {
        let r = care.report
        note
        HStack(spacing: 12) {
            stat(r.conflicts.count, "health.stat.dups", r.conflicts.contains(where: \.critical) ? Theme.bad : Theme.text)
            stat(r.missing.count, "health.stat.missing", r.missing.isEmpty ? Theme.text : Theme.warn)
            stat(r.orphans.count, "health.stat.orphans", r.orphans.isEmpty ? Theme.text : Theme.warn)
            stat(r.affected.count, "health.stat.apps", r.affected.isEmpty ? Theme.text : Theme.warn)
        }
        if !r.conflicts.isEmpty { duplicates }
        if !r.missing.isEmpty {
            Panel(title: L.t("health.missing.title"), sub: L.t("health.missing.sub")) {
                ForEach(r.missing) { m in HRow(title: fileName(m.path), detail: short(m.path), tag: L.t("health.reason." + m.reason.rawValue), color: Theme.warn, line: m != r.missing.last) }
            }
        }
        if !r.orphans.isEmpty {
            Panel(title: L.t("health.orphans.title"), sub: L.t("health.orphans.sub")) {
                ForEach(r.orphans) { m in
                    let away = m.reason == .unmounted
                    Button { care.chosenOrphans.formSymmetricDifference([m.path]) } label: {
                    HRow(title: fileName(m.path), detail: short(m.path) + (away ? " · " + L.t("health.orphans.keep") : ""),
                         tag: L.t("health.reason." + m.reason.rawValue), color: away ? nil : Theme.warn,
                         check: care.chosenOrphans.contains(m.path), line: m != r.orphans.last)
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(care.chosenOrphans.contains(m.path) ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        if !r.affected.isEmpty {
            Panel(title: L.t("health.apps.title"), sub: L.t("health.apps.sub")) {
                ForEach(r.affected) { a in
                    HRow(title: a.command, detail: a.gonePaths.count == 1 ? L.t("health.apps.row.1", String(a.pid)) : L.t("health.apps.row", String(a.pid), a.gonePaths.count),
                         tag: L.t("health.apps.sub"), color: Theme.warn, line: a != r.affected.last)
                }
            }
        }
        resolved
    }

    private struct DuplicateGroup: Identifiable {
        var id: String { family + place.rawValue }
        let family: String, place: FontHealth.Place, critical: Bool
        var paths: [String]
    }

    private var duplicates: some View {
        var groups: [DuplicateGroup] = []
        for c in care.report.conflicts {
            if let i = groups.firstIndex(where: { $0.family == c.font.family && $0.place == c.place }) {
                if !groups[i].paths.contains(c.font.path) { groups[i].paths.append(c.font.path) }
            } else { groups.append(DuplicateGroup(family: c.font.family, place: c.place, critical: c.critical, paths: [c.font.path])) }
        }
        let files = Set(care.report.conflicts.map(\.font.path)).count
        let sub = groups.contains(where: \.critical) ? L.t("health.dups.first") : count("health.dups.count", groups.count, files)
        return Panel(title: L.t("health.dups.title"), sub: sub) {
            ForEach(groups) { g in
                let off = g.place == .registered
                let tag = L.t(g.critical ? (off ? "health.tag.criticalOff" : "health.tag.critical") : (off ? "health.tag.off" : "health.tag.manual"))
                HRow(title: g.family, detail: count("health.files", g.paths.count) + " · " + short(g.paths.first { $0.contains("-Regular.") } ?? g.paths.sorted()[0]) + (g.paths.count > 1 ? "…" : ""),
                     tag: tag, color: g.critical ? Theme.bad : nil, line: g.id != groups.last?.id) {
                    Button(L.t("health.show")) { NSWorkspace.shared.activateFileViewerSelecting(g.paths.map { URL(fileURLWithPath: $0) }) }
                        .buttonStyle(HealthButton(small: true))
                    if g.place == .userFolder { Button(L.t("health.trash")) { confirmTrash(g.paths) }.buttonStyle(HealthButton(small: true)) }
                }
            }
        }
    }

    private var resolved: some View {
        let all = care.report.resolutions
        let bad = all.filter { !$0.ok }.count
        return Panel(title: L.t("health.used.title"), sub: bad == 0 ? L.t("health.used.ok") : bad == 1 ? L.t("health.used.bad.1", all.count) : L.t("health.used.bad", bad, all.count)) {
            ForEach(all, id: \.name) { x in
                HRow(title: x.name, detail: short(x.path), tag: L.t(x.ok ? "health.used.system" : "health.used.replaced"), color: x.ok ? Theme.good : Theme.bad, line: x != all.last)
            }
        }
    }

    private func detail(_ stage: FontCare.Stage, _ result: FontCare.StageResult?) -> String {
        guard let result else {
            switch stage {
            case .cache: return "atsutil databases -removeUser"
            case .daemon: return L.t("health.wait.daemon")
            case .mail: return L.t("health.wait.mail")
            case .verify: return FontHealth.verifiedNames.joined(separator: ", ")
            default: return ""
            }
        }
        if !result.ok {
            guard stage == .verify else { return result.errors.joined(separator: " · ") }
            let home = FileManager.default.homeDirectoryForCurrentUser
            return care.report.resolutions.filter { !$0.ok }.map {
                L.t(FontHealth.place(of: $0.path, home: home) == .userFolder ? "health.verify.trash" : "health.verify.other", $0.name, short($0.path))
            }.joined(separator: " · ")
        }
        switch stage {
        case .unregister, .preferences, .catalog: return count("health.done." + stage.rawValue, result.count)
        case .cache: return L.t("health.done.cache")
        case .daemon: return ""
        case .mail: return count("health.done.mail", result.count == 0 ? 0 : 2)
        case .verify: return L.t("health.used.ok")
        }
    }

    private func steps(title: String, sub: String, numbered: Bool) -> some View {
        Panel(title: title, sub: sub) {
            ForEach(Array(care.stages.enumerated()), id: \.element) { i, stage in
                let result = care.results.first { $0.stage == stage }
                let running = care.current == stage && result == nil
                let state = result.map { $0.ok ? "done" : "failed" } ?? (running ? "running" : "pending")
                let color: Color? = result.map { $0.ok ? Theme.good : Theme.bad } ?? (running ? Theme.acc : nil)
                HRow(title: (numbered ? "\(i + 1). " : "") + L.t("health.step." + stage.rawValue), detail: detail(stage, result),
                     tag: L.t("health.state." + state), color: color, line: i < care.stages.count - 1)
            }
        }
    }

    @ViewBuilder private var bottom: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10) {
                switch care.phase {
                case .report: reportBar
                case .repairing: text(L.t("health.run.note"))
                case .done:
                    text(L.t("health.res.note"))
                    Button(L.t("health.log")) { NSWorkspace.shared.open(FontCare.journal.file) }.buttonStyle(HealthButton())
                    let own = care.report.conflicts.filter { $0.critical && $0.place == .userFolder }.map(\.font.path)
                    if !own.isEmpty { Button(L.t("health.trash.dup")) { confirmTrash(Array(Set(own)).sorted()) }.buttonStyle(HealthButton(primary: true)) }
                default: EmptyView()
                }
            }.padding(.horizontal, 14).frame(minHeight: 47)
        }
    }

    private func text(_ s: String) -> some View {
        Text(s).font(.system(size: 12)).foregroundStyle(Theme.t2).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var reportBar: some View {
        let r = care.report
        if r.needsRepair {
            let release = care.plan.release.count, orphans = care.chosenOrphans.count
            text([release > 0 ? count("health.sum.release", release) : nil, orphans > 0 ? count("health.sum.orphans", orphans) : nil, L.t("health.sum.cache")]
                .compactMap { $0 }.joined(separator: " · "))
            Button(L.t("health.repair")) { care.confirming = true }.buttonStyle(HealthButton(primary: true))
        } else {
            text(L.t("health.sum.nothing") + (r.conflicts.contains { $0.place == .sharedFolder } ? " " + L.t("health.sum.shared") : ""))
            Button(L.t("health.cache")) { care.confirming = true }.buttonStyle(HealthButton())
        }
    }
}

// MARK: dialogues (confirmation de la réparation, activation bloquée)

struct HealthOverlay: View {
    @ObservedObject var cat = Catalog.shared
    @ObservedObject var care = FontCare.shared
    @State private var restartMail = false

    var body: some View {
        if let blocked = cat.blocked { veil { protection(blocked) } }
        else if care.confirming { veil { confirmation }.onAppear { restartMail = false } }
    }

    private func veil<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        ZStack {
            Color.black.opacity(0.5).contentShape(Rectangle()).onTapGesture {}
            VStack(spacing: 14) { content() }
                .padding(24).frame(width: 500).foregroundStyle(Theme.text)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card).shadow(color: .black.opacity(0.22), radius: 8, y: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line, lineWidth: 0.5))
        }
    }

    private func paragraph(_ s: String, size: CGFloat = 13, color: Color = Theme.text) -> some View {
        Text(s).font(.system(size: size)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var confirmation: some View {
        let release = care.plan.release.count, orphans = care.chosenOrphans.count
        let steps = [release > 0 ? count("health.confirm.release", release) : nil, orphans > 0 ? count("health.confirm.orphans", orphans) : nil,
                     L.t("health.confirm.cache"), L.t("health.confirm.daemon"), L.t("health.confirm.catalog")].compactMap { $0 }
        let mail = !MailApp.running.isEmpty || care.plan.mailAffected
        Text(L.t("health.confirm.title")).font(.system(size: 15, weight: .bold))
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.element) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 6) { Text("\(i + 1).").monospacedDigit(); paragraph(s) }
            }
        }.font(.system(size: 13))
        if mail {
            Button { restartMail.toggle() } label: { HStack(spacing: 9) { Check(on: restartMail); paragraph(L.t("health.confirm.mail")) }.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(restartMail ? [.isButton, .isSelected] : .isButton)
        }
        paragraph(L.t("health.confirm.note"), size: 12, color: Theme.t2)
        HStack(spacing: 10) {
            Button(L.t("btn.cancel")) { care.confirming = false }.buttonStyle(HealthButton()).keyboardShortcut(.cancelAction)
            Button(L.t("health.repair").replacingOccurrences(of: "…", with: "")) {
                let release = care.plan.release, orphans = care.chosenOrphans, restart = mail && restartMail
                cat.selection = .health
                Task { await care.repair(release: release, orphans: orphans, restartMail: restart) }
            }.buttonStyle(HealthButton(primary: true))
        }
    }

    @ViewBuilder private func protection(_ b: Catalog.Blocked) -> some View {
        Text(L.t("health.block.title")).font(.system(size: 15, weight: .bold))
        paragraph(L.t("health.block.text"))
        let rows = VStack(spacing: 0) {
            ForEach(b.fonts) { f in HRow(title: f.full, detail: short(f.path), tag: L.t("health.tag.critical"), color: Theme.bad, minHeight: 38, line: f.id != b.fonts.last?.id) }
        }
        Group { if b.fonts.count > 5 { ScrollView { rows }.frame(height: 210) } else { rows } }
            .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
        if b.others > 0 { paragraph(count("health.block.others", b.others), size: 12, color: Theme.t2) }
        HStack(spacing: 10) {
            Button(L.t("health.block.force")) {
                cat.blocked = nil
                cat.setActive(b.fonts.compactMap { f in cat.fonts.first { $0.id == f.id } }, on: true, session: b.session, allowCritical: true)
            }.buttonStyle(HealthButton(red: true))
            Button(L.t("health.block.keep")) { cat.blocked = nil }.buttonStyle(HealthButton(primary: true)).keyboardShortcut(.defaultAction)
        }
    }
}
