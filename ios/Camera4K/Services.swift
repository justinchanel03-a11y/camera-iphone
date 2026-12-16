import Foundation
import Photos
import Security

// MARK: - Photos

enum PhotosSaver {
    enum Failure: LocalizedError {
        case denied
        var errorDescription: String? {
            "Accès à Photos refusé. Autorise-le dans Réglages › Caméra 4K › Photos."
        }
    }

    /// Enregistre la vidéo dans Photos (et la met en favori ♡ si demandé). Renvoie l'identifiant de la photo.
    static func save(_ url: URL, favorite: Bool) async throws -> String? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Failure.denied }
        final class Box: @unchecked Sendable { var id: String? }
        let box = Box()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            request.addResource(with: .video, fileURL: url, options: options)
            request.isFavorite = favorite
            box.id = request.placeholderForCreatedAsset?.localIdentifier
        }
        return box.id
    }

    /// Met ou retire le ♡ Favori de la copie dans Photos.
    static func setFavorite(_ assetId: String, _ favorite: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Failure.denied }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = favorite
        }
    }

    /// Supprime la copie dans Photos (iOS demande lui-même confirmation ; elle va dans « Supprimés récemment »).
    static func delete(_ assetId: String) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Failure.denied }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
        guard assets.count > 0 else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}

// MARK: - Trousseau (le jeton kDrive n'est jamais stocké en clair)

enum Keychain {
    static func set(_ value: String, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - kDrive (API officielle Infomaniak, v3)

struct KDriveFolder: Equatable {
    var driveId: Int
    var folderId: Int

    /// Accepte le lien d'un dossier ouvert dans kDrive sur le web
    /// (ex. https://ksuite.infomaniak.com/kdrive/app/drive/123456/files/789) ou « 123456/789 ».
    static func parse(_ text: String) -> KDriveFolder? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in [#"drive/(\d+)/files/(\d+)"#, #"^(\d+)\s*/\s*(\d+)$"#] {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
                  let r1 = Range(m.range(at: 1), in: t), let r2 = Range(m.range(at: 2), in: t),
                  let a = Int(t[r1]), let b = Int(t[r2]) else { continue }
            return KDriveFolder(driveId: a, folderId: b)
        }
        return nil
    }
}

enum KDriveError: LocalizedError {
    case notConfigured(String)
    case api(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured(let what): return "kDrive n’est pas configuré : \(what). Va dans Réglages."
        case .api(let code, let msg): return "kDrive a répondu \(code) : \(msg)"
        case .badResponse: return "Réponse inattendue de kDrive."
        }
    }
}

struct KDriveClient {
    let token: String
    private static let api = "https://api.infomaniak.com"
    /// Au-delà, envoi par morceaux (« upload session »), comme l'app kDrive officielle.
    private static let directLimit: Int64 = 50 * 1024 * 1024
    private static let chunkSize: Int64 = 50 * 1024 * 1024

    private func request(_ url: String, method: String = "GET") throws -> URLRequest {
        guard let u = URL(string: url) else { throw KDriveError.badResponse }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 600
        return r
    }

    /// Vérifie la réponse et renvoie le champ « data ».
    private func check(_ data: Data, _ response: URLResponse) throws -> Any? {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(code), (json?["result"] as? String) != "error" else {
            let err = json?["error"] as? [String: Any]
            let msg = (err?["description"] as? String) ?? (err?["code"] as? String)
                ?? String(data: data.prefix(200), encoding: .utf8) ?? "erreur"
            throw KDriveError.api(code, msg)
        }
        return json?["data"]
    }

    /// Nom du dossier (pour vérifier la configuration).
    func folderName(_ f: KDriveFolder) async throws -> String {
        let r = try request("\(Self.api)/3/drive/\(f.driveId)/files/\(f.folderId)")
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard let d = try check(data, resp) as? [String: Any] else { throw KDriveError.badResponse }
        let name = d["name"] as? String ?? "?"
        if let type = d["type"] as? String, type != "dir" { throw KDriveError.api(400, "« \(name) » n’est pas un dossier") }
        return name
    }

    /// Envoie un fichier dans un dossier kDrive. `progress` reçoit une valeur entre 0 et 1.
    func upload(_ file: URL, name: String, to folder: KDriveFolder, progress: @escaping (Double) -> Void) async throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        let d = folder.driveId

        if size <= Self.directLimit {
            var r = try request("\(Self.api)/3/drive/\(d)/upload?directory_id=\(folder.folderId)&file_name=\(encodedName)&total_size=\(size)&conflict=rename", method: "POST")
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (data, resp) = try await URLSession.shared.upload(for: r, fromFile: file)
            _ = try check(data, resp)
            progress(1)
            return
        }

        // 1. Ouverture de la session
        let chunks = Int((size + Self.chunkSize - 1) / Self.chunkSize)
        var start = try request("\(Self.api)/3/drive/\(d)/upload/session/start", method: "POST")
        start.setValue("application/json", forHTTPHeaderField: "Content-Type")
        start.httpBody = try JSONSerialization.data(withJSONObject: [
            "conflict": "rename", "directory_id": folder.folderId, "file_name": name,
            "total_chunks": chunks, "total_size": size,
        ])
        let (sData, sResp) = try await URLSession.shared.data(for: start)
        guard let session = try check(sData, sResp) as? [String: Any], let token = session["token"] as? String else {
            throw KDriveError.badResponse
        }
        // L'API indique sur quel serveur envoyer les morceaux (« upload_url »).
        let host = (session["upload_url"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil } ?? Self.api

        // 2. Envoi des morceaux
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        for i in 0..<chunks {
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(Int64(i) * Self.chunkSize))
            guard let chunk = try handle.read(upToCount: Int(Self.chunkSize)), !chunk.isEmpty else { break }
            var r = try request("\(host)/3/drive/\(d)/upload/session/\(token)/chunk?chunk_number=\(i + 1)&chunk_size=\(chunk.count)", method: "POST")
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            var lastError: Error?
            for _ in 0..<3 {   // 3 essais par morceau (réseau mobile)
                do {
                    let (data, resp) = try await URLSession.shared.upload(for: r, from: chunk)
                    _ = try check(data, resp)
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            if let e = lastError { throw e }
            progress(Double(i + 1) / Double(chunks) * 0.98)
        }

        // 3. Fermeture : kDrive assemble le fichier
        var finish = try request("\(Self.api)/3/drive/\(d)/upload/session/\(token)/finish", method: "POST")
        finish.setValue("application/json", forHTTPHeaderField: "Content-Type")
        finish.httpBody = "{}".data(using: .utf8)
        let (fData, fResp) = try await URLSession.shared.data(for: finish)
        _ = try check(fData, fResp)
        progress(1)
    }
}
