// SousTitres — sous-titres français en direct pour des séries en arabe (dialecte syrien)
// Chaîne : audio du Mac (ScreenCaptureKit) → découpage aux pauses → whisper-server (local, Metal)
//          → traduction Apple hors ligne (arabe → français) → bandeau transparent au premier plan.

import Cocoa
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import Translation
import QuartzCore
import Carbon

// MARK: - Réglages (passés en arguments : open SousTitres.app --args --arabe --taille 60 …)

struct Reglages {
    var port = 8178
    var taille: CGFloat = 0          // 0 = automatique (≈ 5,5 % de la hauteur de l'écran)
    var arabe = false                // afficher aussi la ligne arabe
    var ecran = 0                    // index de l'écran
    var minSec = 2.5                 // durée minimale d'un morceau
    var maxSec = 6.0                 // durée maximale d'un morceau
    var pauseMs = 450                // silence qui déclenche la coupure
    var retardMax = 8.0              // au-delà, on saute le morceau (évite que le retard s'accumule)
    var threads = 6
    var serveurExterne = false       // ne pas lancer whisper-server soi-même
    // Whisper turbo affiné sur les dialectes arabes (syrien compris) ; l'ancien modèle sert de secours
    var modele = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/SousTitresSyrie/modeles/ggml-turbo-dialectal-q8_0.bin")
        ? "ggml-turbo-dialectal-q8_0.bin" : "ggml-large-v3-turbo-q8_0.bin"
    var direct = false               // ancien mode : sous-titres en direct, sans différer l'image
    var avance = 15.0                // mode différé : retard de l'image et du son (secondes)
    var maxDefini = false
    var gemma = false                // traduction par le modèle local Gemma au lieu d'Apple
    var tele = false                 // mode télé : son reçu de la Freebox, sous-titres renvoyés à la Freebox
    var partiels = true              // afficher la phrase pendant qu'elle est dite (mode direct / télé)
    var sansFrDirect = false         // --sans-fr-direct : pas de français pendant la phrase (seulement à la fin du morceau)
    var sansAya = false              // --sans-aya : traduction NLLB seule (rapide mais moins juste)
    var arabeDirect = false          // télé : ligne arabe écrite pendant qu'on parle (le français suit par morceaux)
    var sens = "ar-fr"               // ar-fr ou fr-ar (choisi au bouton de la télé ou dans le menu du Dock) ; auto = détection (lente)

    static func depuisArguments() -> Reglages {
        var r = Reglages()
        var a = Array(CommandLine.arguments.dropFirst())
        let a0 = a
        func suivant() -> String? { a.isEmpty ? nil : a.removeFirst() }
        while let x = suivant() {
            switch x {
            case "--arabe": r.arabe = true
            case "--taille": if let v = suivant().flatMap(Double.init) { r.taille = CGFloat(v) }
            case "--ecran": if let v = suivant().flatMap(Int.init) { r.ecran = v }
            case "--max": if let v = suivant().flatMap(Double.init) { r.maxSec = v; r.maxDefini = true }
            case "--direct": r.direct = true
            case "--avance": if let v = suivant().flatMap(Double.init) { r.avance = max(6, v) }
            case "--min": if let v = suivant().flatMap(Double.init) { r.minSec = v }
            case "--pause": if let v = suivant().flatMap(Int.init) { r.pauseMs = v }
            case "--port": if let v = suivant().flatMap(Int.init) { r.port = v }
            case "--threads": if let v = suivant().flatMap(Int.init) { r.threads = v }
            case "--modele": if let v = suivant() { r.modele = v }
            case "--serveur-externe": r.serveurExterne = true
            case "--gemma": r.gemma = true
            case "--tele": r.tele = true
            case "--sans-partiels": r.partiels = false
            case "--sens": if let v = suivant(), ["auto", "ar-fr", "fr-ar"].contains(v) { r.sens = v }
            case "--francais-arabe": r.sens = "fr-ar"
            case "--sans-aya": r.sansAya = true
            case "--sans-fr-direct": r.sansFrDirect = true
            default: break
            }
        }
        if Bundle.main.bundleIdentifier?.hasSuffix(".tele") == true { r.tele = true }
        if r.tele {
            r.direct = true
            // modèle choisi dans reglages-tele.txt : « turbo » (par défaut) ou « large » (entend mieux, mais sur le M1 Pro
            // il ne suit pas les passages très bavards : retard qui s'empile jusqu'à 8-9 s, mesuré le 3/12 sur Top Chef VIP)
            let large = NSHomeDirectory() + "/SousTitresSyrie/modeles/ggml-large-dialectal-q5_0.bin"
            if !a0.contains("--modele"), reglageFichier("modele") == "large", FileManager.default.fileExists(atPath: large) { r.modele = "ggml-large-dialectal-q5_0.bin" }
        }
        if r.direct {
            // en direct, mode « flux » (comme les sous-titres du direct à la télé) : petits morceaux de 1 à 3 s
            // coupés entre deux mots, chacun reconnu, traduit (NLLB, rapide) et affiché aussitôt, rien n'est jeté
            // morceaux courts (1,2-2,5 s) : ≈ 0,3 s de mieux par mot, mesuré sur 2×3 min de vrai son le 3/12
            if !r.maxDefini { r.maxSec = 2.5 }
            r.retardMax = 5
            if !a0.contains("--pause") { r.pauseMs = 200 }
            if !a0.contains("--min") { r.minSec = 1.2 }
            r.partiels = a0.contains("--partiels")
            r.arabeDirect = r.tele && !a0.contains("--sans-arabe-direct")
        }
        if !r.direct {
            if !r.maxDefini { r.maxSec = min(6, r.avance - 6) }   // morceaux plus longs = meilleure reconnaissance (6 s : Aya suit encore)
            r.retardMax = r.avance
        }
        r.maxSec = min(r.maxSec, 9)     // Whisper -ac 512 couvre ≈ 10 s
        return r
    }
}

let horloge0 = CACurrentMediaTime()                 // horloge hôte (la même que l'image, le son et le synchroniseur)
func maintenant() -> Double { CACurrentMediaTime() - horloge0 }

// MARK: - Journal

final class Journal {
    let csv: FileHandle?
    let texte: FileHandle?
    init(dossier: URL) {
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let nom = f.string(from: Date())
        let u = dossier.appendingPathComponent("mesures-\(nom).csv")
        let t = dossier.appendingPathComponent("journal-\(nom).txt")
        FileManager.default.createFile(atPath: u.path, contents: nil)
        FileManager.default.createFile(atPath: t.path, contents: nil)
        csv = try? FileHandle(forWritingTo: u)
        texte = try? FileHandle(forWritingTo: t)
        ligneCSV("debut_parole;coupe;whisper_fini;traduction_finie;affiche;duree_audio;statut;arabe;francais")
    }
    func ligneCSV(_ s: String) { csv?.write((s + "\n").data(using: .utf8)!) }
    func log(_ s: String) {
        let l = String(format: "[%8.2f] ", maintenant()) + s + "\n"
        texte?.write(l.data(using: .utf8)!)
        FileHandle.standardError.write(l.data(using: .utf8)!)
    }
}

// MARK: - Morceau audio

struct Morceau {
    var echantillons: [Float]
    var debutParole: Double   // instant (horloge0) où la parole a commencé
    var coupe: Double         // instant où le morceau a été coupé
    var generation = 0
}

// MARK: - Découpeur : regroupe l'audio en morceaux coupés aux pauses

final class Decoupeur {
    let sr = 16000.0
    let trame = 320                       // 20 ms
    var reste: [Float] = []
    var tampon: [Float] = []
    var dbTrames: [Float] = []
    var preRoll: [[Float]] = []           // 200 ms avant le début de la parole
    var histo: [Float] = []               // énergie des 10 dernières secondes
    var plancher: Float = -60
    var compteur = 0
    var silence = 0
    var voisees = 0
    var debut: Double = 0
    var r: Reglages                       // modifiable à chaud (fichier reglages-tele.txt)
    let sortie: (Morceau) -> Void
    var actif = true
    var generation = 0                    // change à chaque coupe : un partiel d'une phrase finie est ignoré
    var partiel: (([Float], Double, Int) -> Void)?
    var dureePartiel = 0.0

    init(reglages: Reglages, sortie: @escaping (Morceau) -> Void) { r = reglages; self.sortie = sortie }

    func pousser(_ s: [Float], tFin: Double? = nil) {
        let tArrivee = tFin ?? maintenant()
        reste.append(contentsOf: s)
        var i = 0
        while reste.count - i >= trame {
            let f = Array(reste[i..<(i + trame)])
            i += trame
            let tFin = tArrivee - Double(reste.count - i) / sr
            traiterTrame(f, tFin: tFin)
        }
        reste.removeFirst(i)
    }

    private func traiterTrame(_ f: [Float], tFin: Double) {
        var somme: Float = 0
        for x in f { somme += x * x }
        let db = 10 * log10(somme / Float(f.count) + 1e-10)
        histo.append(db); if histo.count > 500 { histo.removeFirst(histo.count - 500) }
        compteur += 1
        if compteur % 25 == 0 {
            let tri = histo.sorted()
            plancher = tri[Int(Double(tri.count) * 0.15)]
        }
        let seuil = max(plancher + 8, -55)
        let voix = db > seuil
        if !actif { return }

        if tampon.isEmpty {
            preRoll.append(f); if preRoll.count > 10 { preRoll.removeFirst() }
            if voix {
                tampon = preRoll.flatMap { $0 }
                dbTrames = Array(repeating: -90, count: preRoll.count - 1) + [db]
                debut = tFin - Double(tampon.count) / sr
                preRoll = []
                silence = 0; voisees = 1
            }
            return
        }
        tampon.append(contentsOf: f); dbTrames.append(db)
        if voix { silence = 0; voisees += 1 } else { silence += 1 }
        let duree = Double(tampon.count) / sr
        let trPause = r.pauseMs / 20
        if let p = partiel, duree >= 0.8, duree - dureePartiel >= 0.7, voisees >= 8 {
            dureePartiel = duree
            p(tampon, debut, generation)
        }

        if silence >= trPause && duree >= r.minSec {
            couper(a: tampon.count, tFin: tFin)
        } else if silence >= 50 {                      // 1 s de silence après un bout de parole court
            if voisees >= 10 { couper(a: tampon.count, tFin: tFin) } else { vider() }
        } else if duree >= r.maxSec {
            // coupe à l'endroit le plus calme de la deuxième moitié
            let n = dbTrames.count
            var meilleur = n - 1
            var minDb: Float = .infinity
            for k in (n / 2)..<n where dbTrames[k] < minDb { minDb = dbTrames[k]; meilleur = k }
            couper(a: (meilleur + 1) * trame, tFin: tFin)
        }
    }

    private func couper(a: Int, tFin: Double) {
        let n = min(a, tampon.count)
        let m = Morceau(echantillons: Array(tampon[0..<n]), debutParole: debut, coupe: tFin, generation: generation)
        let restant = Array(tampon[n...])
        let restantDb = Array(dbTrames[min(n / trame, dbTrames.count)...])
        generation += 1; dureePartiel = 0
        sortie(m)
        if restant.count >= trame * 5 {
            tampon = restant; dbTrames = restantDb
            debut = tFin - Double(restant.count) / sr
            silence = 0; voisees = restantDb.filter { $0 > max(plancher + 8, -55) }.count
        } else { vider() }
    }

    func vider() { tampon = []; dbTrames = []; silence = 0; voisees = 0; generation += 1; dureePartiel = 0 }
}

// MARK: - Capture de l'audio système (ScreenCaptureKit)

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
    var flux: SCStream?
    let file = DispatchQueue(label: "capture.audio")
    var convertisseur: AVAudioConverter?
    let formatSortie = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    let recevoir: ([Float]) -> Void
    var surErreur: ((Error) -> Void)?
    var formatVu = false
    let journal: Journal

    init(journal: Journal, recevoir: @escaping ([Float]) -> Void) { self.journal = journal; self.recevoir = recevoir }

    func demarrer(ecran: Int) async throws {
        let contenu = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = contenu.displays.first else { throw NSError(domain: "SousTitres", code: 1, userInfo: [NSLocalizedDescriptionKey: "Aucun écran trouvé"]) }
        let filtre = SCContentFilter(display: d, excludingApplications: [], exceptingWindows: [])
        let c = SCStreamConfiguration()
        c.capturesAudio = true
        c.excludesCurrentProcessAudio = true
        c.sampleRate = 16000
        c.channelCount = 1
        c.width = 16; c.height = 16
        c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let f = SCStream(filter: filtre, configuration: c, delegate: self)
        try f.addStreamOutput(self, type: .audio, sampleHandlerQueue: file)
        try await f.startCapture()
        flux = f
    }

    func arreter() { flux?.stopCapture(completionHandler: nil) }

    func stream(_ stream: SCStream, didStopWithError error: Error) { surErreur?(error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid, let fd = sb.formatDescription,
              let pAsbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) else { return }
        var asbd = pAsbd.pointee
        guard let fmt = AVAudioFormat(streamDescription: &asbd) else { return }
        let n = AVAudioFrameCount(sb.numSamples)
        guard n > 0, let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { return }
        pcm.frameLength = n
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: pcm.mutableAudioBufferList) == noErr else { return }
        if !formatVu { formatVu = true; journal.log("Format audio capté : \(fmt.sampleRate) Hz, \(fmt.channelCount) canal(aux), \(fmt.commonFormat.rawValue)") }

        if fmt.sampleRate == 16000, fmt.channelCount == 1, fmt.commonFormat == .pcmFormatFloat32, let p = pcm.floatChannelData {
            recevoir(Array(UnsafeBufferPointer(start: p[0], count: Int(n))))
            return
        }
        if convertisseur == nil || convertisseur!.inputFormat != fmt {
            convertisseur = AVAudioConverter(from: fmt, to: formatSortie)
            convertisseur?.downmix = true
        }
        guard let conv = convertisseur else { return }
        let cap = AVAudioFrameCount(Double(n) * 16000 / fmt.sampleRate) + 64
        guard let sortie = AVAudioPCMBuffer(pcmFormat: formatSortie, frameCapacity: cap) else { return }
        var donne = false
        var err: NSError?
        conv.convert(to: sortie, error: &err) { _, statut in
            if donne { statut.pointee = .noDataNow; return nil }
            donne = true; statut.pointee = .haveData; return pcm
        }
        if let p = sortie.floatChannelData, sortie.frameLength > 0 {
            recevoir(Array(UnsafeBufferPointer(start: p[0], count: Int(sortie.frameLength))))
        }
    }
}

// MARK: - Transcription (whisper-server local)

struct Transcripteur {
    let url: URL

    func wav(_ s: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let octets = UInt32(s.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + octets); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(octets)
        var pcm = [Int16](repeating: 0, count: s.count)
        for i in 0..<s.count { pcm[i] = Int16(max(-1, min(1, s[i])) * 32767) }
        pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }

    // texte + début/fin de la parole dans le morceau (secondes) + langue détectée (« auto ») et sa probabilité
    func transcrireMinute(_ s: [Float], langue: String = "ar", delai: Double = 6, contexte: String = "") async throws -> (texte: String, debut: Double, fin: Double, langue: String, proba: Double) {
        let limite = "----st\(UUID().uuidString)"
        var corps = Data()
        func champ(_ nom: String, _ val: String) {
            corps.append("--\(limite)\r\nContent-Disposition: form-data; name=\"\(nom)\"\r\n\r\n\(val)\r\n".data(using: .utf8)!)
        }
        champ("response_format", "verbose_json")
        champ("temperature", "0.0")
        champ("language", langue)
        if !contexte.isEmpty { champ("prompt", contexte) }   // fin du morceau précédent : Whisper garde le fil
        corps.append("--\(limite)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        corps.append(wav(s))
        corps.append("\r\n--\(limite)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: url.appendingPathComponent("inference"))
        req.httpMethod = "POST"
        req.timeoutInterval = delai
        req.setValue("multipart/form-data; boundary=\(limite)", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await URLSession.shared.upload(for: req, from: corps)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", 0, 0, langue, 0) }
        let det = (j["detected_language"] as? String) ?? (j["language"] as? String) ?? langue
        let lg = det.hasPrefix("fr") ? "fr" : det.hasPrefix("ar") ? "ar" : det
        let proba = j["detected_language_probability"] as? Double ?? 1
        var morceaux: [String] = []
        var t0 = Double.infinity, t1 = 0.0
        var info: [String] = []
        var lpSomme = 0.0, lpPoids = 0.0
        for seg in (j["segments"] as? [[String: Any]]) ?? [] {
            let ns = seg["no_speech_prob"] as? Double ?? 0
            let lp = seg["avg_logprob"] as? Double ?? 0
            let t = (seg["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            info.append(String(format: "ns%.2f lp%.2f", ns, lp))
            if !t.isEmpty { lpSomme += lp * Double(t.count); lpPoids += Double(t.count) }
            if ns > 0.5 && lp < -0.45 { continue }     // probablement pas de la parole (musique, bruit, applaudissements)
            if lp < -1.0 { continue }                   // décodage très incertain
            if !t.isEmpty {
                morceaux.append(t)
                t0 = min(t0, seg["start"] as? Double ?? 0); t1 = max(t1, seg["end"] as? Double ?? 0)
            }
        }
        Transcripteur.dernierInfo = info.joined(separator: ",")
        Transcripteur.dernierLP = lpPoids > 0 ? lpSomme / lpPoids : 0
        return (morceaux.joined(separator: " "), t0.isFinite ? t0 : 0, t1, lg, proba)
    }
    nonisolated(unsafe) static var dernierInfo = ""
    nonisolated(unsafe) static var dernierLP = 0.0    // confiance moyenne du texte gardé (≈ -0,1 sûr … -0,9 douteux)   // confiance des segments (journal, pour régler les seuils)
}

// Valeur lue dans ~/SousTitresSyrie/reglages-tele.txt (« clé=valeur »), au lancement
// Glossaire (glossaire.txt) : mots que Aya traduisait mal (béchamel → « baklava »). Quand un mot est entendu,
// l'indice « mot = traduction » est ajouté après la réplique (le début du prompt, mis en cache, ne change pas).
struct Glossaire {
    var ar: [String: String] = [:]            // forme arabe normalisée (un mot) → français
    var arPhrases: [(String, String)] = []    // formes de plusieurs mots
    var fr: [(String, String)] = []           // français (minuscules) → forme arabe, pour le sens français → arabe
    static func normaliser(_ s: String) -> String {
        var r = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x064B...0x065F, 0x0670, 0x0640: continue           // voyelles, tatwil
            case 0x0622, 0x0623, 0x0625: r.append("ا")
            case 0x0629: r.append("ه")
            case 0x0649: r.append("ي")
            default: r.append(u)
            }
        }
        return String(r)
    }
    init() {}
    init(texte: String) {
        for l in texte.split(separator: "\n") where !l.hasPrefix("#") {
            let p = l.split(separator: "=", maxSplits: 1)
            guard p.count == 2 else { continue }
            let trad = p[1].trimmingCharacters(in: .whitespaces)
            let formes = p[0].split(separator: "|").map { Glossaire.normaliser($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
            guard !trad.isEmpty, let premiere = formes.first else { continue }
            for f in formes { if f.contains(" ") { arPhrases.append((f, trad)) } else { ar[f] = trad } }
            let motFr = trad.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
            if motFr.count >= 4 { fr.append((motFr, premiere)) }
        }
    }
    var compte: Int { ar.count + arPhrases.count }
    // « \nVocabulaire : البشامال = béchamel » ou "" si aucun mot du glossaire
    func indice(_ texte: String, de lg: String) -> String {
        var vus: [String] = []
        if lg == "ar" {
            let prefixes = ["وبال", "وال", "بال", "فال", "كال", "عال", "لل", "ال", "و", "ب", "ل", "ف"]
            for mot in texte.components(separatedBy: CharacterSet.letters.inverted) where !mot.isEmpty {
                let n = Glossaire.normaliser(mot)
                var cands = [n]
                for p in prefixes where n.hasPrefix(p) && n.count - p.count >= 3 { cands.append(String(n.dropFirst(p.count))) }
                if let t = cands.lazy.compactMap({ ar[$0] }).first { vus.append("\(mot) = \(t)") }
            }
            let n = Glossaire.normaliser(texte)
            for (f, t) in arPhrases where n.contains(f) { vus.append("\(f) = \(t)") }
        } else {
            let bas = texte.lowercased()
            for (f, a) in fr where bas.contains(f) { vus.append("\(f) = \(a)") }
        }
        var uniques: [String] = [], trads = Set<String>()     // une seule fois par traduction
        for v in vus { let t = v.components(separatedBy: " = ").last ?? v; if trads.insert(t).inserted { uniques.append(v) } }
        return uniques.isEmpty ? "" : "\nVocabulaire : " + uniques.prefix(4).joined(separator: " ; ")
    }
}

func reglageFichier(_ cle: String) -> String? {
    let t = (try? String(contentsOfFile: NSHomeDirectory() + "/SousTitresSyrie/reglages-tele.txt", encoding: .utf8)) ?? ""
    for l in t.split(separator: "\n") {
        let p = l.split(separator: "=", maxSplits: 1)
        if p.count == 2, p[0].trimmingCharacters(in: .whitespaces) == cle { return p[1].trimmingCharacters(in: .whitespaces) }
    }
    return nil
}

// MARK: - Filtre des hallucinations classiques de Whisper en arabe

enum Filtre {
    static let interdits = ["اشترك", "الاشتراك", "شكرا للمشاهدة", "شكراً للمشاهدة", "ترجمة", "المترجم", "نانسي قنقر",
                            "تابعونا", "لا تنسوا", "موسيقى", "سبحان الله وبحمده", "Subtitles", "subscribe", "Amara",
                            "♪", "[", "("]
    static let interditsFr = ["sous-titrage", "sous-titres réalisés", "sous-titré par", "merci d'avoir regardé",
                              "abonnez-vous", "amara", "radio-canada", "st' 501", "♪", "[", "("]

    // répliques que le modèle dialectal invente sur la musique ou le silence (rejetées seulement si elles sont seules)
    static let interjections: Set<String> = ["إيه", "ايه", "آآ", "آ", "آه", "اه", "أه", "أها", "هه", "هي", "هاي", "وو", "ووو", "وووو",
                                             "يا", "ممم", "مم", "أمم", "امم", "إي", "اي", "يي", "واو", "أوه", "اوه", "وا", "فوا", "وإيه", "وايه", "و", "وقتا", "وقتها", "هممم", "همم", "مممم", "آنيو", "ياك", "نا"]
    static func estInterjection(_ w: String) -> Bool {
        interjections.contains(w)
            || w.range(of: "^([اأآإ]*م{2,}|ه+م+|[اأآإ]+ه*|[اأآإ]ي+ه*و?|ه{2,}|و{2,}|(ها)+|ي{2,})$", options: .regularExpression) != nil
    }
    // Anglais écrit en lettres arabes par le modèle dialectal (« پرفكتلي كوكت، ويل سيسوند », « ذا فرست تيم »)
    static let marqueursAnglais: Set<String> = ["ذا", "ذي", "ذيس", "ديس", "دس", "إز", "إيز", "از", "إت", "أند", "اند", "يو", "ذات", "نات",
                                                "فيري", "أوف", "اوف", "أون", "ويذ", "وات", "كوكت", "بيرفكت", "بيرفكتلي", "پرفكتلي", "سيسوند",
                                                "تيست", "فلايفر", "تكستشر", "أوكي", "اوكي", "ماي", "يور", "بيكوز", "ريلي", "جست", "ثانك", "سوري"]
    static func partLatine(_ t: String) -> Double {
        let l = t.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !l.isEmpty else { return 0 }
        return Double(l.filter { $0.isASCII }.count) / Double(l.count)
    }
    static func anglaisProbable(_ t: String, lp: Double, seuil: Double) -> Bool {
        let lat = partLatine(t)
        if lat > 0.9 { return false }                                   // déjà en anglais
        if lat > 0 || t.contains(where: { "پچڤگ".contains($0) }) { return true }
        let mots = t.split(whereSeparator: { " .،,!?؟…-".contains($0) }).map(String.init)
        // pas sur la seule confiance basse : sur un dialecte mal entendu (maghrébin…), l'anglais imposé invente avec aplomb
        return mots.contains { marqueursAnglais.contains($0) }
    }
    static let faussesPhrasesAnglaises = ["thank you", "thanks for watching", "you", "bye", "subscribe", "music", "applause", "laughter"]
    static let nonLevantins: Set<String> = ["توا", "شنوة", "شنو", "ده", "دي", "باهي", "برشا", "ياسر", "قاعدين", "قاعدينين", "علاش", "فين", "دابا", "بزاف"]
    static let seuls: Set<String> = ["إيه ترى", "ايه ترى", "ده", "2", "إيه ده", "ايه ده", "إيه وقتها", "توا", "إيه و توا", "ووو وو"]

    static func sansRepetitions(_ t: String) -> String {
        var mots = t.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        let cle = { (m: String) in m.trimmingCharacters(in: CharacterSet(charactersIn: ".،,!?؟…")).lowercased() }
        var change = true
        while change {
            change = false
            let n = mots.count
            outer: for k in stride(from: min(12, n / 2), through: 1, by: -1) {
                var i = 0
                while i + 2 * k <= n {
                    if (0..<k).allSatisfy({ cle(mots[i + $0]) == cle(mots[i + k + $0]) }) {
                        mots.removeSubrange((i + k)..<(i + 2 * k)); change = true; break outer
                    }
                    i += 1
                }
            }
        }
        return mots.joined(separator: " ")
    }

    static func nettoyer(_ t: String, precedent: String, langue: String = "ar") -> String? {
        var s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        for x in (langue == "fr" ? interditsFr : interdits) where s.localizedCaseInsensitiveContains(x) { return nil }
        // au moins deux lettres de la langue parlée
        let lettres = s.unicodeScalars.filter {
            langue == "fr" ? CharacterSet.letters.contains($0) && $0.value < 0x0250 : (0x0600...0x06FF).contains($0.value)
        }.count
        if lettres < 2 { return nil }
        // boucles du type « لا لا لا لا لا … »
        // suites de mots répétées, même sans ponctuation (« إذا موسى بيعرف… إذا موسى بيعرف… ») : une seule fois
        s = Filtre.sansRepetitions(s)
        if Filtre.seuls.contains(s.trimmingCharacters(in: CharacterSet(charactersIn: " .،,!?؟…"))) { return nil }
        if langue == "ar" {
            let mots = s.split(whereSeparator: { " .،,!?؟…-".contains($0) }).map(String.init)
            // seulement des interjections (« إيه », « آآ », « هي ») : souvent de la musique ou du bruit, et rien à lire
            if mots.allSatisfy({ Filtre.estInterjection($0) }) { return nil }
            // réplique courte avec des mots jamais dits en syrien/libanais : hallucination typique sur la musique
            if mots.count <= 5 && Transcripteur.dernierLP < -0.25
                && (s.contains("ڨ") || mots.contains(where: { Filtre.nonLevantins.contains($0) })) { return nil }
        }
        // phrases répétées dans la même réplique (« On verra demain… On verra demain… ») : une seule fois
        var vues = Set<String>(), phrases: [String] = []
        var courant = ""
        for c in s {
            courant.append(c)
            if ".!?؟".contains(c) {
                let cle = courant.trimmingCharacters(in: .whitespaces).lowercased()
                if !cle.isEmpty, vues.insert(cle).inserted { phrases.append(courant) }
                courant = ""
            }
        }
        let fin = courant.trimmingCharacters(in: .whitespaces).lowercased()
        if !fin.isEmpty, !vues.contains(where: { $0.hasPrefix(fin) }) { phrases.append(courant) }
        s = phrases.joined().trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == precedent { return nil }
        return s
    }
}

// MARK: - Bandeau de sous-titres

final class VueSousTitres: NSView {
    // style « YouTube » (4/12) : chaque ligne sur sa propre bande sombre, alignées à gauche dans un bloc centré ;
    // les nouvelles lignes arrivent en bas et les précédentes remontent
    var lignes: [String] = []
    var ar = ""
    var info = false
    var taille: CGFloat = 56
    var arabe = false

    var police: NSFont { NSFont.systemFont(ofSize: taille, weight: .medium) }
    var largeurMax: CGFloat { bounds.width * 0.8 }

    // découpe un texte en lignes qui tiennent dans la largeur, mot par mot
    func couper(_ t: String) -> [String] {
        let att: [NSAttributedString.Key: Any] = [.font: police]
        var r: [String] = [], l = ""
        for mot in t.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let essai = l.isEmpty ? String(mot) : l + " " + mot
            if !l.isEmpty && (essai as NSString).size(withAttributes: att).width > largeurMax - taille * 0.7 { r.append(l); l = String(mot) }
            else { l = essai }
        }
        if !l.isEmpty { r.append(l) }
        return r
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill(); bounds.fill()
        let padH = taille * 0.32, padV = taille * 0.08
        let coul: NSColor = info ? NSColor(white: 0.8, alpha: 1) : .white
        let attFr: [NSAttributedString.Key: Any] = [.font: police, .foregroundColor: coul]
        let attAr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: taille * 0.6, weight: .medium),
                                                     .foregroundColor: NSColor(red: 1, green: 0.88, blue: 0.45, alpha: 1)]
        let bande = NSColor(white: 0.03, alpha: 0.78)
        let tailles = lignes.map { ($0 as NSString).size(withAttributes: attFr) }
        let bloc = tailles.map { $0.width }.max() ?? 0
        let x0 = (bounds.width - bloc) / 2 - padH
        var y: CGFloat = 0
        for (l, t) in zip(lignes, tailles).reversed() {          // de bas en haut
            let r = NSRect(x: x0, y: y, width: t.width + 2 * padH, height: t.height + 2 * padV)
            bande.setFill(); r.fill()
            (l as NSString).draw(at: NSPoint(x: x0 + padH, y: y + padV), withAttributes: attFr)
            y += r.height
        }
        if arabe && !ar.isEmpty {
            let t = (ar as NSString).size(withAttributes: attAr)
            let w = min(t.width, largeurMax)
            let r = NSRect(x: (bounds.width - w) / 2 - padH, y: y + padV * 2, width: w + 2 * padH, height: t.height + 2 * padV)
            bande.setFill(); r.fill()
            (ar as NSString).draw(in: r.insetBy(dx: padH, dy: padV), withAttributes: attAr)
        }
    }
}

final class Bandeau {
    let panneau: NSPanel
    let vue = VueSousTitres()
    var minuterie: Timer?
    var surveillance: Timer?
    let numeroEcran: Int

    // le sous-titre se pose au-dessus du Dock quand il est visible en bas de l'écran
    // (en plein écran ou Dock masqué : 4,5 % du bas, comme avant)
    static func cadre(_ n: Int) -> NSRect {
        let ecrans = NSScreen.screens
        let e = ecrans.indices.contains(n) ? ecrans[n] : (NSScreen.main ?? ecrans[0])
        let f = e.frame, v = e.visibleFrame
        let dock = max(0, v.minY - f.minY)
        let bas = max(f.height * 0.045, dock > 1 ? dock + f.height * 0.012 : 0)
        return NSRect(x: f.minX, y: f.minY + bas, width: f.width, height: f.height * 0.4)
    }

    func replacer() {
        let c = Bandeau.cadre(numeroEcran)
        if c != panneau.frame { panneau.setFrame(c, display: true) }
    }

    init(r: Reglages) {
        numeroEcran = r.ecran
        let ecrans = NSScreen.screens
        let e = ecrans.indices.contains(r.ecran) ? ecrans[r.ecran] : (NSScreen.main ?? ecrans[0])
        let f = e.frame
        let cadre = Bandeau.cadre(r.ecran)
        panneau = NSPanel(contentRect: cadre, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panneau.level = .screenSaver
        panneau.isOpaque = false
        panneau.backgroundColor = .clear
        panneau.hasShadow = false
        panneau.ignoresMouseEvents = true
        panneau.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panneau.hidesOnDeactivate = false
        vue.taille = r.taille > 0 ? r.taille : max(34, f.height * 0.055)
        vue.arabe = r.arabe
        panneau.contentView = vue
        panneau.orderFrontRegardless()
        // le Dock apparaît ou disparaît (plein écran, réglages, autre écran) : on vérifie toutes les 2 s
        surveillance = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.replacer() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.replacer() }
    }

    var dernierTexte = 0.0
    static let lignesMax = 3
    func afficher(fr: String, ar: String, info: Bool = false, duree: Double? = nil) {
        let t = maintenant()
        // message d'info, retour à l'info, ou après un silence : on repart à vide ; sinon les lignes s'ajoutent en bas
        if info || vue.info || t - dernierTexte > 4 { vue.lignes = [] }
        if !fr.isEmpty { vue.lignes += vue.couper(fr); dernierTexte = t }
        if vue.lignes.count > Bandeau.lignesMax { vue.lignes.removeFirst(vue.lignes.count - Bandeau.lignesMax) }
        vue.ar = ar; vue.info = info
        vue.needsDisplay = true
        minuterie?.invalidate()
        let d = duree ?? min(9, max(3.5, 2.0 + Double(fr.count) * 0.06))
        minuterie = Timer.scheduledTimer(withTimeInterval: d, repeats: false) { [weak self] _ in
            self?.vue.lignes = []; self?.vue.ar = ""; self?.vue.needsDisplay = true
        }
    }
}

// MARK: - Application

final class Appli: NSObject, NSApplicationDelegate {
    var r = Reglages.depuisArguments()
    var bandeau: Bandeau!
    var capture: Capture?
    var projection: ProjectionDifferee?
    var decoupeur: Decoupeur?
    var serveur: Process?
    var serveurGemma: Process?
    var historique: [String] = []
    var journal: Journal!
    var element: NSStatusItem!
    var continuation: AsyncStream<Morceau>.Continuation?
    var enPause = false
    var precedent = ""
    var signaux: [DispatchSourceSignal] = []
    // dossier des modèles et journaux : à côté de l'appli, sinon ~/SousTitresSyrie (appli rangée dans Applications)
    let dossier: URL = {
        let aCote = Bundle.main.bundleURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: aCote.appendingPathComponent("modeles").path) { return aCote }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("SousTitresSyrie")
    }()

    var appliPrecedente: NSRunningApplication?
    func applicationWillFinishLaunching(_ n: Notification) {
        let f = NSWorkspace.shared.frontmostApplication
        if f?.processIdentifier != getpid() { appliPrecedente = f }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        journal = Journal(dossier: dossier.appendingPathComponent("journaux"))
        bandeau = Bandeau(r: r)
        menuPrincipal()
        raccourciArret()
        menu()
        // rendre le clavier à l'appli d'avant (vidéo…)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.appliPrecedente?.activate() }
        if r.tele {
            bandeau.afficher(fr: "SousTitres Télé en marche : sur la télé, ouvrez la tuile « SousTitres FR ». Pour arrêter : clic sur l'icône du Dock ou ⌃⌥Q",
                             ar: "", info: true, duree: 10)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10.5) { [weak self] in self?.bandeau.panneau.orderOut(nil) }
        }
        for s in [SIGINT, SIGTERM] {
            signal(s, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume(); signaux.append(src)
        }
        if !r.tele { bandeau.afficher(fr: "Sous-titres : chargement du modèle… (pour arrêter : ⌃⌥Q ou clic sur l'icône du Dock)", ar: "", info: true, duree: 120) }
        Task { await demarrer() }
    }

    func applicationWillTerminate(_ n: Notification) {
        capture?.arreter()
        projection?.arreter()
        lienTele?.arreter()
        let tous = [serveur, serveurDirect, serveurGemma, serveurNLLB, serveurAya].compactMap { $0 }.filter { $0.isRunning }
        tous.forEach { $0.terminate() }           // tous en même temps, puis on attend (chaque gardien arrête son serveur)
        tous.forEach { $0.waitUntilExit() }
    }

    // Arrêt facile : re-clic sur l'icône du Dock, menu du Dock, ⌃⌥Q partout
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.terminate(nil); return false
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Pause / reprendre", action: #selector(basculerPause), keyEquivalent: "").target = self
        m.addItem(withTitle: "Texte plus grand", action: #selector(plusGrand), keyEquivalent: "").target = self
        m.addItem(withTitle: "Texte plus petit", action: #selector(plusPetit), keyEquivalent: "").target = self
        m.addItem(withTitle: "Afficher / masquer l'arabe", action: #selector(basculerArabe), keyEquivalent: "").target = self
        m.addItem(.separator())
        let a = m.addItem(withTitle: "Arabe → français", action: #selector(sensArFr), keyEquivalent: ""); a.target = self; a.state = r.sens == "ar-fr" ? .on : .off
        let b = m.addItem(withTitle: "Français → arabe", action: #selector(sensFrAr), keyEquivalent: ""); b.target = self; b.state = r.sens == "fr-ar" ? .on : .off
        m.addItem(.separator())
        m.addItem(withTitle: "Arrêter les sous-titres", action: #selector(quitter), keyEquivalent: "").target = self
        return m
    }
    func menuPrincipal() {
        let barre = NSMenu(), item = NSMenuItem(), sous = NSMenu()
        sous.addItem(withTitle: "Arrêter les sous-titres", action: #selector(quitter), keyEquivalent: "q").target = self
        item.submenu = sous; barre.addItem(item); NSApp.mainMenu = barre
    }
    var raccourci: EventHotKeyRef?
    func raccourciArret() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }; return noErr
        }, 1, &spec, nil, nil)
        let st = RegisterEventHotKey(UInt32(kVK_ANSI_Q), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x53545452), id: 1),
                                     GetApplicationEventTarget(), 0, &raccourci)
        journal.log(st == noErr ? "Raccourci ⌃⌥Q actif" : "Raccourci ⌃⌥Q indisponible (\(st))")
    }

    func menu() {
        element = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        element.button?.title = "ع→FR"
        let m = NSMenu()
        m.addItem(withTitle: "Pause / reprendre", action: #selector(basculerPause), keyEquivalent: "p").target = self
        m.addItem(withTitle: "Texte plus grand", action: #selector(plusGrand), keyEquivalent: "+").target = self
        m.addItem(withTitle: "Texte plus petit", action: #selector(plusPetit), keyEquivalent: "-").target = self
        m.addItem(withTitle: "Afficher / masquer l'arabe", action: #selector(basculerArabe), keyEquivalent: "a").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quitter les sous-titres", action: #selector(quitter), keyEquivalent: "q").target = self
        element.menu = m
    }
    @objc func basculerPause() {
        enPause.toggle(); decoupeur?.actif = !enPause
        message(enPause ? "Sous-titres en pause" : "Sous-titres repris", duree: 2.5)
    }
    var vueActive: VueSousTitres { projection?.panneau != nil ? projection!.vue : bandeau.vue }
    @objc func plusGrand() { vueActive.taille += 6; message("Taille du texte : \(Int(vueActive.taille))", duree: 2) }
    @objc func plusPetit() { vueActive.taille = max(20, vueActive.taille - 6); message("Taille du texte : \(Int(vueActive.taille))", duree: 2) }
    @objc func basculerArabe() { vueActive.arabe.toggle(); vueActive.needsDisplay = true }
    @objc func quitter() { NSApp.terminate(nil) }

    func message(_ t: String, duree: Double = 8) {
        if let p = projection, p.panneau != nil { p.message(t, duree: duree); return }
        if r.tele { journal.log("message : \(t)"); lienTele?.envoyer(fr: t, ar: "", info: true, duree: duree); return }
        DispatchQueue.main.async { self.bandeau.afficher(fr: t, ar: "", info: true, duree: duree) }
    }

    // Gardien (4/12) : chaque serveur (Cohere, Whisper, NLLB, Aya, Gemma) est lancé par ce petit script.
    // Si l'appli disparaît, même tuée net ou plantée, le script s'en aperçoit (son parent change) et arrête le serveur
    // en moins de 1 s ; à la fermeture normale (SIGTERM), il l'arrête aussi (KILL au bout de 4 s). Jamais de serveur orphelin
    // qui garderait la mémoire de la carte graphique (16 Go partagés : un seul gros modèle local à la fois).
    static let scriptGarde = """
    p=$1; shift
    "$@" & c=$!
    fin=
    trap 'fin=1' TERM INT HUP
    while [ -z "$fin" ] && kill -0 $c 2>/dev/null && [ "$(ps -o ppid= -p $$ | tr -d ' ')" = "$p" ]; do sleep 0.5 & wait $!; done
    kill -TERM $c 2>/dev/null
    i=0; while kill -0 $c 2>/dev/null && [ $i -lt 16 ]; do sleep 0.25; i=$((i+1)); done
    kill -KILL $c 2>/dev/null
    wait $c 2>/dev/null
    """
    func garder(_ p: Process) {
        guard let exe = p.executableURL, exe.path != "/bin/sh" else { return }
        p.arguments = ["-c", Appli.scriptGarde, "garde", "\(getpid())", exe.path] + (p.arguments ?? [])
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
    }

    // Lance une commande courte et rend sa sortie (vide si échec ou si elle dépasse le délai)
    func sortie(_ exe: String, _ args: [String], delai: Double = 3) async -> String {
        await withCheckedContinuation { (k: CheckedContinuation<String, Never>) in
            DispatchQueue.global().async {
                let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
                let tube = Pipe(); p.standardOutput = tube; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { k.resume(returning: ""); return }
                let minuterie = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + delai, execute: minuterie)
                let d = tube.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); minuterie.cancel()
                k.resume(returning: String(decoding: d, as: UTF8.self))
            }
        }
    }

    // Serveur resté seul d'une ancienne version de l'appli (sans gardien) sur ce port : arrêté s'il est bien à nous
    // (orphelin rattaché à launchd, ligne de commande dans notre dossier). Un serveur d'une autre instance vivante est laissé.
    func nettoyerOrphelin(port: Int) async {
        let pids = await sortie("/usr/sbin/lsof", ["-nP", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]).split(separator: "\n").compactMap { Int32($0) }
        for pid in pids {
            let ppid = await sortie("/bin/ps", ["-o", "ppid=", "-p", "\(pid)"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let cmd = await sortie("/bin/ps", ["-ww", "-o", "command=", "-p", "\(pid)"])
            guard ppid == "1", cmd.contains(dossier.path) else { continue }
            kill(pid, SIGTERM)
            for _ in 0..<20 where kill(pid, 0) == 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            journal.log("Serveur orphelin arrêté sur le port \(port) (pid \(pid))")
        }
    }

    // Modèles chargés dans LM Studio (lecture seule, via « lms ps »). LM Studio n'est interrogé que s'il est déjà ouvert,
    // pour ne jamais le réveiller.
    func modelesLMStudio() async -> [String] {
        let lms = NSHomeDirectory() + "/.lmstudio/bin/lms"
        guard FileManager.default.isExecutableFile(atPath: lms) else { return [] }
        let ouvert = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "ai.elementlabs.lmstudio" }
        let demon = !(await sortie("/usr/bin/pgrep", ["-x", "llmster"])).isEmpty
        guard ouvert || demon else { return [] }
        let j = await sortie(lms, ["ps", "--json"], delai: 5)
        guard let a = try? JSONSerialization.jsonObject(with: Data(j.utf8)) as? [[String: Any]] else { return [] }
        return a.map { ($0["displayName"] as? String) ?? ($0["identifier"] as? String) ?? "modèle" }
    }

    func serveurPret(_ url: URL) async -> Bool {
        var req = URLRequest(url: url); req.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    var urlWhisper: URL { URL(string: "http://127.0.0.1:\(r.port)")! }

    // Lance whisper-server (ou réutilise celui qui tourne) ; false si échec
    func lancerServeur() async -> Bool {
        let url = urlWhisper
        await nettoyerOrphelin(port: r.port)
        if await serveurPret(url) {
            journal.log("whisper-server déjà lancé sur le port \(r.port), réutilisé")
        // mode Mac aussi depuis le 4/12 (sauf sens « auto » : la détection de langue reste à Whisper)
        } else if !r.serveurExterne, r.tele || r.sens != "auto", reglageFichier("asr") == "cohere", let p = lancerCohere() {
            // Cohere Transcribe (arabe dialectal, transcribe.cpp) : entend nettement mieux que Whisper, ≈ 0,2 s par morceau (3/12)
            serveur = p
            var ok = false
            for _ in 0..<120 { if await serveurPret(url) { ok = true; break }; try? await Task.sleep(nanoseconds: 500_000_000) }
            guard ok else { await message("Erreur : Cohere ne s'est pas chargé (voir journaux/cohere-serveur.log)", duree: 60); return false }
            journal.log("Cohere prêt (reconnaissance vocale) : \(reglageFichier("asr_modele") ?? "dialectal")")
        } else if !r.serveurExterne {
            let modele = dossier.appendingPathComponent("modeles/\(r.modele)").path
            let vad = dossier.appendingPathComponent("modeles/ggml-silero-v5.1.2.bin").path
            let bin = ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"].first { FileManager.default.fileExists(atPath: $0) }
            guard let bin else { await message("Erreur : whisper-server introuvable (brew install whisper-cpp)", duree: 60); return false }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            // fenêtre d'écoute de 10 s : à 256 (≈ 5 s), le modèle dialectal se met à répéter (mesuré le 3/12)
            let ac = "512"
            p.arguments = ["-m", modele, "-l", "ar", "--host", "127.0.0.1", "--port", "\(r.port)", "-t", "\(r.direct ? min(r.threads, 4) : r.threads)",
                           "-sns", "-nth", "0.6", "-nf", "-ac", ac]
            _ = vad
            let logURL = dossier.appendingPathComponent("journaux/whisper-server.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: logURL) { p.standardOutput = h; p.standardError = h }
            let argsWhisper = p.arguments!
            garder(p)
            do { try p.run() } catch { await message("Erreur au lancement de whisper-server : \(error.localizedDescription)", duree: 60); return false }
            serveur = p
            var ok = false
            for _ in 0..<120 { if await serveurPret(url) { ok = true; break }; try? await Task.sleep(nanoseconds: 500_000_000) }
            guard ok else { await message("Erreur : le modèle Whisper ne s'est pas chargé (voir journaux/whisper-server.log)", duree: 60); return false }
            journal.log("whisper-server prêt")
            // 2e Whisper réservé à l'arabe en direct : il ne fait jamais attendre les phrases finies
            // 2e Whisper seulement si l'arabe en direct est demandé au lancement (sinon : mémoire et puce libérées)
            if r.arabeDirect && reglageFichier("arabe_direct") == "1" {
                let q = Process(); q.executableURL = URL(fileURLWithPath: bin)
                var a = argsWhisper; if let i = a.firstIndex(of: "--port") { a[i + 1] = "\(r.port + 1)" }
                q.arguments = a
                if let h = try? FileHandle(forWritingTo: logURL) { q.standardOutput = h; q.standardError = h }
                garder(q)
                if (try? q.run()) != nil {
                    serveurDirect = q
                    let u = URL(string: "http://127.0.0.1:\(r.port + 1)")!
                    for _ in 0..<120 { if await serveurPret(u) { transcripteurDirect = Transcripteur(url: u); journal.log("2e Whisper (arabe en direct) prêt"); break }; try? await Task.sleep(nanoseconds: 500_000_000) }
                }
            }
        }
        return true
    }

    // Serveur Python qui imite whisper-server avec le modèle Cohere (cohere-serveur.py) ; nil si fichiers absents
    func lancerCohere() -> Process? {
        let e = dossier.appendingPathComponent("asr-essais")
        let py = e.appendingPathComponent("venv-transcribe/bin/python3").path
        let lib = e.appendingPathComponent("transcribe.cpp/build/src/libtranscribe.dylib").path
        let modele = reglageFichier("asr_modele") == "base"
            ? e.appendingPathComponent("cohere-arabic/gguf/cohere-transcribe-arabic-07-2026-Q8_0.gguf").path
            : e.appendingPathComponent("cohere-dialectal/cohere-dialectal-v1-Q8_0.gguf").path
        let script = dossier.appendingPathComponent("cohere-serveur.py").path
        guard [py, lib, modele, script].allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
            journal.log("Cohere : fichiers absents → Whisper"); return nil
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = ["-I", script, modele, "\(r.port)"]
        var env = ProcessInfo.processInfo.environment; env["TRANSCRIBE_LIBRARY"] = lib; p.environment = env
        let logURL = dossier.appendingPathComponent("journaux/cohere-serveur.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: logURL) { p.standardOutput = h; p.standardError = h }
        garder(p)
        do { try p.run() } catch { journal.log("Cohere : \(error.localizedDescription) → Whisper"); return nil }
        return p
    }

    var serveurDirect: Process?
    var transcripteurDirect: Transcripteur?
    func arreterServeur() {
        if let s = serveur, s.isRunning { s.terminate(); s.waitUntilExit(); journal.log("whisper-server arrêté (télé inactive)") }
        serveur = nil
        if let s = serveurDirect, s.isRunning { s.terminate(); s.waitUntilExit() }
        serveurDirect = nil; transcripteurDirect = nil
        if let s = serveurNLLB, s.isRunning { s.terminate() }
        serveurNLLB = nil
        if let s = serveurAya, s.isRunning { s.terminate() }
        serveurAya = nil
        DispatchQueue.main.async { self.ayaPret = false; self.ayaContexte = []; self.ayaBloque = false }
    }

    // Traduction rapide (NLLB, ≈ 0,3 s) pour la phrase en cours ; Apple reste pour la phrase finale
    var serveurNLLB: Process?
    let urlNLLB = URL(string: "http://127.0.0.1:8180")!
    var nllbPret = false
    func lancerNLLB() async {
        await nettoyerOrphelin(port: 8180)
        if await serveurPret(urlNLLB) { nllbPret = true; return }
        let py = dossier.appendingPathComponent("nllb-env/bin/python").path
        let mod = dossier.appendingPathComponent("modeles/nllb-600M-ct2").path
        guard FileManager.default.fileExists(atPath: py), FileManager.default.fileExists(atPath: mod) else {
            journal.log("NLLB absent : phrases en cours traduites par Apple"); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: py)
        p.arguments = ["-I", dossier.appendingPathComponent("nllb-serveur.py").path, mod, "8180"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        garder(p)
        do { try p.run() } catch { journal.log("NLLB : \(error.localizedDescription)"); return }
        serveurNLLB = p
        for _ in 0..<60 { if await serveurPret(urlNLLB) { nllbPret = true; journal.log("NLLB prêt"); return }; try? await Task.sleep(nanoseconds: 500_000_000) }
    }
    func traduireVite(_ ar: String, de lg: String = "ar") async -> String? {
        guard nllbPret else { return nil }
        var req = URLRequest(url: urlNLLB.appendingPathComponent(lg == "fr" ? "fr-ar" : "ar-fr")); req.httpMethod = "POST"; req.timeoutInterval = 3
        req.httpBody = ar.data(using: .utf8)
        guard let (d, _) = try? await URLSession.shared.data(for: req),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: String], let f = j["fr"], !f.isEmpty else { return nil }
        return f
    }

    // Traduction précise : Aya Expanse 8B (Cohere, local, llama.cpp). ≈ 0,7 s par réplique, bien plus juste que NLLB
    // sur le syrien/libanais (comparé le 3/12 à NLLB, Gemini, Tiny Aya). Les répliques précédentes servent de contexte ;
    // le début du prompt reste identique d'une réplique à l'autre et est précalculé (cache) pour gagner du temps.
    var serveurAya: Process?
    let urlAya = URL(string: "http://127.0.0.1:8186")!
    var ayaPret = false
    var ayaContexte: [String] = []
    nonisolated(unsafe) var ayaDerniere = "", ayaDerniereSource = ""        // répliques précédentes (même sens), vidé au changement de sens / d'épisode
    var ayaLancement = false
    var ayaBloque = false                 // Aya pas chargé car LM Studio occupe la mémoire (message déjà affiché)
    // deux emplacements Aya (3/12) : avec un seul, 1 réplique sur 10 arrivait pendant la précédente et partait chez NLLB (moins bon).
    // Une réplique va chez NLLB seulement si les deux sont occupés.
    var ayaLibres = [true, true]
    var ayaSlotChaud = 0                  // emplacement dont le cache contient le dernier contexte (pré-chauffé)
    var ayaOccupe: Bool { !ayaLibres.contains(true) }
    let ayaSysteme = [
        "ar": "Tu es sous-titreur professionnel. Tu traduis en français les dialogues d'une série syrienne ou libanaise (arabe levantin). "
            + "La transcription automatique contient souvent des fautes. Traduis UNIQUEMENT la dernière réplique, en français naturel et court "
            + "comme un sous-titre, en restant fidèle à ce qui est compréhensible. N'ajoute aucune idée ni aucune exclamation absente de la réplique. "
            // exemple de prénom lié à sa forme arabe (نور) : un exemple seul (« Ahmad », « Amal ») ressortait dans les traductions (3/12)
            + "Un mot qui est un prénom reste un prénom : écris-le toujours en lettres latines selon sa prononciation, jamais en écriture arabe "
            + "et jamais traduit par son sens (نور s'écrit Nour, pas « lumière »). N'ajoute jamais de nom absent de la réplique. "
            // tournures que la traduction mot à mot trahit (« لك » → « pour toi ») ; lexique court : une liste longue ressortait hors propos (3/12)
            + "Quelques tournures syriennes, seulement si elles sont dans la réplique : لك ou ولك en début de phrase = « hé » (pas « pour toi ») ; "
            + "لا يطلع خلقك = « ne t'énerve pas » ; تقبرني = « mon chéri » ou « ma chérie » ; الله يرضى عليك = « que Dieu te bénisse » ; يمّا = « maman ». "
            + "Si la réplique n'a aucun sens, réponds seulement : … "
            + "Réponds uniquement par la traduction, sur une seule ligne.",
        "fr": "Tu es sous-titreur professionnel. Tu traduis en arabe les dialogues d'une série en français, pour un public syrien. "
            + "La transcription automatique peut contenir des fautes : devine le sens le plus probable. Traduis UNIQUEMENT la dernière réplique, "
            + "en arabe simple et naturel (proche du parler syrien), court comme un sous-titre, fidèle au sens. N'invente rien. "
            + "Réponds uniquement par la traduction en écriture arabe, sur une seule ligne."]
    func ayaPrefixe(_ lg: String, _ ctx: [String]) -> String {
        let c = ctx.isEmpty ? "" : "Répliques précédentes (contexte) :\n" + ctx.joined(separator: "\n") + "\n\n"
        return "<BOS_TOKEN><|START_OF_TURN_TOKEN|><|SYSTEM_TOKEN|>\(ayaSysteme[lg] ?? ayaSysteme["ar"]!)<|END_OF_TURN_TOKEN|><|START_OF_TURN_TOKEN|><|USER_TOKEN|>\(c)Réplique à traduire : "
    }
    func ayaRequete(_ corps: [String: Any], delai: Double) async -> [String: Any]? {
        var req = URLRequest(url: urlAya.appendingPathComponent("completion")); req.httpMethod = "POST"; req.timeoutInterval = delai
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: corps)
        guard let (d, rep) = try? await URLSession.shared.data(for: req), (rep as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }
    // Traduction en flux : au-delà du délai on coupe la connexion, ce qui arrête aussi la génération côté serveur
    // (sinon, avec un seul emplacement, une réplique trop longue retarderait toutes les suivantes)
    func ayaFlux(_ corps: [String: Any], delai: Double) async -> String? {
        var c = corps; c["stream"] = true
        var req = URLRequest(url: urlAya.appendingPathComponent("completion")); req.httpMethod = "POST"; req.timeoutInterval = delai + 1
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: c)
        let requete = req
        return await withTaskGroup(of: String?.self) { g in
            g.addTask {
                guard let (octets, rep) = try? await URLSession.shared.bytes(for: requete), (rep as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                var out = ""
                do {
                    for try await ligne in octets.lines {
                        guard ligne.hasPrefix("data:"),
                              let j = try? JSONSerialization.jsonObject(with: Data(ligne.dropFirst(5).utf8)) as? [String: Any] else { continue }
                        out += j["content"] as? String ?? ""
                        if j["stop"] as? Bool == true { return out }
                    }
                } catch { return nil }
                return out
            }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(delai * 1_000_000_000)); return nil }
            let premier = await g.next() ?? nil
            g.cancelAll()
            return premier
        }
    }
    func ayaEnBonneSante() async -> Bool {
        var req = URLRequest(url: urlAya.appendingPathComponent("health")); req.timeoutInterval = 1
        guard let (_, rep) = try? await URLSession.shared.data(for: req) else { return false }
        return (rep as? HTTPURLResponse)?.statusCode == 200
    }
    func lancerAya() async {
        guard !r.sansAya else { return }
        guard await MainActor.run(body: { () -> Bool in if ayaPret || ayaLancement { return false }; ayaLancement = true; return true }) else { return }
        defer { DispatchQueue.main.async { self.ayaLancement = false } }
        let modele = dossier.appendingPathComponent("modeles/aya-expanse-8b-Q4_K_M.gguf").path
        await nettoyerOrphelin(port: 8186)
        if !(await ayaEnBonneSante()) {                    // un serveur d'une autre instance vivante (SousTitres / SousTitres Télé) est réutilisé
            guard FileManager.default.fileExists(atPath: modele) else { journal.log("Aya absent : traduction NLLB"); return }
            // 4/12 : 16 Go partagés = un seul gros modèle local à la fois. Si LM Studio a un modèle chargé (agent local),
            // on ne charge pas Aya par-dessus (le modèle de LM Studio planterait, mémoire pleine) : NLLB traduit, et on réessaie toutes les 30 s.
            let lms = await modelesLMStudio()
            if !lms.isEmpty {
                let noms = lms.joined(separator: ", ")
                let dejaDit = await MainActor.run { () -> Bool in let d = ayaBloque; ayaBloque = true; return d }
                if !dejaDit {
                    journal.log("LM Studio a un modèle chargé (\(noms)) : Aya non chargé, traduction NLLB")
                    await message("LM Studio a un modèle chargé (\(noms)) : traduction simple pour ne pas saturer la mémoire. Éjectez-le dans LM Studio pour la traduction précise.", duree: 10)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    guard let self, self.serveur?.isRunning == true else { return }
                    Task.detached { await self.lancerAya() }
                }
                return
            }
            if await MainActor.run(body: { ayaBloque }) {
                await MainActor.run { ayaBloque = false }
                journal.log("LM Studio libre : chargement d'Aya")
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
            p.arguments = ["-m", modele, "--host", "127.0.0.1", "--port", "8186", "-ngl", "99", "-c", "8192", "-fa", "on", "-np", "2", "-ctk", "q8_0", "-ctv", "q8_0", "--cache-reuse", "16"]
            let logURL = dossier.appendingPathComponent("journaux/aya-server.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: logURL) { p.standardOutput = h; p.standardError = h }
            garder(p)
            do { try p.run() } catch { journal.log("Aya : \(error.localizedDescription)"); return }
            serveurAya = p
            var ok = false
            for _ in 0..<120 { if await ayaEnBonneSante() { ok = true; break }; try? await Task.sleep(nanoseconds: 500_000_000) }
            guard ok else { journal.log("Aya ne s'est pas chargé : traduction NLLB"); return }
        }
        let lg = await MainActor.run { langueForcee }
        for slot in 0..<2 { _ = await ayaRequete(["prompt": ayaPrefixe(lg, []), "n_predict": 0, "cache_prompt": true, "id_slot": slot], delai: 10) }   // pré-chauffage
        await MainActor.run { ayaPret = true }
        journal.log("Aya prêt (traduction précise)")
    }
    func traduireAya(_ texte: String, de lg: String) async -> String? {
        guard await MainActor.run(body: { ayaPret }) else { return nil }
        // un ou deux mots très courts (« صح », « ووو ») : Aya a tendance à broder avec le contexte, NLLB suffit
        let lettres = texte.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if lettres <= 4 { return nil }
        let (slot, partiel) = await MainActor.run { () -> (Int, Task<String?, Never>?) in
            let s = ayaLibres[ayaSlotChaud] ? ayaSlotChaud : (ayaLibres.firstIndex(of: true) ?? -1)
            if s < 0 { return (-1, nil) }
            ayaLibres[s] = false; let t = ayaPartielTache; ayaPartielTache = nil; return (s, t)
        }
        guard slot >= 0 else { journal.log("Aya occupé (2 emplacements) → NLLB"); return nil }
        defer { DispatchQueue.main.async { self.ayaLibres[slot] = true } }
        if let partiel { partiel.cancel(); _ = await partiel.value }   // la traduction finale passe avant le français en direct
        let (ctx, glos) = await MainActor.run { (ayaContexte, glossaire) }
        let ind = glos.indice(texte, de: lg)
        if !ind.isEmpty { journal.log("glossaire :" + ind.dropFirst(14)) }
        let p = ayaPrefixe(lg, ctx) + texte + ind + "<|END_OF_TURN_TOKEN|><|START_OF_TURN_TOKEN|><|CHATBOT_TOKEN|>"
        // en direct : au plus 2 s (sinon NLLB prend le relais) et 50 jetons ; en différé (mode Mac), les morceaux
        // vont jusqu'à 6 s de parole et le différé de 15 s absorbe l'attente : 4 s et 120 jetons
        let direct = await MainActor.run { r.direct }
        let t0 = maintenant()
        let brut = await ayaFlux(["prompt": p, "n_predict": direct ? 50 : 120, "temperature": 0.1, "stop": ["\n", "<|END_OF_TURN_TOKEN|>"],
                                  "cache_prompt": true, "id_slot": slot], delai: direct ? 2.0 : 4.0)
        var t = (brut ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " \"«»“”'"))
        // le contexte s'allonge (16 répliques au plus), puis repart des 4 dernières
        var nouveau = ctx + [texte]; if nouveau.count >= 16 { nouveau = Array(nouveau.suffix(4)) }
        let garde = nouveau
        await MainActor.run { if langueForcee == lg { ayaContexte = garde } }
        // pré-chauffage du prochain début de prompt (même texte, octet pour octet) pendant que la réplique s'affiche
        let suivant = ayaPrefixe(lg, garde)
        await MainActor.run { ayaSlotChaud = slot }
        Task.detached { [weak self] in _ = await self?.ayaRequete(["prompt": suivant, "n_predict": 0, "cache_prompt": true, "id_slot": slot], delai: 5) }
        guard brut != nil else { journal.log(String(format: "Aya : pas de réponse en %.1f s → NLLB", maintenant() - t0)); return nil }
        journal.log(String(format: "Aya %.2f s", maintenant() - t0))
        // traduction bien plus longue que la réplique : Aya a recopié le contexte → rejetée
        let tropLong = t.count > texte.count * 3 + 25
        // mot arabe resté dans la traduction (prénom…) : on l'enlève au lieu de jeter la phrase
        if lg == "ar" && t.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            let sans = t.split(separator: " ").filter { !$0.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) } }.joined(separator: " ")
            if sans.count >= t.count / 2 { t = sans.trimmingCharacters(in: CharacterSet(charactersIn: " ,")) }
        }
        let arabe = t.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
        let lettresAr = texte.filter { $0.isLetter }.count, lettresFr = t.filter { $0.isLetter }.count
        // Aya parle de lui-même au lieu de traduire (« voici la traduction : ») : rien à l'écran
        if ["traduction", "traduire", "réplique", "voici", "vocabulaire"].contains(where: { t.lowercased().contains($0) }) { journal.log("Aya hors sujet | \(t)"); return "…" }
        if lg == "ar" && Double(lettresFr) > Double(lettresAr) * 3.5 + 8 { journal.log("Aya : traduction trop longue, inventée ? rien d'affiché | \(texte) → \(t)"); return "…" }
        if t.trimmingCharacters(in: CharacterSet(charactersIn: " .…")).isEmpty { journal.log("Aya : réplique sans sens, rien d'affiché | \(texte)"); return "…" }
        if t.isEmpty || tropLong || (lg == "ar" && arabe) || (lg == "fr" && !arabe) { journal.log("Aya : réponse rejetée (\(t)) → NLLB"); return nil }
        // Aya recopie parfois la traduction précédente sur un fragment court (« من الحرام » → « C'est un menteur… ») (3/12)
        let mots = { (x: String) in Set(x.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 2 }) }
        let a = mots(t), b = mots(ayaDerniere)
        let motsAr = { (x: String) in Set(x.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 2 }) }
        let srcA = motsAr(texte), srcB = motsAr(ayaDerniereSource)
        let memeSource = !srcA.isEmpty && Double(srcA.intersection(srcB).count) / Double(srcA.count) > 0.5   // vraie répétition du dialogue
        if a.count >= 3, !memeSource, Double(a.intersection(b).count) / Double(a.count) >= 0.6 {
            journal.log("Aya : recopie de la réplique précédente (\(t)) → NLLB"); return nil
        }
        ayaDerniere = t; ayaDerniereSource = texte
        return t
    }

    // Français en direct : la phrase en cours (partiel du 2e Whisper) est traduite par Aya pendant qu'elle est dite,
    // puis remplacée par la traduction finale. Jamais au détriment de la finale : un partiel est annulé dès qu'elle arrive.
    var ayaPartielTache: Task<String?, Never>?
    var affichageGen = -1, affichageA = 0.0          // phrase visible à la télé et depuis quand (temps de lecture)
    var finaleAffichee = -1
    @MainActor func lancerFrancaisDirect(_ ar: String, gen: Int, fin: Double) {
        guard !r.sansFrDirect, vifFrDirect, ayaPret, !ayaOccupe, ayaPartielTache == nil, langueForcee == "ar", lienTele != nil else { return }
        let mots = ar.split(separator: " ").count
        let lettres = ar.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard mots >= 2, lettres > 8 else { return }      // 1-2 mots : Aya brode, on attend le partiel suivant
        let ctx = ayaContexte, ind = glossaire.indice(ar, de: "ar")
        let t0 = maintenant()
        let slot = ayaLibres[ayaSlotChaud] ? ayaSlotChaud : (ayaLibres.firstIndex(of: true) ?? 0)
        let tache = Task { () -> String? in await self.traduirePartielAya(ar, ctx: ctx, indice: ind, slot: slot) }
        ayaPartielTache = tache
        Task {
            let fr = await tache.value
            await MainActor.run {
                if self.ayaPartielTache == tache { self.ayaPartielTache = nil }
                guard let fr else { return }
                let t = maintenant()
                // la finale de cette phrase est déjà là, ou une phrase plus récente : on n'affiche pas
                guard gen >= genAffichee, finaleAffichee < gen else { return }
                // temps de lecture : on ne chasse pas une autre phrase visible depuis moins de 1,5 s
                if affichageGen != gen && t - affichageA < 1.5 { journal.log("fr direct retenu (lecture) | \(fr)"); return }
                genAffichee = gen
                if affichageGen != gen { affichageA = t }
                affichageGen = gen
                lienTele?.envoyer(fr: fr, ar: ar, info: false, duree: 8, ajout: true)
                journal.log(String(format: "fr direct %.1f s après la fin de l'audio (aya %.2f) | %@ → %@", t - fin, t - t0, ar, fr))
            }
        }
    }
    func traduirePartielAya(_ texte: String, ctx: [String], indice: String = "", slot: Int = 0) async -> String? {
        let p = ayaPrefixe("ar", ctx) + texte + indice + "<|END_OF_TURN_TOKEN|><|START_OF_TURN_TOKEN|><|CHATBOT_TOKEN|>"
        guard let brut = await ayaFlux(["prompt": p, "n_predict": 40, "temperature": 0.1, "stop": ["\n", "<|END_OF_TURN_TOKEN|>"],
                                        "cache_prompt": true, "id_slot": slot], delai: 1.5), !Task.isCancelled else { return nil }
        var t = brut.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " \"«»“”'"))
        let arabe = t.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
        if t.isEmpty || arabe || t.count > texte.count * 3 + 25 { return nil }
        return t
    }

    var transcripteur: Transcripteur!
    var session: TranslationSession!
    var partielEnCours = false
    var finalsEnAttente = 0
    let fileVerrou = NSLock()
    nonisolated(unsafe) var fileMorceaux: [Morceau] = []
    var traductions = 0                   // traductions en cours (Apple : ≈ 1 s chacune, une à la fois)
    var genAffichee = -1                  // phrase actuellement à l'écran
    var cache: [String: String] = [:]     // texte déjà traduit (le final reprend souvent le partiel)
    var sessionFrAr: TranslationSession?
    var langue = "ar"                     // langue parlée en ce moment (détectée sur les répliques finies)
    var votesAutre = 0
    var compteurFinals = 0

    // Traduction Apple : arabe → français, ou français → arabe
    func traduire(_ texte: String, de lg: String = "ar") async -> String? {
        let cle = lg + "|" + texte
        if let f = await MainActor.run(body: { cache[cle] }) { return f }
        guard let s = lg == "fr" ? sessionFrAr : session else { return nil }
        await MainActor.run { traductions += 1 }
        defer { DispatchQueue.main.async { self.traductions -= 1 } }
        guard let f = try? await s.translate(texte).targetText, !f.isEmpty else { return nil }
        await MainActor.run { if cache.count > 50 { cache.removeAll() }; cache[cle] = f }
        return f
    }

    // Langue de la réplique : en « auto », la langue détectée change la langue courante si elle est sûre
    func langueDe(_ det: String, proba: Double) async -> String {
        if r.sens != "auto" { return String(r.sens.prefix(2)) }
        return await MainActor.run {
            guard det == "ar" || det == "fr" else { return langue }   // autre langue détectée : on garde la courante
            if det == langue { votesAutre = 0; return det }
            votesAutre += 1
            if proba > 0.8 || votesAutre >= 2 {
                journal.log("Langue parlée : \(det == "fr" ? "français → sous-titres arabes" : "arabe → sous-titres français")")
                langue = det; votesAutre = 0
            }
            return det
        }
    }
    var langueForcee: String { r.sens == "auto" ? langue : String(r.sens.prefix(2)) }

    @MainActor func changerSens(_ sens: String) {
        guard ["ar-fr", "fr-ar", "auto"].contains(sens), sens != r.sens else { return }
        r.sens = sens
        if sens != "auto" { langue = String(sens.prefix(2)) }
        cache.removeAll(); genAffichee = -1; ayaContexte = []
        journal.log("Sens : \(sens)")
        Task {
            if sens != "ar-fr", sessionFrAr == nil, await LanguageAvailability().status(from: Locale.Language(identifier: "fr"), to: Locale.Language(identifier: "ar")) == .installed {
                let s2 = TranslationSession(installedSource: Locale.Language(identifier: "fr"), target: Locale.Language(identifier: "ar"))
                sessionFrAr = s2
            }
        }
        montrer(fr: sens == "fr-ar" ? "Sous-titres : français → arabe" : sens == "ar-fr" ? "Sous-titres : arabe → français" : "Sous-titres : langue automatique",
                ar: "", info: true, duree: 3)
    }
    @objc func sensArFr() { MainActor.assumeIsolated { changerSens("ar-fr") } }
    @objc func sensFrAr() { MainActor.assumeIsolated { changerSens("fr-ar") } }

    // Whisper bloqué (boucle sur un son étiré…) : on le relance
    var relanceEnCours = false
    var echecsWhisper = 0
    func relancerWhisper() async {
        // un retard isolé (Mac chargé) n'est pas un blocage : on relance seulement après 3 délais dépassés d'affilée (≈ 15 s)
        let n = await MainActor.run { () -> Int in echecsWhisper += 1; return echecsWhisper }
        guard n >= 3 else { journal.log("Whisper en retard (\(n)/3)"); return }
        await MainActor.run { echecsWhisper = 0 }
        guard !r.serveurExterne, await MainActor.run(body: { !relanceEnCours }) else { return }
        await MainActor.run { relanceEnCours = true }
        journal.log("Whisper ne répond plus : relance")
        if let s = serveur, s.isRunning { s.terminate(); s.waitUntilExit() }
        serveur = nil
        _ = await lancerServeur()
        await MainActor.run { relanceEnCours = false }
    }
    var lienTele: LienTele?

    func demarrer() async {
        let url = urlWhisper
        // 1. Serveur Whisper (en mode télé : seulement quand la télé envoie du son)
        if !r.tele { guard await lancerServeur() else { return }; if r.direct { await lancerNLLB() } }
        // 2. Traduction Apple hors ligne
        let ar = Locale.Language(identifier: "ar"), fr = Locale.Language(identifier: "fr")
        let statut = await LanguageAvailability().status(from: ar, to: fr)
        guard statut == .installed else {
            await message("Traduction arabe→français non installée : Réglages Système › Général › Langue et région › Langues de traduction › télécharger Arabe et Français", duree: 60)
            return
        }
        let session = TranslationSession(installedSource: ar, target: fr)
        _ = try? await session.translate("مرحبا")      // préchauffage
        let transcripteur = Transcripteur(url: url)
        self.session = session; self.transcripteur = transcripteur
        if r.sens != "ar-fr", await LanguageAvailability().status(from: fr, to: ar) == .installed {
            let s2 = TranslationSession(installedSource: fr, target: ar)
            _ = try? await s2.translate("Bonjour")
            sessionFrAr = s2
        } else if r.sens != "ar-fr" { journal.log("Traduction français→arabe non installée : sens unique arabe→français") }
        if r.sens == "fr-ar" { langue = "fr" }
        if r.gemma { await demarrerGemma() }
        // mode Mac : Aya traduit aussi (4/12) ; avec le différé de 15 s, ses 0,6 s ne coûtent rien. Apple prend le relais en attendant.
        if !r.tele { Task.detached { [self] in await self.lancerAya() } }

        // 3. File de traitement
        let (flux, cont) = AsyncStream.makeStream(of: Morceau.self, bufferingPolicy: .unbounded)
        continuation = cont
        Task.detached { [self] in
            // quand on parle vite, les morceaux s'accumulent pendant que Whisper travaille : on les traite ensemble
            // (un seul passage Whisper + une seule traduction Aya, au lieu d'une file qui fait monter le retard)
            for await _ in flux {
                let lot: [Morceau] = self.fileVerrou.withLock { let l = self.fileMorceaux; self.fileMorceaux.removeAll(); return l }
                guard !lot.isEmpty else { continue }                  // déjà traité dans un regroupement précédent
                var garde: [Morceau] = []; var duree = 0.0
                for m in lot.reversed() {                               // les plus récents, 8 s au plus
                    let d = Double(m.echantillons.count) / 16000
                    if !garde.isEmpty && duree + d > 8 { break }
                    garde.insert(m, at: 0); duree += d
                }
                var m = garde.last!
                if garde.count > 1 {
                    m.echantillons = garde.flatMap { $0.echantillons }
                    m.debutParole = garde[0].debutParole
                    self.journal.log("\(garde.count) morceaux en attente regroupés (\(String(format: "%.1f", duree)) s)")
                }
                await self.traiter(m, transcripteur: transcripteur, session: session)
                await MainActor.run { self.finalsEnAttente -= lot.count }
            }
        }

        if r.tele { await demarrerTele(); return }

        if !r.direct { await demarrerDiffere(); return }

        // 4. Capture audio (mode direct)
        let dec = nouveauDecoupeur()
        let cap = Capture(journal: journal) { s in dec.pousser(s) }
        capture = cap
        cap.surErreur = { [weak self] e in
            guard let self else { return }
            self.journal.log("Capture arrêtée : \(e.localizedDescription) — nouvelle tentative")
            Task { @MainActor in self.message("Son interrompu — reprise automatique…", duree: 4) }
            Task { await self.lancerCapture(cap, premiere: false) }
        }
        await lancerCapture(cap, premiere: true)
    }

    // Mode différé universel : son coupé à la source et rejoué avec l'image, L secondes plus tard
    func demarrerDiffere() async {
        let p = ProjectionDifferee(L: r.avance, ecranIndex: r.ecran, taille: r.taille, arabe: r.arabe, journal: journal)
        let dec = Decoupeur(reglages: r) { [weak self] m in
            self?.fileVerrou.withLock { self?.fileMorceaux.append(m) }
            self?.continuation?.yield(m)
        }
        decoupeur = dec
        p.surAudio16k = { s, tFin in dec.pousser(s, tFin: tFin) }
        do { try p.demarrerSon() } catch {
            journal.log("Échec tap audio : \(error.localizedDescription)")
            message("Autorisez « SousTitres » à enregistrer l'audio : Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système (partie « Audio système uniquement »), puis relancez. Ou lancez avec --direct.", duree: 120)
            return
        }
        // la vidéo : réessaie toutes les 3 s si l'écran change (AirScreen, verrouillage…)
        var essais = 0
        while true {
            do { try await p.demarrerVideo(); break } catch {
                essais += 1
                journal.log("Échec capture vidéo (essai \(essais)) : \(error.localizedDescription)")
                if essais == 1 { message("Autorisez « SousTitres » : Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système, puis relancez", duree: 120) }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        p.surErreurVideo = { [weak self, weak p] e in
            guard let self, let p else { return }
            self.journal.log("Capture vidéo arrêtée : \(e.localizedDescription) — nouvelle tentative")
            Task {
                while true {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if p.arretee { break }
                    do { try await p.demarrerVideo(); break } catch { self.journal.log("Reprise vidéo : \(error.localizedDescription)") }
                }
            }
        }
        p.surEcranNoir = { [weak self] in Task { await self?.basculerDirect() } }
        projection = p
        await MainActor.run {
            bandeau.afficher(fr: "", ar: "", duree: 0.1)
            p.creerFenetre()
            p.demarrerSynchro()
        }
        journal.log("Mode différé actif : retard \(r.avance) s")
        p.message("Pour arrêter : ⌃⌥Q, ou clic sur l'icône SousTitres du Dock", duree: 25)
        // bilan périodique
        Task.detached { [weak p, journal] in
            while let p {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                var u = rusage(); getrusage(RUSAGE_SELF, &u)
                journal?.log("Bilan : \(p.imagesRecues) images, \(p.imagesEncodees) encodées, attente vidéo \(p.attenteVideo.count), audio \(p.attenteAudio.count), mémoire max \(u.ru_maxrss / 1_048_576) Mo")
            }
        }
    }

    // Image noire (vidéo protégée : Netflix, Shahid…) : on ne contourne pas la protection.
    // On arrête le différé et on passe en direct : image et son normaux, sous-titres ≈ 8 s après la parole.
    func basculerDirect() async {
        guard let p = projection else { return }
        p.arreter()
        await MainActor.run { projection = nil }
        r.direct = true
        if !r.maxDefini { r.maxSec = 5 }
        r.pauseMs = 350; r.minSec = 1.5
        await lancerNLLB()
        let dec = nouveauDecoupeur()
        let cap = Capture(journal: journal) { s in dec.pousser(s) }
        capture = cap
        cap.surErreur = { [weak self] e in
            guard let self else { return }
            self.journal.log("Capture arrêtée : \(e.localizedDescription) — nouvelle tentative")
            Task { await self.lancerCapture(cap, premiere: false) }
        }
        await lancerCapture(cap, premiere: false)
        await MainActor.run {
            bandeau.afficher(fr: "Vidéo protégée : l'image ne peut pas être rejouée. Sous-titres en direct (≈ 8 s de décalage).", ar: "", info: true, duree: 10)
        }
    }

    // Découpeur du mode direct / télé, avec affichage de la phrase en cours
    func nouveauDecoupeur() -> Decoupeur {
        let dec = Decoupeur(reglages: r) { [weak self] m in
            DispatchQueue.main.async { self?.finalsEnAttente += 1 }
            self?.fileVerrou.withLock { self?.fileMorceaux.append(m) }
            self?.continuation?.yield(m)
        }
        if r.arabeDirect && !r.partiels {
            dec.partiel = { [weak self, weak dec] echantillons, debut, gen in
                DispatchQueue.main.async {
                    // une seule requête Whisper à la fois, et la phrase finie passe toujours avant
                    guard let self, let dec, self.vifArabeDirect, !self.partielEnCours, self.transcripteurDirect != nil, !self.enPause,
                          self.langueForcee == "ar", self.lienTele != nil else { return }
                    self.partielEnCours = true
                    let fin = debut + Double(echantillons.count) / 16000
                    Task { await self.traiterArabeDirect(echantillons, gen: gen, dec: dec, fin: fin) }
                }
            }
        } else if r.partiels {
            dec.partiel = { [weak self, weak dec] echantillons, debut, gen in
                DispatchQueue.main.async {
                    guard let self, let dec, !self.partielEnCours, self.nllbPret || self.traductions == 0, !self.enPause else { return }
                    self.partielEnCours = true
                    Task { await self.traiterPartiel(echantillons, debut: debut, gen: gen, dec: dec) }
                }
            }
        }
        decoupeur = dec
        return dec
    }

    // Arabe en direct : on retranscrit le morceau en cours ; les mots identiques à la version précédente sont « confirmés »
    var directGen = -1, directMots: [String] = []
    func traiterArabeDirect(_ s: [Float], gen: Int, dec: Decoupeur, fin: Double) async {
        defer { DispatchQueue.main.async { self.partielEnCours = false } }
        guard let tr = transcripteurDirect else { return }
        let texte: String
        let tw0 = maintenant()
        do { texte = try await tr.transcrireMinute(s, langue: "ar", delai: 3).texte } catch { return }
        let tW = maintenant() - tw0
        guard let propre = Filtre.nettoyer(texte, precedent: "", langue: "ar") else { return }
        await MainActor.run {
            guard dec.generation == gen else { return }   // morceau déjà coupé : le final arrive
            journal.log(String(format: "arabe direct %.1f s après le dernier mot (whisper %.2f) | %@", maintenant() - fin, tW, propre))
            lancerFrancaisDirect(propre, gen: gen, fin: fin)
            let mots = propre.split(separator: " ").map(String.init)
            var k = 0
            if gen == directGen { while k < min(mots.count, directMots.count), mots[k] == directMots[k] { k += 1 } }
            directGen = gen; directMots = mots
            lienTele?.envoyerDirect(stable: mots[..<k].joined(separator: " "), hypothese: mots[k...].joined(separator: " "))
        }
    }

    func traiterPartiel(_ s: [Float], debut: Double, gen: Int, dec: Decoupeur) async {
        defer { DispatchQueue.main.async { self.partielEnCours = false } }
        guard let tr = transcripteur, session != nil else { return }
        let lg = await MainActor.run { langueForcee }
        let texte: String
        do { texte = try await tr.transcrireMinute(s, langue: lg, delai: 4).texte }
        catch { if (error as? URLError)?.code == .timedOut { await relancerWhisper() }; return }
        guard let propre = Filtre.nettoyer(texte, precedent: precedent, langue: lg) else { return }
        var fr = await traduireVite(propre, de: lg)
        if fr == nil, await MainActor.run(body: { traductions == 0 }) { fr = await traduire(propre, de: lg) }
        guard let fr else { return }
        await MainActor.run {
            guard dec.generation == gen, gen >= self.genAffichee else { return }   // phrase déjà finie : le final s'affiche
            self.genAffichee = gen
            self.montrer(fr: fr, ar: propre, duree: 3.5)
            self.journal.log(String(format: "partiel %.1f s après le début de la parole | %@", maintenant() - debut, fr))
        }
    }

    // Affiche sur le Mac (bandeau) et/ou sur la télé
    var ligneAvant = "", ligneAvantA = 0.0
    var teleAffichA = 0.0, teleTexte = "", teleAttente: String?, teleEnvoiPrevu = false
    @MainActor func montrer(fr: String, ar: String, info: Bool = false, duree: Double? = nil) {
        var d = duree ?? min(9, max(3.5, 2.0 + Double(fr.count) * 0.06))
        var fr = fr
        if let l = lienTele, r.direct, !r.partiels, !info {   // la télé fait remonter les lignes elle-même (style YouTube)
            let a = (r.arabe || vifArabeDirect) ? ar : ""   // français seul par défaut
            // temps de lecture : un sous-titre reste au moins 1,5 s ; ce qui arrive avant attend, regroupé avec ce qui attend
            // déjà (jamais avec la phrase affichée : la télé la garde au-dessus, elle s'afficherait deux fois)
            let t = maintenant(), reste = teleAffichA + 1.5 - t
            if reste <= 0 && teleAttente == nil { teleAffichA = t; teleTexte = fr; l.envoyer(fr: fr, ar: a, info: false, duree: 8, ajout: true); return }
            if let p = teleAttente, (p + " " + fr).count <= 84 { teleAttente = p + " " + fr }
            else { teleAttente = fr }
            if !teleEnvoiPrevu {
                teleEnvoiPrevu = true
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, reste)) { [weak self] in
                    guard let self, let p = self.teleAttente else { return }
                    self.teleEnvoiPrevu = false; self.teleAttente = nil
                    self.teleAffichA = maintenant(); self.teleTexte = p
                    self.lienTele?.envoyer(fr: p, ar: "", info: false, duree: 8, ajout: true)
                }
            }
            return
        }
        if r.direct && !r.partiels && !info { d = 4.5 }   // les lignes remontent d'elles-mêmes (Bandeau.afficher)
        if let l = lienTele { l.envoyer(fr: fr, ar: r.arabe ? ar : "", info: info, duree: d) }
        else { bandeau.afficher(fr: fr, ar: ar, info: info, duree: d) }
    }

    // Réglages modifiables sans relancer : ~/SousTitresSyrie/reglages-tele.txt (lu toutes les 3 s), lignes « clé=valeur » :
    // arabe_direct=0/1, fr_direct=0/1, max=2.5 (durée max d'un morceau, s), min=1.2, pause=200 (ms)
    var vifArabeDirect = true, vifFrDirect = true, vifTexte = ""
    nonisolated(unsafe) var vifConfiance = 0.38
    var glossaire = Glossaire(), glossaireTexte = ""
    @MainActor func lireReglagesVifs() {
        let g = (try? String(contentsOf: dossier.appendingPathComponent("glossaire.txt"), encoding: .utf8)) ?? ""
        if g != glossaireTexte {
            glossaireTexte = g; glossaire = Glossaire(texte: g)
            journal.log("Glossaire : \(glossaire.compte) mots")
        }
        let url = dossier.appendingPathComponent("reglages-tele.txt")
        let t = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard t != vifTexte else { return }
        vifTexte = t
        var kv: [String: String] = [:]
        for l in t.split(separator: "\n") { let p = l.split(separator: "=", maxSplits: 1); if p.count == 2 { kv[p[0].trimmingCharacters(in: .whitespaces)] = p[1].trimmingCharacters(in: .whitespaces) } }
        vifArabeDirect = kv["arabe_direct"] != "0"
        vifFrDirect = kv["fr_direct"] != "0"
        if let v = kv["confiance"].flatMap(Double.init), v > 0, v < 2 { vifConfiance = v }
        if let v = kv["position"].flatMap(Double.init), v >= 0, v <= 60 { LienTele.position = v }
        if let d = decoupeur {
            if let v = kv["max"].flatMap(Double.init), v >= 0.8 { d.r.maxSec = v }
            if let v = kv["min"].flatMap(Double.init), v >= 0.3 { d.r.minSec = v }
            if let v = kv["pause"].flatMap(Int.init), v >= 60 { d.r.pauseMs = v }
            journal.log("Réglages à chaud : arabe direct \(vifArabeDirect), fr direct \(vifFrDirect), max \(d.r.maxSec), min \(d.r.minSec), pause \(d.r.pauseMs)")
        }
    }

    // Mode télé : la Freebox envoie son son, on lui renvoie les sous-titres
    func demarrerTele() async {
        DispatchQueue.main.async {
            Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lireReglagesVifs() } }
        }
        let dec = nouveauDecoupeur()
        let lien = LienTele(journal: journal)
        lien.surAudio = { s in dec.pousser(s) }
        lien.surSens = { [weak self] sens in DispatchQueue.main.async { MainActor.assumeIsolated { self?.changerSens(sens) } } }
        var arretPrevu: DispatchWorkItem?
        lien.surConnexion = { [weak self] in
            guard let self else { return }
            arretPrevu?.cancel()
            Task {
                if self.serveur?.isRunning != true {
                    lien.envoyer(fr: "Sous-titres : chargement…", ar: "", info: true, duree: 8)
                    if await self.lancerServeur() {
                        await self.lancerNLLB()
                        lien.envoyer(fr: "Sous-titres FR prêts", ar: "", info: true, duree: 3)
                    }
                }
                await self.lancerAya()      // ≈ 10 s de chargement ; NLLB traduit en attendant
            }
        }
        lien.surDeconnexion = { [weak self] in
            DispatchQueue.main.async { self?.ayaContexte = [] }   // autre épisode probable : contexte repart de zéro
            dec.vider()          // phrase coupée par la déconnexion : jetée, pour ne pas l'afficher en retard à la reconnexion
            let w = DispatchWorkItem { self?.arreterServeur() }
            arretPrevu = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: w)
        }
        await MainActor.run { lienTele = lien }
        lien.demarrer()
        journal.log("Mode télé actif : en attente du son de la Freebox")
    }

    // Démarre la capture ; en cas d'échec (écran changé, AirScreen, verrouillage…) réessaie toutes les 3 s
    func lancerCapture(_ cap: Capture, premiere: Bool) async {
        var essais = 0
        while true {
            do {
                if !premiere || essais > 0 { cap.arreter(); try? await Task.sleep(nanoseconds: 3_000_000_000) }
                try await cap.demarrer(ecran: r.ecran)
                journal.log("Capture audio démarrée")
                await message(premiere ? "Sous-titres prêts — lancez la vidéo. Pour arrêter : ⌃⌥Q ou clic sur l’icône du Dock" : "Sous-titres repris", duree: premiere ? 10 : 4)
                return
            } catch {
                essais += 1
                journal.log("Échec capture (essai \(essais)) : \(error.localizedDescription)")
                if (error as NSError).code == -3801 {
                    await message("Autorisez « SousTitres » : Réglages Système › Confidentialité et sécurité › Enregistrement de l'écran et de l'audio système, puis relancez", duree: 120)
                } else if essais == 1 {
                    await message("Son indisponible — nouvelle tentative…", duree: 4)
                }
            }
        }
    }

    // Traduction optionnelle par Gemma 3 4B (llama.cpp, local) : plus naturelle mais invente parfois
    let urlGemma = URL(string: "http://127.0.0.1:8179")!
    func demarrerGemma() async {
        let modele = dossier.appendingPathComponent("modeles/gemma-3-4b-it-Q4_K_M.gguf").path
        await nettoyerOrphelin(port: 8179)
        if await serveurPret(urlGemma.appendingPathComponent("health")) { return }
        guard FileManager.default.fileExists(atPath: modele) else {
            journal.log("Modèle Gemma absent : traduction Apple utilisée"); r.gemma = false; return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
        p.arguments = ["-m", modele, "--host", "127.0.0.1", "--port", "8179", "-ngl", "99", "-c", "4096"]
        let logURL = dossier.appendingPathComponent("journaux/llama-server.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: logURL) { p.standardOutput = h; p.standardError = h }
        garder(p)
        do { try p.run() } catch { r.gemma = false; return }
        serveurGemma = p
        for _ in 0..<120 { if await serveurPret(urlGemma.appendingPathComponent("health")) { journal.log("Gemma prêt"); return }; try? await Task.sleep(nanoseconds: 500_000_000) }
        r.gemma = false
    }

    func traduireGemma(_ ar: String) async throws -> String {
        let contexte = historique.isEmpty ? "" : "Répliques précédentes (contexte) :\n" + historique.joined(separator: "\n") + "\n\n"
        let corps: [String: Any] = [
            "messages": [
                ["role": "system", "content": "Tu traduis en direct les dialogues d'une série syrienne (dialecte de Damas). Traduis la réplique arabe en français naturel et court, comme un sous-titre. Réponds uniquement par la traduction. Si la phrase est confuse, traduis au mieux sans inventer."],
                ["role": "user", "content": contexte + "Réplique à traduire : " + ar]],
            "temperature": 0.2, "max_tokens": 80]
        var req = URLRequest(url: urlGemma.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"; req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: corps)
        let (d, _) = try await URLSession.shared.data(for: req)
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        let c = ((j?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
        let t = c.trimmingCharacters(in: .whitespacesAndNewlines)
        // si le modèle a recopié l'arabe, on rejette
        if t.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) { return "" }
        return t
    }

    func traiter(_ m: Morceau, transcripteur: Transcripteur, session: TranslationSession) async {
        let duree = Double(m.echantillons.count) / 16000
        func csv(_ tW: Double, _ tT: Double, _ tA: Double, _ statut: String, _ a: String, _ f: String) {
            func n(_ x: Double) -> String { x < 0 ? "" : String(format: "%.2f", x) }
            let propre = { (s: String) in s.replacingOccurrences(of: ";", with: ",").replacingOccurrences(of: "\n", with: " ") }
            journal.ligneCSV([n(m.debutParole), n(m.coupe), n(tW), n(tT), n(tA), String(format: "%.2f", duree), statut, propre(a), propre(f)].joined(separator: ";"))
        }
        if maintenant() - m.coupe > r.retardMax { csv(-1, -1, -1, "saute_retard", "", ""); journal.log("morceau sauté (retard)"); return }
        if r.direct, r.partiels, projection == nil {
            // une phrase plus récente est déjà à l'écran : inutile d'occuper Whisper avec celle-ci
            if await MainActor.run(body: { m.generation < genAffichee || (decoupeur?.generation ?? 0) > m.generation + 1 }) {
                csv(-1, -1, -1, "depasse", "", ""); return
            }
        }
        var texte: String
        var segDebut = 0.0, segFin = duree
        var lg = await MainActor.run { langueForcee }
        compteurFinals += 1
        let tW0 = maintenant()
        let detecter = r.sens == "auto" && (compteurFinals % 4 == 1 || votesAutre > 0)
        do {
            // de temps en temps (coûteux), Whisper détecte la langue de la réplique (arabe ou français)
            let ctx = ""        // la phrase précédente en contexte favorisait les répétitions (mesuré le 3/12)
            var res = try await transcripteur.transcrireMinute(m.echantillons, langue: detecter ? "auto" : lg, delai: r.direct ? 5 : 10, contexte: ctx)
            if detecter {
                let det = await langueDe(res.langue, proba: res.proba)
                if res.langue != "ar" && res.langue != "fr" {      // ni arabe ni français : on refait dans la langue courante
                    res = try await transcripteur.transcrireMinute(m.echantillons, langue: det)
                }
                lg = det
            }
            texte = res.texte; segDebut = res.debut; segFin = res.fin
            await MainActor.run { echecsWhisper = 0 }
        } catch {
            journal.log("Erreur whisper : \(error.localizedDescription)"); csv(-1, -1, -1, "erreur_whisper", "", "")
            if (error as? URLError)?.code == .timedOut { await relancerWhisper() }
            return
        }
        let infoW = Transcripteur.dernierInfo, lpW = Transcripteur.dernierLP
        // Anglais (jurés, mots repris) : le modèle dialectal l'écrit en lettres arabes, et ne sait plus détecter la langue.
        // Réplique suspecte → second passage en anglais imposé : l'anglais y sort en lettres latines, l'arabe reste en arabe.
        var anglais = false
        if r.direct, lg == "ar", !texte.isEmpty, Filtre.anglaisProbable(texte, lp: lpW, seuil: vifConfiance),
           let en = try? await transcripteur.transcrireMinute(m.echantillons, langue: "en", delai: 4) {
            let latA = Filtre.partLatine(texte), latE = Filtre.partLatine(en.texte)
            let bas = en.texte.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
            let fausse = Filtre.faussesPhrasesAnglaises.contains(bas) || en.texte.split(separator: " ").count < 2
            // sur du bruit ou de l'arabe mal entendu, l'anglais imposé invente aussi (« All the way to the way ») :
            // on ne le garde que si Whisper en est nettement plus sûr que de l'arabe (1er essai en direct le 3/12)
            let lpE = Transcripteur.dernierLP
            let latinOk = latE >= 0.6 || (latE >= latA + 0.3 && latE >= 0.3)
            // l'anglais écrit en lettres arabes a à peu près autant de mots que sa version en lettres latines
            let nA = Double(texte.split(separator: " ").count), nE = Double(en.texte.split(separator: " ").count)
            let memeLongueur = nE >= nA * 0.5 && nE <= nA * 2 + 1
            if !fausse, latinOk, memeLongueur, lpE > -0.3, lpE > lpW + 0.1 {
                journal.log(String(format: "anglais reconnu (en %.2f, ar %.2f) | ", lpE, lpW) + "\(texte) → \(en.texte)")
                texte = en.texte; anglais = true
            } else if latinOk {
                journal.log(String(format: "anglais écarté (en %.2f, ar %.2f) | ", lpE, lpW) + "\(texte) → \(en.texte)")
            }
        }
        let tW = maintenant()
        // réplique courte mal entendue (confiance basse) : le plus souvent de la musique ou du bruit pris pour des mots
        let nMots = texte.split(separator: " ").count
        // mesuré le 3/12 (1340 répliques) : sous −0,38, les répliques courtes sont presque toutes du charabia, qu'Aya habillait d'un sens inventé
        let seuilConf = vifConfiance
        let douteux = r.direct && lg == "ar" && !anglais && ((lpW < -seuilConf && nMots <= 7) || (lpW < -0.5 && nMots <= 10))
        guard !douteux, let propre = Filtre.nettoyer(texte, precedent: precedent, langue: anglais ? "fr" : lg) else {   // « fr » : contrôle en lettres latines
            if !texte.isEmpty { journal.log("filtré\(douteux ? " (confiance basse)" : "") [\(infoW)] | \(texte)") }
            csv(tW, -1, -1, texte.isEmpty ? "vide" : "filtre", texte, ""); return
        }
        precedent = propre
        // en direct : la traduction se fait à côté, pour que Whisper passe aussitôt au morceau suivant
        // (sinon, sur une parole continue, chaque morceau attend la traduction du précédent et le retard s'accumule)
        let suite = { [self] () async -> Void in
        var tr = ""
        if r.gemma, lg == "ar", let g = try? await traduireGemma(propre), !g.isEmpty { tr = g }
        if tr.isEmpty, let f = await traduireAya(propre, de: lg) { tr = f }    // traduction précise (Aya), télé et Mac
        if tr.isEmpty, anglais { tr = propre }                                           // anglais : NLLB/Apple ne savent pas (arabe → français), on l'affiche tel quel
        if tr.isEmpty, r.direct, let f = await traduireVite(propre, de: lg) { tr = f }   // secours : traduction rapide (NLLB)
        if tr.isEmpty {
            if let f = await traduire(propre, de: lg) { tr = f } else { journal.log("Erreur traduction") }
        }
        if tr == "…" { csv(tW, maintenant(), -1, "sans_sens", propre, ""); return }   // Aya : réplique incompréhensible, rien à l'écran
        historique.append(propre); if historique.count > 3 { historique.removeFirst() }
        let francais = tr
        let tT = maintenant()
        let texteFr = francais.isEmpty ? "(\(propre))" : francais
        var marge = ""
        if let p = projection {
            let debut = m.debutParole + segDebut + horloge0
            let fin = m.debutParole + max(segFin, segDebut + 0.5) + horloge0
            p.ajouter(SousTitre(debut: debut, fin: fin, fr: texteFr, ar: propre))
            marge = String(format: "%.2f", debut + r.avance - CACurrentMediaTime())
        } else {
            await MainActor.run {
                // ne pas écraser une phrase plus récente déjà affichée
                let frais = !r.direct || maintenant() - m.coupe < 4.5
                if m.generation >= genAffichee && frais {
                    genAffichee = m.generation; finaleAffichee = m.generation
                    if affichageGen != m.generation { affichageA = maintenant() }
                    affichageGen = m.generation
                    montrer(fr: texteFr, ar: propre)
                }
                else { journal.log(String(format: "NON affiché (%@, %.1f s après la coupe) | %@", frais ? "phrase plus récente déjà là" : "trop tard", maintenant() - m.coupe, texteFr)) }
            }
        }
        let tA = maintenant()
        csv(tW, tT, tA, "ok" + (marge.isEmpty ? "" : " marge=\(marge)"), propre, francais)
        journal.log(String(format: "délai %.1f s (parole→écran), %.1f s après la fin de l'audio (whisper %.2f) [%@] | %@ → %@", tA - m.debutParole, tA - m.coupe, tW - tW0, infoW, propre, francais))
        }
        if r.direct && projection == nil { Task { await suite() } } else { await suite() }
    }
}

@main struct Principal {
    static let delegue = Appli()
    static func main() {
        let app = NSApplication.shared
        app.delegate = delegue
        app.setActivationPolicy(.regular)   // icône dans le Dock tant que ça tourne (clic = arrêter)
        app.run()
    }
}
