import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/translations.dart';
import '../services/scanner_service.dart';
import 'mini_player_screen.dart';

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
  final _comboCtrl = TextEditingController();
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
    final combo = _comboCtrl.text.trim();
    if (server.isEmpty || combo.isEmpty) return;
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

  /// Tap sur une puce = remplit les champs ET lance directement la lecture
  /// (ouvre la liste des chaines en mode zapping, sans repasser par Verifier).
  Future<void> _playSaved(Map<String, String> p) async {
    _applySaved(p);
    final mac = (p['combo'] ?? '').trim();
    if (mac.isEmpty) return;
    await _openChannels(mac, '', null);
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

  @override
  void dispose() {
    _serverCtrl.dispose();
    _comboCtrl.dispose();
    super.dispose();
  }

  String t(String key) => Translations.t(widget.language, key);

  Future<void> _check() async {
    FocusScope.of(context).requestFocus(FocusNode());
    final server = _serverCtrl.text.trim();
    final combo = _comboCtrl.text.trim();
    if (server.isEmpty || combo.isEmpty) return;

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
    return GestureDetector(
      onTap: () => FocusScope.of(context).requestFocus(FocusNode()),
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppBar(title: Text(t('test_server'))),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _serverCtrl,
                  decoration: InputDecoration(
                    labelText: t('enter_server'),
                    hintText: 'http://host:port/c/',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _comboCtrl,
                  decoration: InputDecoration(
                    labelText: t('ts_combo'),
                    hintText: 'MAC  ou  user:pass',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: InputDecoration(
                    labelText: t('ts_type'),
                    border: const OutlineInputBorder(),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _type,
                      isExpanded: true,
                      items: const [
                        DropdownMenuItem(value: 'auto', child: Text('Auto (detection)')),
                        DropdownMenuItem(value: 'mag', child: Text('MAG / Stalker')),
                        DropdownMenuItem(value: 'xtream', child: Text('Xtream Codes')),
                        DropdownMenuItem(value: 'm3u', child: Text('M3U')),
                      ],
                      onChanged: (v) => setState(() => _type = v ?? 'auto'),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _loading ? null : _check,
                      icon: _loading
                          ? const SizedBox(
                              width: 18, height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.search),
                      label: Text(_loading ? t('ts_checking') : t('ts_check')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _savePortal,
                    icon: const Icon(Icons.bookmark_add_outlined),
                    label: Text(t('ts_save')),
                  ),
                ]),
                if (_saved.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(t('ts_saved_portals'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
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

    add(t('ts_type'), type);
    if (valid) {
      if (r['mac'] != null) add('MAC', r['mac']);
      if (r['user'] != null) add('User', r['user']);
      if (r['pass'] != null) add('Pass', r['pass']);
      add(t('ts_server'), r['host']);
      add(t('ts_expire'), r['exp']);
      if (r['days'] != null) add(t('ts_days'), r['days']);
      if (r['max_conn'] != null) add(t('ts_maxconn'), r['max_conn']);
      add('Live', r['live']);
      add('VOD', r['vod']);
      add(t('ts_series'), r['series']);
      if (r['m3u'] != null) add('M3U', r['m3u']);
    } else {
      add(t('ts_reason'), r['reason']);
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
        ],
      ),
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
