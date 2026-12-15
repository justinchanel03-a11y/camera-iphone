# Caméra 4K — app iPhone

App native (SwiftUI + AVFoundation) :

- **4K à 60 i/s** en HEVC (ou 4K 30, 1080p 60, 1080p 30), stabilisation automatique ;
- **roue de zoom** comme l'app Appareil photo (glisser le pouce, toucher 0,5 / 1 / 2…, pincer l'image), avec passage automatique d'un objectif à l'autre **pendant** l'enregistrement ;
- enregistrement **automatique dans Photos**, ★ Favori = ♡ dans Photos ;
- **galerie** : Toutes / ★ Favoris / Autres, sélection multiple, envoi groupé, partage, suppression ;
- **kDrive** : chaque vidéo part dans ton dossier « Favori » ou « Autre » (API officielle Infomaniak, envoi par morceaux pour les gros fichiers).

## Comment l'app est fabriquée

Tu n'as pas besoin de Mac : à chaque modification, GitHub compile l'app sur un Mac dans le cloud
(onglet **Actions**) et publie le fichier installable **`Camera4K.ipa`** dans
**Releases › app-latest** :
https://github.com/justinchanel03-a11y/camera-iphone/releases/tag/app-latest

Ce fichier n'est pas signé : il doit être signé avec ton identifiant Apple au moment de l'installation.

## Installer sur l'iPhone (gratuit, avec un ordinateur Windows ou Mac)

1. Sur l'ordinateur, installe **Sideloadly** (sideloadly.io) et **iTunes** (version du site d'Apple, pas celle du Microsoft Store) si tu es sur Windows.
2. Télécharge `Camera4K.ipa` depuis le lien ci-dessus.
3. Branche l'iPhone en USB, déverrouille-le et touche « Se fier à cet ordinateur ».
4. Dans Sideloadly : glisse `Camera4K.ipa`, saisis ton identifiant Apple, clique **Start**.
5. Sur l'iPhone :
   - Réglages › Confidentialité et sécurité › **Mode développeur** › activer (l'iPhone redémarre) ;
   - Réglages › Général › **VPN et gestion de l'appareil** › ton identifiant Apple › **Faire confiance**.
6. Ouvre **Caméra 4K** et autorise Caméra, Micro et Photos.

Avec un identifiant Apple gratuit, l'app doit être **re-signée tous les 7 jours** (relancer Sideloadly ;
il peut le faire automatiquement par Wi-Fi si l'ordinateur reste allumé). Tes vidéos restent dans l'app.

Avec un compte **Apple Developer payant** (99 $/an), l'app peut être distribuée par **TestFlight** :
plus besoin d'ordinateur ni de re-signature hebdomadaire (il faut alors ajouter la signature au workflow).

## Configurer kDrive

Dans l'app : ⚙︎ › kDrive

1. **Jeton** : Manager Infomaniak › ton profil › Développeur › **Tokens API** › créer un token avec l'accès **kDrive**. Colle-le dans l'app (il est rangé dans le trousseau de l'iPhone).
2. **Liens des dossiers** : dans kDrive sur le web, ouvre le dossier « Favori » et copie l'adresse de la page
   (elle contient `…/drive/123456/files/789`). Pareil pour « Autre ».
3. Touche **Enregistrer et tester** : l'app affiche le nom des deux dossiers si tout est bon.

Garde l'app ouverte pendant un envoi : iOS coupe les apps en arrière-plan au bout de quelques secondes.

## Structure

- `project.yml` : description du projet (générée en projet Xcode par XcodeGen) ;
- `Camera4K/CameraController.swift` : caméra, format 4K 60, zoom, enregistrement ;
- `Camera4K/CameraViews.swift` : aperçu, roue de zoom, bouton ;
- `Camera4K/ContentView.swift` : écran principal et carte « Vidéo prête » ;
- `Camera4K/GalleryView.swift` : galerie et lecteur ;
- `Camera4K/SettingsView.swift` : réglages ;
- `Camera4K/Services.swift` : Photos, trousseau, client kDrive ;
- `Camera4K/UploadManager.swift` : file d'envoi kDrive ;
- `Camera4K/VideoLibrary.swift` : stockage des vidéos dans l'app.
