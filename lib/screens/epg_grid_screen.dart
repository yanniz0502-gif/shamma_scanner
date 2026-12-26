// v6.9.52 — Guide TV en grille style TiviMate / Wavio.
// Vue dédiée, ouverte depuis le lecteur, qui affiche en 2D :
//  - colonne gauche fixe : chaîne (logo + nom)
//  - zone droite scrollable horizontalement : programmes positionnés sur la
//    timeline (1 pixel = 1 minute, 24 h = 1440 px)
//  - ligne verticale rouge qui marque l'instant présent
//  - clic sur un programme = détails + bouton Lancer la chaîne
//  - chips de date pour passer à J+1 / J+2 si l'EPG serveur le couvre.
//
// Le fetcher EPG est injecté par l'appelant (MAG ou Xtream), ce qui garde
// l'écran découplé du PlayerScreen et de ses services.

import 'dart:async';
import 'package:flutter/material.dart';
import '../services/translations.dart';

typedef EpgFetcher = Future<List<Map<String, dynamic>>> Function(Map channel);

class EpgGridScreen extends StatefulWidget {
  final List<Map> channels;
  final EpgFetcher fetcher;
  final void Function(Map channel) onPlay;
  final String? playingChannelName;
  final String language;

  const EpgGridScreen({
    super.key,
    required this.channels,
    required this.fetcher,
    required this.onPlay,
    this.playingChannelName,
    this.language = 'fr',
  });

  @override
  State<EpgGridScreen> createState() => _EpgGridScreenState();
}

class _EpgGridScreenState extends State<EpgGridScreen> {
  String t(String k) => Translations.t(widget.language, k);
  // 1 minute = _pxPerMin pixels horizontalement.
  static const double _pxPerMin = 3.0;
  static const double _rowHeight = 62.0;
  static const double _chanWidth = 180.0;
  static const double _hourWidth = 60 * _pxPerMin; // 180 px / heure

  // Scrolls synchronisés
  final _timeHCtrl = ScrollController();
  final _gridHCtrl = ScrollController();
  final _chansVCtrl = ScrollController();
  final _gridVCtrl = ScrollController();

  // Cache EPG : channelKey → liste de programmes {name, startTs, endTs, descr}
  final Map<String, List<Map<String, dynamic>>> _cache = {};
  final Set<String> _loading = {};

  // Jour affiché (0 = aujourd'hui, 1 = demain, 2 = J+2)
  int _dayOffset = 0;

  // Horloge "maintenant" rafraîchie toutes les 30 s pour la ligne rouge
  late Timer _tickTimer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    // Synchronise les scrolls deux à deux
    _timeHCtrl.addListener(() {
      if (_gridHCtrl.hasClients && _gridHCtrl.offset != _timeHCtrl.offset) {
        _gridHCtrl.jumpTo(_timeHCtrl.offset);
      }
    });
    _gridHCtrl.addListener(() {
      if (_timeHCtrl.hasClients && _timeHCtrl.offset != _gridHCtrl.offset) {
        _timeHCtrl.jumpTo(_gridHCtrl.offset);
      }
    });
    _chansVCtrl.addListener(() {
      if (_gridVCtrl.hasClients && _gridVCtrl.offset != _chansVCtrl.offset) {
        _gridVCtrl.jumpTo(_chansVCtrl.offset);
      }
    });
    _gridVCtrl.addListener(() {
      if (_chansVCtrl.hasClients && _chansVCtrl.offset != _gridVCtrl.offset) {
        _chansVCtrl.jumpTo(_gridVCtrl.offset);
      }
    });
    // Scrolle la grille à l'heure actuelle après le 1er frame
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToNow());
  }

  @override
  void dispose() {
    _tickTimer.cancel();
    _timeHCtrl.dispose();
    _gridHCtrl.dispose();
    _chansVCtrl.dispose();
    _gridVCtrl.dispose();
    super.dispose();
  }

  DateTime get _dayStart {
    final n = DateTime.now().add(Duration(days: _dayOffset));
    return DateTime(n.year, n.month, n.day);
  }

  double _pxFromTs(int ts) {
    final startSec = _dayStart.millisecondsSinceEpoch ~/ 1000;
    return ((ts - startSec) / 60.0) * _pxPerMin;
  }

  void _scrollToNow() {
    if (_dayOffset != 0) return;
    if (!_gridHCtrl.hasClients) return;
    final nowPx = _pxFromTs(_now.millisecondsSinceEpoch ~/ 1000);
    final target = (nowPx - 100).clamp(0.0, _gridHCtrl.position.maxScrollExtent);
    _gridHCtrl.jumpTo(target);
  }

  String _chanKey(Map c) => (c['id'] ?? c['stream_id'] ?? c['name'] ?? '').toString();

  Future<void> _ensureLoaded(Map c) async {
    final k = _chanKey(c);
    if (_cache.containsKey(k) || _loading.contains(k)) return;
    _loading.add(k);
    try {
      final list = await widget.fetcher(c);
      if (!mounted) return;
      setState(() {
        _cache[k] = list;
        _loading.remove(k);
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loading.remove(k));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: const Color(0xFF0a0a0a),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0d0d1f),
        iconTheme: const IconThemeData(color: Colors.white70),
        title: Row(children: [
          Icon(Icons.grid_view_rounded, color: primary, size: 20),
          const SizedBox(width: 8),
          Text(t('eg_title'),
              style: TextStyle(color: primary, fontWeight: FontWeight.bold, fontSize: 16)),
        ]),
        actions: [
          IconButton(
            tooltip: t('eg_goto_now'),
            icon: Icon(Icons.schedule, color: primary, size: 20),
            onPressed: () {
              setState(() {
                _dayOffset = 0;
                _now = DateTime.now();
              });
              WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToNow());
            },
          ),
        ],
      ),
      body: Column(children: [
        // Chips de date
        _buildDayChips(),
        Container(height: 0.8, color: Colors.white12),
        // En-tête timeline (heures)
        _buildTimeHeader(),
        Container(height: 0.8, color: Colors.white12),
        // Corps : chaînes à gauche + grille à droite
        Expanded(child: _buildBody()),
      ]),
    );
  }

  Widget _buildDayChips() {
    final labels = ['Aujourd\'hui', 'Demain', 'Après-demain'];
    return Container(
      color: const Color(0xFF0d0d1f),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(children: List.generate(3, (i) {
        final sel = _dayOffset == i;
        final primary = Theme.of(context).colorScheme.primary;
        return Padding(
          padding: const EdgeInsets.only(right: 6),
          child: InkWell(
            onTap: () {
              setState(() => _dayOffset = i);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_gridHCtrl.hasClients) _gridHCtrl.jumpTo(0);
                if (_dayOffset == 0) _scrollToNow();
              });
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: sel ? primary.withValues(alpha: 0.18) : Colors.transparent,
                border: Border.all(color: sel ? primary : Colors.white24, width: 1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(labels[i],
                  style: TextStyle(
                    color: sel ? primary : Colors.white60,
                    fontSize: 11,
                    fontWeight: sel ? FontWeight.bold : FontWeight.normal,
                  )),
            ),
          ),
        );
      })),
    );
  }

  Widget _buildTimeHeader() {
    return SizedBox(
      height: 30,
      child: Row(children: [
        // Corner (vide, aligné avec la colonne chaînes)
        Container(
          width: _chanWidth,
          color: const Color(0xFF0d0d1f),
          alignment: Alignment.center,
          child: Text(
              _dayStart.day == DateTime.now().day
                  ? 'MAINTENANT'
                  : '${_dayStart.day.toString().padLeft(2, '0')}/${_dayStart.month.toString().padLeft(2, '0')}',
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2,
              )),
        ),
        Container(width: 0.8, color: Colors.white12),
        // Heures 0h-23h
        Expanded(
          child: SingleChildScrollView(
            controller: _timeHCtrl,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: _hourWidth * 24,
              child: Row(children: List.generate(24, (h) => SizedBox(
                width: _hourWidth,
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('${h.toString().padLeft(2, '0')}h',
                        style: const TextStyle(color: Colors.white54, fontSize: 11, fontFamily: 'monospace')),
                  ),
                ),
              ))),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _buildBody() {
    return Row(children: [
      // Colonne gauche fixe : chaînes
      SizedBox(
        width: _chanWidth,
        child: ListView.builder(
          controller: _chansVCtrl,
          itemCount: widget.channels.length,
          itemExtent: _rowHeight,
          itemBuilder: (_, i) => _buildChannelCell(widget.channels[i]),
        ),
      ),
      Container(width: 0.8, color: Colors.white12),
      // Zone grille : scroll bidirectionnel
      Expanded(
        child: SingleChildScrollView(
          controller: _gridHCtrl,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: _hourWidth * 24,
            child: Stack(children: [
              ListView.builder(
                controller: _gridVCtrl,
                itemCount: widget.channels.length,
                itemExtent: _rowHeight,
                itemBuilder: (_, i) => _buildProgramsRow(widget.channels[i]),
              ),
              // Ligne verticale rouge "maintenant"
              if (_dayOffset == 0) _buildNowLine(),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _buildChannelCell(Map c) {
    final name = c['name']?.toString() ?? '';
    final isPlaying = widget.playingChannelName == name;
    final logo = c['stream_icon']?.toString().isNotEmpty == true
        ? c['stream_icon'].toString()
        : c['logo']?.toString() ?? '';
    final primary = Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: () => widget.onPlay(c),
      child: Container(
        decoration: BoxDecoration(
          color: isPlaying ? primary.withValues(alpha: 0.08) : Colors.transparent,
          border: Border(
            bottom: BorderSide(color: Colors.white12, width: 0.5),
            left: BorderSide(
              color: isPlaying ? primary : Colors.transparent, width: 3),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(children: [
          SizedBox(
            width: 42, height: 32,
            child: logo.isNotEmpty
                ? Image.network(logo, fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        Icon(Icons.live_tv, color: isPlaying ? primary : Colors.white38, size: 18))
                : Icon(Icons.live_tv, color: isPlaying ? primary : Colors.white38, size: 18),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(name,
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isPlaying ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: isPlaying ? FontWeight.bold : FontWeight.normal,
                )),
          ),
        ]),
      ),
    );
  }

  Widget _buildProgramsRow(Map c) {
    final k = _chanKey(c);
    final primary = Theme.of(context).colorScheme.primary;
    // Lazy load EPG lors du premier rendu de la ligne
    if (!_cache.containsKey(k) && !_loading.contains(k)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded(c));
    }
    final progs = _cache[k];
    final isLoading = _loading.contains(k);
    final dayStartSec = _dayStart.millisecondsSinceEpoch ~/ 1000;
    final dayEndSec = dayStartSec + 86400;
    // Filtre : garde les programmes qui chevauchent ce jour
    final today = (progs ?? const <Map<String, dynamic>>[]).where((p) {
      final s = (p['startTs'] as int?) ?? 0;
      final e = (p['endTs'] as int?) ?? 0;
      return s < dayEndSec && e > dayStartSec;
    }).toList();

    // États vides : charge en cours OU pas d'EPG
    Widget? emptyLabel;
    if (isLoading || progs == null) {
      emptyLabel = Padding(
        padding: const EdgeInsets.only(left: 10, top: 20),
        child: Text(t('eg_loading'),
            style: const TextStyle(color: Colors.white38, fontSize: 11, fontStyle: FontStyle.italic)),
      );
    } else if (today.isEmpty) {
      emptyLabel = Padding(
        padding: const EdgeInsets.only(left: 10, top: 20),
        child: Text(t('eg_no_prog'),
            style: const TextStyle(color: Colors.white24, fontSize: 11, fontStyle: FontStyle.italic)),
      );
    }

    // v6.9.53 — Largeur FIXE sur le Stack, sans ça les Positioned se
    // positionnent dans un conteneur de taille 0 et rien n'est visible.
    return Container(
      width: _hourWidth * 24,
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.white12, width: 0.5)),
      ),
      child: Stack(children: [
        if (emptyLabel != null) emptyLabel,
        ...today.map((p) {
        final s = (p['startTs'] as int?) ?? 0;
        final e = (p['endTs'] as int?) ?? 0;
        if (e <= s) return const SizedBox.shrink();
        final left = _pxFromTs(s < dayStartSec ? dayStartSec : s);
        final right = _pxFromTs(e > dayEndSec ? dayEndSec : e);
        final width = (right - left).clamp(20.0, _hourWidth * 24);
        final name = p['name']?.toString() ?? '';
        final isNow = _now.millisecondsSinceEpoch ~/ 1000 >= s &&
                      _now.millisecondsSinceEpoch ~/ 1000 < e;
        return Positioned(
          left: left, top: 2, bottom: 2, width: width,
          child: InkWell(
            // v6.9.53 — Clic sur le programme EN COURS = lance direct la
            // chaîne (comme toute app IPTV sérieuse). Clic sur un programme
            // passé ou futur = fiche détail avec synopsis.
            onTap: isNow
                ? () {
                    Navigator.pop(context);
                    widget.onPlay(c);
                  }
                : () => _showProgramDetail(c, p),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 1),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: isNow
                    ? primary.withValues(alpha: 0.18)
                    : const Color(0xFF1a1a2a),
                border: Border.all(
                  color: isNow ? primary : Colors.white12,
                  width: isNow ? 1.2 : 0.5,
                ),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_fmtHm(s),
                      style: TextStyle(
                        color: isNow ? primary : Colors.white38,
                        fontSize: 9, fontFamily: 'monospace',
                      )),
                  if (width > 50) Expanded(
                    child: Text(name,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isNow ? Colors.white : Colors.white70,
                          fontSize: 11,
                          fontWeight: isNow ? FontWeight.bold : FontWeight.normal,
                        )),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
      ]),
    );
  }

  Widget _buildNowLine() {
    final nowSec = _now.millisecondsSinceEpoch ~/ 1000;
    final startSec = _dayStart.millisecondsSinceEpoch ~/ 1000;
    if (nowSec < startSec || nowSec > startSec + 86400) {
      return const SizedBox.shrink();
    }
    final left = _pxFromTs(nowSec);
    return Positioned(
      left: left - 1, top: 0, bottom: 0, width: 2,
      child: Container(
        color: Colors.redAccent.withValues(alpha: 0.9),
      ),
    );
  }

  String _fmtHm(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  void _showProgramDetail(Map c, Map<String, dynamic> p) {
    final primary = Theme.of(context).colorScheme.primary;
    final name = p['name']?.toString() ?? '';
    final descr = p['descr']?.toString() ?? '';
    final s = (p['startTs'] as int?) ?? 0;
    final e = (p['endTs'] as int?) ?? 0;
    final chanName = c['name']?.toString() ?? '';
    final isNow = _now.millisecondsSinceEpoch ~/ 1000 >= s &&
                  _now.millisecondsSinceEpoch ~/ 1000 < e;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0a0a0a),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.live_tv, color: primary, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(chanName,
                style: TextStyle(color: primary, fontSize: 13, fontWeight: FontWeight.bold))),
            if (isNow) Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.2),
                border: Border.all(color: Colors.redAccent, width: 0.8),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(t('eg_now'),
                  style: const TextStyle(color: Colors.redAccent, fontSize: 9, fontWeight: FontWeight.bold, letterSpacing: 1)),
            ),
          ]),
          const SizedBox(height: 10),
          Text(name, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('${_fmtHm(s)} – ${_fmtHm(e)}  ·  ${((e - s) / 60).round()} min',
              style: const TextStyle(color: Colors.white54, fontSize: 12, fontFamily: 'monospace')),
          if (descr.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(descr, style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4)),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.play_arrow, size: 16),
              label: Text(isNow ? 'Regarder maintenant' : 'Aller à cette chaîne'),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 10),
              ),
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.pop(context);
                widget.onPlay(c);
              },
            ),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }
}
