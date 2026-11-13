<p align="center">
  <img src="assets/logo.png" width="170" alt="ONI Logo" />
</p>

<h1 align="center">🦅 Shamma MacScanner V5 AI</h1>

<p align="center"><i>by ONI</i></p>

Application **Flutter (Android)** de scan de portails IPTV — prend en charge les comptes **MAG / Stalker**, **Xtream Codes** et **M3U**.

> ⚠️ Outil destiné à un usage **autorisé** uniquement (test de tes propres serveurs / portails dont tu as l'autorisation). L'utilisateur est seul responsable de l'usage qu'il en fait.

---

## ✨ Fonctionnalités

- **3 moteurs de scan** :
  - **MAG / Stalker** — handshake complet (token → profile → account info), test multi-modèles (MAG200/250/254/270…), rotation User-Agent + IP française.
  - **Xtream Codes** — `player_api.php` / `panel_api.php`, détection auth/statut/expiration, comptage Live / VOD / Séries.
  - **M3U** — validation du flux `get.php`.
- **Empreinte TLS libcurl** (via `flutter_curl`) pour le handshake MAG, afin de contourner les portails qui filtrent l'empreinte TLS.
- **Scan multi-threads** configurable (package `executor`).
- **Rotation de proxies** optionnelle.
- **Détection de honeypot** (arrêt automatique si trop de hits consécutifs).
- **Dashboard temps réel enrichi** : temps écoulé + ETA, restants, %, CPM, taux de hit, compteur d'erreurs, console live colorée, cartes de hits détaillées (badge type + Live/VOD/Séries).
- **🔊 Son à chaque hit** : activable/désactivable, son personnalisé au choix (`.mp3`/`.wav`), vibration, réglage mémorisé.
- **Notifications Telegram** optionnelles (bot token + chat id).
- **Sauvegarde des hits** sur disque (`/storage/emulated/0/Hits/…`).
- **Interface multilingue** : 🇫🇷 Français · 🇬🇧 Anglais · 🇪🇸 Espagnol · 🇩🇪 Allemand.

---

## 🛠️ Stack technique

- **Flutter / Dart** (SDK `>=3.0.0 <4.0.0`)
- `dio` + `flutter_curl` (requêtes HTTP / handshake TLS)
- `audioplayers` + `shared_preferences` (son des hits + persistance)
- `file_picker`, `permission_handler`, `crypto`, `executor`, `html`

---

## 🚀 Installation & build

```bash
# Récupérer les dépendances
flutter pub get

# Lancer en debug sur un appareil connecté
flutter run

# Générer un APK release
flutter build apk --release
```

> Après l'ajout d'un plugin natif (`audioplayers`, `shared_preferences`, `flutter_curl`), fais un **rebuild complet** (`flutter run` à froid), un hot reload ne suffit pas.

---

## 📁 Structure

```
lib/
├── main.dart
├── screens/          # UI (dashboard, combo, telegram/IA, splash…)
└── services/
    ├── scanner_service.dart   # moteurs MAG / Xtream / M3U
    ├── translations.dart      # i18n (fr/en/es/de)
    ├── proxy_manager.dart
    ├── telegram_notifier.dart
    └── ai_manager.dart
assets/
├── logo.png
└── hit.wav           # son de notification par défaut
```

---

## 📝 Notes

- Les APK de build sont **exclus du dépôt** (`.gitignore`).
- Un portail qui renvoie `{"error":"There is an Database Error"}` a sa **base de données HS côté serveur** — ce n'est pas un bug de l'app ; il faut un portail vivant.
