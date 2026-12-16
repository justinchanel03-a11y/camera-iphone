import Foundation
import UIKit

/// Réglages kDrive : le jeton est dans le trousseau, les liens des dossiers dans les préférences.
enum KDriveSettings {
    static let tokenKey = "kdriveToken"
    static let favKey = "kdriveFavLink"
    static let otherKey = "kdriveOtherLink"

    static var token: String { Keychain.get(tokenKey) ?? "" }
    static var favFolder: KDriveFolder? { KDriveFolder.parse(UserDefaults.standard.string(forKey: favKey) ?? "") }
    static var otherFolder: KDriveFolder? { KDriveFolder.parse(UserDefaults.standard.string(forKey: otherKey) ?? "") }
    static var isConfigured: Bool { !token.isEmpty && favFolder != nil && otherFolder != nil }
}

/// File d'envoi vers kDrive : une vidéo à la fois, avec progression.
@MainActor
final class UploadManager: ObservableObject {
    @Published private(set) var progress: [UUID: Double] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    @Published var message: String?

    private var queue: [UUID] = []
    private var running = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    var isBusy: Bool { running }

    func enqueue(_ ids: [UUID], library: VideoLibrary) {
        guard KDriveSettings.isConfigured else {
            message = "Configure kDrive dans Réglages (jeton + liens des dossiers Favori et Autre)."
            return
        }
        for id in ids where !queue.contains(id) && progress[id] == nil {
            queue.append(id)
            progress[id] = 0
            errors[id] = nil
        }
        if !running { Task { await run(library) } }
    }

    /// Retire une vidéo de la file d'attente (si son envoi n'a pas encore commencé).
    func cancel(_ id: UUID) {
        if let i = queue.firstIndex(of: id) {
            queue.remove(at: i)
            progress[id] = nil
        }
        errors[id] = nil
    }

    private func run(_ library: VideoLibrary) async {
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        // Laisse quelques instants pour finir un morceau si l'app passe en arrière-plan.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "kDrive") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
        var done = 0, failed = 0
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let item = library.item(id),
                  let folder = item.favorite ? KDriveSettings.favFolder : KDriveSettings.otherFolder else {
                progress[id] = nil
                continue
            }
            let client = KDriveClient(token: KDriveSettings.token)
            do {
                try await client.upload(library.url(for: item), name: item.exportName, to: folder) { p in
                    Task { @MainActor in
                        if self.progress[id] != nil { self.progress[id] = p }
                    }
                }
                library.update(id) { $0.uploadedTo = item.favorite ? "Favori" : "Autre" }
                done += 1
            } catch {
                errors[id] = error.localizedDescription
                failed += 1
            }
            progress[id] = nil
        }
        if failed > 0 {
            message = "\(failed) envoi(s) kDrive échoué(s). Réessaie depuis la galerie (garde l’app ouverte pendant l’envoi)."
        } else if done > 1 {
            message = "\(done) vidéos envoyées dans kDrive ✓"
        }
        UIApplication.shared.isIdleTimerDisabled = false
        endBackgroundTask()
        running = false
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
