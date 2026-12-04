// Lien avec l'appli « SousTitres FR » de la Freebox :
//  - balise UDP diffusée sur le réseau (port 5007) pour que la télé trouve le Mac ;
//  - son de la télé reçu en TCP (port 5006), PCM 16 bits 16 kHz mono ;
//  - sous-titres renvoyés à la télé en UDP (port 5005), en JSON.
// Appairage (4/12) : un jeton secret partagé (jeton-appairage.txt, mis dans l'appli télé par tele/construire.sh).
//  - TCP 5006 : poignée de main mutuelle AVANT tout son (HMAC-SHA256 des nonces et des deux adresses IP vues de
//    chaque côté, ce qui empêche aussi de relayer la poignée de main) ; une connexion n'en remplace une autre
//    qu'une fois authentifiée.
//  - UDP 5005 / 5008 : chaque message porte « \n » + numéro + « \n » + HMAC, calculé avec une clé propre à la séance
//    (dérivée du jeton et des deux nonces de la poignée de main) et le sens du message (m2t / t2m) ; le numéro doit
//    toujours augmenter : un message intercepté puis renvoyé, ou venu d'une séance précédente, est ignoré (4/12).
//    La source doit en plus être l'appareil appairé.
import Foundation
import Network
import IOKit.pwr_mgt
import CryptoKit

enum Appairage {
    static let chemin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("SousTitresSyrie/jeton-appairage.txt")
    // lu (ou créé) au démarrage ; tele/construire.sh met le même jeton dans l'appli télé
    static let cle: SymmetricKey = {
        var j = (try? String(contentsOf: chemin, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if j.count < 32 {
            var o = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, o.count, &o)
            j = o.map { String(format: "%02x", $0) }.joined()
            FileManager.default.createFile(atPath: chemin.path, contents: Data((j + "\n").utf8), attributes: [.posixPermissions: 0o600])
        }
        return SymmetricKey(data: Data(j.utf8))
    }()
    static func code(_ d: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: d, using: cle)) }
    static func valide(_ c: Data, _ d: Data) -> Bool { HMAC<SHA256>.isValidAuthenticationCode(c, authenticating: d, using: cle) }
    static func hasard(_ n: Int) -> Data { var o = [UInt8](repeating: 0, count: n); _ = SecRandomCopyBytes(kSecRandomDefault, n, &o); return Data(o) }
    // adresse IPv4 lisible, identique des deux côtés (« 192.168.1.20 », par exemple)
    static func ip(_ h: NWEndpoint.Host?) -> String {
        guard let h else { return "?" }
        var t = "\(h)"
        if let i = t.firstIndex(of: "%") { t = String(t[..<i]) }
        if t.hasPrefix("::ffff:") { t = String(t.dropFirst(7)) }
        return t
    }
    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func octets(_ h: String) -> Data? {
        guard h.count % 2 == 0 else { return nil }
        var c = Data(); var k = h.startIndex
        while k < h.endIndex { let f = h.index(k, offsetBy: 2); guard let b = UInt8(h[k..<f], radix: 16) else { return nil }; c.append(b); k = f }
        return c
    }
    // clé de la séance : HMAC(jeton, "seance" + nonce Mac + nonce télé)
    static func cleSeance(_ nM: Data, _ nT: Data) -> SymmetricKey { SymmetricKey(data: code(Data("seance".utf8) + nM + nT)) }
}

final class LienTele {
    nonisolated(unsafe) static var position = 3.0   // hauteur des sous-titres sur la télé, en % depuis le bas (réglages à chaud)
    let journal: Journal
    let file = DispatchQueue(label: "tele")
    var ecoute: NWListener?
    var connexion: NWConnection?
    var versTele: NWConnection?
    var adresseTele: NWEndpoint.Host?
    var reste = Data()
    var minuterieBalise: DispatchSourceTimer?
    var veille: IOPMAssertionID = 0
    var surAudio: (([Float]) -> Void)?
    var surConnexion: (() -> Void)?
    var surDeconnexion: (() -> Void)?
    var surSens: ((String) -> Void)?
    var ecouteSens: NWListener?
    // séance en cours (tout est lu et modifié sur la file « tele »)
    var seance: SymmetricKey?
    var compteurEnvoi: UInt64 = 0
    var dernierRecu: UInt64 = 0

    // message UDP signé : contenu + « \n » + numéro + « \n » + HMAC(clé de séance, "m2t\n" + numéro + "\n" + contenu)
    func signer(_ d: Data) -> Data? {
        guard let k = seance else { return nil }
        compteurEnvoi += 1
        let n = Data(String(compteurEnvoi).utf8), sep = Data("\n".utf8)
        let c = Data(HMAC<SHA256>.authenticationCode(for: Data("m2t\n".utf8) + n + sep + d, using: k))
        return d + sep + n + sep + Data(Appairage.hex(c).utf8)
    }
    // message de la télé : signature de la séance (sens t2m) et numéro plus grand que le dernier reçu
    func verifier(_ d0: Data) -> Data? {
        let d = Data(d0)
        guard let k = seance, let i = d.lastIndex(of: 0x0A), let j = d[..<i].lastIndex(of: 0x0A) else { return nil }
        let corps = d[..<j], nTxt = String(decoding: d[(j + 1)..<i], as: UTF8.self)
        guard let n = UInt64(nTxt), n > dernierRecu, let c = Appairage.octets(String(decoding: d[(i + 1)...], as: UTF8.self)), c.count == 32,
              HMAC<SHA256>.isValidAuthenticationCode(c, authenticating: Data("t2m\n".utf8) + Data(nTxt.utf8) + Data("\n".utf8) + Data(corps), using: k)
        else { return nil }
        dernierRecu = n
        return Data(corps)
    }

    init(journal: Journal) { self.journal = journal }

    func demarrer() {
        do {
            let l = try NWListener(using: .tcp, on: 5006)
            l.newConnectionHandler = { [weak self] c in self?.accepter(c) }
            l.stateUpdateHandler = { [weak self] e in
                if case .failed(let err) = e { self?.journal.log("Écoute 5006 en échec : \(err)") }
            }
            l.start(queue: file)
            ecoute = l
        } catch { journal.log("Impossible d'écouter le port 5006 : \(error)") }
        // la télé annonce le sens voulu (« SENS ar-fr » / « SENS fr-ar ») en UDP 5008
        if let u = try? NWListener(using: .udp, on: 5008) {
            u.newConnectionHandler = { [weak self] c in
                c.start(queue: self?.file ?? .main)
                c.receiveMessage { d0, _, _, _ in
                    // seulement la télé appairée et connectée, message signé
                    var source: NWEndpoint.Host?; if case .hostPort(let h, _) = c.endpoint { source = h }
                    let d = d0.flatMap { self?.verifier($0) }
                    guard d != nil, let a = self?.adresseTele, Appairage.ip(source) == Appairage.ip(a) else { c.cancel(); return }
                    if let d, let t = String(data: d, encoding: .utf8), t.hasPrefix("LAT ") { self?.journal.log("latence capture télé \(t.dropFirst(4)) ms") }
                    if let d, let t = String(data: d, encoding: .utf8), t.hasPrefix("SENS ") {
                        self?.surSens?(String(t.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    c.cancel()
                }
            }
            u.start(queue: file); ecouteSens = u
        }
        // balise toutes les 2 s
        let t = DispatchSource.makeTimerSource(queue: file)
        t.schedule(deadline: .now(), repeating: 2)
        t.setEventHandler { [weak self] in self?.balise() }
        t.resume(); minuterieBalise = t
    }

    func balise() {
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return }
        defer { close(fd) }
        var oui: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &oui, socklen_t(MemoryLayout<Int32>.size))
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(5007).bigEndian
        a.sin_addr.s_addr = INADDR_BROADCAST
        let m = Array("SOUSTITRES 5006".utf8)
        _ = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, m, m.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    // lit exactement n octets (poignée de main), avec un délai maximal
    func lireExact(_ c: NWConnection, _ n: Int, _ fini: @escaping (Data?) -> Void) {
        c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, err in fini(err == nil && d?.count == n ? d : nil) }
    }

    // Poignée de main (aucun son accepté avant) :
    //  Mac → télé : « ST1 » + nonce Mac (16 octets)
    //  télé → Mac : HMAC(jeton, "tele" + nonce Mac + IP télé + IP Mac) (32) + nonce télé (16)
    //  Mac → télé : HMAC(jeton, "mac" + nonce télé + IP télé + IP Mac) (32)
    func accepter(_ c: NWConnection) {
        var hote: NWEndpoint.Host?; if case .hostPort(let h, _) = c.endpoint { hote = h }
        let nM = Appairage.hasard(16)
        var fini = false
        file.asyncAfter(deadline: .now() + 4) { [weak self] in
            if !fini { fini = true; c.cancel(); self?.journal.log("Appairage : pas de réponse de \(Appairage.ip(hote)), connexion refusée") }
        }
        c.start(queue: file)
        c.send(content: Data("ST1".utf8) + nM, completion: .contentProcessed { _ in })
        lireExact(c, 48) { [weak self] d in
            guard let self, !fini else { return }
            var local: NWEndpoint.Host?; if case .hostPort(let h, _)? = c.currentPath?.localEndpoint { local = h }
            let ipT = Appairage.ip(hote), ipM = Appairage.ip(local)
            guard let d else { fini = true; c.cancel(); return }
            let preuve = d.prefix(32), nT = d.suffix(16)
            guard Appairage.valide(Data(preuve), Data("tele".utf8) + nM + Data(ipT.utf8) + Data(ipM.utf8)) else {
                fini = true; c.cancel()
                self.journal.log("Appairage refusé pour \(ipT) (jeton différent : réinstaller l'appli télé avec tele/construire.sh) [vu : \(ipT) → \(ipM)]")
                return
            }
            fini = true
            c.send(content: Appairage.code(Data("mac".utf8) + Data(nT) + Data(ipT.utf8) + Data(ipM.utf8)), completion: .contentProcessed { _ in })
            self.journal.log("Appairage vérifié : \(ipT)")
            self.adopter(c, seance: Appairage.cleSeance(nM, Data(nT)))
        }
    }

    // connexion authentifiée : elle remplace la précédente
    func adopter(_ c: NWConnection, seance k: SymmetricKey) {
        connexion?.cancel()
        connexion = c; reste = Data()
        seance = k; compteurEnvoi = 0; dernierRecu = 0
        if case .hostPort(let h, _) = c.endpoint {
            adresseTele = h
            versTele?.cancel()
            let u = NWConnection(host: h, port: 5005, using: .udp)
            u.start(queue: file); versTele = u
            journal.log("Télé connectée : \(h)")
        }
        c.stateUpdateHandler = { [weak self, weak c] e in
            guard let self else { return }
            switch e {
            case .failed, .cancelled:
                if c === self.connexion { self.fin() }
            default: break
            }
        }
        if veille == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "Sous-titres pour la télé" as CFString, &veille)
        }
        surConnexion?()
        recevoir(c)
    }

    func fin() {
        connexion = nil
        if veille != 0 { IOPMAssertionRelease(veille); veille = 0 }
        journal.log("Télé déconnectée")
        surDeconnexion?()
    }

    func recevoir(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, finie, err in
            guard let self else { return }
            if let d, !d.isEmpty {
                self.reste.append(d)
                let n = self.reste.count / 2
                if n > 0 {
                    var s = [Float](repeating: 0, count: n)
                    self.reste.withUnsafeBytes { b in
                        for i in 0..<n { s[i] = Float(Int16(littleEndian: b.loadUnaligned(fromByteOffset: 2 * i, as: Int16.self))) / 32768 }
                    }
                    self.reste.removeFirst(2 * n)
                    self.surAudio?(s)
                    self.enregistrer(s)
                }
            }
            if finie || err != nil { c.cancel(); return }
            self.recevoir(c)
        }
    }

    // Pour les essais : si le fichier « enregistrer » existe, garde 3 min du son reçu (journaux/son-tele.wav, 16 kHz mono)
    var enreg: FileHandle?
    var enregOctets = 0
    func enregistrer(_ s: [Float]) {
        let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("SousTitresSyrie")
        if enreg == nil {
            guard enregOctets == 0, FileManager.default.fileExists(atPath: dossier.appendingPathComponent("enregistrer").path) else { return }
            let u = dossier.appendingPathComponent("journaux/son-tele.raw")
            FileManager.default.createFile(atPath: u.path, contents: nil)
            enreg = try? FileHandle(forWritingTo: u)
            journal.log("Enregistrement du son de la télé (essais) : journaux/son-tele.raw")
        }
        var d = Data(capacity: s.count * 2)
        for x in s { var v = Int16(max(-1, min(1, x)) * 32767).littleEndian; d.append(Data(bytes: &v, count: 2)) }
        enreg?.write(d); enregOctets += d.count
        if enregOctets >= 16000 * 2 * 180 { try? enreg?.close(); enreg = nil; journal.log("Enregistrement terminé (3 min)") }
    }

    func envoyer(fr: String, ar: String, info: Bool, duree: Double, ajout: Bool = false) {
        let j: [String: Any] = ["fr": fr, "ar": ar, "info": info, "duree": duree, "ajout": ajout, "position": LienTele.position]
        guard let d = try? JSONSerialization.data(withJSONObject: j) else { return }
        file.async { if let m = self.signer(d) { self.versTele?.send(content: m, completion: .idempotent) } }
    }

    func envoyerDirect(stable: String, hypothese: String) {
        let j: [String: Any] = ["direct": true, "ar": stable, "arh": hypothese]
        guard let d = try? JSONSerialization.data(withJSONObject: j) else { return }
        file.async { if let m = self.signer(d) { self.versTele?.send(content: m, completion: .idempotent) } }
    }

    func arreter() {
        if let v = versTele {   // prévenir la télé, envoi immédiat avant de quitter
            let j = try? JSONSerialization.data(withJSONObject: ["fr": "SousTitres Télé arrêté sur le Mac", "ar": "", "info": true, "duree": 6] as [String: Any])
            let fin = DispatchSemaphore(value: 0)
            let m = file.sync { j.flatMap { self.signer($0) } }
            v.send(content: m, completion: .contentProcessed { _ in fin.signal() })
            _ = fin.wait(timeout: .now() + 0.5)
        }
        minuterieBalise?.cancel(); ecoute?.cancel(); ecouteSens?.cancel(); connexion?.cancel()
        if veille != 0 { IOPMAssertionRelease(veille); veille = 0 }
    }
}
