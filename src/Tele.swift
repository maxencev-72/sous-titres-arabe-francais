// Lien avec l'appli « SousTitres FR » de la Freebox :
//  - balise UDP diffusée sur le réseau (port 5007) pour que la télé trouve le Mac ;
//  - son de la télé reçu en TCP (port 5006), PCM 16 bits 16 kHz mono ;
//  - sous-titres renvoyés à la télé en UDP (port 5005), en JSON.
import Foundation
import Network
import IOKit.pwr_mgt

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
                c.receiveMessage { d, _, _, _ in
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

    func accepter(_ c: NWConnection) {
        connexion?.cancel()
        connexion = c; reste = Data()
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
            case .ready:
                IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn), "Sous-titres pour la télé" as CFString, &self.veille)
                self.surConnexion?()
            case .failed, .cancelled:
                if c === self.connexion { self.fin() }
            default: break
            }
        }
        c.start(queue: file)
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
        file.async { self.versTele?.send(content: d, completion: .idempotent) }
    }

    func envoyerDirect(stable: String, hypothese: String) {
        let j: [String: Any] = ["direct": true, "ar": stable, "arh": hypothese]
        guard let d = try? JSONSerialization.data(withJSONObject: j) else { return }
        file.async { self.versTele?.send(content: d, completion: .idempotent) }
    }

    func arreter() {
        if let v = versTele {   // prévenir la télé, envoi immédiat avant de quitter
            let j = try? JSONSerialization.data(withJSONObject: ["fr": "SousTitres Télé arrêté sur le Mac", "ar": "", "info": true, "duree": 6] as [String: Any])
            let fin = DispatchSemaphore(value: 0)
            v.send(content: j, completion: .contentProcessed { _ in fin.signal() })
            _ = fin.wait(timeout: .now() + 0.5)
        }
        minuterieBalise?.cancel(); ecoute?.cancel(); ecouteSens?.cancel(); connexion?.cancel()
        if veille != 0 { IOPMAssertionRelease(veille); veille = 0 }
    }
}
