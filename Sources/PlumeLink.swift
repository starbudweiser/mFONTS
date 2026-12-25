// mFONTS — réception de mPLUME (tablette Android) par le Wi-Fi local ou le Bluetooth.
// Jumelage une fois par code à 4 chiffres affiché ici, puis échanges chiffrés (AES-GCM).
// Protocole : mPLUME/dev/docs/liaison-mac.md. Les fichiers reçus vont dans Application Support/mFONTS/mPLUME.
import AppKit
import CoreBluetooth
import CryptoKit
import Foundation
import Network
import Security
import SwiftUI

@MainActor
final class PlumeLink: ObservableObject {
    static let shared = PlumeLink()
    nonisolated static let port: NWEndpoint.Port = 47931
    nonisolated static let service = CBUUID(string: "6d504c55-4d45-4c49-4e4b-000000000001")
    nonisolated static let rxUUID = CBUUID(string: "6d504c55-4d45-4c49-4e4b-000000000002")
    nonisolated static let txUUID = CBUUID(string: "6d504c55-4d45-4c49-4e4b-000000000003")

    /// Tablette jumelée ; sa clé est dans le Trousseau (service « mFONTS mPLUME », compte = identifiant de l'appli / de la tablette).
    struct Device: Codable { var name: String; var paired: Date }

    /// Code à recopier sur la tablette, pendant un jumelage.
    @Published var code: String?
    @Published var pairingWith: String?
    /// Tablette qui a tapé le bon code et attend l'accord de la personne devant le Mac.
    @Published private(set) var approval: String?
    private var decide: ((Bool) -> Void)?
    private var decideToken = 0
    private var pairingBusy = false
    @Published private(set) var devices: [String: Device] = [:]
    @Published private(set) var received: [URL] = []
    @Published private(set) var wifi = false
    @Published private(set) var bluetooth = false
    @Published private(set) var lastReceived: Date?
    /// Appelé sur le fil principal pour chaque .mplume reçu, déjà écrit en entier (écriture atomique).
    var onReceive: ((URL) -> Void)?

    /// Dans le dossier de données de l'édition lancée : la version de dev ne touche pas aux envois de la version installée.
    let folder = Catalog.dataDir.appendingPathComponent("mPLUME", isDirectory: true)
    private var devicesFile: URL { folder.appendingPathComponent("appareils.json") }
    private var listener: NWListener?
    private var ble: PlumeBLE?

    var macName: String { Host.current().localizedName ?? "Mac" }

    /// `bluetooth: false` : Wi-Fi seul ; `wifi: false` : Bluetooth seul (essais).
    private var started = false

    func start(bluetooth useBLE: Bool = true, wifi useWifi: Bool = true) {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: devicesFile), let list = try? JSONDecoder().decode([String: Device].self, from: d) { devices = list }
        reloadReceived()
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if useWifi, let l = try? NWListener(using: parameters, on: Self.port) {
            l.service = NWListener.Service(type: "_mplume._tcp")
            l.stateUpdateHandler = { state in
                let ready: Bool = { if case .ready = state { return true } else { return false } }()
                Task { @MainActor in PlumeLink.shared.wifi = ready }
            }
            l.newConnectionHandler = { connection in PlumeTCP.serve(connection) }
            l.start(queue: .global())
            listener = l
        }
        if useBLE { ble = PlumeBLE() }
    }

    func stop() {
        started = false
        listener?.cancel(); listener = nil
        ble?.stop(); ble = nil
        wifi = false; bluetooth = false
    }

    func setBluetooth(_ on: Bool) { bluetooth = on }

    func forget(_ id: String) { devices[id] = nil; saveDevices(); PlumeKeychain.remove(id) }

    func key(for id: String) -> SymmetricKey? { devices[id] == nil ? nil : PlumeKeychain.read(id).map { SymmetricKey(data: $0) } }

    /// Un seul jumelage à la fois : un second appareil est refusé tant que le premier n'a pas fini.
    func beginPairing() -> Bool {
        if pairingBusy { return false }
        pairingBusy = true; return true
    }

    func endPairing() {
        pairingBusy = false; code = nil; pairingWith = nil; approval = nil
        let d = decide; decide = nil; d?(false)
    }

    /// Le code juste a été tapé sur la tablette : la personne devant le Mac accepte ou refuse. Sans réponse en 2 min, c'est non.
    func askApproval(_ device: String, _ completion: @escaping (Bool) -> Void) {
        approval = device; decide = completion; decideToken += 1
        let token = decideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            if let self, self.decideToken == token, self.decide != nil { self.answer(false) }
        }
    }

    func answer(_ accept: Bool) {
        let d = decide; decide = nil; approval = nil; d?(accept)
    }

    func paired(id: String, name: String, key: SymmetricKey) -> Bool {
        guard PlumeKeychain.write(id, key.withUnsafeBytes { Data($0) }) else { return false }
        devices[id] = Device(name: name, paired: Date())
        saveDevices(); return true
    }

    private func saveDevices() {
        guard let d = try? JSONEncoder().encode(devices) else { return }
        FileManager.default.createFile(atPath: devicesFile.path, contents: d, attributes: [.posixPermissions: 0o600])
    }

    /// Range un fichier reçu : nom de la police + date, jamais d'écrasement.
    func store(_ data: Data, name: String) -> URL? {
        let clean = String(name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? " " : $0 }.prefix(60)).trimmingCharacters(in: .whitespaces)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH'h'mm ss"
        let stamp = f.string(from: Date())
        let url = folder.appendingPathComponent("\(clean.isEmpty ? "mPLUME" : clean) \(stamp).mplume")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        reloadReceived(); lastReceived = Date()
        onReceive?(url)
        return url
    }

    func reloadReceived() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        received = urls.filter { $0.pathExtension == "mplume" }.sorted {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
            ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
    }
}

// MARK: - Trousseau

enum PlumeKeychain {
    private static let service = "mFONTS mPLUME"
    /// Compte = appli + tablette : mFONTS dev et mFONTS publié ont chacun leurs clés (le Trousseau ne laisse pas l'un remplacer celles de l'autre).
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "\(Bundle.main.bundleIdentifier ?? "mfonts")/\(id)"]
    }
    static func write(_ id: String, _ key: Data) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        var q = query(id)
        q[kSecValueData as String] = key
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        if status != errSecSuccess { NSLog("mPLUME : clé non enregistrée dans le Trousseau (%d)", status) }
        return status == errSecSuccess
    }
    static func read(_ id: String) -> Data? {
        var q = query(id)
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

// MARK: - Conversation (commune au Wi-Fi et au Bluetooth)

/// Une conversation avec une tablette : reçoit des trames, en renvoie par `reply`. Les erreurs ferment sans rien révéler.
final class PlumeConversation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "mplume.conversation")
    private let reply: (Data) -> Void
    private let close: () -> Void
    private enum State { case start, pairing, awaitConfirm, awaitApproval, awaitHeader, awaitPayload(String, Int), done }
    /// Taille maximale de la prochaine trame : petite tant que l'appareil n'est pas authentifié.
    private let lock = NSLock()
    private var _limit = 64 * 1024
    var limit: Int { lock.lock(); defer { lock.unlock() }; return _limit }
    private func setLimit(_ v: Int) { lock.lock(); _limit = v; lock.unlock() }
    private var ownsPairing = false
    private var state = State.start
    private var id = "", device = "", commit = ""
    private var priv: P256.KeyAgreement.PrivateKey?
    private var nonceM = Data()
    private var key: SymmetricKey?

    private let store: (Data, String) -> URL?

    init(reply: @escaping (Data) -> Void, close: @escaping () -> Void,
         store: @escaping (Data, String) -> URL? = { d, n in DispatchQueue.main.sync { PlumeLink.shared.store(d, name: n) } }) {
        self.reply = reply; self.close = close; self.store = store
    }

    /// Essai seulement : conversation déjà authentifiée, en attente de l'en-tête d'envoi.
    init(testKey: SymmetricKey, reply: @escaping (Data) -> Void, store: @escaping (Data, String) -> URL?) {
        self.reply = reply; self.close = {}; self.store = store; self.key = testKey; self.state = .awaitHeader
    }

    /// Traitement synchrone : la limite de la trame suivante dépend de la précédente (l'en-tête « send » l'élève à 40 Mo).
    /// Appelé depuis la file réseau ou Bluetooth, jamais depuis la file principale : les main.sync internes ne bloquent pas.
    func handle(_ frame: Data) { queue.sync { self.process(frame) } }

    /// Découpe les trames « longueur sur 4 octets + contenu » et les traite dans l'ordre.
    /// Renvoie false si une trame dépasse la limite du moment : la connexion doit être coupée.
    func drain(_ buffer: inout Data) -> Bool {
        while buffer.count >= 4 {
            let n = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= limit else { buffer = Data(); return false }
            guard buffer.count >= 4 + n else { break }
            let frame = Data(buffer.dropFirst(4).prefix(n))
            buffer = Data(buffer.dropFirst(4 + n))
            handle(frame)
        }
        return true
    }

    private func json(_ d: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
    private func send(_ o: [String: Any]) { if let d = try? JSONSerialization.data(withJSONObject: o) { reply(d) } }
    private func sendSealed(_ o: [String: Any]) {
        guard let key, let d = try? JSONSerialization.data(withJSONObject: o), let s = try? AES.GCM.seal(d, using: key).combined else { return }
        reply(s)
    }
    private func openSealed(_ d: Data) -> Data? {
        guard let key, let box = try? AES.GCM.SealedBox(combined: d) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
    private func fail() {
        state = .done
        if ownsPairing { ownsPairing = false; DispatchQueue.main.async { PlumeLink.shared.endPairing() } }
        close()
    }

    /// Fin de connexion côté transport : libère un jumelage resté en cours.
    func closed() { queue.async { if self.ownsPairing { self.ownsPairing = false; DispatchQueue.main.async { PlumeLink.shared.endPairing() } } } }
    private static func safe(_ s: String) -> Bool { !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }

    private func process(_ frame: Data) {
        switch state {
        case .start:
            guard let m = json(frame), let op = m["op"] as? String, let id = m["id"] as? String, Self.safe(id) else { return fail() }
            self.id = id
            if op == "pair1", let commit = m["commit"] as? String, commit.count == 64 {
                guard DispatchQueue.main.sync(execute: { PlumeLink.shared.beginPairing() }) else {
                    send(["op": "error", "reason": "busy"]); state = .done; return close()
                }
                ownsPairing = true
                self.commit = commit; device = String((m["device"] as? String ?? "Android").prefix(40))
                let p = P256.KeyAgreement.PrivateKey(); priv = p
                nonceM = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
                state = .pairing
                let name = DispatchQueue.main.sync { PlumeLink.shared.macName }
                send(["op": "pair2", "pub": p.publicKey.derRepresentation.base64EncodedString(), "nonce": nonceM.base64EncodedString(), "name": name])
            } else if op == "hello" {
                key = DispatchQueue.main.sync { PlumeLink.shared.key(for: id) }
                guard key != nil else { send(["op": "error", "reason": "unpaired"]); return fail() }
                state = .awaitHeader
            } else { fail() }
        case .pairing:
            guard let m = json(frame), m["op"] as? String == "pair3", let pubB = (m["pub"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let nT = (m["nonce"] as? String).flatMap({ Data(base64Encoded: $0) }), nT.count == 16, let priv,
                  SHA256.hash(data: pubB + nT).map({ String(format: "%02x", $0) }).joined() == commit,
                  let pubT = try? P256.KeyAgreement.PublicKey(derRepresentation: pubB),
                  let secret = try? priv.sharedSecretFromKeyAgreement(with: pubT) else { return fail() }
            key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: nT + nonceM, sharedInfo: Data("mPLUME v1".utf8), outputByteCount: 32)
            let h = Array(SHA256.hash(data: pubB + priv.publicKey.derRepresentation + nT + nonceM))
            let n = (UInt32(h[0]) << 24 | UInt32(h[1]) << 16 | UInt32(h[2]) << 8 | UInt32(h[3])) % 10000
            let code = String(format: "%04d", n), device = self.device
            DispatchQueue.main.async { PlumeLink.shared.code = code; PlumeLink.shared.pairingWith = device }
            state = .awaitConfirm
            send(["op": "pair4"])
        case .awaitConfirm:
            guard let clear = openSealed(frame), json(clear)?["op"] as? String == "pair5", let key else { return fail() }
            // Le bon code a été tapé sur la tablette ; rien n'est enregistré sans l'accord donné sur le Mac.
            state = .awaitApproval
            let id = self.id, device = self.device
            DispatchQueue.main.async {
                PlumeLink.shared.askApproval(device) { accept in
                    self.queue.async {
                        guard case .awaitApproval = self.state else { return }
                        let ok = accept && DispatchQueue.main.sync { PlumeLink.shared.paired(id: id, name: device, key: key) }
                        if ok { self.sendSealed(["op": "ok", "name": DispatchQueue.main.sync { PlumeLink.shared.macName }]) }
                        else { self.sendSealed(["op": "error", "reason": "refused"]) }
                        self.fail()
                    }
                }
            }
        case .awaitApproval:
            fail()
        case .awaitHeader:
            guard let clear = openSealed(frame), let m = json(clear), m["op"] as? String == "send",
                  let size = m["size"] as? Int, size > 0, size < 200_000_000 else { return fail() }
            state = .awaitPayload(String((m["name"] as? String ?? "mPLUME").prefix(60)), size)
            setLimit(40_000_000)
        case .awaitPayload(let name, let size):
            guard let packed = openSealed(frame), let data = try? (packed as NSData).decompressed(using: .zlib) as Data,
                  data.count == size, json(data)?["format"] as? String == "mplume" else {
                sendSealed(["op": "error", "reason": "fichier illisible"]); return fail()
            }
            let url = store(data, name)
            if let url { sendSealed(["op": "ok", "file": url.lastPathComponent]) } else { sendSealed(["op": "error", "reason": "écriture impossible"]) }
            state = .done
        case .done:
            break
        }
    }
}

// MARK: - Wi-Fi (TCP, trames longueur + contenu)

enum PlumeTCP {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var open = 0

    static func serve(_ connection: NWConnection) {
        lock.lock(); let allowed = open < 4; if allowed { open += 1 }; lock.unlock()
        guard allowed else { connection.cancel(); return }
        var released = false
        let release = { lock.lock(); if !released { released = true; open -= 1 }; lock.unlock() }
        let conversation = PlumeConversation(reply: { data in
            var frame = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
            frame.append(data)
            connection.send(content: frame, completion: .contentProcessed { _ in })
        }, close: {
            // Fermeture après les réponses déjà en file (la tablette doit lire « non jumelée »).
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        })
        connection.stateUpdateHandler = { state in
            switch state { case .cancelled, .failed: release(); conversation.closed(); default: break }
        }
        connection.start(queue: .global())
        // Un jumelage laisse le temps de taper le code ; au-delà, la connexion est coupée.
        DispatchQueue.global().asyncAfter(deadline: .now() + 300) { connection.cancel() }
        receive(connection, Data(), conversation)
    }

    private static func receive(_ c: NWConnection, _ buffer: Data, _ conv: PlumeConversation) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, done, error in
            var all = buffer
            if let chunk { all.append(chunk) }
            guard conv.drain(&all) else { c.cancel(); return }
            if done || error != nil { return }
            receive(c, all, conv)
        }
    }
}

// MARK: - Bluetooth basse consommation (le Mac est périphérique)

final class PlumeBLE: NSObject, CBPeripheralManagerDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "mplume.ble")
    private var manager: CBPeripheralManager!
    private var tx: CBMutableCharacteristic?
    private var central: CBCentral?
    private var buffer = Data()
    private var outgoing = Data()
    private var conversation: PlumeConversation?

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: queue)
    }

    func stop() { queue.async { self.manager.stopAdvertising(); self.manager.removeAllServices() } }

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        let on = p.state == .poweredOn
        DispatchQueue.main.async { PlumeLink.shared.setBluetooth(on) }
        guard on else { return }
        let rx = CBMutableCharacteristic(type: PlumeLink.rxUUID, properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
        let tx = CBMutableCharacteristic(type: PlumeLink.txUUID, properties: [.notify], value: nil, permissions: [.readable])
        self.tx = tx
        let service = CBMutableService(type: PlumeLink.service, primary: true)
        service.characteristics = [rx, tx]
        p.removeAllServices(); p.add(service)
        p.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [PlumeLink.service], CBAdvertisementDataLocalNameKey: "mFONTS"])
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        // Une tablette à la fois : une nouvelle conversation repart de zéro.
        conversation?.closed()
        self.central = central; buffer = Data(); outgoing = Data()
        conversation = PlumeConversation(reply: { [weak self] data in
            self?.queue.async {
                guard let self else { return }
                self.outgoing.append(withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) })
                self.outgoing.append(data)
                self.pump()
            }
        }, close: { [weak self] in self?.queue.async { self?.conversation = nil } })
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        if central.identifier == self.central?.identifier { conversation?.closed(); conversation = nil; self.central = nil; buffer = Data(); outgoing = Data() }
    }

    func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests where r.characteristic.uuid == PlumeLink.rxUUID {
            if let v = r.value { buffer.append(v) }
        }
        if let first = requests.first { p.respond(to: first, withResult: .success) }
        guard let conversation else { buffer = Data(); return }
        if !conversation.drain(&buffer) { conversation.closed(); self.conversation = nil }
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) { pump() }

    private func pump() {
        guard let tx, let central else { return }
        let step = max(20, central.maximumUpdateValueLength)
        while !outgoing.isEmpty {
            let part = outgoing.prefix(step)
            guard manager.updateValue(Data(part), for: tx, onSubscribedCentrals: [central]) else { return }
            outgoing = Data(outgoing.dropFirst(part.count))
        }
    }
}

// MARK: - Interface (étape « Importer » de l'atelier)

struct PlumeLinkCard: View {
    @ObservedObject var link = PlumeLink.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L.t("plume.title")).font(.system(size: 13, weight: .semibold))
            let on = [link.wifi ? L.t("plume.wifi") : nil, link.bluetooth ? L.t("plume.ble") : nil].compactMap { $0 }
            Text(L.t("plume.listen", on.isEmpty ? L.t("plume.none") : on.joined(separator: " · "))).font(.system(size: 12)).foregroundStyle(.secondary)
            if let device = link.approval {
                Text(L.t("plume.ask", device)).font(.system(size: 12, weight: .semibold))
                HStack(spacing: 8) {
                    Button(L.t("plume.refuse")) { link.answer(false) }
                    Button(L.t("plume.accept")) { link.answer(true) }.keyboardShortcut(.defaultAction)
                }
            } else if let code = link.code {
                Text(L.t("plume.code", link.pairingWith ?? "mPLUME")).font(.system(size: 12))
                Text(code.map(String.init).joined(separator: " ")).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
            } else if link.devices.isEmpty {
                Text(L.t("plume.unpaired")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(link.devices.keys.sorted(), id: \.self) { id in
                    HStack {
                        Text(L.t("plume.paired", link.devices[id]?.name ?? "")).font(.system(size: 12))
                        Spacer()
                        Button(L.t("plume.forget")) { link.forget(id) }.buttonStyle(.link).font(.system(size: 12))
                    }
                }
            }
            if let last = link.received.first {
                Button { NSWorkspace.shared.activateFileViewerSelecting([last]) } label: {
                    Text(L.t("plume.last", last.deletingPathExtension().lastPathComponent)).font(.system(size: 12))
                }.buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
