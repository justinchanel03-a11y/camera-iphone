import AVFoundation
import SwiftUI
import UIKit

// MARK: - Aperçu caméra

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        // L'interface est en portrait : l'aperçu est toujours tourné de 90°.
        if let c = previewLayer.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 {
            c.videoRotationAngle = 90
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.setNeedsLayout()
    }
}

// MARK: - Roue de zoom (comme l'app Appareil photo)

/// Glisser le pouce fait tourner la roue (vers la gauche = zoom avant). Toucher un chiffre y va directement.
struct ZoomDial: View {
    @EnvironmentObject var camera: CameraController
    @State private var dragStart: CGFloat?
    @State private var lastMarkIndex = -1
    private let pxPerDoubling: CGFloat = 150
    private let top: CGFloat = 34
    private let haptic = UISelectionFeedbackGenerator()

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in draw(ctx, size) }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if dragStart == nil { dragStart = camera.zoom; haptic.prepare() }
                            guard abs(v.translation.width) > 4, let z0 = dragStart else { return }
                            let z = z0 * pow(2, -v.translation.width / pxPerDoubling)
                            camera.setZoom(z)
                            tick()
                        }
                        .onEnded { v in
                            if abs(v.translation.width) <= 4, let m = nearestMark(x: v.location.x, width: geo.size.width) {
                                camera.setZoom(m, animated: true)
                                haptic.selectionChanged()
                            }
                            dragStart = nil
                        }
                )
        }
        .accessibilityElement()
        .accessibilityLabel("Zoom \(Format.zoom(camera.zoom))×")
        .accessibilityAdjustableAction { dir in
            camera.setZoom(camera.zoom * (dir == .increment ? 1.25 : 0.8), animated: true)
        }
    }

    /// Petit « clic » haptique quand on passe sur 0,5 / 1 / 2…
    private func tick() {
        let idx = camera.zoomMarks.lastIndex { camera.zoom >= $0 - 0.01 } ?? -1
        if idx != lastMarkIndex { lastMarkIndex = idx; haptic.selectionChanged() }
    }

    private func geometry(_ width: CGFloat) -> (r: CGFloat, cx: CGFloat, cy: CGFloat) {
        let r = max(width * 1.2, 440)
        return (r, width / 2, top + r)
    }

    private func angle(for z: CGFloat, r: CGFloat) -> CGFloat {
        (log2(z) - log2(camera.zoom)) * pxPerDoubling / r
    }

    private func nearestMark(x: CGFloat, width: CGFloat) -> CGFloat? {
        let (r, cx, _) = geometry(width)
        let best = camera.zoomMarks.min { abs(cx + (r - 30) * sin(angle(for: $0, r: r)) - x) < abs(cx + (r - 30) * sin(angle(for: $1, r: r)) - x) }
        guard let m = best, abs(cx + (r - 30) * sin(angle(for: m, r: r)) - x) < 36 else { return nil }
        return m
    }

    private func ticks() -> [CGFloat] {
        var out: [CGFloat] = []
        var z = (camera.zoomRange.lowerBound * 20 - 0.0001).rounded(.up) / 20
        while z <= camera.zoomRange.upperBound + 0.0001 {
            out.append(z)
            let step: CGFloat = z < 1 ? 0.05 : z < 2 ? 0.1 : z < 5 ? 0.25 : z < 10 ? 0.5 : 1
            z = ((z + step) * 100).rounded() / 100
        }
        return out
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let (r, cx, cy) = geometry(size.width)
        ctx.fill(Path(ellipseIn: CGRect(x: cx - r - 8, y: cy - r - 8, width: 2 * (r + 8), height: 2 * (r + 8))),
                 with: .color(.black.opacity(0.42)))
        let maxAngle = asin(min(1, (size.width / 2 + 10) / r))
        let marks = Set(camera.zoomMarks.map { ($0 * 100).rounded() })
        for z in ticks() {
            let a = angle(for: z, r: r)
            guard abs(a) <= maxAngle else { continue }
            let major = marks.contains((z * 100).rounded())
            let len: CGFloat = major ? 13 : 7
            var p = Path()
            p.move(to: CGPoint(x: cx + r * sin(a), y: cy - r * cos(a)))
            p.addLine(to: CGPoint(x: cx + (r - len) * sin(a), y: cy - (r - len) * cos(a)))
            ctx.stroke(p, with: .color(.white.opacity(major ? 0.95 : 0.5)), lineWidth: major ? 2 : 1)
            if major {
                ctx.draw(Text(Format.zoom(z)).font(.system(size: 14, weight: .semibold)).foregroundColor(.white),
                         at: CGPoint(x: cx + (r - 30) * sin(a), y: cy - (r - 30) * cos(a)))
            }
        }
        var pointer = Path()
        pointer.move(to: CGPoint(x: cx, y: top - 4))
        pointer.addLine(to: CGPoint(x: cx, y: top + 18))
        ctx.stroke(pointer, with: .color(.yellow), lineWidth: 3)
        ctx.draw(Text(Format.zoom(camera.zoom) + "×").font(.system(size: 17, weight: .bold)).foregroundColor(.yellow),
                 at: CGPoint(x: cx, y: top - 18))
    }
}

// MARK: - Bouton d'enregistrement

struct RecordButton: View {
    let recording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 5).frame(width: 84, height: 84)
                RoundedRectangle(cornerRadius: recording ? 8 : 34)
                    .fill(Color.red)
                    .frame(width: recording ? 34 : 68, height: recording ? 34 : 68)
            }
            .animation(.easeInOut(duration: 0.2), value: recording)
        }
        .accessibilityLabel(recording ? "Arrêter l’enregistrement" : "Filmer")
    }
}
