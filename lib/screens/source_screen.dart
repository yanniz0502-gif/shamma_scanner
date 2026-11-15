import 'package:flutter/material.dart';
import 'server_type_screen.dart';
import 'server_test_screen.dart';
import '../services/translations.dart';
import '../services/server_sources.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/scanner_service.dart';

class SourceScreen extends StatefulWidget {
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;

  const SourceScreen({
    super.key, 
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
  });
  
  @override
  State<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends State<SourceScreen> {
  final _serverCtrl = TextEditingController();
  final _pasteCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: 'Papy Gogo');
  final _serverFocus = FocusNode(); // Pour gérer le focus
  final _nameFocus = FocusNode();   // Pour gérer le focus
  
  List<String> _foundUrls = [];
  bool _isLoading = false;
  final _scanner = ScannerService();

  @override
  void dispose() {
    _serverCtrl.dispose();
    _pasteCtrl.dispose();
    _nameCtrl.dispose();
    _serverFocus.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  // Fonction pour fermer le clavier
  void _unfocus() {
    FocusScope.of(context).requestFocus(FocusNode());
  }

  Future<void> _fetchUrlscan() async {
    _unfocus();
    setState(() => _isLoading = true);
    final urls = await ServerSources.getUrlsFromUrlscan();
    setState(() {
      _foundUrls = urls;
      _isLoading = false;
    });
  }

  Future<void> _fetchRentry() async {
    _unfocus();
    final paste = _pasteCtrl.text.trim();
    if (paste.isEmpty) {
      showDialog(
        context: context,
        builder: (_) => AlertDialog(
          content: Text(Translations.t(widget.language, 'paste_hint')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
          ],
        ),
      );
      return;
    }
    setState(() => _isLoading = true);
    final urls = await ServerSources.extractUrlsFromPaste(paste);
    if (!mounted) return;
    setState(() {
      _foundUrls = urls;
      _isLoading = false;
    });
  }

  void _goToServerType(String url) async {
    _unfocus();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    // On teste la joignabilite A TRAVERS le proxy si l'utilisateur en a un :
    // beaucoup de portails IPTV refusent les connexions directes.
    final proxy = widget.proxyManager.getProxy();
    final reachable = await _scanner.isServerReachable(url, proxy: proxy);

    if (!mounted) return;
    Navigator.pop(context);

    void goToScan() {
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => ServerTypeScreen(
          server: url,
          language: widget.language,
          aiManager: widget.aiManager,
          telegram: widget.telegram,
          proxyManager: widget.proxyManager,
          scannerName: _nameCtrl.text.trim(),
        )
      ));
    }

    if (reachable) {
      goToScan();
    } else {
      // Le test direct peut echouer alors que le serveur est scannable via
      // la rotation de proxy : on n'empeche donc pas de continuer.
      showDialog(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('Serveur injoignable en direct'),
          content: const Text(
            'Le test n\'a pas pu joindre le serveur directement.\n'
            'Cela arrive souvent avec les portails qui n\'acceptent que le proxy.\n\n'
            'Tu peux quand même lancer le scan (il utilisera la rotation de proxy).',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Annuler'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogCtx);
                goToScan();
              },
              child: const Text('Continuer quand même'),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    
    return GestureDetector(
      onTap: _unfocus, // Ferme le clavier si on tape ailleurs
      child: Scaffold(
        resizeToAvoidBottomInset: false, // Empêche les rayures jaunes avec le clavier
        appBar: AppBar(title: Text(t('server_source'))),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    _unfocus();
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => ServerTestScreen(language: widget.language),
                    ));
                  },
                  icon: const Icon(Icons.network_check),
                  label: Text(t('test_server')),
                ),
                const Divider(height: 32),
                Text('1. ${t('manual_input')}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                TextField(
                  controller: _serverCtrl,
                  focusNode: _serverFocus,
                  decoration: InputDecoration(
                    labelText: t('enter_server'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) {
                    if (_serverCtrl.text.trim().isNotEmpty) {
                      _goToServerType(_serverCtrl.text.trim());
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _nameCtrl,
                  focusNode: _nameFocus,
                  decoration: const InputDecoration(
                    labelText: 'Nom du Scanner (apparaîtra dans les hits)',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _unfocus(),
                ),
                const SizedBox(height: 10),
                ElevatedButton(
                  onPressed: () {
                    _unfocus(); // Ferme le clavier
                    if (_serverCtrl.text.trim().isEmpty) return;
                    _goToServerType(_serverCtrl.text.trim());
                  },
                  child: Text(t('validate')),
                ),
                
                const Divider(height: 40),
                Text('2. ${t('urlscan')} / ${t('rentry')}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),

                OutlinedButton.icon(
                  onPressed: _isLoading ? null : _fetchUrlscan,
                  icon: const Icon(Icons.travel_explore),
                  label: Text(t('urlscan')),
                ),
                const SizedBox(height: 16),

                TextField(
                  controller: _pasteCtrl,
                  decoration: InputDecoration(
                    labelText: t('paste_url'),
                    hintText: 'https://rentry.co/xxxx',
                    helperText: t('paste_hint'),
                    helperMaxLines: 2,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _fetchRentry(),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _isLoading ? null : _fetchRentry,
                  icon: const Icon(Icons.download),
                  label: Text(t('paste_fetch')),
                ),
                
                const SizedBox(height: 16),
                if (_isLoading) const Center(child: CircularProgressIndicator()),
                
                if (_foundUrls.isNotEmpty) ...[
                  Text('${_foundUrls.length} URLs trouvées :', style: const TextStyle(color: Colors.green)),
                  const SizedBox(height: 8),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _foundUrls.length,
                    itemBuilder: (context, index) {
                      final url = _foundUrls[index];
                      final cleanUrl = url.replaceAll('http://', '').replaceAll('https://', '').split('/')[0];
                      return ListTile(
                        title: Text(cleanUrl),
                        trailing: const Icon(Icons.arrow_forward),
                        onTap: () => _goToServerType(url),
                      );
                    },
                  ),
                ] else if (!_isLoading) 
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(child: Text('Aucune URL chargée. Cliquez sur un bouton ci-dessus.', style: TextStyle(color: Colors.grey))),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}