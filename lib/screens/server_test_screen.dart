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
    // Evite les doublons (meme serveur + combo).
    _saved.removeWhere((e) => e['server'] == server && e['combo'] == combo);
    _saved.insert(0, {'server': server, 'combo': combo, 'type': _type});
    if (_saved.length > 30) _saved = _saved.sublist(0, 30);
    setState(() {});
    await _persistSaved();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('ts_saved')), duration: const Duration(seconds: 1)),
      );
    }
  }

  Future<void> _deleteSaved(int i) async {
    setState(() => _saved.removeAt(i));
    await _persistSaved();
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

  /// Tap sur une puce = remplit les champs.
  /// MAG → lance la lecture directement ; Xtream → lance juste la vérification.
  Future<void> _playSaved(Map<String, String> p) async {
    _applySaved(p);
    final combo = (p['combo'] ?? '').trim();
    if (combo.isEmpty) return;
    final isMac = RegExp(r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$')
        .hasMatch(combo.replaceAll('-', ':'));
    if (isMac) {
      await _openChannels(combo, '', null);
    } else {
      // Xtream ou M3U → vérifier les identifiants
      await _check();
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
    final categories = (res['categories'] as List?)?.map((e) => e.toString()).toList();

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

    Navigator.push(context, MaterialPageRoute(
      builder: (_) => MiniPlayerScreen(
        streamUrl: startUrl,
        language: widget.language,
        title: startTitle,
        scanner: _scanner,
        host: res['host']?.toString(),
        serv: res['serv']?.toString(),
        mac: res['mac']?.toString(),
        token: res['token']?.toString(),
        channels: channels,
        categories: categories,
      ),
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
        borderSide: const BorderSide(color: Colors.cyanAccent, width: 1.2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      isDense: true,
    );

    return GestureDetector(
      onTap: () => FocusScope.of(context).requestFocus(FocusNode()),
      child: Scaffold(
        backgroundColor: const Color(0xFF080D12),
        resizeToAvoidBottomInset: false,
        appBar: AppBar(
          backgroundColor: const Color(0xFF0D1A2A),
          title: Row(children: [
            const Icon(Icons.manage_search, color: Colors.cyanAccent, size: 18),
            const SizedBox(width: 8),
            Text(
              t('test_server'),
              style: const TextStyle(
                color: Colors.cyanAccent,
                fontWeight: FontWeight.bold,
                fontSize: 15,
                fontFamily: 'monospace',
              ),
            ),
          ]),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                // ── Carte principale ──────────────────────────────────────
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF0d1a2a),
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
                          Container(width: 3, height: 14, color: Colors.cyanAccent,
                            margin: const EdgeInsets.only(right: 8)),
                          const Text('TARGET // SERVER',
                            style: TextStyle(color: Colors.cyanAccent, fontSize: 11,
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
                                prefixIcon: const Icon(Icons.dns_outlined, color: Colors.cyanAccent, size: 18),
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
                          ? const SizedBox(width: 15, height: 15,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.cyanAccent))
                          : const Icon(Icons.search, size: 16),
                      label: Text(_loading ? t('ts_checking') : t('ts_check'),
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _loading ? Colors.white38 : Colors.cyanAccent,
                        side: BorderSide(
                          color: _loading
                              ? Colors.white12
                              : Colors.cyanAccent.withValues(alpha: 0.7),
                          width: 1,
                        ),
                        backgroundColor: _loading
                            ? Colors.transparent
                            : Colors.cyanAccent.withValues(alpha: 0.08),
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
                    Container(width: 2, height: 12, color: Colors.white38),
                    const SizedBox(width: 6),
                    Text(t('ts_saved_portals'),
                        style: const TextStyle(color: Colors.white60, fontSize: 11,
                          fontWeight: FontWeight.bold, letterSpacing: 0.6)),
                  ]),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (int i = 0; i < _saved.length; i++)
                        InputChip(
                          avatar: _channelsLoading
                              ? const SizedBox(
                                  width: 16, height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.play_arrow, size: 18),
                          label: Text(
                            '${Uri.tryParse(_saved[i]['server'] ?? '')?.host ?? _saved[i]['server']} · ${_saved[i]['combo']}',
                            style: const TextStyle(fontSize: 11),
                          ),
                          // Tap = remplit les champs ET lance directement la lecture.
                          onPressed: _channelsLoading ? null : () => _playSaved(_saved[i]),
                          onDeleted: () => _deleteSaved(i),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                if (_result != null) _buildResult(_result!),
              ],
            ),
          ),
        ),
      ),
    );
  }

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
              ? Colors.cyanAccent.withValues(alpha: 0.15)
              : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: sel
                ? Colors.cyanAccent.withValues(alpha: 0.6)
                : Colors.white12,
            width: sel ? 1.0 : 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: sel ? Colors.cyanAccent : Colors.white38,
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
    final type = (r['type'] ?? _type).toString().toUpperCase();

    final color = valid ? Colors.green : Colors.red;
    final icon = valid ? Icons.check_circle : Icons.cancel;
    final title = valid ? t('ts_valid') : t('ts_invalid');

    final rows = <Widget>[];
    void add(String label, dynamic value) {
      if (value == null) return;
      final s = value.toString();
      if (s.isEmpty || s == 'null') return;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 120,
              child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            Expanded(child: SelectableText(s)),
          ],
        ),
      ));
    }

    final detectedType = (r['type'] ?? _type).toString().toLowerCase();
    add(t('ts_type'), type);
    if (valid) {
      if (r['mac'] != null) add('MAC', r['mac']);
      if (detectedType != 'mag' && r['user'] != null) add('Username', r['user']);
      if (detectedType != 'mag' && r['pass'] != null) add('Password', r['pass']);
      add(t('ts_server'), r['host']);
      add(t('ts_expire'), r['exp']);
      if (r['days'] != null) add(t('ts_days'), r['days']);
      if (r['max_conn'] != null) add(t('ts_maxconn'), r['max_conn']);
      add('Live', '${r['live'] ?? 0} catégories');
      add('VOD', '${r['vod'] ?? 0} catégories');
      add(t('ts_series'), '${r['series'] ?? 0} catégories');
      if (r['m3u'] != null) add('M3U', r['m3u']);
    } else {
      // Traduire les codes MAG en messages compréhensibles pour Xtream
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
    }
    add(t('ts_code'), code);

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: color, width: 2),
        borderRadius: BorderRadius.circular(12),
        color: color.withValues(alpha: 0.06),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 28),
              const SizedBox(width: 8),
              Text(title, style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.bold)),
              const Spacer(),
              if (valid)
                IconButton(
                  tooltip: t('ts_copy'),
                  icon: const Icon(Icons.copy, size: 20),
                  onPressed: () {
                    final buf = StringBuffer();
                    r.forEach((k, v) {
                      if (v != null && v.toString().isNotEmpty && k != 'valid') {
                        buf.writeln('$k: $v');
                      }
                    });
                    Clipboard.setData(ClipboardData(text: buf.toString()));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(t('ts_copied')), duration: const Duration(seconds: 1)),
                    );
                  },
                ),
            ],
          ),
          const Divider(),
          ...rows,
          if (valid && r['mac'] != null) ...[
            const SizedBox(height: 12),
            const Divider(),
            _buildStreamSection(r['mac'].toString()),
          ],
          if (valid && detectedType == 'xtream') ...[
            const SizedBox(height: 12),
            const Divider(),
            _buildXtreamPlaySection(r),
          ],
        ],
      ),
    );
  }

  Widget _buildXtreamPlaySection(Map<String, dynamic> r) {
    final m3u = r['m3u']?.toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Lecture', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        // Bouton principal : ouvrir le lecteur (Live + VOD + Séries)
        ElevatedButton.icon(
          icon: const Icon(Icons.play_circle_fill, color: Colors.black),
          label: const Text('OUVRIR LE LECTEUR',
              style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1)),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.cyanAccent,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: () {
            Navigator.push(context, MaterialPageRoute(
              builder: (_) => PlayerScreen(hit: Map<String, dynamic>.from(r)),
            ));
          },
        ),
        if (m3u != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copier M3U'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.teal[700]),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: m3u));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('M3U copié !'), duration: Duration(seconds: 2)),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.share, size: 16),
                label: const Text('Partager'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.indigo[700]),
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
          style: ElevatedButton.styleFrom(backgroundColor: Colors.deepPurple),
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
