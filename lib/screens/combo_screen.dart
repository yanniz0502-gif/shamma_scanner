import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'proxy_screen.dart';
import '../services/translations.dart';
import '../services/ai_manager.dart';
import '../services/telegram_notifier.dart';
import '../services/proxy_manager.dart';
import '../services/mac_generator.dart';

class ComboScreen extends StatefulWidget {
  final String server;
  final String serverType;
  final String language;
  final AIManager aiManager;
  final TelegramNotifier telegram;
  final ProxyManager proxyManager;
  final String scannerName; // <-- NOUVEAU

  const ComboScreen({
    super.key, 
    required this.server, 
    required this.serverType, 
    required this.language,
    required this.aiManager,
    required this.telegram,
    required this.proxyManager,
    required this.scannerName,
  });
  
  @override
  State<ComboScreen> createState() => _ComboScreenState();
}

class _ComboScreenState extends State<ComboScreen> {
  List<String> _combos = [];
  String? _fileName;

  Future<void> _loadCombo() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt']);
    if (result != null && result.files.single.path != null) {
      final file = File(result.files.single.path!);
      final lines = await file.readAsLines();
      setState(() {
        _combos = lines.map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
        _fileName = result.files.single.name;
      });
    }
  }

  void _showMacGeneratorDialog() {
    String selectedPrefix = MacGenerator.prefixes[0];
    int amount = 1000;

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('🎲 Générateur de MAC'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      initialValue: selectedPrefix,
                      decoration: const InputDecoration(labelText: 'Préfixe MAC'),
                      items: MacGenerator.prefixes.map((p) {
                        return DropdownMenuItem(value: p, child: Text('${p}XX:XX:XX'));
                      }).toList(),
                      onChanged: (v) {
                        if (v != null) setDialogState(() => selectedPrefix = v);
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      initialValue: amount.toString(),
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Nombre de MACs'),
                      onChanged: (v) {
                        final val = int.tryParse(v);
                        if (val != null) amount = val;
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Annuler'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final generated = MacGenerator.generate(selectedPrefix, amount);
                    setState(() {
                      _combos = generated;
                      _fileName = 'Généré ($amount MACs)';
                    });
                    Navigator.pop(context);
                  },
                  child: const Text('Générer'),
                ),
              ],
            );
          }
        );
      }
    );
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => Translations.t(widget.language, key);
    return Scaffold(
      appBar: AppBar(title: Text(t('combo_title'))),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              icon: const Icon(Icons.folder_open), 
              label: Text(t('load_combo')), 
              onPressed: _loadCombo
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              icon: const Icon(Icons.casino), 
              label: const Text('🎲 Générer des MACs aléatoires'), 
              style: ElevatedButton.styleFrom(backgroundColor: Colors.purple[800]),
              onPressed: _showMacGeneratorDialog
            ),
            
            const SizedBox(height: 20),
            if (_fileName != null)
              Text('✅ ${t('combo_loaded')} : $_fileName (${_combos.length})', style: const TextStyle(color: Colors.green, fontSize: 16)),
            const Spacer(),
            ElevatedButton(
              onPressed: _combos.isEmpty ? null : () {
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => ProxyScreen(
                    server: widget.server, 
                    serverType: widget.serverType, 
                    combos: _combos, 
                    language: widget.language,
                    aiManager: widget.aiManager,
                    telegram: widget.telegram,
                    proxyManager: widget.proxyManager,
                    scannerName: widget.scannerName, // <-- PROPAGATION
                  )
                ));
              },
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16)),
              child: Text(t('next')),
            ),
          ],
        ),
      ),
    );
  }
}