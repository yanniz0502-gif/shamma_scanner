// ignore_for_file: avoid_print
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Bibliothèque de comptes IPTV sauvegardés (MAG, Xtream, M3U).
/// Persistant via SharedPreferences. Utilisé pour :
///  - rejouer un compte sans refaire un scan
///  - partager entre scanner et lecteur standalone
class AccountLibraryService {
  static const _storageKey = 'account_library_v1';
  static List<SavedAccount> _cache = [];
  static bool _loaded = false;

  static Future<void> _load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey) ?? '[]';
      final list = jsonDecode(raw) as List;
      _cache = list.map((e) => SavedAccount.fromJson(e as Map<String, dynamic>)).toList();
    } catch (e) {
      print('[LIB] load err: $e');
    }
    _loaded = true;
  }

  static Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, jsonEncode(_cache.map((a) => a.toJson()).toList()));
    } catch (e) {
      print('[LIB] save err: $e');
    }
  }

  /// Liste de tous les comptes sauvegardés (plus récents en premier).
  static Future<List<SavedAccount>> list() async {
    await _load();
    final out = List<SavedAccount>.from(_cache);
    out.sort((a, b) => b.addedMs.compareTo(a.addedMs));
    return out;
  }

  /// Ajoute un compte depuis un hit scanner ou une saisie manuelle.
  /// Déduplique par (type, server, mac/user).
  /// Si un compte identique existe déjà, enrichit ses champs vides
  /// (expires, counts) avec les nouvelles valeurs si elles sont dispo.
  static Future<bool> add(SavedAccount acc) async {
    await _load();
    final key = acc.dedupKey();
    final idx = _cache.indexWhere((a) => a.dedupKey() == key);
    if (idx >= 0) {
      // Enrichir les champs manquants sur le compte existant
      final old = _cache[idx];
      final enriched = old.copyWith(
        expires: (old.expires == null || old.expires!.isEmpty || old.expires == 'Inconnu')
            ? acc.expires : old.expires,
        liveCount: old.liveCount ?? acc.liveCount,
        vodCount: old.vodCount ?? acc.vodCount,
        seriesCount: old.seriesCount ?? acc.seriesCount,
        liveCats:   old.liveCats   ?? acc.liveCats,
        vodCats:    old.vodCats    ?? acc.vodCats,
        seriesCats: old.seriesCats ?? acc.seriesCats,
      );
      if (enriched.expires != old.expires ||
          enriched.liveCount != old.liveCount ||
          enriched.vodCount != old.vodCount ||
          enriched.seriesCount != old.seriesCount ||
          enriched.liveCats != old.liveCats ||
          enriched.vodCats != old.vodCats ||
          enriched.seriesCats != old.seriesCats) {
        _cache[idx] = enriched;
        await _save();
      }
      return false;
    }
    _cache.add(acc);
    await _save();
    return true;
  }

  /// Met à jour un compte existant avec les champs d'un hit fraîchement scanné.
  /// Écrase les champs expires/counts si le hit en fournit (même si déjà présents).
  static Future<void> updateFromHit(String id, Map<String, dynamic> hit) async {
    await _load();
    final idx = _cache.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    final fresh = SavedAccount.fromHit(hit);
    final old = _cache[idx];
    _cache[idx] = old.copyWith(
      expires: (fresh.expires != null && fresh.expires!.isNotEmpty) ? fresh.expires : old.expires,
      liveCount: fresh.liveCount ?? old.liveCount,
      vodCount: fresh.vodCount ?? old.vodCount,
      seriesCount: fresh.seriesCount ?? old.seriesCount,
      liveCats:   fresh.liveCats   ?? old.liveCats,
      vodCats:    fresh.vodCats    ?? old.vodCats,
      seriesCats: fresh.seriesCats ?? old.seriesCats,
    );
    await _save();
  }

  /// Met à jour le label et/ou les notes d'un compte existant.
  static Future<void> update(String id, {String? label, String? notes, String? source}) async {
    await _load();
    final idx = _cache.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    final a = _cache[idx];
    _cache[idx] = a.copyWith(
      label: label ?? a.label,
      notes: notes ?? a.notes,
      source: source ?? a.source,
    );
    await _save();
  }

  /// Met à jour le timestamp "dernier usage" pour tri par récence d'usage.
  static Future<void> markUsed(String id) async {
    await _load();
    final idx = _cache.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    _cache[idx] = _cache[idx].copyWith(lastUsedMs: DateTime.now().millisecondsSinceEpoch);
    await _save();
  }

  static Future<void> remove(String id) async {
    await _load();
    _cache.removeWhere((a) => a.id == id);
    await _save();
  }

  /// v6.9.96 — Supprime en lot une liste d'IDs (sélection multiple).
  /// Retourne le nombre réellement supprimé.
  static Future<int> removeMany(Iterable<String> ids) async {
    await _load();
    final set = ids.toSet();
    final before = _cache.length;
    _cache.removeWhere((a) => set.contains(a.id));
    final removed = before - _cache.length;
    if (removed > 0) await _save();
    return removed;
  }

  /// v6.9.96 — Supprime tous les comptes d'une source donnée ('hit' | 'manual').
  /// Retourne le nombre réellement supprimé.
  static Future<int> removeBySource(String source) async {
    await _load();
    final before = _cache.length;
    _cache.removeWhere((a) => a.source == source);
    final removed = before - _cache.length;
    if (removed > 0) await _save();
    return removed;
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    _cache.clear();
    _loaded = false;
  }

  static Future<int> count() async {
    await _load();
    return _cache.length;
  }

  /// Export complet au format JSON (pour partage/sauvegarde).
  static Future<String> exportJson() async {
    await _load();
    return jsonEncode(_cache.map((a) => a.toJson()).toList());
  }

  /// Import depuis JSON (fusionne, ne remplace pas).
  /// Retourne le nombre de comptes réellement ajoutés.
  static Future<int> importJson(String json) async {
    await _load();
    try {
      final list = jsonDecode(json) as List;
      int added = 0;
      for (final item in list) {
        final acc = SavedAccount.fromJson(item as Map<String, dynamic>);
        if (await add(acc)) added++;
      }
      return added;
    } catch (e) {
      print('[LIB] import err: $e');
      return 0;
    }
  }
}

class SavedAccount {
  final String id;
  final String type;  // 'mag' | 'xtream' | 'm3u'
  final String server;
  final String? mac;        // mag
  final String? user;       // xtream
  final String? password;   // xtream
  final String? m3uUrl;     // m3u direct
  final String? label;      // nom affiché personnalisé
  final String? notes;
  final String? expires;    // date d'expiration vue (optionnel)
  final int? liveCount;
  final int? vodCount;
  final int? seriesCount;
  // v6.9.28 — catégories et pays snapshotés depuis le hit : la fiche
  // détaillée (bouton « i ») peut ainsi afficher la liste des bouquets
  // Live / VOD / Séries et les pays détectés sans retourner au serveur.
  final List<String>? liveCats;
  final List<String>? vodCats;
  final List<String>? seriesCats;
  final int addedMs;
  final int lastUsedMs;
  // v6.9.95 — Origine du compte : 'hit' (issu d'un scan) ou 'manual' (ajouté
  // à la main depuis l'écran Ajouter un compte). Permet de séparer dans la
  // bibliothèque. Les comptes antérieurs à v6.9.95 n'ont pas ce champ en
  // storage : _load leur assigne 'hit' par défaut (la grande majorité).
  final String source;

  SavedAccount({
    required this.id,
    required this.type,
    required this.server,
    this.mac, this.user, this.password, this.m3uUrl,
    this.label, this.notes, this.expires,
    this.liveCount, this.vodCount, this.seriesCount,
    this.liveCats, this.vodCats, this.seriesCats,
    required this.addedMs,
    required this.lastUsedMs,
    this.source = 'hit',
  });

  factory SavedAccount.create({
    required String type,
    required String server,
    String? mac, String? user, String? password, String? m3uUrl,
    String? label, String? notes, String? expires,
    int? liveCount, int? vodCount, int? seriesCount,
    List<String>? liveCats, List<String>? vodCats, List<String>? seriesCats,
    String source = 'hit',
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return SavedAccount(
      id: 'acc_${now}_${(mac ?? user ?? m3uUrl ?? "").hashCode.abs()}',
      type: type, server: server,
      mac: mac, user: user, password: password, m3uUrl: m3uUrl,
      label: label, notes: notes, expires: expires,
      liveCount: liveCount, vodCount: vodCount, seriesCount: seriesCount,
      liveCats: liveCats, vodCats: vodCats, seriesCats: seriesCats,
      addedMs: now, lastUsedMs: now,
      source: source,
    );
  }

  /// Crée depuis un hit du scanner.
  factory SavedAccount.fromHit(Map<String, dynamic> hit) {
    final type = (hit['type'] ?? 'mag').toString();
    // Nos hits utilisent la clé 'exp'; on accepte aussi 'expires'/'exp_date'/'expiration'
    final expVal = hit['exp'] ?? hit['expires'] ?? hit['exp_date'] ??
                   hit['expiration'] ?? hit['expiry'];
    final expStr = expVal?.toString().trim();
    return SavedAccount.create(
      type: type,
      server: (hit['host'] ?? hit['server'] ?? hit['_server'] ?? '').toString(),
      mac: hit['mac']?.toString(),
      user: hit['user']?.toString(),
      password: hit['pass']?.toString() ?? hit['password']?.toString(),
      m3uUrl: hit['m3u_url']?.toString(),
      expires: (expStr != null && expStr.isNotEmpty && expStr != 'null') ? expStr : null,
      liveCount: _asInt(hit['live_count'] ?? hit['live']),
      vodCount: _asInt(hit['vod_count'] ?? hit['vod']),
      seriesCount: _asInt(hit['series_count'] ?? hit['series']),
      liveCats:   _asStrList(hit['live_cats']),
      vodCats:    _asStrList(hit['vod_cats']),
      seriesCats: _asStrList(hit['series_cats']),
    );
  }

  static List<String>? _asStrList(dynamic v) {
    if (v == null) return null;
    if (v is List) {
      final out = v.map((e) => e?.toString() ?? '').where((s) => s.isNotEmpty).toList();
      return out.isEmpty ? null : out;
    }
    return null;
  }

  static int? _asInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    return int.tryParse(v.toString());
  }

  String dedupKey() {
    final idn = mac ?? user ?? m3uUrl ?? '';
    return '$type|$server|$idn'.toLowerCase();
  }

  String get displayName {
    if (label != null && label!.isNotEmpty) return label!;
    final idn = mac ?? user ?? m3uUrl ?? '?';
    return '${type.toUpperCase()} · $idn';
  }

  SavedAccount copyWith({
    String? label, String? notes, int? lastUsedMs,
    String? expires, int? liveCount, int? vodCount, int? seriesCount,
    List<String>? liveCats, List<String>? vodCats, List<String>? seriesCats,
    String? source,
  }) =>
      SavedAccount(
        id: id, type: type, server: server,
        mac: mac, user: user, password: password, m3uUrl: m3uUrl,
        label: label ?? this.label, notes: notes ?? this.notes,
        expires: expires ?? this.expires,
        liveCount: liveCount ?? this.liveCount,
        vodCount: vodCount ?? this.vodCount,
        seriesCount: seriesCount ?? this.seriesCount,
        liveCats: liveCats ?? this.liveCats,
        vodCats: vodCats ?? this.vodCats,
        seriesCats: seriesCats ?? this.seriesCats,
        addedMs: addedMs,
        lastUsedMs: lastUsedMs ?? this.lastUsedMs,
        source: source ?? this.source,
      );

  Map<String, dynamic> toJson() => {
    'id': id, 'type': type, 'server': server,
    if (mac != null) 'mac': mac,
    if (user != null) 'user': user,
    if (password != null) 'password': password,
    if (m3uUrl != null) 'm3u_url': m3uUrl,
    if (label != null) 'label': label,
    if (notes != null) 'notes': notes,
    if (expires != null) 'expires': expires,
    if (liveCount != null) 'live_count': liveCount,
    if (vodCount != null) 'vod_count': vodCount,
    if (seriesCount != null) 'series_count': seriesCount,
    if (liveCats != null)   'live_cats':   liveCats,
    if (vodCats != null)    'vod_cats':    vodCats,
    if (seriesCats != null) 'series_cats': seriesCats,
    'added': addedMs, 'last_used': lastUsedMs,
    'source': source,
  };

  factory SavedAccount.fromJson(Map<String, dynamic> j) => SavedAccount(
    id: j['id'] as String,
    type: j['type'] as String,
    server: j['server'] as String,
    mac: j['mac'] as String?,
    user: j['user'] as String?,
    password: j['password'] as String?,
    m3uUrl: j['m3u_url'] as String?,
    label: j['label'] as String?,
    notes: j['notes'] as String?,
    expires: j['expires'] as String?,
    liveCount: j['live_count'] as int?,
    vodCount: j['vod_count'] as int?,
    seriesCount: j['series_count'] as int?,
    liveCats:   _asStrList(j['live_cats']),
    vodCats:    _asStrList(j['vod_cats']),
    seriesCats: _asStrList(j['series_cats']),
    addedMs: j['added'] as int? ?? 0,
    lastUsedMs: j['last_used'] as int? ?? 0,
    source: (j['source'] as String?) ?? 'hit',
  );

  /// Reconstruit un "hit" compatible PlayerScreen pour rejouer ce compte.
  Map<String, dynamic> toHit() => {
    'type': type,
    'host': server,
    'server': server,
    if (mac != null) 'mac': mac,
    if (user != null) 'user': user,
    if (password != null) 'pass': password,
    if (m3uUrl != null) 'm3u_url': m3uUrl,
    if (expires != null) 'exp': expires,
    if (expires != null) 'expires': expires,
    if (liveCount != null) 'live': liveCount,
    if (liveCount != null) 'live_count': liveCount,
    if (vodCount != null) 'vod': vodCount,
    if (vodCount != null) 'vod_count': vodCount,
    if (seriesCount != null) 'series': seriesCount,
    if (seriesCount != null) 'series_count': seriesCount,
    if (liveCats != null)   'live_cats':   liveCats,
    if (vodCats != null)    'vod_cats':    vodCats,
    if (seriesCats != null) 'series_cats': seriesCats,
  };
}
