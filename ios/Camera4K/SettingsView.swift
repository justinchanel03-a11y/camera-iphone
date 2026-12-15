import SwiftUI

struct SettingsView: View {
    var onQualityChange: (VideoQuality) -> Void

    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var library: VideoLibrary
    @Environment(\.dismiss) private var dismiss

    @AppStorage("quality") private var qualityRaw = VideoQuality.uhd60.rawValue
    @AppStorage("autoPhotos") private var autoPhotos = true
    @AppStorage("autoKDrive") private var autoKDrive = false
    @AppStorage(KDriveSettings.favKey) private var favLink = ""
    @AppStorage(KDriveSettings.otherKey) private var otherLink = ""

    @State private var token = KDriveSettings.token
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Qualité", selection: $qualityRaw) {
                        ForEach(VideoQuality.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .onChange(of: qualityRaw) { _, new in
                        if let q = VideoQuality(rawValue: new) { onQualityChange(q) }
                    }
                    LabeledContent("Obtenu", value: camera.activeQuality?.label ?? "…")
                    LabeledContent("Caméra", value: camera.cameraName)
                    if let n = camera.note { Text(n).font(.footnote).foregroundColor(.orange) }
                } header: { Text("Vidéo") } footer: {
                    Text("Format HEVC (Haute efficacité). En 4K 60, une minute pèse environ 400 Mo.")
                }

                Section {
                    Toggle("Enregistrer automatiquement dans Photos", isOn: $autoPhotos)
                } footer: {
                    Text("Chaque vidéo est ajoutée à Photos dès la fin de la prise. « Favori » met aussi le ♡ dans Photos.")
                }

                Section {
                    SecureField("Jeton API Infomaniak", text: $token)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { Keychain.set(token, for: KDriveSettings.tokenKey) }
                    TextField("Lien du dossier « Favori »", text: $favLink, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                    TextField("Lien du dossier « Autre »", text: $otherLink, axis: .vertical)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                    Button(testing ? "Vérification…" : "Enregistrer et tester") { Task { await test() } }
                        .disabled(testing)
                    if let r = testResult { Text(r).font(.footnote) }
                    Toggle("Envoyer automatiquement à la fin de chaque vidéo", isOn: $autoKDrive)
                } header: { Text("kDrive") } footer: {
                    Text("""
                    1. Jeton : sur le site Infomaniak, ouvre le Manager › ton profil › « Développeur » › « Tokens API » › Créer un token avec l’accès kDrive. Colle-le ici.
                    2. Liens : dans kDrive sur le web, ouvre le dossier « Favori » et copie l’adresse de la page (elle contient …/drive/123456/files/789). Pareil pour « Autre ».
                    Le jeton reste dans le trousseau de l’iPhone. Garde l’app ouverte pendant un envoi.
                    """)
                }

                Section {
                    LabeledContent("Vidéos dans l’app", value: "\(library.items.count) · \(Format.size(library.totalSize))")
                } footer: {
                    Text("Les vidéos sont aussi visibles dans l’app Fichiers › Sur mon iPhone › Caméra 4K › Videos.")
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("OK") { Keychain.set(token, for: KDriveSettings.tokenKey); dismiss() }
                }
            }
        }
    }

    private func test() async {
        Keychain.set(token, for: KDriveSettings.tokenKey)
        guard !token.isEmpty else { testResult = "Colle d’abord ton jeton."; return }
        guard let fav = KDriveFolder.parse(favLink), let other = KDriveFolder.parse(otherLink) else {
            testResult = "Lien de dossier non reconnu : il doit contenir …/drive/<numéro>/files/<numéro>."
            return
        }
        testing = true
        defer { testing = false }
        let client = KDriveClient(token: token)
        do {
            let a = try await client.folderName(fav)
            let b = try await client.folderName(other)
            testResult = "✓ Connecté. Favoris → « \(a) », Autres → « \(b) »."
        } catch {
            testResult = "✗ \(error.localizedDescription)"
        }
    }
}
