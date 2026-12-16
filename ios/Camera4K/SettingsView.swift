import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var library: VideoLibrary
    @Environment(\.dismiss) private var dismiss

    @AppStorage("quality") private var qualityRaw = VideoQuality.uhd60.rawValue
    @AppStorage("lens") private var lensRaw = LensMode.auto.rawValue
    @AppStorage("autoPhotos") private var autoPhotos = true
    @AppStorage("favoriteByDefault") private var favoriteByDefault = false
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
                        ForEach(camera.availableQualities) { Text($0.label).tag($0.rawValue) }
                        if !camera.availableQualities.contains(where: { $0.rawValue == qualityRaw }),
                           let q = VideoQuality(rawValue: qualityRaw) {
                            Text("\(q.label) (indisponible)").tag(qualityRaw)
                        }
                    }
                    .onChange(of: qualityRaw) { _, _ in applyCamera() }
                    Picker("Objectif", selection: $lensRaw) {
                        ForEach(camera.availableLenses) { Text($0.label).tag($0.rawValue) }
                    }
                    .onChange(of: lensRaw) { _, _ in applyCamera() }
                    LabeledContent("Obtenu", value: camera.activeQuality?.label ?? "…")
                    LabeledContent("Caméra", value: camera.cameraName)
                    if let n = camera.note { Text(n).font(.footnote).foregroundColor(.orange) }
                } header: { Text("Vidéo") } footer: {
                    Text("La liste montre ce que cet iPhone sait filmer. « Automatique » change d’objectif quand tu zoomes, ce qui peut faire un petit saut d’image : choisis un seul objectif pour une image parfaitement continue (zoom numérique). Format HEVC ; en 4K 60, une minute pèse environ 400 Mo.")
                }

                Section {
                    Toggle("Enregistrer automatiquement dans Photos", isOn: $autoPhotos)
                    Toggle("Nouvelles vidéos en Favori", isOn: $favoriteByDefault)
                } footer: {
                    Text("Activé : chaque vidéo est ajoutée à Photos dès la fin de la prise (« Favori » met aussi le ♡). Désactivé : les vidéos restent dans l’app ; ajoute-les à Photos depuis la galerie. Par défaut, une nouvelle vidéo est classée « Autre ».")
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

    private func applyCamera() {
        camera.change(quality: VideoQuality(rawValue: qualityRaw) ?? .uhd60,
                      lens: LensMode(rawValue: lensRaw) ?? .auto)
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
