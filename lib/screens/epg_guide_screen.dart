import 'dart:async';
import 'package:flutter/material.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
import '../services/logo_mapper_service.dart';

/// Guide EPG simplifié : liste des chaînes avec programme en cours + suivant.
/// Le fetch EPG est paresseux (par rangée visible).
class EpgGuideScreen extends StatefulWidget {
  final List<Map<String, String>> channels;
  final String host, serv, mac, token;
  final ScannerService? scanner;
  final String language;
  /// Callback optionnel pour lancer une chaîne. Si fourni, le guide propose
  /// un bouton ▶ sur chaque rangée et dans le détail du programme ;
  /// un tap sélectionne la chaîne et ferme le guide pour la lire.
  final void Function(Map<String, String> channel)? onPlay;
  /// Fetcher custom (Xtream). Si fourni, remplace l'appel scanner.getMagEpg.
  /// Signature : (chId, count) → {'now':..., 'next':..., 'all':[...]}
  final Future<Map<String, dynamic>> Function(String chId, int count)? fetchEpg;
  /// Si fourni, un bouton ⏪ Replay apparaît sur les programmes passés.
  /// Reçoit (chaîne, programme) — le programme a 'name', 'timeFrom', 'startTs', 'durationMin'.
  final void Function(Map<String, String> channel, Map<String, dynamic> program)? onReplay;

  const EpgGuideScreen({
    super.key,
    required this.channels,
    required this.host,
    required this.serv,
    required this.mac,
    required this.token,
    this.scanner,
    this.language = 'fr',
    this.onPlay,
    this.fetchEpg,
    this.onReplay,
  });

  @override
  State<EpgGuideScreen> createState() => _EpgGuideScreenState();
}

class _EpgGuideScreenState extends State<EpgGuideScreen> {
  String t(String key) => Translations.t(widget.language, key);

  final Map<String, Future<Map<String, dynamic>>> _epgFutures = {};

  Future<Map<String, dynamic>> _fetch(String chId, int count) {
    if (widget.fetchEpg != null) return widget.fetchEpg!(chId, count);
    return widget.scanner!.getMagEpg(
      host: widget.host, serv: widget.serv,
      mac: widget.mac, token: widget.token,
      chId: chId, count: count,
    );
  }

  Future<Map<String, dynamic>> _epg(String chId) =>
      _epgFutures.putIfAbsent(chId, () => _fetch(chId, 2));

  Future<void> _openFullProgram(Map<String, String> ch) async {
    final chId = ch['id']!;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0a0a0a),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (c) => DraggableScrollableSheet(
        initialChildSize: 0.75, minChildSize: 0.4, maxChildSize: 0.95,
        expand: false,
        builder: (_, scroll) => FutureBuilder<Map<String, dynamic>>(
          future: _fetch(chId, 100),
          builder: (ctx, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snap.data ?? {};
            final all = (data['all'] as List?) ?? [];
            if (all.isEmpty) {
              return Center(child: Text(t('epg_no_prog'),
                  style: const TextStyle(color: Colors.white54)));
            }
            return Column(children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: const BoxDecoration(border:
                  Border(bottom: BorderSide(color: Color(0xFF1a1a1a)))),
                child: Row(children: [
                  Container(width: 4, height: 24, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(child: Text(ch['name'] ?? '',
                      style: const TextStyle(color: Colors.white,
                          fontWeight: FontWeight.bold, fontSize: 15))),
                  Text('${all.length} progs',
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                  if (widget.onPlay != null) ...[
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop(); // ferme le sheet
                        Navigator.of(context).pop(); // ferme l'écran EPG
                        widget.onPlay!(ch);
                      },
                      icon: const Icon(Icons.play_arrow, size: 16),
                      label: const Text('Lire'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.greenAccent[700],
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: const Size(0, 0),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ],
                ]),
              ),
              Expanded(child: ListView.builder(
                controller: scroll,
                itemCount: all.length,
                itemBuilder: (_, i) {
                  final p = all[i] as Map<String, dynamic>;
                  final isNow = i == 0 && (p['progress'] as double? ?? 0) > 0
                             && (p['progress'] as double? ?? 1) < 1;
                  final ts = (p['startTs'] as int?) ?? 0;
                  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
                  final isPast = ts > 0 && ts < nowSec && !isNow;
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: isNow ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.08) : null,
                      border: const Border(bottom: BorderSide(color: Color(0xFF151515))),
                    ),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 90, child: Text(
                        '${p['timeFrom']} - ${p['timeTo']}',
                        style: TextStyle(
                          fontFamily: 'monospace', fontSize: 11,
                          color: isNow ? Theme.of(context).colorScheme.primary : Colors.white54,
                          fontWeight: isNow ? FontWeight.bold : FontWeight.normal,
                        ),
                      )),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(p['name']?.toString() ?? '',
                            style: TextStyle(color: Colors.white,
                                fontWeight: isNow ? FontWeight.bold : FontWeight.w500, fontSize: 12)),
                        if ((p['descr'] as String?)?.isNotEmpty == true) ...[
                          const SizedBox(height: 4),
                          Text(p['descr'].toString(),
                              style: const TextStyle(color: Colors.white54, fontSize: 10),
                              maxLines: 3, overflow: TextOverflow.ellipsis),
                        ],
                      ])),
                      if (isNow) Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          borderRadius: BorderRadius.circular(3),
                        ),
                        child: const Text('LIVE', style: TextStyle(
                          color: Colors.black, fontSize: 9, fontWeight: FontWeight.bold)),
                      ),
                      if (isPast && widget.onReplay != null) IconButton(
                        icon: const Icon(Icons.replay, color: Colors.orangeAccent, size: 22),
                        tooltip: 'Replay',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          Navigator.of(context).pop();
                          widget.onReplay!(ch, p);
                        },
                      ),
                    ]),
                  );
                },
              )),
            ]);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channels = widget.channels.where((c) => c['id']?.isNotEmpty == true).toList();
    return Scaffold(      appBar: AppBar(        title: Text(t('pl_guide'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold)),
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
                  builder: (_, snap) => Stack(children: [
                    InkWell(
                      onTap: () => _openFullProgram(ch),
                      child: _EpgRow(
                        channel: ch,
                        epg: snap.data ?? {},
                        loading: snap.connectionState == ConnectionState.waiting,
                        language: widget.language,
                      ),
                    ),
                    if (widget.onPlay != null)
                      Positioned(right: 6, top: 10,
                        child: IconButton(
                          icon: const Icon(Icons.play_circle_fill,
                              color: Colors.greenAccent, size: 26),
                          tooltip: 'Lire',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                          onPressed: () {
                            Navigator.of(context).pop();
                            widget.onPlay!(ch);
                          },
                        ),
                      ),
                  ]),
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
    final name = channel['name'] ?? '';
    // Fallback logo officiel si le serveur n'en fournit pas ou s'il est vide
    final logo = LogoMapperService.resolve(channel['logo'], name) ?? '';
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
              SizedBox(
                height: 10,
                width: 80,
                child: LinearProgressIndicator(color: Theme.of(context).colorScheme.primary, backgroundColor: Color(0xFF1E2E3E)),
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
                  backgroundColor: Color(0xFF1E2E3E),
                  color: Theme.of(context).colorScheme.primary,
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
