import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import '../services/translations.dart';
import '../services/scanner_service.dart';
import 'mini_player_screen.dart';
import 'player_screen.dart';

/// Ecran "Tester un serveur" : verifie un seul compte / MAC a la main
/// et affiche le status detaille (le meme moteur que le scan complet).
class ServerTestScreen extends StatefulWidget {
  final String language;

  const ServerTestScreen({super.key, required this.language});

  @override
  State<ServerTestScreen> createState() => _ServerTestScreenState();
}

class _ServerTestScreenState extends State<ServerTestScreen> {
  final _serverCtrl = TextEditingController();
  final _comboCtrl  = TextEditingController(); // MAG: MAC, Xtream auto: user:pass
  final _userCtrl   = TextEditingController(); // Xtream: username séparé
  final _passCtrl   = TextEditingController(); // Xtream: password séparé
  final _scanner = ScannerService();

  String _type = 'auto';
  bool _loading = false;
  Map<String, dynamic>? _result;

  bool _streamLoading = false;
  Map<String, dynamic>? _streamResult;
  bool _channelsLoading = false;

  // Portails enregistres (serveur + combo + type), persistes.
  List<Map<String, String>> _saved = [];
  final Set<int> _refreshingIdx = {}; // indices en cours de rafraîchissement

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('shamma_saved_portals');
      if (raw != null && raw.isNotEmpty) {
        final list = (jsonDecode(raw) as List)
            .map((e) => Map<String, String>.from(e as Map))
            .toList();
        if (mounted) setState(() => _saved = list);
      }
    } catch (_) {}
  }

  Future<void> _persistSaved() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('shamma_saved_portals', jsonEncode(_saved));
    } catch (_) {}
  }

  Future<void> _savePortal() async {
    final server = _serverCtrl.text.trim();
    final combo = _effectiveCombo;
    if (server.isEmpty || combo.isEmpty || combo == ':') return;
    _saved.removeWhere((e) => e['server'] == server && e['combo'] == combo);
    final entry = <String, String>{
      'server': server,
      'combo': combo,
      'type': _type,
      'savedAt': DateTime.now().toIso8601String(),
    };
    // Enrichir avec le résultat de vérification si disponible
    if (_result != null && _result!['valid'] == true) {
      if (_result!['exp'] != null) entry['exp'] = _result!['exp'].toString();
      if (_result!['days'] != null) entry['days'] = _result!['days'].toString();
      if (_result!['live'] != null) entry['live'] = _result!['live'].toString();
      if (_result!['vod'] != null) entry['vod'] = _result!['vod'].toString();
      final detType = (_result!['type'] ?? _type).toString().toLowerCase();
      entry['type'] = detType;
    }
    _saved.insert(0, entry);
    if (_saved.length > 30) _saved = _saved.sublist(0, 30);
    setState(() {});
    await _persistSaved();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('ts_saved')), duration: const Duration(seconds: 1),
            backgroundColor: Colors.green[800]),
      );
    }
  }

  Future<void> _deleteSaved(int i) async {
    setState(() => _saved.removeAt(i));
    await _persistSaved();
  }

  Future<void> _refreshPortalExpiry(Map<String, String> p, int idx) async {
    if (_refreshingIdx.contains(idx)) return;
    setState(() => _refreshingIdx.add(idx));
    final prevServer = _serverCtrl.text;
    final prevCombo = _comboCtrl.text;
    final prevType = _type;
    _serverCtrl.text = p['server'] ?? '';
    _comboCtrl.text = p['combo'] ?? '';
    _type = p['type'] ?? 'auto';
    await _check();
    if (_result != null) await _updateSavedFromResult(p, _result!);
    _serverCtrl.text = prevServer;
    _comboCtrl.text = prevCombo;
    _type = prevType;
    _result = null;
    if (mounted) setState(() => _refreshingIdx.remove(idx));
  }

  void _applySaved(Map<String, String> p) {
    setState(() {
      _serverCtrl.text = p['server'] ?? '';
      _comboCtrl.text = p['combo'] ?? '';
      _type = p['type'] ?? 'auto';
      _result = null;
      _streamResult = null;
    });
  }

  /// Met à jour silencieusement l'expiry d'une entrée sauvegardée après vérification.
  Future<void> _updateSavedFromResult(Map<String, String> p, Map<String, dynamic> result) async {
    if (result['valid'] != true || !mounted) return;
    final idx = _saved.indexWhere(
        (e) => e['server'] == p['server'] && e['combo'] == p['combo']);
    if (idx < 0) return;
    final updated = Map<String, String>.from(_saved[idx]);
    final exp = result['exp']?.toString() ?? '';
    if (exp.isNotEmpty && exp != 'Inconnu') updated['exp'] = exp;
    if (result['days'] != null) updated['days'] = result['days'].toString();
    if (result['live'] != null) updated['live'] = result['live'].toString();
    if (result['vod'] != null) updated['vod'] = result['vod'].toString();
    updated['type'] = (result['type'] ?? p['type'] ?? 'auto').toString().toLowerCase();
    setState(() => _saved[idx] = updated);
    await _persistSaved();
  }

  /// Tap sur une puce = remplit les champs.
  /// MAG → lecture directe + check expiry en arrière-plan ; Xtream → vérification + maj expiry.
  Future<void> _playSaved(Map<String, String> p) async {
    _applySaved(p);
    final combo = (p['combo'] ?? '').trim();
    if (combo.isEmpty) return;
    final isMac = RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$')
        .hasMatch(combo.replaceAll('-', ':'));
    if (isMac) {
      // Lance la lecture ET vérifie l'expiry en parallèle (si pas encore connue)
      final needsExpiry = p['exp'] == null || p['exp']!.isEmpty || p['exp'] == 'Inconnu';
      if (needsExpiry) {
        // Vérification en arrière-plan sans bloquer la lecture
        _scanner.checkAccount(p['server'] ?? '', combo, 'mag', null).then((result) {
          _updateSavedFromResult(p, result);
        }).catchError((_) {});
      }
      await _openChannels(combo, '', null);
    } else {
      await _check();
      if (_result != null) await _updateSavedFromResult(p, _result!);
    }
  }

  /// Recupere toute la liste de chaines et ouvre le lecteur en mode zapping.
  Future<void> _openChannels(String mac, String initialUrl, String? initialTitle) async {
    setState(() => _channelsLoading = true);
    Map<String, dynamic> res;
    try {
      res = await _scanner.getMagChannelList(_serverCtrl.text.trim(), mac);
    } catch (e) {
      res = {'ok': false, 'reason': '$e'};
    }
    if (!mounted) return;
    setState(() => _channelsLoading = false);
    if (res['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res['reason']?.toString() ?? t('mp_zap_fail'))),
      );
      return;
    }
    final channels = (res['channels'] as List)
        .map((e) => Map<String, String>.from(e as Map))
        .toList();

    // IMPORTANT : le nouveau handshake (getMagChannelList) a cree une nouvelle
    // session, ce qui invalide l'URL du test (ancienne session). On regenere
    // donc l'URL de la 1ere chaine avec le token courant pour rester coherent.
    String startUrl = initialUrl;
    String? startTitle = initialTitle;
    final first = channels.first;
    final fresh = await _scanner.createMagStreamUrl(
      host: res['host'].toString(),
      serv: res['serv']?.toString() ?? '',
      mac: res['mac'].toString(),
      token: res['token'].toString(),
      cmd: first['cmd'] ?? '',
    );
    if (fresh != null) {
      startUrl = fresh;
      startTitle = first['name'];
    }
    if (!mounted) return;

    // v6.7.7 : ouvrir le lecteur COMPLET (PlayerScreen) avec tabs Live/Films/Séries/Favoris
    // au lieu du MiniPlayerScreen limité. On a toutes les infos nécessaires.
    final hit = <String, dynamic>{
      'type': 'mag',
      'host': res['host']?.toString() ?? '',
      'server': res['host']?.toString() ?? '',
      'serv': res['serv']?.toString() ?? '',
      'mac': res['mac']?.toString() ?? '',
      'token': res['token']?.toString() ?? '',
      'stream_url': startUrl,
      'channel': startTitle,
    };
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => PlayerScreen(hit: hit, language: widget.language),
    ));
  }

  Future<void> _testStream(String mac) async {
    setState(() {
      _streamLoading = true;
      _streamResult = null;
    });
    Map<String, dynamic> res;
    try {
      res = await _scanner.testMagStream(_serverCtrl.text.trim(), mac);
    } catch (e) {
      res = {'ok': false, 'reason': '$e'};
    }
    if (!mounted) return;
    setState(() {
      _streamLoading = false;
      _streamResult = res;
    });
  }

  // Vrai pour les modes qui affichent user+pass séparés
  bool get _isSplitMode => _type == 'xtream' || _type == 'm3u';

  // Combo final envoyé au scanner
  String get _effectiveCombo {
    if (_isSplitMode) {
      final u = _userCtrl.text.trim();
      final p = _passCtrl.text.trim();
      return '$u:$p';
    }
    return _comboCtrl.text.trim();
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _comboCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  String t(String key) => Translations.t(widget.language, key);

  Future<void> _check() async {
    FocusScope.of(context).requestFocus(FocusNode());
    final server = _serverCtrl.text.trim();
    final combo = _effectiveCombo;
    if (server.isEmpty || combo.isEmpty || combo == ':') return;

    setState(() {
      _loading = true;
      _result = null;
      _streamResult = null;
    });

    Map<String, dynamic> res;
    try {
      res = await _scanner.checkAccount(server, combo, _type, null);
    } catch (e) {
      res = {'valid': false, 'responseCode': 'ERREUR', 'reason': '$e'};
    }

    if (!mounted) return;
    setState(() {
      _loading = false;
      _result = res;
    });
  }

  @override
  Widget build(BuildContext context) {
    final inputStyle = TextStyle(
      color: Colors.white,
      fontSize: 13,
      fontFamily: 'monospace',
    );
    final inputDecBase = InputDecoration(
      filled: true,
      fillColor: const Color(0xFF111E2B),
      hintStyle: const TextStyle(color: Colors.white30, fontSize: 12),
      labelStyle: const TextStyle(color: Colors.white38, fontSize: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Colors.white12, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1.2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      isDense: true,
    );

    return GestureDetector(
      onTap: () => FocusScope.of(context).requestFocus(FocusNode()),
      child: Scaffold(        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          backgroundColor: Theme.of(context).colorScheme.surface,
          iconTheme: const IconThemeData(color: Colors.white70),
          title: Row(children: [
            Icon(Icons.manage_search, color: Theme.of(context).colorScheme.primary, size: 20),
            const SizedBox(width: 8),
            Text(t('test_server'),
                style: TextStyle(color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.bold, fontSize: 16)),
          ]),
        ),
        body: LayoutBuilder(builder: (ctx, c) {
          final inner = SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                // ── Carte principale ──────────────────────────────────────
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF13133A),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.06), width: 1),
                  ),
                  child: Column(
                    children: [
                      // Header carte
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: const BoxDecoration(
                          color: Color(0xFF0A1829),
                          borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
                        ),
                        child: Row(children: [
                          Container(width: 3, height: 14, color: Theme.of(context).colorScheme.primary,
                            margin: const EdgeInsets.only(right: 8)),
                          Text('TARGET // SERVER',
                            style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11,
                              fontWeight: FontWeight.bold, letterSpacing: 1.0, fontFamily: 'monospace')),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // URL
                            TextField(
                              controller: _serverCtrl,
                              style: inputStyle,
                              decoration: inputDecBase.copyWith(
                                hintText: 'http://host:port/c/',
                                labelText: t('enter_server'),
                                prefixIcon: Icon(Icons.dns_outlined, color: Theme.of(context).colorScheme.primary, size: 18),
                              ),
                            ),
                            const SizedBox(height: 10),

                            // Type selector chips
                            Row(children: [
                              const Text('TYPE', style: TextStyle(color: Colors.white38, fontSize: 10,
                                letterSpacing: 0.6, fontWeight: FontWeight.bold)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      for (final opt in [
                                        ('auto',   '⚡ AUTO'),
                                        ('xtream', 'XTREAM'),
                                        ('mag',    'MAG'),
                                        ('m3u',    'M3U'),
                                      ])
                                        _typeChip(opt.$1, opt.$2),
                                    ],
                                  ),
                                ),
                              ),
                            ]),
                            const SizedBox(height: 10),

                            // Champs identifiants selon le type
                            if (_isSplitMode) ...[
                              TextField(
                                controller: _userCtrl,
                                style: inputStyle,
                                decoration: inputDecBase.copyWith(
                                  labelText: 'Username',
                                  hintText: 'mon_user',
                                  prefixIcon: const Icon(Icons.person_outline, color: Colors.white38, size: 18),
                                ),
                              ),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _passCtrl,
                                style: inputStyle,
                                decoration: inputDecBase.copyWith(
                                  labelText: 'Password',
                                  hintText: 'mon_pass',
                                  prefixIcon: const Icon(Icons.lock_outline, color: Colors.white38, size: 18),
                                ),
                              ),
                            ] else
                              TextField(
                                controller: _comboCtrl,
                                style: inputStyle,
                                decoration: inputDecBase.copyWith(
                                  labelText: _type == 'mag' ? 'Adresse MAC' : t('ts_combo'),
                                  hintText: _type == 'mag' ? '00:1A:79:XX:XX:XX' : 'user:pass  ou  MAC',
                                  prefixIcon: Icon(
                                    _type == 'mag' ? Icons.router_outlined : Icons.vpn_key_outlined,
                                    color: Colors.white38, size: 18,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // ── Boutons action ────────────────────────────────────────
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _loading ? null : _check,
                      icon: _loading
                          ? SizedBox(width: 15, height: 15,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: Theme.of(context).colorScheme.primary))
                          : const Icon(Icons.search, size: 16),
                      label: Text(_loading ? t('ts_checking') : t('ts_check'),
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _loading ? Colors.white38 : Theme.of(context).colorScheme.primary,
                        side: BorderSide(
                          color: _loading
                              ? Colors.white12
                              : Theme.of(context).colorScheme.primary.withValues(alpha: 0.7),
                          width: 1,
                        ),
                        backgroundColor: _loading
                            ? Colors.transparent
                            : Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _savePortal,
                    icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                    label: Text(t('ts_save'), style: const TextStyle(fontSize: 13)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white60,
                      side: const BorderSide(color: Colors.white24, width: 1),
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ]),

                if (_saved.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(children: [
                    Container(width: 3, height: 14, color: Colors.amberAccent,
                        margin: const EdgeInsets.only(right: 8)),
                    Text(t('ts_saved_portals'),
                        style: const TextStyle(color: Colors.amberAccent, fontSize: 11,
                          fontWeight: FontWeight.bold, letterSpacing: 1.0, fontFamily: 'monospace')),
                    const Spacer(),
                    Text('${_saved.length}/30',
                        style: const TextStyle(color: Colors.white38, fontSize: 10)),
                  ]),
                  const SizedBox(height: 8),
                  for (int i = 0; i < _saved.length; i++)
                    _savedPortalCard(_saved[i], i),
                ],
                const SizedBox(height: 20),
                if (_result != null) _buildResult(_result!),
              ],
            ),
          ),
          );
          if (c.maxWidth < 600) return inner;
          return Align(alignment: Alignment.topCenter, child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: inner));
        }),
      ),
    );
  }

  // ── Carte portail enregistré ─────────────────────────────────────────────────
  Widget _savedPortalCard(Map<String, String> p, int idx) {
    final host = Uri.tryParse(p['server'] ?? '')?.host ?? p['server'] ?? '';
    final combo = p['combo'] ?? '';
    final type = (p['type'] ?? 'auto').toUpperCase();
    final exp = p['exp'];
    final daysStr = p['days'];
    final live = p['live'];
    final vod = p['vod'];
    final days = int.tryParse(daysStr ?? '');

    // Couleur d'expiry
    Color expiryColor = Colors.greenAccent;
    if (days != null) {
      if (days <= 7) expiryColor = Colors.redAccent;
      else if (days <= 30) expiryColor = Colors.orangeAccent;
      else if (days <= 90) expiryColor = Colors.amberAccent;
    }

    // Badge type
    Color typeColor;
    switch (type.toLowerCase()) {
      case 'mag': typeColor = Colors.amberAccent; break;
      case 'xtream': typeColor = Theme.of(context).colorScheme.primary; break;
      case 'm3u': typeColor = Colors.tealAccent; break;
      default: typeColor = Colors.white38;
    }

    return GestureDetector(
      onTap: _channelsLoading ? null : () => _playSaved(p),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF13133A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08), width: 0.8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Ligne 1 : play + host + badge type + suppr
          Row(children: [
            _channelsLoading
                ? SizedBox(width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Theme.of(context).colorScheme.primary))
                : Icon(Icons.play_circle_outline, color: Theme.of(context).colorScheme.primary, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(host,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold,
                    fontSize: 13, fontFamily: 'monospace'),
                overflow: TextOverflow.ellipsis)),
            // Badge type
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: typeColor.withValues(alpha: 0.12),
                border: Border.all(color: typeColor.withValues(alpha: 0.5), width: 0.6),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(type, style: TextStyle(color: typeColor, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 6),
            // Bouton rafraîchir expiry
            GestureDetector(
              onTap: _refreshingIdx.contains(idx) ? null : () => _refreshPortalExpiry(p, idx),
              child: _refreshingIdx.contains(idx)
                  ? SizedBox(width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.5, color: Theme.of(context).colorScheme.primary))
                  : Icon(Icons.refresh,
                      color: exp == null ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.7) : Colors.white24,
                      size: 16),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () => _deleteSaved(idx),
              child: const Icon(Icons.close, color: Colors.white38, size: 16),
            ),
          ]),
          // Ligne 2 : combo
          Padding(
            padding: const EdgeInsets.only(left: 26, top: 3),
            child: Text(combo,
                style: const TextStyle(color: Colors.white54, fontSize: 11, fontFamily: 'monospace'),
                overflow: TextOverflow.ellipsis),
          ),
          // Ligne 3 : expiry + live/vod (si disponibles)
          if (exp != null || live != null) ...[
            const SizedBox(height: 6),
            if (days != null) ...[
              LinearProgressIndicator(
                value: (days / 365).clamp(0.0, 1.0),
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation<Color>(expiryColor.withValues(alpha: 0.7)),
                minHeight: 2,
                borderRadius: BorderRadius.circular(2),
              ),
              const SizedBox(height: 4),
            ],
            Row(children: [
              const SizedBox(width: 26),
              if (exp != null)
                _miniTag(Icons.event_outlined, exp, expiryColor),
              if (days != null) ...[
                const SizedBox(width: 8),
                _miniTag(Icons.hourglass_bottom_outlined, '$days j', expiryColor),
              ],
              if (live != null) ...[
                const SizedBox(width: 8),
                _miniTag(Icons.live_tv_outlined, '$live live', Colors.blueAccent),
              ],
              if (vod != null) ...[
                const SizedBox(width: 8),
                _miniTag(Icons.movie_outlined, '$vod vod', Colors.purpleAccent),
              ],
            ]),
          ] else ...[
            // Placeholder "Non vérifié" avec bouton rafraîchir
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 5),
              child: Row(children: [
                Icon(Icons.info_outline, size: 10, color: Colors.white.withValues(alpha: 0.25)),
                const SizedBox(width: 4),
                Text(t('st_unverified'),
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.25), fontSize: 9,
                        fontStyle: FontStyle.italic)),
              ]),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _miniTag(IconData icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 10, color: color),
      const SizedBox(width: 3),
      Text(label, style: TextStyle(color: color, fontSize: 10, fontFamily: 'monospace')),
    ],
  );

  Widget _typeChip(String value, String label) {
    final sel = _type == value;
    return GestureDetector(
      onTap: () => setState(() {
        _type = value;
        _result = null;
        _streamResult = null;
      }),
      child: Container(
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: sel
              ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15)
              : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: sel
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.6)
                : Colors.white12,
            width: sel ? 1.0 : 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: sel ? Theme.of(context).colorScheme.primary : Colors.white38,
            fontSize: 10,
            fontWeight: sel ? FontWeight.bold : FontWeight.normal,
            letterSpacing: 0.5,
            fontFamily: 'monospace',
          ),
        ),
      ),
    );
  }

  Widget _buildResult(Map<String, dynamic> r) {
    final valid = r['valid'] == true;
    final code = (r['responseCode'] ?? r['reason'] ?? '').toString();
    final detectedType = (r['type'] ?? _type).toString().toLowerCase();
    final type = detectedType.toUpperCase();

    final color = valid ? Colors.greenAccent : Colors.redAccent;
    final icon = valid ? Icons.check_circle_outline : Icons.cancel_outlined;
    final title = valid ? t('ts_valid') : t('ts_invalid');

    // Expiry
    final days = int.tryParse(r['days']?.toString() ?? '');
    Color expiryColor = Colors.greenAccent;
    if (days != null) {
      if (days <= 7) expiryColor = Colors.redAccent;
      else if (days <= 30) expiryColor = Colors.orangeAccent;
      else if (days <= 90) expiryColor = Colors.amberAccent;
    }

    final rows = <Widget>[];
    void add(String label, dynamic value) {
      if (value == null) return;
      final s = value.toString();
      if (s.isEmpty || s == 'null') return;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120,
              child: Text(label, style: const TextStyle(color: Colors.white54,
                  fontWeight: FontWeight.bold, fontSize: 12))),
          Expanded(child: SelectableText(s,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'))),
        ]),
      ));
    }

    if (valid) {
      if (r['mac'] != null) add('MAC', r['mac']);
      if (detectedType != 'mag' && r['user'] != null) add('Username', r['user']);
      if (detectedType != 'mag' && r['pass'] != null) add('Password', r['pass']);
      add(t('ts_server'), r['host']);
      if (r['max_conn'] != null) add(t('ts_maxconn'), r['max_conn']);
      if (r['m3u'] != null) add('M3U', r['m3u']);
    } else {
      String reason = r['reason']?.toString() ?? '';
      final comboUsed = _effectiveCombo;
      final comboIsXtream = !RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$')
          .hasMatch(comboUsed.replaceAll('-', ':'));
      if (_isSplitMode || detectedType == 'xtream' || comboIsXtream) {
        if (reason.toLowerCase().contains('mac') || reason.toLowerCase().contains('inconnu')
            || reason.toLowerCase().contains('invalide')) {
          reason = 'Identifiants incorrects ou serveur inaccessible';
        }
      }
      add(t('ts_reason'), reason.isNotEmpty ? reason : code);
      add(t('ts_code'), code);
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.6), width: 1),
        borderRadius: BorderRadius.circular(12),
        color: const Color(0xFF13133A),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // ── Header ──────────────────────────────────────────────────────────
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
          ),
          child: Row(children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 8),
            Text(title, style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(width: 8),
            // Badge type
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                border: Border.all(color: color.withValues(alpha: 0.5), width: 0.6),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(type, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.bold)),
            ),
            const Spacer(),
            if (valid)
              IconButton(
                tooltip: t('ts_copy'),
                icon: Icon(Icons.copy, size: 18, color: color),
                onPressed: () {
                  final buf = StringBuffer();
                  r.forEach((k, v) {
                    if (v != null && v.toString().isNotEmpty && k != 'valid') buf.writeln('$k: $v');
                  });
                  Clipboard.setData(ClipboardData(text: buf.toString()));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(t('ts_copied')), duration: const Duration(seconds: 1),
                        backgroundColor: Colors.green[800]),
                  );
                },
              ),
          ]),
        ),
        // ── Barre expiry ─────────────────────────────────────────────────────
        if (valid && days != null) ...[
          LinearProgressIndicator(
            value: (days / 365).clamp(0.0, 1.0),
            backgroundColor: Colors.white.withValues(alpha: 0.06),
            valueColor: AlwaysStoppedAnimation<Color>(expiryColor.withValues(alpha: 0.8)),
            minHeight: 3,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Row(children: [
              _miniTag(Icons.event_outlined, r['exp']?.toString() ?? '', expiryColor),
              const SizedBox(width: 10),
              _miniTag(Icons.hourglass_bottom_outlined, '$days jours restants', expiryColor),
              if (r['max_conn'] != null) ...[
                const SizedBox(width: 10),
                _miniTag(Icons.people_outline, '${r['max_conn']} conn.', Colors.white54),
              ],
            ]),
          ),
        ],
        // ── Badges live / vod / series ───────────────────────────────────────
        if (valid && (r['live'] != null || r['vod'] != null)) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              if (r['live'] != null) _statBadge('${r['live']}', 'LIVE', Colors.blueAccent),
              if (r['live'] != null) const SizedBox(width: 6),
              if (r['vod'] != null) _statBadge('${r['vod']}', 'VOD', Colors.purpleAccent),
              if (r['vod'] != null) const SizedBox(width: 6),
              if (r['series'] != null && r['series'].toString() != '0')
                _statBadge('${r['series']}', 'SÉRIES', Colors.orangeAccent),
            ]),
          ),
        ],
        // ── Rows détails ─────────────────────────────────────────────────────
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ...rows,
            if (valid && r['mac'] != null) ...[
              const SizedBox(height: 12),
              const Divider(color: Colors.white12),
              _buildStreamSection(r['mac'].toString()),
            ],
            if (valid && detectedType == 'xtream') ...[
              const SizedBox(height: 12),
              const Divider(color: Colors.white12),
              _buildXtreamPlaySection(r),
            ],
          ]),
        ),
      ]),
    );
  }

  Widget _statBadge(String value, String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.1),
      border: Border.all(color: color.withValues(alpha: 0.4), width: 0.7),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(value, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 13)),
      Text(label, style: TextStyle(color: color.withValues(alpha: 0.7), fontSize: 8, letterSpacing: 0.5)),
    ]),
  );

  Widget _buildXtreamPlaySection(Map<String, dynamic> r) {
    final m3u = r['m3u']?.toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t('st_playback'), style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        // Bouton principal : ouvrir le lecteur (Live + VOD + Séries)
        ElevatedButton.icon(
          icon: const Icon(Icons.play_circle_fill, color: Colors.black),
          label: Text(t('open_player'),
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1)),
          style: ElevatedButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.primary,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: () {
            Navigator.push(context, MaterialPageRoute(
              builder: (_) => PlayerScreen(hit: Map<String, dynamic>.from(r), language: widget.language),
            ));
          },
        ),
        if (m3u != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: Text(t('dash_copy_m3u_btn')),
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF13133A),
                    side: const BorderSide(color: Colors.tealAccent, width: 0.8),
                    foregroundColor: Colors.tealAccent),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: m3u));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(t('dash_m3u_copied')), duration: const Duration(seconds: 2)),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.share, size: 16),
                label: Text(t('share')),
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF13133A),
                    side: const BorderSide(color: Colors.purpleAccent, width: 0.8),
                    foregroundColor: Colors.purpleAccent),
                onPressed: () {
                  final cred = '${r['user'] ?? ''}:${r['pass'] ?? ''}';
                  Share.share('🎯 Xtream VALIDE\n$cred\n🌐 ${r['host'] ?? ''}\n📺 M3U: $m3u');
                },
              ),
            ),
          ]),
        ],
      ],
    );
  }

  Widget _buildStreamSection(String mac) {
    final sr = _streamResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ElevatedButton.icon(
          onPressed: _streamLoading ? null : () => _testStream(mac),
          icon: _streamLoading
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.play_circle_outline),
          label: Text(_streamLoading ? t('sf_testing') : t('sf_test')),
          style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF13133A),
              side: const BorderSide(color: Colors.deepPurpleAccent, width: 0.8),
              foregroundColor: Colors.deepPurpleAccent),
        ),
        Text(t('sf_note'), style: const TextStyle(fontSize: 11, color: Colors.grey)),
        if (sr != null) ...[
          const SizedBox(height: 10),
          if (sr['ok'] == true) ...[
            Row(children: [
              const Icon(Icons.check_circle, color: Colors.green, size: 20),
              const SizedBox(width: 6),
              Expanded(child: Text(t('sf_ok'),
                  style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold))),
            ]),
            const SizedBox(height: 4),
            if (sr['channel'] != null) Text('${t('sf_channel')}: ${sr['channel']}', style: const TextStyle(fontSize: 12)),
            if (sr['contentType'] != null) Text('Type: ${sr['contentType']}', style: const TextStyle(fontSize: 12)),
            if (sr['node'] != null) Text('${t('sf_node')}: ${sr['node']}', style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => MiniPlayerScreen(
                        streamUrl: sr['streamUrl'].toString(),
                        language: widget.language,
                        title: sr['channel']?.toString(),
                      ),
                    ));
                  },
                  icon: const Icon(Icons.play_arrow),
                  label: Text(t('sf_play')),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: t('ts_copy'),
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: sr['streamUrl'].toString()));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(t('ts_copied')), duration: const Duration(seconds: 1)),
                  );
                },
              ),
            ]),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _channelsLoading
                  ? null
                  : () => _openChannels(mac, sr['streamUrl'].toString(), sr['channel']?.toString()),
              icon: _channelsLoading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.live_tv),
              label: Text(_channelsLoading ? t('sf_channels_loading') : t('sf_channels')),
            ),
          ] else ...[
            Row(children: [
              const Icon(Icons.cancel, color: Colors.red, size: 20),
              const SizedBox(width: 6),
              Expanded(child: Text(sr['reason']?.toString() ?? t('sf_ko'),
                  style: const TextStyle(color: Colors.red))),
            ]),
            if (sr['streamUrl'] != null) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.push(context, MaterialPageRoute(
                        builder: (_) => MiniPlayerScreen(
                          streamUrl: sr['streamUrl'].toString(),
                          language: widget.language,
                          title: sr['channel']?.toString(),
                        ),
                      ));
                    },
                    icon: const Icon(Icons.play_arrow),
                    label: Text(t('sf_play_anyway')),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: t('ts_copy'),
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: sr['streamUrl'].toString()));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(t('ts_copied')), duration: const Duration(seconds: 1)),
                    );
                  },
                ),
              ]),
              const SizedBox(height: 6),
              SelectableText(sr['streamUrl'].toString(), style: const TextStyle(fontSize: 11, color: Colors.grey)),
            ],
          ],
        ],
      ],
    );
  }
}
