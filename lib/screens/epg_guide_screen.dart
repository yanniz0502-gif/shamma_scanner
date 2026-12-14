import 'dart:async';
import 'package:flutter/material.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';

/// Guide EPG simplifié : liste des chaînes avec programme en cours + suivant.
/// Le fetch EPG est paresseux (par rangée visible).
class EpgGuideScreen extends StatefulWidget {
  final List<Map<String, String>> channels;
  final String host, serv, mac, token;
  final ScannerService scanner;
  final String language;

  const EpgGuideScreen({
    super.key,
    required this.channels,
    required this.host,
    required this.serv,
    required this.mac,
    required this.token,
    required this.scanner,
    this.language = 'fr',
  });

  @override
  State<EpgGuideScreen> createState() => _EpgGuideScreenState();
}

class _EpgGuideScreenState extends State<EpgGuideScreen> {
  String t(String key) => Translations.t(widget.language, key);

  final Map<String, Future<Map<String, dynamic>>> _epgFutures = {};

  Future<Map<String, dynamic>> _epg(String chId) =>
      _epgFutures.putIfAbsent(chId, () => widget.scanner.getMagEpg(
            host: widget.host,
            serv: widget.serv,
            mac: widget.mac,
            token: widget.token,
            chId: chId,
          ));

  @override
  Widget build(BuildContext context) {
    final channels = widget.channels.where((c) => c['id']?.isNotEmpty == true).toList();
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0A0A),
        title: Text(t('pl_guide'), style: const TextStyle(color: Colors.cyanAccent, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white70),
      ),
      body: channels.isEmpty
          ? Center(child: Text(t('epg_no_channels'), style: const TextStyle(color: Colors.grey)))
          : ListView.builder(
              itemCount: channels.length,
              itemBuilder: (_, i) {
                final ch = channels[i];
                final chId = ch['id']!;
                return FutureBuilder<Map<String, dynamic>>(
                  future: _epg(chId),
                  builder: (_, snap) => _EpgRow(
                    channel: ch,
                    epg: snap.data ?? {},
                    loading: snap.connectionState == ConnectionState.waiting,
                    language: widget.language,
                  ),
                );
              },
            ),
    );
  }
}

class _EpgRow extends StatelessWidget {
  final Map<String, String> channel;
  final Map<String, dynamic> epg;
  final bool loading;
  final String language;

  const _EpgRow({required this.channel, required this.epg, required this.loading, this.language = 'fr'});

  @override
  Widget build(BuildContext context) {
    final now = epg['now'] as Map<String, dynamic>?;
    final next = epg['next'] as Map<String, dynamic>?;
    final logo = channel['logo'] ?? '';
    final name = channel['name'] ?? '';
    final nowName = now?['name']?.toString() ?? '';
    final nextName = next?['name']?.toString() ?? '';
    final timeFrom = now?['timeFrom']?.toString() ?? '';
    final timeTo = now?['timeTo']?.toString() ?? '';
    final nextTime = next?['timeFrom']?.toString() ?? '';
    final progress = (now?['progress'] as double?) ?? 0.0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1A1A1A))),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        // Logo ou icône
        SizedBox(
          width: 42,
          child: logo.isNotEmpty
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image.network(logo, width: 42, height: 28, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const Icon(Icons.live_tv, color: Colors.white24, size: 22)),
                )
              : const Icon(Icons.live_tv, color: Colors.white24, size: 22),
        ),
        const SizedBox(width: 10),
        // Nom + programmes
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white70, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            if (loading)
              const SizedBox(
                height: 10,
                width: 80,
                child: LinearProgressIndicator(color: Colors.cyanAccent, backgroundColor: Color(0xFF1E2E3E)),
              )
            else if (nowName.isEmpty)
              Text(Translations.t(language, 'epg_no_prog'), style: const TextStyle(fontSize: 11, color: Colors.white24))
            else ...[
              Row(children: [
                Expanded(
                  child: Text(
                    timeFrom.isNotEmpty ? '$timeFrom – $timeTo  $nowName' : nowName,
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white),
                  ),
                ),
              ]),
              const SizedBox(height: 3),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  backgroundColor: const Color(0xFF1E2E3E),
                  color: Colors.cyanAccent,
                ),
              ),
              if (nextName.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    nextTime.isNotEmpty ? 'Suivant $nextTime : $nextName' : 'Suivant : $nextName',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.white38),
                  ),
                ),
            ],
          ]),
        ),
      ]),
    );
  }
}
