// ignore_for_file: avoid_print
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/tmdb_service.dart';
import '../services/translations.dart';
import '../services/recording_service.dart';

/// Fiche TMDB style Netflix pour un film ou une série, avec boutons
/// Lire et Enregistrer, affichée AVANT de lancer le flux.
/// Pour les séries : liste des épisodes dessous.
class VodDetailScreen extends StatefulWidget {
  final String title;
  final bool isSeries;
  final String? serverPoster; // fallback si TMDB échoue
  final VoidCallback onPlay;
  /// Pour une série : les épisodes disponibles (chacun = Map avec 'name', 'cmd', etc).
  /// Chaque élément déclenche onPlayEpisode(episode) sur clic.
  final List<Map>? episodes;
  final void Function(Map episode)? onPlayEpisode;
  /// URL de flux pour l'enregistrement (optionnel). Si null, bouton DVR grisé.
  /// Pour une série, on enregistre l'épisode choisi via [resolveEpisodeUrl].
  final Future<String?> Function()? resolveStreamUrl;
  final Future<String?> Function(Map episode)? resolveEpisodeUrl;
  final String language;

  const VodDetailScreen({
    super.key,
    required this.title,
    required this.onPlay,
    this.isSeries = false,
    this.serverPoster,
    this.episodes,
    this.onPlayEpisode,
    this.resolveStreamUrl,
    this.resolveEpisodeUrl,
    this.language = 'fr',
  });

  @override
  State<VodDetailScreen> createState() => _VodDetailScreenState();
}

class _VodDetailScreenState extends State<VodDetailScreen> {
  String t(String k) => Translations.t(widget.language, k);
  TmdbFullDetails? _d;
  bool _loading = true;
  bool _recording = false;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    final d = await TmdbService.getFullDetails(widget.title, isSeries: widget.isSeries);
    if (!mounted) return;
    setState(() { _d = d; _loading = false; });
  }

  Future<void> _record() async {
    if (_recording) return;
    final activeId = RecordingService.activeIdFor(widget.title);
    if (activeId != null) {
      await RecordingService.stop(activeId);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('vd_rec_stopped')), backgroundColor: Colors.redAccent));
      return;
    }
    final resolver = widget.resolveStreamUrl;
    if (resolver == null) return;
    setState(() => _recording = true);
    final url = await resolver();
    if (!mounted) return;
    if (url == null || url.isEmpty) {
      setState(() => _recording = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('vd_no_stream')), backgroundColor: Colors.orangeAccent));
      return;
    }
    final id = await RecordingService.start(streamUrl: url, channelName: widget.title);
    if (!mounted) return;
    setState(() => _recording = false);
    if (id != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('vd_rec_started').replaceAll('%1\$s', widget.title)),
        backgroundColor: Colors.redAccent, duration: const Duration(seconds: 2)));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pl_rec_start_fail')), backgroundColor: Colors.redAccent));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isActiveRec = RecordingService.isRecording(widget.title);
    final posterUrl = _d?.posterLargeUrl ?? _d?.posterUrl ?? widget.serverPoster;
    final backdropUrl = _d?.backdropUrl ?? _d?.posterLargeUrl ?? widget.serverPoster;
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      body: CustomScrollView(slivers: [
        SliverAppBar(
          backgroundColor: const Color(0xFF0a0a0a),
          expandedHeight: 280,
          pinned: true,
          iconTheme: const IconThemeData(color: Colors.white),
          flexibleSpace: FlexibleSpaceBar(
            background: Stack(fit: StackFit.expand, children: [
              if (backdropUrl != null)
                Image.network(backdropUrl, fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(color: const Color(0xFF151515))),
              Container(decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.transparent, Color(0xFF0a0a0a)],
                  stops: [0, 0.5, 1],
                ),
              )),
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverList(delegate: SliverChildListDelegate([
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (posterUrl != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(posterUrl, width: 100, height: 150, fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 100, height: 150, color: const Color(0xFF151515),
                        child: const Icon(Icons.movie, color: Colors.white24))),
                ),
              const SizedBox(width: 14),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_d?.title ?? widget.title,
                    style: const TextStyle(color: Colors.white,
                        fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                if (_d != null) Wrap(spacing: 10, runSpacing: 4, children: [
                  if (_d!.year.isNotEmpty) _info(_d!.year, Colors.white70),
                  if (_d!.runtime != null) _info('${_d!.runtime} min', Colors.white70),
                  if (_d!.rating > 0) _info('⭐ ${_d!.rating.toStringAsFixed(1)}', Colors.amber),
                ]),
                const SizedBox(height: 6),
                if (_d?.genres.isNotEmpty == true) Wrap(spacing: 4, runSpacing: 4,
                  children: _d!.genres.take(4).map((g) => Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white24, width: 0.5),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Text(g, style: const TextStyle(color: Colors.white70, fontSize: 10)),
                  )).toList(),
                ),
                if (_d?.director != null) ...[
                  const SizedBox(height: 6),
                  Text('${t('vd_director')}${_d!.director}',
                      style: const TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              ])),
            ]),
            const SizedBox(height: 16),
            // Boutons d'action
            Row(children: [
              Expanded(child: ElevatedButton.icon(
                onPressed: widget.onPlay,
                icon: const Icon(Icons.play_arrow),
                label: Text(widget.isSeries ? 'Lire S1 E1' : 'Lire'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white, foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  textStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              )),
              if (!widget.isSeries && widget.resolveStreamUrl != null) ...[
                const SizedBox(width: 10),
                Expanded(child: OutlinedButton.icon(
                  onPressed: _recording ? null : _record,
                  icon: Icon(isActiveRec ? Icons.stop_circle : Icons.fiber_manual_record,
                      color: isActiveRec ? Colors.redAccent : Colors.white),
                  label: Text(isActiveRec ? t('vd_rec_toggle_stop') : t('vd_rec_toggle_start'),
                      style: TextStyle(color: isActiveRec ? Colors.redAccent : Colors.white)),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: isActiveRec ? Colors.redAccent : Colors.white54),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                )),
              ],
            ]),
            if (_loading) ...[
              const SizedBox(height: 20),
              const Center(child: CircularProgressIndicator()),
            ],
            if (_d?.overview.isNotEmpty == true) ...[
              const SizedBox(height: 20),
              Text(t('vd_synopsis'),
                  style: const TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(_d!.overview,
                  style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.4)),
            ],
            if (_d?.cast.isNotEmpty == true) ...[
              const SizedBox(height: 20),
              Text(t('vd_cast'),
                  style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              SizedBox(height: 120, child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _d!.cast.length,
                itemBuilder: (_, i) {
                  final c = _d!.cast[i];
                  return Container(width: 70, margin: const EdgeInsets.only(right: 8),
                    child: Column(children: [
                      ClipRRect(borderRadius: BorderRadius.circular(35),
                        child: c.photoUrl != null
                          ? Image.network(c.photoUrl!, width: 60, height: 60, fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(width: 60, height: 60,
                                color: const Color(0xFF151515),
                                child: const Icon(Icons.person, color: Colors.white24))
                            )
                          : Container(width: 60, height: 60, color: const Color(0xFF151515),
                              child: const Icon(Icons.person, color: Colors.white24)),
                      ),
                      const SizedBox(height: 4),
                      Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 10)),
                      if (c.character.isNotEmpty) Text(c.character,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white38, fontSize: 9)),
                    ]),
                  );
                },
              )),
            ],
            if (widget.isSeries && (widget.episodes?.isNotEmpty ?? false)) ...[
              const SizedBox(height: 20),
              Text(t('vd_episodes').replaceAll('%1\$s', '${widget.episodes!.length}'),
                  style: const TextStyle(color: Colors.white54, fontSize: 11,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              ...widget.episodes!.asMap().entries.map((e) {
                final idx = e.key;
                final ep = e.value;
                final epName = ep['name']?.toString() ?? 'Épisode ${idx + 1}';
                return InkWell(
                  onTap: () => widget.onPlayEpisode?.call(ep),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                    decoration: const BoxDecoration(border:
                      Border(bottom: BorderSide(color: Color(0xFF1a1a1a)))),
                    child: Row(children: [
                      SizedBox(width: 30, child: Text('${idx + 1}',
                          style: const TextStyle(color: Colors.white38,
                              fontSize: 16, fontWeight: FontWeight.bold))),
                      Expanded(child: Text(epName,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                          maxLines: 2, overflow: TextOverflow.ellipsis)),
                      const Icon(Icons.play_arrow, color: Colors.white54, size: 20),
                    ]),
                  ),
                );
              }),
            ],
            const SizedBox(height: 40),
          ])),
        ),
      ]),
    );
  }

  Widget _info(String text, Color color) => Text(text,
      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600));
}
