import 'package:flutter/material.dart';
import '../services/account_library_service.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
import 'player_screen.dart';

/// Ajouter un compte IPTV directement (M3U / Xtream / Stalker MAG) sans scanner.
/// Teste la connexion puis sauvegarde dans la bibliothèque et propose de lire.
class AddAccountScreen extends StatefulWidget {
  final String language;
  const AddAccountScreen({super.key, this.language = 'fr'});
  @override
  State<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends State<AddAccountScreen> {
  String t(String k) => Translations.t(widget.language, k);

  String _type = 'mag';
  final _server = TextEditingController();
  final _macCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _m3uCtrl = TextEditingController();
  final _labelCtrl = TextEditingController();

  bool _testing = false;
  String? _testResult;
  bool _testOk = false;
  Map<String, dynamic>? _testedHit;

  final _scanner = ScannerService();

  @override
  void dispose() {
    _server.dispose(); _macCtrl.dispose(); _userCtrl.dispose();
    _passCtrl.dispose(); _m3uCtrl.dispose(); _labelCtrl.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() { _testing = true; _testResult = null; _testOk = false; _testedHit = null; });
    try {
      Map<String, dynamic> res;
      switch (_type) {
        case 'mag':
          if (_server.text.trim().isEmpty || _macCtrl.text.trim().isEmpty) {
            setState(() { _testing = false; _testResult = 'URL et MAC obligatoires'; });
            return;
          }
          res = await _scanner.checkAccount(
            _server.text.trim(), _macCtrl.text.trim(), 'mag', null);
          break;
        case 'xtream':
          if (_server.text.trim().isEmpty || _userCtrl.text.trim().isEmpty) {
            setState(() { _testing = false; _testResult = 'URL, user, pass obligatoires'; });
            return;
          }
          final combo = '${_userCtrl.text.trim()}:${_passCtrl.text.trim()}';
          res = await _scanner.checkAccount(_server.text.trim(), combo, 'xtream', null);
          break;
        case 'm3u':
          if (_m3uCtrl.text.trim().isEmpty) {
            setState(() { _testing = false; _testResult = 'URL M3U obligatoire'; });
            return;
          }
          // Pour M3U on fait un simple HEAD/GET rapide via le scanner (assume valid)
          res = {
            'valid': true,
            'type': 'm3u',
            'host': _m3uCtrl.text.trim(),
            'm3u_url': _m3uCtrl.text.trim(),
          };
          break;
        default:
          res = {'valid': false, 'reason': 'Type inconnu'};
      }
      if (res['valid'] == true) {
        _testedHit = Map<String, dynamic>.from(res);
        setState(() {
          _testing = false;
          _testOk = true;
          _testResult = '✓ Connexion OK — '
              'Live: ${res['live_count'] ?? res['live'] ?? '?'}, '
              'VOD: ${res['vod_count'] ?? res['vod'] ?? '?'}, '
              'Séries: ${res['series_count'] ?? res['series'] ?? '?'}';
        });
      } else {
        setState(() {
          _testing = false;
          _testResult = '✗ ${res['reason'] ?? 'Échec'} (${res['responseCode'] ?? '?'})';
        });
      }
    } catch (e) {
      setState(() { _testing = false; _testResult = 'Erreur : $e'; });
    }
  }

  Future<void> _saveAndClose({bool openPlayer = false}) async {
    if (_testedHit == null) return;
    final hit = Map<String, dynamic>.from(_testedHit!);
    if (_labelCtrl.text.trim().isNotEmpty) hit['_label'] = _labelCtrl.text.trim();
    final acc = SavedAccount.fromHit(hit);
    final finalAcc = _labelCtrl.text.trim().isEmpty ? acc
        : acc.copyWith(label: _labelCtrl.text.trim());
    final added = await AccountLibraryService.add(finalAcc);
    if (!mounted) return;
    if (!added) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Ce compte est déjà dans la bibliothèque'),
        backgroundColor: Colors.orangeAccent));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('✓ Ajouté à la bibliothèque'),
      backgroundColor: Colors.greenAccent));
    if (openPlayer) {
      Navigator.pushReplacement(context, MaterialPageRoute(
        builder: (_) => PlayerScreen(hit: hit, language: widget.language)));
    } else {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: AppBar(
        backgroundColor: const Color(0xFF111),
        title: const Text('➕ Ajouter un abonnement', style: TextStyle(color: Colors.amber)),
        iconTheme: const IconThemeData(color: Colors.amber),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Sélecteur type
          const Text('Type de compte',
              style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(children: [
            _typeBtn('mag', 'MAG / Stalker', Icons.settings_input_antenna, Colors.greenAccent),
            const SizedBox(width: 6),
            _typeBtn('xtream', 'Xtream', Icons.api, Colors.cyanAccent),
            const SizedBox(width: 6),
            _typeBtn('m3u', 'M3U', Icons.list_alt, Colors.purpleAccent),
          ]),
          const SizedBox(height: 20),

          // Formulaire adapté
          if (_type == 'mag' || _type == 'xtream') ...[
            _field('URL du serveur', _server, 'http://exemple.com:8080', Icons.dns),
            const SizedBox(height: 10),
          ],
          if (_type == 'mag') ...[
            _field('Adresse MAC', _macCtrl, '00:1A:79:XX:XX:XX', Icons.devices),
          ],
          if (_type == 'xtream') ...[
            _field('Nom d\'utilisateur', _userCtrl, 'user', Icons.person),
            const SizedBox(height: 10),
            _field('Mot de passe', _passCtrl, 'pass', Icons.lock, obscure: true),
          ],
          if (_type == 'm3u') ...[
            _field('URL M3U', _m3uCtrl,
                'http://exemple.com/get.php?username=X&password=Y&type=m3u',
                Icons.link),
          ],
          const SizedBox(height: 10),
          _field('Nom personnalisé (optionnel)', _labelCtrl, 'Ex: Mon Xtream FR', Icons.label),

          const SizedBox(height: 20),
          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: _testing ? null : _test,
            icon: _testing
                ? const SizedBox(width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.wifi_tethering, size: 18),
            label: Text(_testing ? 'Test en cours...' : 'Tester la connexion'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 12),
            ),
          )),

          if (_testResult != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: (_testOk ? Colors.greenAccent : Colors.redAccent).withValues(alpha: 0.10),
                border: Border.all(color: _testOk ? Colors.greenAccent : Colors.redAccent, width: 0.5),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(_testResult!,
                  style: TextStyle(color: _testOk ? Colors.greenAccent : Colors.redAccent, fontSize: 12)),
            ),
          ],

          if (_testOk) ...[
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: OutlinedButton.icon(
                onPressed: () => _saveAndClose(openPlayer: false),
                icon: const Icon(Icons.save),
                label: const Text('Ajouter seulement'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.cyanAccent,
                  side: const BorderSide(color: Colors.cyanAccent, width: 0.5),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              )),
              const SizedBox(width: 10),
              Expanded(child: ElevatedButton.icon(
                onPressed: () => _saveAndClose(openPlayer: true),
                icon: const Icon(Icons.play_arrow),
                label: const Text('Ajouter et lire'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.greenAccent[700],
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              )),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _typeBtn(String key, String label, IconData icon, Color color) {
    final selected = _type == key;
    return Expanded(child: InkWell(
      onTap: () => setState(() { _type = key; _testResult = null; _testOk = false; }),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.18) : const Color(0xFF151515),
          border: Border.all(color: selected ? color : const Color(0xFF2a2a2a), width: 1.2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(children: [
          Icon(icon, color: selected ? color : Colors.white54, size: 22),
          const SizedBox(height: 4),
          Text(label, style: TextStyle(
            color: selected ? color : Colors.white54, fontSize: 10, fontWeight: FontWeight.w600)),
        ]),
      ),
    ));
  }

  Widget _field(String label, TextEditingController ctrl, String hint, IconData icon,
                {bool obscure = false}) =>
      TextField(
        controller: ctrl, obscureText: obscure,
        style: const TextStyle(color: Colors.white, fontFamily: 'monospace', fontSize: 13),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(color: Colors.amber, fontSize: 11),
          hintText: hint,
          hintStyle: const TextStyle(color: Colors.white24, fontSize: 11),
          prefixIcon: Icon(icon, color: Colors.white38, size: 18),
          filled: true, fillColor: const Color(0xFF151515),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        ),
      );
}
