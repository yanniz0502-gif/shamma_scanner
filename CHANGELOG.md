# Shamma Scanner — Changelog

## v6.7.55 → v6.7.69 (décembre 2026)

Gros bloc d'améliorations autour du Precheck, de la gestion des proxies, de
la détection anti-bot et de la robustesse des scans.

### 🎯 Precheck — les 3 moteurs Pure / iPlay / Ippon (à la OvAin)

- **Pure** (mode Bearer Token) : call direct `/c/portal.php?type=account_info`
  avec `Authorization: Bearer <token>`. Nouveau champ bearer dans l'UI,
  obligatoire pour ce mode. Fallback vers mode MAG classique si token vide.
- **iPlay** : handshake + get_profile signé complet avec payload OvAin-style
  (sn + device_id + signature + metrics + client_type=STB + image_version=2018).
- **Ippon** : variante minimaliste `auth_second_step=1&hw_version_2=adece2bb…`
  pour portails stricts (301702.com, 102103.com).
- Chaque bouton de mode pré-remplit l'URL Portail avec un serveur de la
  famille correspondante (`kKnownServers.Pure`, `.Iplay`, `.Ippon`).
- Reclic sur le même mode = rotation vers le serveur suivant (29/125/16 dispos).
- Rotation UAs par mode : Pure(MAG254), iPlay(×3), Ippon(×6 MAG+Tizen5).
- Toggle **Test MAJ+MIN ×2** : teste chaque MAC dans les 2 casings pour
  portails type Masterlocal qui n'acceptent qu'un casing précis.
- Toggle **Rotation proxy** : utilise le `ProxyManager` partagé, quarantaine
  exponentielle sur BAN, auto-swap entre proxies.
- Toggle **Pré-check sur le portail cible** : jette les proxies déjà bannis
  sur le portail cible avant de les mettre dans le pool.
- Arrêt auto sur burst de 10 bans IP consécutifs avec message clair.
- Log enrichi : chaque HIT montre `{Panel · Pays} | exp · L/V/S counts · conn · plan · user`.
- Ligne `[INFO] 🛡 Infinity · 🇫🇷 FR · v5.3.1 · 78 ms` au démarrage (analyse
  portail en parallèle), avec alertes WAF/honeypot/datacenter.
- Affichage de **tous les MACs testés** (y compris INVALID en gris) comme OvAin.
- Scroll auto `jumpTo` (plus fluide que l'ancien `animateTo`).
- Buffer étendu à 2000 lignes, limite MACs/pass étendue à 2000.

### 🌐 Gestion proxies

- **Dialogue rapide "Charger pool"** (icône ☁️ dans Precheck) avec :
  - Sélection multi-protocoles : HTTP / SOCKS4 / SOCKS5
  - Sélection multi-pays (28 drapeaux avec chips FilterChip)
  - Champ **Limite téléchargement** (chips 500/1000/2000/5000/10000/∞)
  - Pré-check contre le portail cible (optionnel)
  - Barre de progression live + bouton Annuler
- Sources mondiales **cumulées** aux sources country-aware (sinon les API par
  pays plafonnent à ~88 proxies ; avec cumul : 2000-10000 selon réglages).
- `ProxyManager` : mini-cooldown preventif 1.5s par proxy (évite les bursts
  détectables anti-bot), score succès/échec, quarantaine exponentielle
  20→300s, blacklist après N échecs cumulatifs ou consécutifs.
- **`ProxyChecker.checkAllAgainstTarget()`** : nouveau mode de check qui teste
  chaque proxy contre le portail IPTV cible et rejette ceux qui retournent
  429/502/503/520/522/524 (déjà en rate-limit). Pool final ultra-pur.
- +6 sources OvAin ajoutées : spys.me, hideip.me, VPSLab elite, Geonode FR/BE,
  ProxyScrape v2 country=fr.
- Pages Geonode étendues (5 pages × 500 proxies par pays × protocole).

### 🔒 Anti-Cloudflare — curl-impersonate chrome124

Nouveau service `CurlImpersonate` (`lib/services/curl_impersonate.dart`) qui
détecte automatiquement `third_party/curl-impersonate.exe` (fork lexiforest,
~4 Mo) à côté du binaire Shamma Windows et l'utilise pour le mode Pure.

- Reproduit l'empreinte TLS/JA3 d'un vrai Chrome 124
- Passe les WAF Cloudflare qui détectent `curl` standard
- 48 presets Chrome/Firefox/Safari/Edge disponibles dans `third_party/`
- Windows uniquement (Android reste sur curl standard — pas d'équivalent ARM64)
- Nouvelle méthode `ScannerService._runCurlImpersonate()` qui wrappe le binaire
  et retourne la full response (headers + body) pour détection Cloudflare laxiste
- `pureCheckAccount` détecte HIT sur 200 + (body "js" OU headers cf-ray/cloudflare
  OU JSON sans proxy) — matche la logique OvAin
- Détection BAN affinée : "access denied" / "attention required" / "blocked"
  seulement si pas de cf-ray

### 🛠️ ScannerService — robustesse & honeypot

- Signature double variante : sha256(snCut+mac) ET sha256(snCut+"+"+mac)
  essayées en cascade dans get_profile V1 et V1b (couvre portails modernes et
  historiques Stalker).
- Headers géo-FR étendus : X-Forwarded-For + X-Real-IP + **True-Client-IP** +
  **CF-Connecting-IP** + **Forwarded** (5 headers spoofés en même temps).
- Nouvelle cascade get_profile à **9 variantes** (V0 Ippon-mini, V1 OvAin-Full,
  V1b Shamma-Full, V2-V7 fallbacks).
- UAs étendus à 24 (ajoutés : MAG256/324/351, Tizen4/5/6, WebOS4/5, AndroidTV,
  variantes r200 et s pour MAG250/254/322) — l'écran "Type serveur" expose
  tous ces UAs et ils fonctionnent réellement maintenant.
- `_checkMac` préserve le casing du MAC entrant (MAJ ou min) dans les cookies
  envoyés au portail, tout en calculant le SN/signature en MAJUSCULES.
- Détection honeypot **relâchée** : threshold répétition passé de 5 à 20
  occurrences, liste de mots-clés réduite aux insultes explicites (plus de
  faux positifs sur portails Stalker normaux).
- Garde-fou : si un UA forcé inconnu est passé, retombe sur la liste complète
  au lieu de planter avec "Bad state: No element".

### 🗂️ Mini-hits

Nouveau format de fichier **mini-hit** (hits restrictifs sans creds) sauvé
dans `Hits/Shamma Scanner/Mini-hits/<JJ-MM-AAAA>/<portail>.txt`. Contient
uniquement : expiration, pays serveur, panel, version, quantités Live/VOD/Séries,
bouquets, connexions max, plan, flux testés (Player API, M3U, TS, Enigma2),
MAC (si MAG) ou user:pass + lien M3U (si Xtream). Pensé pour le partage sûr
ou suivi rapide sans exposer les creds.

### 📡 Badge VPN / réseau

`NetworkStatusService` affiche un badge dans l'AppBar (source_screen + dashboard)
avec le pays + état (VPN / PROXY / HOSTING / DIRECT) + drapeau emoji. Au tap,
dialog avec IP, ville, ISP, ASN, chips d'état et bouton Rafraîchir. Détection
VPN auto via matching ISP sur ~25 providers connus.

### 🛡️ Divers

- Fichier `curl_impersonate.dart` + dossier `third_party/` (binaire + presets)
- Bouton "Suivant" de server_type_screen refait en ElevatedButton avec
  contraste blanc/primary pour être lisible sur TOUS les thèmes (le thème
  Portugal cassait le bouton quasi invisible)
- Timeout IP check étendu, cache DNS, cache portal_detect
- Un badge VPN qui se met à jour auto toutes les 2 min

### 📦 Build

- APK Android : 117.7 MB
- Exe Windows : 35 MB (inclut `third_party/curl-impersonate.exe` + 48 presets)
- Installeur NSIS : compilé via `shamma_sfx.nsi` avec version auto
