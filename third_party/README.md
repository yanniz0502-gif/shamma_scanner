# third_party/

Contient **curl-impersonate** (fork lexiforest v2.4.2 pour Windows x86_64),
utilisé en option par Shamma sur Windows pour les requêtes du mode Precheck
Pure. Reproduit l'empreinte TLS/JA3 d'un vrai navigateur (Chrome / Firefox /
Safari / Edge) pour passer les WAF type Cloudflare qui détectent
instantanément `curl` standard.

## Fichiers

- `curl-impersonate.exe` (~4 Mo) — binaire principal
- `curl-impersonate-config` — config du binaire
- `curl_<browser><version>.bat` (48 fichiers) — wrappers par preset de
  navigateur (chrome100…chrome154, firefox133…firefox160, safari153…safari270,
  edge99, edge101, tor145)
- `LICENSE_*` — licences des composants (BoringSSL, Brotli, cURL, nghttp2,
  nghttp3, ngtcp2, zlib, zstd, cares)

## Intégration Shamma

`lib/services/curl_impersonate.dart` cherche automatiquement ce dossier à
côté du binaire release Windows (via `Platform.resolvedExecutable`). Si
trouvé, le mode Precheck Pure l'utilise en priorité via `curl_chrome124.bat`.

Si le dossier n'est pas copié dans le dossier de sortie du build, Shamma
retombe sur le `curl.exe` système — fonctionnel mais détectable par les WAF
avancés.

## Build Windows

Le dossier doit être copié dans `build/windows/x64/runner/Release/` après
chaque `flutter build windows`. Automatisé dans le script PowerShell de
build :

```powershell
Copy-Item -Recurse -Force "third_party" "build\windows\x64\runner\Release\"
```

## Build Android

**Non applicable** — curl-impersonate n'est pas disponible en ARM64 Android.
Sur Android, Shamma reste sur `curl` standard. Les portails sous WAF agressif
(Cloudflare) seront moins accessibles que sur Windows.

## Source

Fork maintenu : https://github.com/lexiforest/curl-impersonate
Release : v2.4.2 (2024)
