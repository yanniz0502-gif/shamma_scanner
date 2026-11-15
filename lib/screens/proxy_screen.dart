import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'thread_screen.dart';
import '../services/translations.dart';
import '../services/proxy_scraper.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';

class ProxyScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final List<String> combos;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName; // <-- NOUVEAU

  const ProxyScreen({
    super.key, 
    required this.server, 
    required this.serverType, 
    required this.combos, 
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
  });
  
  @override
  State<ProxyScreen> createState() => _ProxyScreenState();
}

class _ProxyScreenState extends State<ProxyScreen> {
  int _proxyCount = 0;
  bool _isScraping = false;
  bool _wantProxies = true;
  final _pasteCtrl = TextEditingController();

  @override
  void dispose() {
    _pasteCtrl.dispose();
    super.dispose();
  }

  void _loadPastedProxies() {
    FocusScope.of(context).requestFocus(FocusNode());
    final lines = _pasteCtrl.text.split(RegExp(r'[\r\n]+'));
    widget.proxyManager.loadFromLines(lines);
    setState(() => _proxyCount = widget.proxyManager.total);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$_proxyCount ${Translations.t(widget.language, 'proxy_loaded')}')),
      );
    }
  }

  Future<void> _loadProxies() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt']);
    if (result != null && result.files.single.path != null) {
      final file = File(result.files.single.path!);
      final lines = await file.readAsLines();
      
      widget.proxyManager.loadFromLines(lines);
      setState(() {
        _proxyCount = widget.proxyManager.total;
      });
    }
  }

  Future<void> _autoScrape() async {
    setState(() => _isScraping = true);
    final scraped = await ProxyScraper.scrapeProxies();
    
    widget.proxyManager.loadFromLines(scraped);
    setState(() {
      _proxyCount = widget.proxyManager.total;
      _isScraping = false;
    });
    
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$_proxyCount proxies téléchargés !')),
      );
    }
  }

  void _nextStep() {
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => ThreadScreen(
        server: widget.server, 
        serverType: widget.serverType, 
        combos: widget.combos, 
        proxyManager: widget.proxyManager,
        language: widget.language,
        aiManager: widget.aiManager,
        telegram: widget.telegram,
        useProxies: _wantProxies && _proxyCount > 0,
        scannerName: widget.scannerName, // <-- PROPAGATION
      )
    ));
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      appBar: AppBar(title: Text(t('proxy_title'))),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Voulez-vous utiliser des proxies ?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ChoiceChip(
                  label: const Text('OUI'),
                  selected: _wantProxies,
                  onSelected: (_) => setState(() => _wantProxies = true),
                ),
                ChoiceChip(
                  label: const Text('NON'),
                  selected: !_wantProxies,
                  onSelected: (_) => setState(() => _wantProxies = false),
                ),
              ],
            ),
            const SizedBox(height: 20),

            if (_wantProxies) ...[
              TextField(
                controller: _pasteCtrl,
                maxLines: 4,
                minLines: 2,
                style: const TextStyle(fontSize: 13, fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: t('paste_proxies'),
                  hintText: 'host:port:user:pass\nou user:pass@host:port\nou host:port',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                icon: const Icon(Icons.content_paste_go),
                label: Text(t('use_pasted_proxies')),
                onPressed: _isScraping ? null : _loadPastedProxies,
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                icon: const Icon(Icons.folder_open),
                label: Text(t('load_proxy')),
                onPressed: _isScraping ? null : _loadProxies
              ),
              const SizedBox(height: 10),
              ElevatedButton.icon(
                icon: _isScraping ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.download),
                label: Text(_isScraping ? 'Téléchargement...' : 'Auto-Scrape (Proxies)'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue[900]),
                onPressed: _isScraping ? null : _autoScrape,
              ),
              const SizedBox(height: 10),
              if (_proxyCount > 0)
                Text('✅ $_proxyCount ${t('proxy_loaded')}', style: const TextStyle(color: Colors.green, fontSize: 16)),
            ],
            
            const Spacer(),
            ElevatedButton(
              onPressed: _isScraping ? null : _nextStep,
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
              child: Text(t('next')),
            ),
          ],
        ),
      ),
    );
  }
}