import AVFoundation
import UIKit

/// Qualités proposées. Toutes sont filmées en HEVC (comme l'app Appareil photo en « Haute efficacité »).
enum VideoQuality: String, CaseIterable, Identifiable {
    case uhd60, uhd30, hd60, hd30

    var id: String { rawValue }
    var label: String {
        switch self {
        case .uhd60: return "4K · 60 i/s"
        case .uhd30: return "4K · 30 i/s"
        case .hd60: return "1080p · 60 i/s"
        case .hd30: return "1080p · 30 i/s"
        }
    }
    var width: Int32 { (self == .uhd60 || self == .uhd30) ? 3840 : 1920 }
    var height: Int32 { (self == .uhd60 || self == .uhd30) ? 2160 : 1080 }
    var fps: Double { (self == .uhd60 || self == .hd60) ? 60 : 30 }
    /// Ordre de repli si l'iPhone ne propose pas la qualité demandée.
    var fallbacks: [VideoQuality] {
        switch self {
        case .uhd60: return [.uhd60, .uhd30, .hd60, .hd30]
        case .uhd30: return [.uhd30, .hd30]
        case .hd60: return [.hd60, .hd30]
        case .hd30: return [.hd30]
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

    func start(quality: VideoQuality) {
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
                self.configure(quality: quality, withAudio: audioOK)
                if !self.session.isRunning { self.session.startRunning() }
                let running = self.session.isRunning
                DispatchQueue.main.async {
                    self.isRunning = running
                    if !audioOK { self.note = "Micro refusé : vidéos sans son" }
                }
            }
        }
    }

    func change(quality: VideoQuality) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording else { return }
            self.configure(quality: quality, withAudio: self.audioInput != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        }
    }

    @objc private func runtimeError(_ n: Notification) {
        sessionQueue.async {
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    // MARK: - Choix de l'objectif et du format

    /// Caméras arrière, de la plus polyvalente à la plus simple. Une caméra « virtuelle » (Triple, Double grand-angle)
    /// passe toute seule d'un objectif à l'autre quand on zoome, même pendant l'enregistrement.
    private static let deviceOrder: [AVCaptureDevice.DeviceType] = [
        .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
    ]

    private func backDevices() -> [AVCaptureDevice] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: Self.deviceOrder, mediaType: .video, position: .back).devices
        return Self.deviceOrder.compactMap { t in found.first { $0.deviceType == t } }
    }

    private func bestFormat(_ d: AVCaptureDevice, _ q: VideoQuality) -> AVCaptureDevice.Format? {
        let candidates = d.formats.filter { f in
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return dims.width == q.width && dims.height == q.height &&
                f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= q.fps - 0.5 }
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
    private func pick(_ q: VideoQuality) -> (AVCaptureDevice, AVCaptureDevice.Format, VideoQuality)? {
        let devices = backDevices()
        for alt in q.fallbacks {
            for d in devices {
                if let f = bestFormat(d, alt) { return (d, f, alt) }
            }
        }
        return nil
    }

    private func configure(quality: VideoQuality, withAudio: Bool) {
        guard let picked = pick(quality) else {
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
            let frame = CMTime(value: 1, timescale: CMTimeScale(got.fps))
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
        }
        displayMultiplier = m
        let switchOvers = d.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) * m }
        let lo = d.minAvailableVideoZoomFactor * m
        let tele = max(1, switchOvers.last ?? 1)
        let hi = max(lo + 0.1, min(d.maxAvailableVideoZoomFactor * m, 5 * tele))
        var marks = Set<CGFloat>()
        let baseMarks: [CGFloat] = [0.5, 1, 2, 5, 10, 15, 25]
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
        default: name = "Grand-angle"
        }
        let exact = got == quality
        DispatchQueue.main.async {
            self.zoomRange = lo...hi
            self.zoomMarks = marks.sorted()
            self.zoom = target
            self.activeQuality = got
            self.cameraName = name
            self.note = exact ? nil : "\(quality.label) indisponible : \(got.label)"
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
