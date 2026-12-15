import AVKit
import SwiftUI

enum GalleryFilter: String, CaseIterable, Identifiable {
    case all = "Toutes", fav = "★ Favoris", other = "Autres"
    var id: String { rawValue }
}

struct GalleryView: View {
    @EnvironmentObject var library: VideoLibrary
    @EnvironmentObject var uploader: UploadManager
    @Environment(\.dismiss) private var dismiss

    @State private var filter: GalleryFilter = .all
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var playing: VideoItem?
    @State private var confirmDelete = false
    @State private var message: String?
    @State private var busy = false

    private var shown: [VideoItem] {
        library.items.filter { filter == .all || (filter == .fav) == $0.favorite }
    }
    private var selected: [VideoItem] { library.items.filter { selection.contains($0.id) } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("Filtre", selection: $filter) {
                    ForEach(GalleryFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if selecting { quickSelect }

                ScrollView {
                    if shown.isEmpty {
                        Text(filter == .fav ? "Aucune vidéo favorite." : filter == .other ? "Aucune vidéo « Autre »." : "Aucune vidéo pour l’instant.")
                            .foregroundColor(.secondary).padding(.top, 60)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        ForEach(shown) { item in cell(item) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, selecting ? 150 : 20)
                }
            }
            .navigationTitle("Mes vidéos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(selecting ? "Annuler" : "Sélectionner") {
                        selecting.toggle(); selection.removeAll()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Fermer") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) { if selecting { actionBar } }
            .sheet(item: $playing) { PlayerView(itemId: $0.id) }
            .confirmationDialog("Supprimer \(selection.count) vidéo(s) de l’app ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    library.delete(selection); selection.removeAll()
                }
            } message: { Text("Les copies déjà dans Photos ou kDrive ne sont pas touchées.") }
            .alert("Galerie", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }

    private var quickSelect: some View {
        HStack(spacing: 8) {
            Button("Tous les ★") { select { $0.favorite }; filter = .fav }
            Button("Tous les Autres") { select { !$0.favorite }; filter = .other }
            Button("Tout") { select { _ in true }; filter = .all }
            Button("Aucun") { selection.removeAll() }
        }
        .buttonStyle(.bordered)
        .font(.footnote)
    }

    private func select(_ keep: (VideoItem) -> Bool) {
        selection = Set(library.items.filter(keep).map(\.id))
    }

    private func cell(_ item: VideoItem) -> some View {
        let isSel = selection.contains(item.id)
        return ZStack(alignment: .topLeading) {
            Group {
                if let img = library.thumbnail(for: item) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.3)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: 150)
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Text(Format.duration(item.duration)).font(.caption2.monospacedDigit())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5)).padding(5)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if item.photosAssetId != nil { Image(systemName: "photo") }
                    if item.uploadedTo != nil { Image(systemName: "checkmark.icloud") }
                    if uploader.progress[item.id] != nil { Image(systemName: "icloud.and.arrow.up") }
                    if uploader.errors[item.id] != nil { Image(systemName: "exclamationmark.icloud").foregroundColor(.orange) }
                }
                .font(.caption2).padding(5)
            }
            if item.favorite {
                Image(systemName: "star.fill").foregroundColor(.yellow).padding(6)
            }
            if selecting {
                Image(systemName: isSel ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundColor(isSel ? .blue : .white)
                    .background(Circle().fill(.black.opacity(0.3)))
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isSel && selecting ? Color.blue : .clear, lineWidth: 3))
        .contentShape(Rectangle())
        .onTapGesture {
            if selecting {
                if isSel { selection.remove(item.id) } else { selection.insert(item.id) }
            } else {
                playing = item
            }
        }
    }

    private var actionBar: some View {
        let list = selected
        let total = list.reduce(Int64(0)) { $0 + $1.size }
        return VStack(spacing: 8) {
            Text(list.isEmpty ? "Aucune vidéo sélectionnée" : "\(list.count) vidéo(s) · \(Format.size(total))")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                Button {
                    uploader.enqueue(list.map(\.id), library: library)
                } label: { Label("kDrive", systemImage: "icloud.and.arrow.up").frame(maxWidth: .infinity) }
                Button {
                    Task {
                        busy = true
                        var err: String?
                        for v in list { if let e = await VideoActions.saveToPhotos(v.id, library: library) { err = e } }
                        busy = false
                        message = err ?? "Enregistrées dans Photos ✓"
                    }
                } label: { Label("Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity) }
                ShareLink(items: list.map { library.shareURL(for: $0) }) {
                    Label("Partager", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash").frame(width: 30)
                }
            }
            .buttonStyle(.bordered)
            .disabled(list.isEmpty || busy)
            Text("kDrive : les Favoris vont dans « Favori », les autres dans « Autre ». Partager › Enregistrer dans Fichiers = stockage de l’iPhone.")
                .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .padding(12)
        .background(.regularMaterial)
    }
}

struct PlayerView: View {
    let itemId: UUID
    @EnvironmentObject var library: VideoLibrary
    @EnvironmentObject var uploader: UploadManager
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var message: String?
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let player { VideoPlayer(player: player).frame(maxHeight: .infinity) }
                if let item = library.item(itemId) {
                    Text("\(item.created.formatted(date: .abbreviated, time: .shortened)) · \(Format.duration(item.duration)) · \(Format.size(item.size)) · \(item.quality)")
                        .font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button {
                            Task { await VideoActions.setFavorite(itemId, !item.favorite, library: library) }
                        } label: { Label("Favori", systemImage: item.favorite ? "star.fill" : "star").frame(maxWidth: .infinity) }
                            .tint(.yellow)
                        Button { uploader.enqueue([itemId], library: library) } label: {
                            Label(uploader.progress[itemId].map { "\(Int($0 * 100)) %" } ?? (item.uploadedTo.map { "kDrive ✓ \($0)" } ?? "kDrive"),
                                  systemImage: "icloud.and.arrow.up").frame(maxWidth: .infinity)
                        }
                    }
                    HStack(spacing: 10) {
                        Button {
                            Task { message = await VideoActions.saveToPhotos(itemId, library: library) ?? "Enregistrée dans Photos ✓" }
                        } label: { Label(item.photosAssetId == nil ? "Photos" : "Photos ✓", systemImage: "photo").frame(maxWidth: .infinity) }
                        ShareLink(item: library.shareURL(for: item)) {
                            Label("Partager", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash").frame(width: 30) }
                    }
                    if let e = uploader.errors[itemId] { Text(e).font(.caption2).foregroundColor(.orange) }
                }
            }
            .buttonStyle(.bordered)
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fermer") { dismiss() } } }
            .onAppear {
                if let item = library.item(itemId) { player = AVPlayer(url: library.url(for: item)); player?.play() }
            }
            .onDisappear { player?.pause() }
            .confirmationDialog("Supprimer cette vidéo de l’app ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) { player?.pause(); library.delete([itemId]); dismiss() }
            }
            .alert("Vidéo", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }
}
