import AVFoundation
import Foundation
import UIKit

/// Une vidéo filmée avec l'app, rangée dans Documents/Videos (visible aussi dans l'app Fichiers).
struct VideoItem: Codable, Identifiable, Equatable {
    var id: UUID
    var fileName: String
    var created: Date
    var duration: Double
    var size: Int64
    var favorite: Bool
    var quality: String
    /// Identifiant de la copie dans Photos, si elle y a été enregistrée.
    var photosAssetId: String?
    /// Dossier kDrive où la vidéo a été envoyée (« Favori » ou « Autre »).
    var uploadedTo: String?

    /// Nom utilisé pour le partage et kDrive, ex. « Favori_2026-12-15_14-03-22.mov ».
    var exportName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "\(favorite ? "Favori" : "Autre")_\(f.string(from: created)).mov"
    }
}

@MainActor
final class VideoLibrary: ObservableObject {
    @Published private(set) var items: [VideoItem] = []

    let folder: URL
    private let thumbs: URL
    private let indexURL: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Videos", isDirectory: true)
        thumbs = docs.appendingPathComponent(".thumbs", isDirectory: true)
        indexURL = docs.appendingPathComponent(".videos.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([VideoItem].self, from: data) else { return }
        // On ne garde que les vidéos dont le fichier existe encore (l'utilisateur a pu en supprimer dans Fichiers).
        items = list.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
            .sorted { $0.created > $1.created }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func url(for item: VideoItem) -> URL { folder.appendingPathComponent(item.fileName) }
    func thumbURL(for item: VideoItem) -> URL { thumbs.appendingPathComponent(item.id.uuidString + ".jpg") }

    func thumbnail(for item: VideoItem) -> UIImage? { UIImage(contentsOfFile: thumbURL(for: item).path) }

    func item(_ id: UUID) -> VideoItem? { items.first { $0.id == id } }

    /// Range une vidéo qui vient d'être filmée.
    func add(tempURL: URL, favorite: Bool, quality: String) async -> VideoItem? {
        let id = UUID()
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "Video_\(f.string(from: Date()))_\(id.uuidString.prefix(4)).mov"
        let dest = folder.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: tempURL, to: dest)
        } catch {
            return nil
        }
        let asset = AVURLAsset(url: dest)
        var seconds = 0.0
        if let d = try? await asset.load(.duration) { seconds = d.seconds.isFinite ? d.seconds : 0 }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        var item = VideoItem(id: id, fileName: name, created: Date(), duration: seconds, size: size,
                             favorite: favorite, quality: quality, photosAssetId: nil, uploadedTo: nil)
        // Vignette pour la galerie.
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 400, height: 400)
        if let cg = try? await gen.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image,
           let jpg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.75) {
            try? jpg.write(to: thumbURL(for: item))
        }
        item.size = size
        items.insert(item, at: 0)
        save()
        return item
    }

    func update(_ id: UUID, _ change: (inout VideoItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        save()
    }

    func delete(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) {
            try? FileManager.default.removeItem(at: url(for: item))
            try? FileManager.default.removeItem(at: thumbURL(for: item))
        }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    /// Copie temporaire avec un nom lisible (Favori_… / Autre_…) pour le partage.
    func shareURL(for item: VideoItem) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(item.exportName)
        try? FileManager.default.removeItem(at: dest)
        // Lien physique : instantané et sans copier des centaines de Mo.
        if (try? FileManager.default.linkItem(at: url(for: item), to: dest)) == nil {
            try? FileManager.default.copyItem(at: url(for: item), to: dest)
        }
        return dest
    }
}

enum Format {
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func size(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
    static func zoom(_ z: CGFloat) -> String {
        let r = (z * 10).rounded() / 10
        let s = abs(r - r.rounded()) < 0.05 ? String(Int(r.rounded())) : String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",")
        return z < 0.95 ? String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",") : s
    }
}
