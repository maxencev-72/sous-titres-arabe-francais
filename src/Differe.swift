// Mode différé universel : l'image et le son de n'importe quelle appli sont rejoués avec L secondes
// de retard, ce qui laisse le temps de transcrire et traduire ; les sous-titres apparaissent pile au
// moment de la réplique.
//  - Son : « tap » Core Audio global (toutes les applis sauf celle-ci), coupé à la source pendant la capture,
//          puis rejoué en différé par AVSampleBufferAudioRenderer.
//  - Image : ScreenCaptureKit (écran entier, sauf nos fenêtres) → H.264 matériel → AVSampleBufferDisplayLayer.
//  - Une seule horloge : AVSampleBufferRenderSynchronizer réglé sur (horloge hôte − L).

import Cocoa
import AVFoundation
import CoreAudio
import CoreMedia
import ScreenCaptureKit
import VideoToolbox
import QuartzCore

func secondesHote(_ h: UInt64) -> Double {
    var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
    return Double(h) * Double(tb.numer) / Double(tb.denom) / 1e9
}

struct SousTitre { let debut: Double; let fin: Double; let fr: String; let ar: String }   // horloge hôte (s)

func erreur(_ quoi: String, _ st: OSStatus) -> NSError {
    NSError(domain: "SousTitres", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "\(quoi) (code \(st))"])
}

// MARK: - Conversion vers 16 kHz mono pour Whisper

final class Convertisseur16k {
    var conv: AVAudioConverter?
    let sortie = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    func convertir(_ pcm: AVAudioPCMBuffer) -> [Float] {
        if conv == nil || conv!.inputFormat != pcm.format {
            conv = AVAudioConverter(from: pcm.format, to: sortie); conv?.downmix = true
        }
        guard let c = conv else { return [] }
        let cap = AVAudioFrameCount(Double(pcm.frameLength) * 16000 / pcm.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: sortie, frameCapacity: cap) else { return [] }
        var donne = false
        var err: NSError?
        c.convert(to: out, error: &err) { _, st in
            if donne { st.pointee = .noDataNow; return nil }
            donne = true; st.pointee = .haveData; return pcm
        }
        guard let p = out.floatChannelData, out.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

// MARK: - Tap Core Audio global (son de toutes les applis, coupé à la source)

final class TapAudio {
    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggID = AudioObjectID(kAudioObjectUnknown)
    var procID: AudioDeviceIOProcID?
    var format = AudioStreamBasicDescription()
    let file = DispatchQueue(label: "tap.audio", qos: .userInteractive)
    var surTampon: ((UnsafePointer<AudioBufferList>, UInt32, UInt64) -> Void)?

    private func propriete<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ val: inout T) -> OSStatus {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var t = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &t, &val)
    }

    func uidSortie() -> String? {
        var dev = AudioDeviceID(0)
        guard propriete(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &dev) == noErr else { return nil }
        var uid: Unmanaged<CFString>?
        guard propriete(dev, kAudioDevicePropertyDeviceUID, &uid) == noErr, let u = uid else { return nil }
        return u.takeRetainedValue() as String
    }

    func demarrer() throws {
        // notre propre processus est exclu : sinon le son différé serait lui-même coupé
        var pid = getpid()
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var moi = AudioObjectID(kAudioObjectUnknown)
        var taille = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &pid, &taille, &moi)
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: moi != kAudioObjectUnknown ? [moi] : [])
        desc.uuid = UUID()
        desc.name = "SousTitres"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        var st = AudioHardwareCreateProcessTap(desc, &tapID)
        guard st == noErr else { throw erreur("Création du tap audio impossible", st) }
        st = propriete(tapID, kAudioTapPropertyFormat, &format)
        guard st == noErr else { throw erreur("Format du tap illisible", st) }

        func agregat(avecSortie: Bool) -> OSStatus {
            var d: [String: Any] = [
                kAudioAggregateDeviceNameKey: "SousTitres-Tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]]]
            if avecSortie, let u = uidSortie() {
                d[kAudioAggregateDeviceMainSubDeviceKey] = u
                d[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: u]]
            }
            return AudioHardwareCreateAggregateDevice(d as CFDictionary, &aggID)
        }
        st = agregat(avecSortie: true)
        if st != noErr { st = agregat(avecSortie: false) }
        guard st == noErr else { throw erreur("Périphérique audio agrégé impossible", st) }

        let bpf = format.mBytesPerFrame
        st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, file) { [weak self] _, entree, tEntree, _, _ in
            guard let self, bpf > 0 else { return }
            let n = entree.pointee.mBuffers.mDataByteSize / bpf
            if n > 0 { self.surTampon?(entree, n, tEntree.pointee.mHostTime) }
        }
        guard st == noErr else { throw erreur("Lecture du tap impossible", st) }
        st = AudioDeviceStart(aggID, procID)
        guard st == noErr else { throw erreur("Démarrage du tap impossible (autorisation « audio » refusée ?)", st) }
    }

    func arreter() {
        if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p); procID = nil }
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = kAudioObjectUnknown }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = kAudioObjectUnknown }
    }
}

// MARK: - Projection différée (image + son + sous-titres)

final class ProjectionDifferee: NSObject, SCStreamOutput, SCStreamDelegate {
    let L: Double
    let journal: Journal
    var panneau: NSPanel!
    let vue = VueSousTitres()
    let couche = AVSampleBufferDisplayLayer()
    let rendu = AVSampleBufferAudioRenderer()
    let synchro = AVSampleBufferRenderSynchronizer()
    let tap = TapAudio()
    let conv = Convertisseur16k()
    var fluxVideo: SCStream?
    var session: VTCompressionSession?
    var dims = (0, 0)
    let fileCapture = DispatchQueue(label: "video.capture", qos: .userInteractive)
    let fileV = DispatchQueue(label: "video.rendu")
    let fileA = DispatchQueue(label: "audio.rendu")
    var attenteVideo: [CMSampleBuffer] = []
    var attenteAudio: [CMSampleBuffer] = []
    var formatAudio: CMAudioFormatDescription?
    var formatAV: AVAudioFormat?
    var sousTitres: [SousTitre] = []
    var debutHote = 0.0
    var messageTexte = ""
    var messageJusqua = 0.0
    var minuterie: Timer?
    var ecran: NSScreen
    var surAudio16k: (([Float], Double) -> Void)?
    var imagesRecues = 0, imagesEncodees = 0
    var ecartHorlogeLog = false
    // détection d'image noire (vidéo protégée) : tout noir pendant ~7 s alors que le son joue
    var surEcranNoir: (() -> Void)?
    var sonJusqua = 0.0
    var noirDepuis: Double?
    var noirSignale = false
    var arretee = false

    init(L: Double, ecranIndex: Int, taille: CGFloat, arabe: Bool, journal: Journal) {
        self.L = L; self.journal = journal
        let ecrans = NSScreen.screens
        ecran = ecrans.indices.contains(ecranIndex) ? ecrans[ecranIndex] : (NSScreen.main ?? ecrans[0])
        super.init()
        vue.taille = taille > 0 ? taille : max(34, ecran.frame.height * 0.055)
        vue.arabe = arabe
    }

    @MainActor func creerFenetre() {
        let f = ecran.frame
        let p = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)   // sous le Dock : il reste visible et cliquable
        p.isOpaque = true
        p.backgroundColor = .black
        p.hasShadow = false
        p.ignoresMouseEvents = true                         // les clics passent à l'appli dessous
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        let racine = NSView(frame: NSRect(origin: .zero, size: f.size))
        racine.wantsLayer = true
        racine.layer?.backgroundColor = NSColor.black.cgColor
        couche.frame = racine.bounds
        couche.videoGravity = .resizeAspect
        couche.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        racine.layer?.addSublayer(couche)
        let hauteur = f.height * 0.4
        vue.frame = NSRect(x: 0, y: f.height * 0.045, width: f.width, height: hauteur)
        vue.wantsLayer = true
        racine.addSubview(vue)
        p.contentView = racine
        p.setFrame(f, display: true)
        p.orderFrontRegardless()
        panneau = p
        minuterie = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in self?.rafraichir() }
    }

    func message(_ t: String, duree: Double) {
        DispatchQueue.main.async { self.messageTexte = t; self.messageJusqua = CACurrentMediaTime() + duree }
    }

    func ajouter(_ s: SousTitre) {
        DispatchQueue.main.async {
            self.sousTitres.append(s)
            self.sousTitres.sort { $0.debut < $1.debut }
            if self.sousTitres.count > 400 { self.sousTitres.removeFirst(100) }
        }
    }

    var cleAffichee = ""
    @MainActor func rafraichir() {
        let t = synchro.currentTime().seconds
        var fr = "", ar = "", info = false, avant = ""
        if let i = sousTitres.lastIndex(where: { $0.debut <= t + 0.05 }) {
            let s = sousTitres[i]
            let suivant = i + 1 < sousTitres.count ? sousTitres[i + 1].debut : .infinity
            let lecture = 1.6 + 0.055 * Double(s.fr.count)
            let finAff = min(suivant, max(s.fin + 0.7, s.debut + lecture), s.debut + 9)
            if t < finAff {
                fr = s.fr; ar = s.ar
                // style YouTube : la fin de la réplique d'avant reste au-dessus si elle vient juste de finir
                if i > 0, s.debut - sousTitres[i - 1].fin < 3 { avant = sousTitres[i - 1].fr }
            }
        }
        let maintenant = CACurrentMediaTime()
        if fr.isEmpty {
            let restant = debutHote + L - maintenant
            if debutHote > 0 && restant > 0 {
                fr = "Préparation des sous-titres… \(Int(restant.rounded(.up))) s — pour arrêter : ⌃⌥Q ou clic sur l'icône du Dock"; info = true
            } else if maintenant < messageJusqua { fr = messageTexte; info = true }
        }
        let cle = avant + "\u{1}" + fr
        if cle != cleAffichee || ar != vue.ar || info != vue.info {
            cleAffichee = cle
            let l = (avant.isEmpty ? [] : vue.couper(avant)) + (fr.isEmpty ? [] : vue.couper(fr))
            vue.lignes = Array(l.suffix(Bandeau.lignesMax)); vue.ar = ar; vue.info = info; vue.needsDisplay = true
        }
    }

    // --- démarrage ---

    func demarrerSynchro() {
        synchro.delaysRateChangeUntilHasSufficientMediaData = false
        synchro.addRenderer(couche.sampleBufferRenderer)
        synchro.addRenderer(rendu)
        debutHote = CACurrentMediaTime()
        let hote = CMClockGetTime(CMClockGetHostTimeClock())
        synchro.setRate(1, time: CMTimeSubtract(hote, CMTime(seconds: L, preferredTimescale: 1_000_000_000)), atHostTime: hote)
        couche.sampleBufferRenderer.requestMediaDataWhenReady(on: fileV) { [weak self] in self?.alimenterVideo() }
        rendu.requestMediaDataWhenReady(on: fileA) { [weak self] in self?.alimenterAudio() }
    }

    func demarrerSon() throws {
        tap.surTampon = { [weak self] abl, n, hote in self?.recevoirAudio(abl, n, hote) }
        try tap.demarrer()
        var asbd = tap.format
        formatAV = AVAudioFormat(streamDescription: &asbd)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &formatAudio)
        journal.log("Tap audio démarré : \(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) canaux")
    }

    func recevoirAudio(_ abl: UnsafePointer<AudioBufferList>, _ n: UInt32, _ hote: UInt64) {
        guard let fd = formatAudio, let fav = formatAV else { return }
        // 1. copie pour la lecture différée
        var sb: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(tap.format.mSampleRate)),
                                        presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(hote), decodeTimeStamp: .invalid)
        if CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                formatDescription: fd, sampleCount: CMItemCount(n), sampleTimingEntryCount: 1,
                                sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sb) == noErr,
           let s = sb, CMSampleBufferSetDataBufferFromAudioBufferList(s, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: abl) == noErr {
            fileA.async { self.attenteAudio.append(s); self.alimenterAudio() }
        }
        // 2. vers Whisper (16 kHz mono)
        if let pcm = AVAudioPCMBuffer(pcmFormat: fav, bufferListNoCopy: abl, deallocator: nil) {
            pcm.frameLength = n
            let s16 = conv.convertir(pcm)
            if let m = s16.lazy.map({ abs($0) }).max(), m > 0.01 { sonJusqua = CACurrentMediaTime() + 1.0 }
            let tFin = secondesHote(hote) + Double(n) / tap.format.mSampleRate - horloge0
            surAudio16k?(s16, tFin)
        }
    }

    func alimenterAudio() {
        var i = 0
        while i < attenteAudio.count && rendu.isReadyForMoreMediaData { rendu.enqueue(attenteAudio[i]); i += 1 }
        if i > 0 { attenteAudio.removeFirst(i) }
    }

    func alimenterVideo() {
        let v = couche.sampleBufferRenderer
        if v.status == .failed {
            journal.log("Affichage vidéo en échec : \(v.error?.localizedDescription ?? "?") — réinitialisation")
            v.flush()
        }
        var i = 0
        while i < attenteVideo.count && v.isReadyForMoreMediaData { v.enqueue(attenteVideo[i]); i += 1 }
        if i > 0 { attenteVideo.removeFirst(i) }
    }

    func demarrerVideo() async throws {
        let contenu = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let idEcran = (ecran.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        guard let d = contenu.displays.first(where: { $0.displayID == idEcran }) ?? contenu.displays.first else {
            throw NSError(domain: "SousTitres", code: 2, userInfo: [NSLocalizedDescriptionKey: "Aucun écran à capturer"])
        }
        let moi = contenu.applications.filter { $0.processID == getpid() }
        let filtre = SCContentFilter(display: d, excludingApplications: moi, exceptingWindows: [])
        let c = SCStreamConfiguration()
        let largeur = min(1920, d.width * 2)
        c.width = largeur & ~1
        c.height = Int(Double(largeur) * Double(d.height) / Double(d.width)) & ~1
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.showsCursor = false
        c.queueDepth = 6
        c.capturesAudio = false
        let f = SCStream(filter: filtre, configuration: c, delegate: self)
        try f.addStreamOutput(self, type: .screen, sampleHandlerQueue: fileCapture)
        try await f.startCapture()
        fluxVideo = f
        journal.log("Capture vidéo démarrée : \(c.width)×\(c.height) (exclut \(moi.count) appli)")
    }

    var surErreurVideo: ((Error) -> Void)?
    func stream(_ stream: SCStream, didStopWithError error: Error) { surErreurVideo?(error) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let brut = att.first?[.status] as? Int, SCFrameStatus(rawValue: brut) == .complete,
              let pb = sb.imageBuffer else { return }
        let pts = sb.presentationTimeStamp
        imagesRecues += 1
        if !ecartHorlogeLog {
            ecartHorlogeLog = true
            journal.log(String(format: "Horloge image − horloge hôte = %.3f s", pts.seconds - CACurrentMediaTime()))
        }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        if imagesRecues % 15 == 0 { verifierNoir(pb) }
        if session == nil || dims != (w, h) { creerSession(w, h) }
        guard let s = session else { return }
        VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: nil, infoFlagsOut: nil) { [weak self] st, _, sortie in
            guard let self, st == noErr, let sortie else { return }
            self.imagesEncodees += 1
            self.fileV.async { self.attenteVideo.append(sortie); self.alimenterVideo() }
        }
    }

    // Luminance max du centre de l'image (plan Y du 420v) ; < 30 partout = image noire
    func verifierNoir(_ pb: CVPixelBuffer) {
        guard !noirSignale, CVPixelBufferGetPlaneCount(pb) >= 1 else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let ligne = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let o = base.assumingMemoryBound(to: UInt8.self)
        var maxY: UInt8 = 0
        for j in 0..<24 {
            let y = h / 5 + j * (h * 3 / 5) / 24
            for i in 0..<40 {
                let x = w / 5 + i * (w * 3 / 5) / 40
                maxY = max(maxY, o[y * ligne + x])
            }
        }
        let t = CACurrentMediaTime()
        if maxY < 30 && t < sonJusqua {
            if noirDepuis == nil { noirDepuis = t }
            if t - noirDepuis! > 7 {
                noirSignale = true
                journal.log("Image noire depuis 7 s avec du son (vidéo protégée ?) → bascule en mode direct")
                surEcranNoir?()
            }
        } else { noirDepuis = nil }
    }

    func creerSession(_ w: Int, _ h: Int) {
        if let s = session { VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate(s) }
        var s: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                            encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { journal.log("Encodeur vidéo impossible (\(st))"); session = nil; return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 30 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: 12_000_000 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s; dims = (w, h)
        journal.log("Encodeur H.264 prêt : \(w)×\(h)")
    }

    func arreter() {
        arretee = true
        tap.arreter()
        fluxVideo?.stopCapture(completionHandler: nil); fluxVideo = nil
        if let s = session { VTCompressionSessionInvalidate(s); session = nil }
        DispatchQueue.main.async {
            self.minuterie?.invalidate()
            self.synchro.setRate(0, time: .zero)
            self.couche.sampleBufferRenderer.flush(); self.rendu.flush()
            self.panneau?.orderOut(nil); self.panneau = nil
        }
    }
}
