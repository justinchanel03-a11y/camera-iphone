import AVFoundation
import UIKit

/// Une qualité vidéo (définition + images par seconde). La liste proposée dans Réglages
/// est lue sur l'iPhone lui-même : un modèle récent peut offrir 4K 120 i/s, 1080p 240 i/s…
/// Toutes sont filmées en HEVC (comme l'app Appareil photo en « Haute efficacité »).
struct VideoQuality: Hashable, Identifiable {
    let width: Int32
    let height: Int32
    let fps: Double

    static let uhd60 = VideoQuality(width: 3840, height: 2160, fps: 60)
    static let resolutions: [(Int32, Int32)] = [(3840, 2160), (1920, 1080)]
    static let frameRates: [Double] = [240, 120, 100, 60, 50, 30, 25, 24]

    var id: String { rawValue }
    var rawValue: String { "\(width)x\(height)@\(Int(fps))" }

    init(width: Int32, height: Int32, fps: Double) {
        self.width = width; self.height = height; self.fps = fps
    }

    init?(rawValue: String) {
        let p = rawValue.split(whereSeparator: { $0 == "x" || $0 == "@" }).compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        self.init(width: Int32(p[0]), height: Int32(p[1]), fps: Double(p[2]))
    }

    var resolutionLabel: String { width >= 3840 ? "4K" : "\(height)p" }
    var label: String { "\(resolutionLabel) · \(Int(fps)) i/s" }

    /// Ordre de repli si la qualité demandée n'existe pas sur cet objectif :
    /// même définition à moins d'images, puis 1080p.
    var fallbacks: [VideoQuality] {
        var list = [self]
        for r in Self.resolutions where r.1 <= height {
            for f in Self.frameRates where f <= fps {
                let q = VideoQuality(width: r.0, height: r.1, fps: f)
                if !list.contains(q) { list.append(q) }
            }
        }
        return list
    }
}

/// Choix de l'objectif. « Automatique » laisse l'iPhone changer d'objectif quand on zoome
/// (comme l'app Appareil photo), ce qui peut faire un petit saut d'image pendant la prise.
/// Un objectif fixe n'en change jamais : zoom numérique uniquement, image parfaitement continue.
enum LensMode: String, CaseIterable, Identifiable {
    case auto, wide, ultraWide, tele

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatique (plusieurs objectifs)"
        case .wide: return "Grand-angle 1× uniquement"
        case .ultraWide: return "Ultra grand-angle 0,5× uniquement"
        case .tele: return "Téléobjectif uniquement"
        }
    }
    var deviceTypes: [AVCaptureDevice.DeviceType] {
        switch self {
        case .auto: return [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        case .wide: return [.builtInWideAngleCamera]
        case .ultraWide: return [.builtInUltraWideCamera]
        case .tele: return [.builtInTelephotoCamera]
        }
    }
}

/// Pilote la caméra avec AVFoundation : choix de l'objectif, du format (4K 60…), zoom et enregistrement.
final class CameraController: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var configured = false

    // État affiché par l'interface (toujours modifié sur le fil principal).
    @Published var isRunning = false
    @Published var isRecording = false
    @Published var recordingStart: Date?
    @Published var zoom: CGFloat = 1
    @Published var zoomRange: ClosedRange<CGFloat> = 1...5
    @Published var zoomMarks: [CGFloat] = [1, 2, 5]
    @Published var activeQuality: VideoQuality?
    @Published var availableQualities: [VideoQuality] = []
    @Published var availableLenses: [LensMode] = [.auto]
    @Published var cameraName = ""
    @Published var note: String?
    @Published var errorMessage: String?

    /// Appelé quand une vidéo est terminée (fichier temporaire).
    var onFinishedRecording: ((URL) -> Void)?

    /// Facteur entre le zoom de l'API (videoZoomFactor) et le zoom affiché (0,5× / 1× / 2×…).
    private var displayMultiplier: CGFloat = 1

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(runtimeError(_:)),
                                               name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    // MARK: - Démarrage

    func start(quality: VideoQuality, lens: LensMode) {
        Task {
            let videoOK = await AVCaptureDevice.requestAccess(for: .video)
            guard videoOK else {
                await MainActor.run {
                    self.errorMessage = "Accès à la caméra refusé. Autorise-le dans Réglages › Caméra 4K › Appareil photo."
                }
                return
            }
            let audioOK = await AVCaptureDevice.requestAccess(for: .audio)
            sessionQueue.async {
                self.configure(quality: quality, lens: lens, withAudio: audioOK)
                if !self.session.isRunning { self.session.startRunning() }
                let running = self.session.isRunning
                DispatchQueue.main.async {
                    self.isRunning = running
                    if !audioOK { self.note = "Micro refusé : vidéos sans son" }
                }
            }
        }
    }

    func change(quality: VideoQuality, lens: LensMode) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording else { return }
            self.configure(quality: quality, lens: lens, withAudio: self.audioInput != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        }
    }

    @objc private func runtimeError(_ n: Notification) {
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    // MARK: - Choix de l'objectif et du format

    /// Caméras arrière pour un mode d'objectif. En automatique : de la plus polyvalente à la plus simple ;
    /// une caméra « virtuelle » (Triple, Double grand-angle) passe d'un objectif à l'autre quand on zoome.
    private func backDevices(_ lens: LensMode) -> [AVCaptureDevice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: lens.deviceTypes, mediaType: .video, position: .back).devices
        return lens.deviceTypes.compactMap { t in found.first { $0.deviceType == t } }
    }

    /// Toutes les qualités que cet iPhone sait filmer avec ce mode d'objectif, de la meilleure à la plus simple.
    private func qualities(_ lens: LensMode) -> [VideoQuality] {
        let devices = backDevices(lens)
        var list: [VideoQuality] = []
        for r in VideoQuality.resolutions {
            for f in VideoQuality.frameRates {
                let q = VideoQuality(width: r.0, height: r.1, fps: f)
                if devices.contains(where: { bestFormat($0, q) != nil }) { list.append(q) }
            }
        }
        return list
    }

    /// Zoom affiché du téléobjectif (2×, 3×, 5×…), lu sur la caméra virtuelle qui le contient.
    private func telephotoDisplayZoom() -> CGFloat {
        let virt = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTripleCamera, .builtInDualCamera],
                                                    mediaType: .video, position: .back).devices
        for d in virt {
            guard let last = d.virtualDeviceSwitchOverVideoZoomFactors.last else { continue }
            let m: CGFloat = d.deviceType == .builtInTripleCamera ? 0.5 : 1
            return (CGFloat(truncating: last) * m).rounded()
        }
        return 2
    }

    private func bestFormat(_ d: AVCaptureDevice, _ q: VideoQuality) -> AVCaptureDevice.Format? {
        let candidates = d.formats.filter { f in
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return dims.width == q.width && dims.height == q.height &&
                f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= q.fps - 0.5 && $0.minFrameRate <= q.fps + 0.5 }
        }
        func score(_ f: AVCaptureDevice.Format) -> Int {
            var s = 0
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            if sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange { s += 4 }
            else if sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange { s += 3 }
            if f.isVideoStabilizationModeSupported(.cinematicExtended) { s += 2 }
            else if f.isVideoStabilizationModeSupported(.cinematic) { s += 1 }
            return s
        }
        return candidates.max { score($0) < score($1) }
    }

    /// Cherche d'abord la qualité exacte sur la caméra la plus polyvalente, puis se replie.
    private func pick(_ q: VideoQuality, _ lens: LensMode) -> (AVCaptureDevice, AVCaptureDevice.Format, VideoQuality)? {
        let devices = backDevices(lens)
        for alt in q.fallbacks {
            for d in devices {
                if let f = bestFormat(d, alt) { return (d, f, alt) }
            }
        }
        return nil
    }

    private func configure(quality: VideoQuality, lens requestedLens: LensMode, withAudio: Bool) {
        let lenses = LensMode.allCases.filter { !backDevices($0).isEmpty }
        // Objectif absent sur cet iPhone (ex. pas de téléobjectif) : on revient au grand-angle seul.
        let lens = lenses.contains(requestedLens) ? requestedLens : (lenses.contains(.wide) ? .wide : .auto)
        let list = qualities(lens)
        DispatchQueue.main.async {
            self.availableLenses = lenses
            self.availableQualities = list
        }
        guard let picked = pick(quality, lens) ?? list.first.flatMap({ pick($0, lens) }) else {
            DispatchQueue.main.async { self.errorMessage = "Aucune caméra arrière compatible trouvée." }
            return
        }
        let (d, format, got) = picked
        let previousDisplayZoom = DispatchQueue.main.sync { self.zoom }

        session.beginConfiguration()
        session.sessionPreset = .inputPriority

        if videoInput?.device != d {
            if let old = videoInput { session.removeInput(old) }
            do {
                let input = try AVCaptureDeviceInput(device: d)
                if session.canAddInput(input) { session.addInput(input); videoInput = input }
            } catch {
                session.commitConfiguration()
                DispatchQueue.main.async { self.errorMessage = "Impossible d’ouvrir la caméra : \(error.localizedDescription)" }
                return
            }
        }
        if withAudio, audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
           let ai = try? AVCaptureDeviceInput(device: mic), session.canAddInput(ai) {
            session.addInput(ai)
            audioInput = ai
        }
        if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        do {
            try d.lockForConfiguration()
            d.activeFormat = format
            let frame = CMTime(value: 1, timescale: CMTimeScale(got.fps.rounded()))
            d.activeVideoMinFrameDuration = frame
            d.activeVideoMaxFrameDuration = frame
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
        } catch {
            DispatchQueue.main.async { self.errorMessage = "Réglage de la caméra impossible : \(error.localizedDescription)" }
        }

        if let c = movieOutput.connection(with: .video) {
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .auto }
            if movieOutput.availableVideoCodecTypes.contains(.hevc) {
                movieOutput.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: c)
            }
        }
        session.commitConfiguration()

        device = d
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)

        // Zoom affiché comme dans l'app Appareil photo : sur une caméra qui inclut l'ultra grand-angle,
        // le zoom 1 de l'API correspond à « 0,5× ».
        var m: CGFloat = 1
        if d.deviceType == .builtInUltraWideCamera || d.constituentDevices.first?.deviceType == .builtInUltraWideCamera {
            m = 0.5
        } else if d.deviceType == .builtInTelephotoCamera {
            m = telephotoDisplayZoom()
        }
        displayMultiplier = m
        let switchOvers = d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) * m }
        let lo = d.minAvailableVideoZoomFactor * m
        let tele = max(1, switchOvers.last ?? 1)
        // Objectif seul : zoom numérique jusqu'à 10× sa valeur. Caméra virtuelle : 5× le téléobjectif, comme l'app Appareil photo.
        let cap = switchOvers.isEmpty ? m * 10 : 5 * tele
        let hi = max(lo + 0.1, min(d.maxAvailableVideoZoomFactor * m, cap))
        var marks = Set<CGFloat>()
        let baseMarks: [CGFloat] = [0.5, 1, 2, 5, 10, 15, 25, m]
        for v in baseMarks + switchOvers.map({ ($0 * 10).rounded() / 10 }) where v >= lo - 0.01 && v <= hi + 0.01 {
            marks.insert(v)
        }
        let target = min(max(previousDisplayZoom, lo), hi)
        do {
            try d.lockForConfiguration()
            d.videoZoomFactor = min(max(target / m, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            d.unlockForConfiguration()
        } catch {}

        let name: String
        switch d.deviceType {
        case .builtInTripleCamera: name = "Triple caméra"
        case .builtInDualWideCamera: name = "Double caméra grand-angle"
        case .builtInDualCamera: name = "Double caméra"
        case .builtInUltraWideCamera: name = "Ultra grand-angle seul"
        case .builtInTelephotoCamera: name = "Téléobjectif seul"
        default: name = d.isVirtualDevice ? "Caméra" : "Grand-angle seul"
        }
        let exact = got == quality
        let lensNote = lens == requestedLens ? nil : "Objectif demandé absent sur cet iPhone"
        DispatchQueue.main.async {
            self.zoomRange = lo...hi
            self.zoomMarks = marks.sorted()
            self.zoom = target
            self.activeQuality = got
            self.cameraName = name
            self.note = exact ? lensNote : "\(quality.label) indisponible avec cet objectif : \(got.label)"
        }
    }

    // MARK: - Zoom

    /// `z` est le zoom affiché (0,5×, 1×, 2×…). `animated` : transition douce (toucher d'un chiffre).
    func setZoom(_ z: CGFloat, animated: Bool = false) {
        let clamped = min(max(z, zoomRange.lowerBound), zoomRange.upperBound)
        zoom = clamped
        let factor = clamped / displayMultiplier
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                let f = min(max(factor, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
                if animated {
                    d.ramp(toVideoZoomFactor: f, withRate: 8)
                } else {
                    if d.isRampingVideoZoom { d.cancelVideoZoomRamp() }
                    d.videoZoomFactor = f
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    // MARK: - Enregistrement

    func startRecording() {
        sessionQueue.async {
            guard !self.movieOutput.isRecording else { return }
            if let c = self.movieOutput.connection(with: .video), let rc = self.rotationCoordinator {
                // Vidéo à l'endroit selon la façon dont on tient l'iPhone (portrait ou paysage).
                let angle = rc.videoRotationAngleForHorizonLevelCapture
                if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        sessionQueue.async {
            if self.movieOutput.isRecording { self.movieOutput.stopRecording() }
        }
    }
}

extension CameraController: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.isRecording = true
            self.recordingStart = Date()
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        var ok = true
        if let e = error as NSError? {
            // Une vidéo coupée (appel, arrière-plan, stockage plein) est souvent quand même utilisable.
            ok = (e.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
        }
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordingStart = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if ok {
                self.onFinishedRecording?(outputFileURL)
            } else {
                self.errorMessage = "L’enregistrement a échoué : \(error?.localizedDescription ?? "erreur inconnue")"
            }
        }
    }
}
