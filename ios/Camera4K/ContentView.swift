import SwiftUI

@main
struct Camera4KApp: App {
    @StateObject private var camera = CameraController()
    @StateObject private var library = VideoLibrary()
    @StateObject private var uploader = UploadManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(camera)
                .environmentObject(library)
                .environmentObject(uploader)
                .preferredColorScheme(.dark)
        }
    }
}

/// Actions partagées par l'écran caméra, la galerie et le lecteur.
@MainActor
enum VideoActions {
    /// Enregistre dans Photos (si ce n'est pas déjà fait).
    static func saveToPhotos(_ id: UUID, library: VideoLibrary) async -> String? {
        guard let item = library.item(id), item.photosAssetId == nil else { return nil }
        do {
            let assetId = try await PhotosSaver.save(library.url(for: item), favorite: item.favorite)
            library.update(id) { $0.photosAssetId = assetId }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Classe la vidéo (Favori / Autre) : met à jour le ♡ dans Photos.
    static func setFavorite(_ id: UUID, _ fav: Bool, library: VideoLibrary) async {
        library.update(id) { $0.favorite = fav }
        if let assetId = library.item(id)?.photosAssetId {
            try? await PhotosSaver.setFavorite(assetId, fav)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var library: VideoLibrary
    @EnvironmentObject var uploader: UploadManager

    @AppStorage("quality") private var qualityRaw = VideoQuality.uhd60.rawValue
    @AppStorage("lens") private var lensRaw = LensMode.auto.rawValue
    @AppStorage("autoPhotos") private var autoPhotos = true
    @AppStorage("autoKDrive") private var autoKDrive = false

    @State private var pendingFavorite = false
    @State private var lastId: UUID?
    @State private var showAfter = false
    @State private var showGallery = false
    @State private var showSettings = false
    @State private var pinchStart: CGFloat?
    @State private var alert: String?
    @State private var confirmDelete = false

    private var quality: VideoQuality { VideoQuality(rawValue: qualityRaw) ?? .uhd60 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: camera.session)
                .ignoresSafeArea()
                .gesture(
                    MagnificationGesture()
                        .onChanged { s in
                            if pinchStart == nil { pinchStart = camera.zoom }
                            if let z0 = pinchStart { camera.setZoom(z0 * s) }
                        }
                        .onEnded { _ in pinchStart = nil }
                )

            VStack(spacing: 0) {
                topBar
                Spacer()
                if showAfter, let id = lastId, let item = library.item(id) {
                    afterCard(item)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                ZoomDial().frame(height: 96)
                controls
                    .padding(.horizontal, 22)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .background(Color.black.opacity(0.35).ignoresSafeArea(edges: .bottom))
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showGallery) { GalleryView() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("Caméra 4K", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(alert ?? "") }
        .onReceive(camera.$errorMessage) { if let m = $0 { alert = m; camera.errorMessage = nil } }
        .onReceive(uploader.$message) { if let m = $0 { alert = m; uploader.message = nil } }
        .onAppear {
            camera.onFinishedRecording = { url in Task { await finished(url) } }
            if VideoQuality(rawValue: qualityRaw) == nil { qualityRaw = VideoQuality.uhd60.rawValue }  // ancien format
            camera.start(quality: quality, lens: LensMode(rawValue: lensRaw) ?? .auto)
        }
    }

    // MARK: Barre du haut

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(camera.activeQuality?.label ?? "…").font(.system(size: 13, weight: .semibold))
                if let n = camera.note { Text(n).font(.system(size: 11)).foregroundColor(.orange) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            Spacer()
            if camera.isRecording, let start = camera.recordingStart {
                TimelineView(.periodic(from: start, by: 0.5)) { ctx in
                    HStack(spacing: 6) {
                        Circle().fill(.white).frame(width: 8, height: 8)
                        Text(Format.duration(ctx.date.timeIntervalSince(start))).monospacedDigit()
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 20))
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .disabled(camera.isRecording)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.top, 6)
    }

    // MARK: Commandes du bas

    private var controls: some View {
        HStack {
            Button { showGallery = true } label: {
                Group {
                    if let first = library.items.first, let img = library.thumbnail(for: first) {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle").font(.system(size: 24))
                    }
                }
                .frame(width: 60, height: 60)
                .background(Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.8), lineWidth: 2))
            }
            .disabled(camera.isRecording)
            .accessibilityLabel("Galerie")

            Spacer()
            RecordButton(recording: camera.isRecording) {
                if camera.isRecording {
                    camera.stopRecording()
                } else {
                    withAnimation { showAfter = false }
                    pendingFavorite = false
                    camera.startRecording()
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            Spacer()

            Button {
                if camera.isRecording {
                    pendingFavorite.toggle()   // ★ pendant la prise : la vidéo sera classée Favori
                } else if let id = lastId ?? library.items.first?.id, let item = library.item(id) {
                    Task { await VideoActions.setFavorite(id, !item.favorite, library: library) }
                }
                UISelectionFeedbackGenerator().selectionChanged()
            } label: {
                let on = camera.isRecording ? pendingFavorite : ((lastId.flatMap { library.item($0) } ?? library.items.first)?.favorite ?? false)
                VStack(spacing: 2) {
                    Image(systemName: on ? "star.fill" : "star").font(.system(size: 26))
                    Text("Favori").font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(on ? .yellow : .white)
                .frame(width: 60, height: 60)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel("Favori")
        }
        .foregroundColor(.white)
    }

    // MARK: Carte « Vidéo prête »

    private func afterCard(_ item: VideoItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let img = library.thumbnail(for: item) {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vidéo prête").font(.headline)
                    Text("\(Format.duration(item.duration)) · \(Format.size(item.size)) · \(item.quality)")
                        .font(.caption).foregroundColor(.secondary)
                    statusLine(item)
                }
                Spacer()
                Button { withAnimation { showAfter = false } } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 36).background(Color.white.opacity(0.15), in: Circle())
                }
            }
            HStack(spacing: 10) {
                Button { classify(item.id, favorite: true) } label: {
                    Label("Favori", systemImage: "star.fill").frame(maxWidth: .infinity, minHeight: 50)
                }
                .background(Color.yellow.opacity(item.favorite ? 0.35 : 0.18), in: RoundedRectangle(cornerRadius: 12))
                .foregroundColor(.yellow)
                Button { classify(item.id, favorite: false) } label: {
                    Label("Autre", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 50)
                }
                .background(Color.blue.opacity(item.favorite ? 0.25 : 0.45), in: RoundedRectangle(cornerRadius: 12))
                Button { confirmDelete = true } label: {
                    Image(systemName: "trash").frame(width: 56, height: 50)
                }
                .background(Color.red.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                .foregroundColor(.red)
                .accessibilityLabel("Supprimer ce clip")
            }
            .font(.system(size: 17, weight: .semibold))
            .confirmationDialog("Supprimer ce clip ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) { deleteLast(item) }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text(item.photosAssetId != nil
                     ? "Il sera aussi retiré de Photos (iOS te demandera de confirmer)."
                     : "La vidéo sera définitivement supprimée.")
            }
            Text(KDriveSettings.isConfigured ? "Range la vidéo et l’envoie dans le dossier kDrive correspondant."
                 : "Range la vidéo (configure kDrive dans Réglages pour l’envoi automatique).")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private func statusLine(_ item: VideoItem) -> some View {
        HStack(spacing: 8) {
            if item.photosAssetId != nil { Label("Photos", systemImage: "checkmark") }
            if let p = uploader.progress[item.id] {
                Label("kDrive \(Int(p * 100)) %", systemImage: "icloud.and.arrow.up")
            } else if let f = item.uploadedTo {
                Label("kDrive › \(f)", systemImage: "checkmark.icloud")
            } else if uploader.errors[item.id] != nil {
                Label("kDrive : échec", systemImage: "exclamationmark.icloud").foregroundColor(.orange)
            }
        }
        .font(.caption2)
        .foregroundColor(.green)
    }

    private func classify(_ id: UUID, favorite: Bool) {
        Task {
            await VideoActions.setFavorite(id, favorite, library: library)
            if !autoPhotos, let err = await VideoActions.saveToPhotos(id, library: library) { alert = err }
            if KDriveSettings.isConfigured, library.item(id)?.uploadedTo == nil {
                uploader.enqueue([id], library: library)
            }
        }
    }

    private func deleteLast(_ item: VideoItem) {
        withAnimation { showAfter = false }
        uploader.cancel(item.id)
        library.delete([item.id])
        lastId = nil
        if let assetId = item.photosAssetId {
            Task {
                do { try await PhotosSaver.delete(assetId) }
                catch { alert = "Clip supprimé de l’app, mais pas de Photos : \(error.localizedDescription)" }
            }
        }
    }

    // MARK: Fin d'une prise

    private func finished(_ url: URL) async {
        let fav = pendingFavorite
        pendingFavorite = false
        guard let item = await library.add(tempURL: url, favorite: fav, quality: camera.activeQuality?.label ?? "") else {
            alert = "Impossible de ranger la vidéo (stockage plein ?)."
            return
        }
        lastId = item.id
        withAnimation { showAfter = true }
        if autoPhotos, let err = await VideoActions.saveToPhotos(item.id, library: library) { alert = err }
        if autoKDrive, KDriveSettings.isConfigured { uploader.enqueue([item.id], library: library) }
    }
}
