import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import '../services/translations.dart';
import '../services/scanner_service.dart';
import '../services/tmdb_service.dart';
import '../widgets/iptv_controls_overlay.dart';

/// Mini lecteur integre (media_kit / libmpv = moteur type VLC).
/// Lit le MPEG-TS live des portails MAG la ou ExoPlayer calait.
///
/// Deux modes :
///  - simple : un seul [streamUrl] (test de flux).
///  - zapping : fournit [scanner] + [host]/[serv]/[mac]/[token] + [channels]
///    pour pouvoir changer de chaine depuis le panneau lateral.
class MiniPlayerScreen extends StatefulWidget {
  final String streamUrl;
  final String language;
  final String? title;

  // Mode zapping (optionnel)
  final ScannerService? scanner;
  final String? host;
  final String? serv;
  final String? mac;
  final String? token;
  final List<Map<String, String>>? channels;
  final List<String>? categories;

  const MiniPlayerScreen({
    super.key,
    required this.streamUrl,
    required this.language,
    this.title,
    this.scanner,
    this.host,
    this.serv,
    this.mac,
    this.token,
    this.channels,
    this.categories,
  });

  @override
  State<MiniPlayerScreen> createState() => _MiniPlayerScreenState();
}

class _MiniPlayerScreenState extends State<MiniPlayerScreen> {
  late final Player _player;
  late final VideoController _controller;
  String? _fatalError;
  String? _currentTitle;
  bool _zapping = false;
  String? _currentUrl;
  bool _triedHttpFallback = false;
  bool _hasRealPlayback = false;
  String _currentType = 'itv'; // itv (live) / vod / series -> change les controles

  // ── Overlay IPTV ─────────────────────────────────────────────────────────
  BoxFit _videoFit = BoxFit.contain;
  String _currentLogo = '';
  String _currentCmd = '';

  // EPG
  Map<String, dynamic>? _epgNow;
  Map<String, dynamic>? _epgNext;
  bool _epgLoading = false;
  int _currentChIdx = -1; // index dans la liste itv courante
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  // ── Historique des chaînes (10 max, plus récent en tête) ─────────────────
  final List<Map<String, String>> _channelHistory = [];

  // ── Favoris ───────────────────────────────────────────────────────────────
  Set<String> _favorites = {};

  // ── Sleep timer ───────────────────────────────────────────────────────────
  Timer? _sleepTimer;
  int _sleepRemaining = 0; // secondes restantes, 0 = off

  // Cache de futures TMDB pour éviter les requêtes dupliquées lors des rebuild.
  final Map<String, Future<String?>> _posterFutures = {};
  Future<String?> _poster(String name, bool isSeries) =>
      _posterFutures.putIfAbsent('${isSeries ? 'tv' : 'mv'}:$name',
          () => TmdbService.posterUrl(name, isSeries: isSeries));

  Future<void> _seekBy(int seconds) async {
    var target = _player.state.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    await _player.seek(target);
  }

  Future<void> _openExternal() async {
    final uri = Uri.parse(widget.streamUrl);
    // Essaye d'abord avec un lecteur non-navigateur (VLC, MX Player…)
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalNonBrowserApplication);
    } else {
      // Fallback : ouvre avec n'importe quelle app (navigateur inclus)
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  List<Map<String, String>> get _itvChannels {
    final data = _tabData['itv'];
    return (data?['channels'] as List?)?.cast<Map<String, String>>()
        ?? widget.channels ?? [];
  }

  Future<void> _fetchEpg(String chId) async {
    if (widget.scanner == null || widget.host == null || widget.token == null || chId.isEmpty) return;
    setState(() { _epgLoading = true; _epgNow = null; _epgNext = null; });
    try {
      final res = await widget.scanner!.getMagEpg(
        host: widget.host!,
        serv: widget.serv ?? '',
        mac: widget.mac ?? '',
        token: widget.token!,
        chId: chId,
      );
      if (mounted) setState(() {
        _epgNow  = res['now']  != null ? Map<String, dynamic>.from(res['now']  as Map) : null;
        _epgNext = res['next'] != null ? Map<String, dynamic>.from(res['next'] as Map) : null;
        _epgLoading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _epgLoading = false);
    }
  }

  Future<void> _zapPrev() async {
    final chans = _itvChannels;
    if (chans.isEmpty || _currentChIdx <= 0) return;
    _currentChIdx--;
    await _zapTo(chans[_currentChIdx]);
  }

  Future<void> _zapNext() async {
    final chans = _itvChannels;
    if (chans.isEmpty || _currentChIdx < 0 || _currentChIdx >= chans.length - 1) return;
    _currentChIdx++;
    await _zapTo(chans[_currentChIdx]);
  }

  // Onglets de contenu : itv (TV), vod (Films), series (Series).
  String _tab = 'itv';
  final Map<String, Map<String, dynamic>> _tabData = {}; // type -> {channels, categories}
  bool _tabLoading = false;
  String? _selectedCat; // groupe selectionne (style TiviMate), null = Tout
  // Groupes masques par l'utilisateur, par onglet (persiste dans les prefs).
  final Map<String, Set<String>> _hiddenByTab = {};
  Set<String> get _hidden => _hiddenByTab.putIfAbsent(_tab, () => <String>{});

  Future<void> _loadHidden(String type) async {
    try {
      final p = await SharedPreferences.getInstance();
      _hiddenByTab[type] = (p.getStringList('shamma_hidden_$type') ?? []).toSet();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _saveHidden(String type) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList('shamma_hidden_$type', (_hiddenByTab[type] ?? {}).toList());
    } catch (_) {}
  }

  bool get _hasChannels =>
      widget.scanner != null &&
      widget.channels != null &&
      widget.channels!.isNotEmpty &&
      widget.host != null &&
      widget.token != null;

  @override
  void initState() {
    super.initState();
    _currentTitle = widget.title;
    // L'onglet TV est deja charge (passe par l'ecran de test).
    if (widget.channels != null) {
      _tabData['itv'] = {
        'channels': widget.channels!,
        'categories': widget.categories ?? const <String>[],
      };
    }
    _loadHidden('itv');
    _player = Player();
    _controller = VideoController(_player);
    _listenErrors();
    _loadFavorites();
    _openUrl(widget.streamUrl);
    // Initialiser l'index de la 1ère chaîne et son EPG
    if (widget.channels != null && widget.channels!.isNotEmpty) {
      _currentChIdx = 0;
      final first = widget.channels!.first;
      if (first['id']?.isNotEmpty == true) {
        Future.delayed(const Duration(seconds: 2), () => _fetchEpg(first['id']!));
      }
    }
  }

  Future<void> _loadTab(String type) async {
    if (_tabData.containsKey(type)) {
      setState(() {
        _tab = type;
        _selectedCat = null;
      });
      if (!_hiddenByTab.containsKey(type)) _loadHidden(type);
      return;
    }
    setState(() => _tabLoading = true);
    Map<String, dynamic> res;
    try {
      res = await widget.scanner!.getMagCategoryList(
        host: widget.host!,
        serv: widget.serv ?? '',
        mac: widget.mac ?? '',
        token: widget.token!,
        type: type,
      );
    } catch (e) {
      res = {'ok': false, 'reason': '$e'};
    }
    if (!mounted) return;
    setState(() => _tabLoading = false);
    if (res['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res['reason']?.toString() ?? t('mp_zap_fail'))),
      );
      return;
    }
    final channels = (res['channels'] as List)
        .map((e) => Map<String, String>.from(e as Map))
        .toList();
    final categories = (res['categories'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
    setState(() {
      _tabData[type] = {'channels': channels, 'categories': categories};
      _tab = type;
      _selectedCat = null; // revient sur "Tout" en changeant d'onglet
    });
    if (!_hiddenByTab.containsKey(type)) _loadHidden(type);
  }

  void _openManageGroups(List<String> allCats) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(children: [
                  const Icon(Icons.tune, size: 20),
                  const SizedBox(width: 8),
                  Expanded(child: Text(t('mp_manage_groups'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(children: [
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.visibility, size: 18),
                      label: Text(t('mp_show_all')),
                      onPressed: () {
                        setSheet(() => _hidden.clear());
                        setState(() {});
                        _saveHidden(_tab);
                      },
                    ),
                  ),
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.visibility_off, size: 18),
                      label: Text(t('mp_hide_all')),
                      onPressed: () {
                        setSheet(() => _hidden
                          ..clear()
                          ..addAll(allCats));
                        setState(() => _selectedCat = null);
                        _saveHidden(_tab);
                      },
                    ),
                  ),
                ]),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: allCats.map((c) {
                    final visible = !_hidden.contains(c);
                    return SwitchListTile(
                      dense: true,
                      title: Text(c, maxLines: 1, overflow: TextOverflow.ellipsis),
                      value: visible,
                      onChanged: (v) {
                        setSheet(() {
                          if (v) {
                            _hidden.remove(c);
                          } else {
                            _hidden.add(c);
                          }
                        });
                        setState(() {
                          if (_selectedCat != null && _hidden.contains(_selectedCat)) {
                            _selectedCat = null;
                          }
                        });
                        _saveHidden(_tab);
                      },
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _listenErrors() {
    // La plupart des messages mpv (force-seekable...) sont des AVERTISSEMENTS
    // non-fatals. Tant que ca joue, on ne masque pas le lecteur.
    _player.stream.error.listen((e) {
      if (!mounted || e.isEmpty) return;
      // REPLI EN PREMIER : ces portails servent la video en http:80, pas en
      // https. On ne se fie PAS a state.playing (vrai des qu'on demande play:
      // true, meme si la source n'a jamais charge). Des qu'une URL https
      // echoue, on retente en http:80.
      final u = _currentUrl == null ? null : Uri.tryParse(_currentUrl!);
      if (u != null && u.scheme == 'https' && !_triedHttpFallback) {
        _triedHttpFallback = true;
        _openUrl(u.replace(scheme: 'http', port: 80).toString(), isFallback: true);
        return;
      }
      // Si on a deja vu defiler la video, l'erreur est transitoire -> info.
      if (_hasRealPlayback) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('mpv: $e'), duration: const Duration(seconds: 3)),
        );
        return;
      }
      setState(() => _fatalError = e);
    });
    // Marque qu'on a une vraie lecture des que la position avance.
    _player.stream.position.listen((p) {
      if (p > const Duration(milliseconds: 500)) _hasRealPlayback = true;
    });
  }

  Future<void> _applyLiveProps() async {
    final native = _player.platform;
    if (native is NativePlayer) {
      await native.setProperty('force-seekable', 'yes');
      // Gros cache pour amortir les coupures du flux TV live (TS).
      await native.setProperty('cache', 'yes');
      await native.setProperty('cache-secs', '60');          // 60 s d'avance
      await native.setProperty('demuxer-max-bytes', '64MiB'); // buffer avant
      await native.setProperty('demuxer-max-back-bytes', '32MiB');
      await native.setProperty('demuxer-readahead-secs', '30');
      // Reconnexion auto si le serveur coupe la connexion en cours.
      await native.setProperty('demuxer-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5');
      await native.setProperty('network-timeout', '30');
    }
  }

  Map<String, String> _streamHeaders(String url) {
    final uri = Uri.parse(url);
    final referer = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}/';
    return {
      'User-Agent':
          'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4',
      'Referer': referer,
      'Accept': '*/*',
    };
  }

  Future<void> _openUrl(String url, {bool isFallback = false}) async {
    _currentUrl = url;
    if (!isFallback) {
      _triedHttpFallback = false; // nouvelle chaine : reset
      _hasRealPlayback = false;
    }
    try {
      await _applyLiveProps();
      await _player.open(Media(url, httpHeaders: _streamHeaders(url)), play: true);
      if (mounted) setState(() => _fatalError = null);
    } catch (e) {
      if (mounted) setState(() => _fatalError = '$e');
    }
  }

  Future<void> _zapTo(Map<String, String> ch) async {
    if (!_hasChannels || _zapping) return;
    // Ferme le drawer si ouvert, sans quitter l'écran.
    if (_scaffoldKey.currentState?.isDrawerOpen == true) {
      _scaffoldKey.currentState!.closeDrawer();
    }
    // Pousse la chaîne courante dans l'historique avant de zapper
    if (_currentCmd.isNotEmpty && _currentTitle != null) {
      final entry = {
        'name': _currentTitle ?? '',
        'cmd': _currentCmd,
        'type': _currentType,
        'logo': _currentLogo,
      };
      _channelHistory.removeWhere((h) => h['cmd'] == _currentCmd);
      _channelHistory.insert(0, entry);
      if (_channelHistory.length > 10) _channelHistory.removeLast();
    }
    // Mettre à jour l'index dans la liste itv
    final chans = _itvChannels;
    final idx = chans.indexWhere((c) => c['cmd'] == ch['cmd']);
    if (idx >= 0) _currentChIdx = idx;
    setState(() {
      _zapping = true;
      _currentTitle = ch['name'];
      _currentType = ch['type'] ?? 'itv';
      _currentLogo = ch['logo']?.toString() ?? '';
      _currentCmd = ch['cmd']?.toString() ?? ch['name']?.toString() ?? '';
      _epgNow = null; _epgNext = null;
    });
    try {
      final url = await widget.scanner!.createMagStreamUrl(
        host: widget.host!,
        serv: widget.serv ?? '',
        mac: widget.mac ?? '',
        token: widget.token!,
        cmd: ch['cmd'] ?? '',
        type: ch['type'] ?? 'itv',
        episode: ch['episode'] ?? '',
      );
      if (url == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(t('mp_zap_fail')), duration: const Duration(seconds: 2)),
          );
        }
      } else {
        await _openUrl(url);
        // Fetch EPG après lecture réussie (en arrière-plan, non bloquant)
        if ((ch['type'] ?? 'itv') == 'itv') {
          _fetchEpg(ch['id'] ?? '');
        }
      }
    } finally {
      if (mounted) setState(() => _zapping = false);
    }
  }

  void _zapToIndex(int i) {
    final channels = (_tabData[_tab]?['channels'] as List?)?.cast<Map<String, String>>() ?? const [];
    if (i < 0 || i >= channels.length) return;
    _currentChIdx = i;
    _zapTo(channels[i]);
  }

  // Une serie : on charge ses episodes et on les affiche pour choisir.
  Future<void> _openEpisodes(Map<String, String> serie) async {
    if (_zapping) return;
    setState(() => _zapping = true);
    Map<String, dynamic> res;
    try {
      res = await widget.scanner!.getMagSeriesEpisodes(
        host: widget.host!,
        serv: widget.serv ?? '',
        mac: widget.mac ?? '',
        token: widget.token!,
        seriesId: serie['seriesId'] ?? '',
        catId: serie['catId'] ?? '',
      );
    } catch (e) {
      res = {'ok': false, 'reason': '$e'};
    }
    if (!mounted) return;
    setState(() => _zapping = false);
    if (res['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('mp_no_episodes'))),
      );
      return;
    }
    final episodes = (res['episodes'] as List)
        .map((e) => Map<String, String>.from(e as Map))
        .toList();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (_, scroll) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(children: [
                const Icon(Icons.video_library_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(serie['name'] ?? t('mp_tab_series'),
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                Text('${episodes.length}', style: const TextStyle(color: Colors.grey)),
              ]),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemCount: episodes.length,
                itemBuilder: (_, i) {
                  final ep = episodes[i];
                  return ListTile(
                    dense: true,
                    leading: const Icon(Icons.play_circle_outline, size: 20),
                    title: Text(ep['name'] ?? t('mp_episode_name'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () {
                      Navigator.of(context).pop(); // ferme la feuille episodes
                      _zapTo({...ep, 'type': 'series'});
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    _player.dispose();
    super.dispose();
  }

  String t(String key) => Translations.t(widget.language, key);

  Widget _tabButton(String type, String label, IconData icon) {
    final sel = _tab == type;
    return Expanded(
      child: InkWell(
        onTap: _tabLoading ? null : () => _loadTab(type),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: sel ? Theme.of(context).colorScheme.primary : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: sel ? Theme.of(context).colorScheme.primary : Colors.grey),
              const SizedBox(height: 2),
              Text(label, style: TextStyle(fontSize: 11,
                  color: sel ? Theme.of(context).colorScheme.primary : Colors.grey,
                  fontWeight: sel ? FontWeight.bold : FontWeight.normal)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChannelDrawer() {
    final data = _tabData[_tab];
    final chans = (data?['channels'] as List?)?.cast<Map<String, String>>() ?? const [];
    final tabCategories = (data?['categories'] as List?)?.cast<String>() ?? const <String>[];
    // Groupe les chaines par categorie (dans l'ordre fourni par le portail).
    final byCat = <String, List<Map<String, String>>>{};
    for (final ch in chans) {
      final cat = ch['category'] ?? t('mp_other_cat');
      byCat.putIfAbsent(cat, () => []).add(ch);
    }
    final cats = tabCategories.isNotEmpty
        ? tabCategories.where(byCat.containsKey).toList()
        : byCat.keys.toList();

    final accent = Theme.of(context).colorScheme.primary;

    // Filtre les groupes masques par l'utilisateur.
    final hidden = _hidden;
    final visibleCats = cats.where((c) => !hidden.contains(c)).toList();

    // Groupes = "⭐ Favoris" (si dispo) + "Tout" + categories visibles.
    final favKey = '⭐ ${t('mp_all')}';
    final hasFavs = _favorites.isNotEmpty &&
        chans.any((c) => _favorites.contains(c['cmd'] ?? c['name']));
    final groups = <String>[
      if (hasFavs) favKey,
      t('mp_all'), ...visibleCats,
    ];
    final currentGroup = _selectedCat ?? t('mp_all');
    // "Tout" exclut les chaines des groupes masques. "Favoris" filtre.
    final shown = _selectedCat == favKey
        ? chans.where((c) => _favorites.contains(c['cmd'] ?? c['name'])).toList()
        : (_selectedCat == null)
            ? chans.where((c) => !hidden.contains(c['category'] ?? t('mp_other_cat'))).toList()
            : (byCat[_selectedCat] ?? const []);

    // Colonne gauche : groupes (style TiviMate).
    Widget groupRow(String g) {
      final sel = g == currentGroup;
      final count = g == t('mp_all') ? shown.length : (byCat[g]?.length ?? 0);
      return InkWell(
        onTap: () => setState(() => _selectedCat = g == t('mp_all') ? null : g),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: sel ? accent.withValues(alpha: 0.15) : Colors.transparent,
            border: Border(left: BorderSide(color: sel ? accent : Colors.transparent, width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(g, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5,
                      fontWeight: sel ? FontWeight.bold : FontWeight.w500,
                      color: sel ? accent : null)),
              const SizedBox(height: 2),
              Text('$count', style: const TextStyle(fontSize: 10, color: Colors.grey)),
            ],
          ),
        ),
      );
    }

    // Colonne droite : chaines du groupe courant.
    final showPosters = _tab == 'vod' || _tab == 'series';
    Widget channelRow(Map<String, String> ch, int index) {
      final selected = ch['name'] == _currentTitle;
      // Une serie (dossier d'episodes) : fleche ">" et ouvre les episodes.
      final isSerie = ch['type'] == 'series' && (ch['seriesId']?.isNotEmpty ?? false);
      return InkWell(
        onTap: () => isSerie ? _openEpisodes(ch) : _zapTo(ch),
        child: Container(
          color: selected ? accent.withValues(alpha: 0.12) : Colors.transparent,
          padding: EdgeInsets.symmetric(
              horizontal: 10, vertical: showPosters ? 5 : 11),
          child: Row(
            children: [
              // ── Affiche TMDB (VOD / Séries uniquement) ──────────────
              if (showPosters)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: GestureDetector(
                    onTap: () => _showTmdbDetail(ch, _tab == 'series'),
                    child: FutureBuilder<String?>(
                      future: _poster(ch['name'] ?? '', _tab == 'series'),
                      builder: (_, snap) {
                        final url = snap.data;
                        if (url != null) {
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Image.network(
                              url,
                              width: 38, height: 56,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  _posterPlaceholder(isSerie),
                            ),
                          );
                        }
                        if (snap.connectionState == ConnectionState.waiting) {
                          return SizedBox(
                            width: 38, height: 56,
                            child: Center(
                              child: SizedBox(
                                width: 16, height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 1.5,
                                    color: accent.withValues(alpha: 0.5)),
                              ),
                            ),
                          );
                        }
                        return _posterPlaceholder(isSerie);
                      },
                    ),
                  ),
                )
              else
                (() {
                  final logo = ch['logo'] ?? '';
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: logo.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: Image.network(logo,
                                width: 36, height: 24,
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) =>
                                    Icon(Icons.live_tv, size: 18,
                                        color: selected ? accent : Colors.white24)),
                          )
                        : (selected
                            ? Icon(Icons.play_arrow, size: 18, color: accent)
                            : const Icon(Icons.live_tv, size: 18, color: Colors.white24)),
                  );
                })(),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(ch['name'] ?? t('mp_channel_name'),
                        maxLines: showPosters ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13,
                            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                            color: selected ? accent : null)),
                    if (selected && showPosters)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(Icons.play_arrow, size: 14, color: accent),
                      ),
                  ],
                ),
              ),
              if (isSerie)
                const Icon(Icons.chevron_right, size: 18, color: Colors.grey)
              else
                GestureDetector(
                  onTap: () => _toggleFavorite(ch['cmd'] ?? ch['name'] ?? ''),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(
                      _favorites.contains(ch['cmd'] ?? ch['name'])
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      size: 18,
                      color: _favorites.contains(ch['cmd'] ?? ch['name'])
                          ? Colors.amber
                          : Colors.grey.shade600,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final w = MediaQuery.of(context).size.width;
    return Drawer(
      width: w * 0.92 > 460 ? 460 : w * 0.92,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Container(
        color: const Color(0xD90D1A2A), // 85 % opaque
        child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 4, 4),
              child: Row(children: [
                const Icon(Icons.playlist_play, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text('${shown.length} ${t('mp_channels').toLowerCase()}',
                    style: const TextStyle(fontWeight: FontWeight.bold))),
                IconButton(
                  tooltip: t('mp_manage_groups'),
                  icon: const Icon(Icons.tune),
                  onPressed: cats.isEmpty ? null : () => _openManageGroups(cats),
                ),
              ]),
            ),
            Row(children: [
              _tabButton('itv', t('mp_tab_tv'), Icons.live_tv),
              _tabButton('vod', t('mp_tab_films'), Icons.movie_outlined),
              _tabButton('series', t('mp_tab_series'), Icons.video_library_outlined),
            ]),
            const Divider(height: 1),
            // ── EPG (programme en cours) ─────────────────────────
            if (_tab == 'itv' && (_epgNow != null || _epgLoading))
              _buildEpgBar(),
            const Divider(height: 1),
            Expanded(
              child: _tabLoading
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 12),
                        Text(t('sf_channels_loading'), style: const TextStyle(color: Colors.grey)),
                      ]),
                    )
                  : chans.isEmpty
                      ? Center(child: Text(t('mp_zap_fail'), style: const TextStyle(color: Colors.grey)))
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // GROUPES
                            SizedBox(
                              width: 128,
                              child: ListView(
                                children: groups.map(groupRow).toList(),
                              ),
                            ),
                            const VerticalDivider(width: 1),
                            // CHAINES du groupe
                            Expanded(
                              child: ListView.builder(
                                itemCount: shown.length,
                                itemBuilder: (_, i) => channelRow(shown[i], i),
                              ),
                            ),
                          ],
                        ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  String _fmtSleep(int s) {
    final m = s ~/ 60, sec = s % 60;
    return m > 0 ? '${m}m${sec.toString().padLeft(2, '0')}' : '${sec}s';
  }

  void _showTmdbDetail(Map<String, String> ch, bool isSeries) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _TmdbDetailSheet(ch: ch, isSeries: isSeries, language: widget.language, onPlay: () {
        Navigator.of(context).pop();
        _zapTo(ch);
      }),
    );
  }

  Widget _posterPlaceholder(bool isSerie) => Container(
        width: 38, height: 56,
        decoration: BoxDecoration(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(isSerie ? Icons.video_library_outlined : Icons.movie_outlined,
            size: 20, color: Colors.white30),
      );

  Widget _buildEpgBar() {
    if (_epgLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 6, horizontal: 16),
        child: Row(children: [
          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
          SizedBox(width: 8),
          Text('EPG...', style: TextStyle(fontSize: 11, color: Colors.grey)),
        ]),
      );
    }
    final now = _epgNow;
    if (now == null) return const SizedBox.shrink();
    final progress = (now['progress'] as double? ?? 0.0);
    final timeFrom = now['timeFrom'] as String? ?? '';
    final timeTo   = now['timeTo']   as String? ?? '';
    final name     = now['name']     as String? ?? '';
    final nextName = (_epgNext?['name'] as String?) ?? '';
    final nextTime = (_epgNext?['timeFrom'] as String?) ?? '';
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.tv, size: 12, color: Colors.grey),
          const SizedBox(width: 4),
          Expanded(child: Text(
            name.isNotEmpty ? name : t('mp_prog_unknown'),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          )),
          if (timeFrom.isNotEmpty)
            Text('$timeFrom–$timeTo',
                style: const TextStyle(fontSize: 10, color: Colors.grey)),
        ]),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 3,
            backgroundColor: Colors.white12,
            valueColor: AlwaysStoppedAnimation(accent),
          ),
        ),
        if (nextName.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            '▸ $nextName${nextTime.isNotEmpty ? '  $nextTime' : ''}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10, color: Colors.grey),
          ),
        ],
      ]),
    );
  }

  // ── Favoris ───────────────────────────────────────────────────────────────
  Future<void> _loadFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (mounted) setState(() => _favorites = (p.getStringList('shamma_favs') ?? []).toSet());
    } catch (_) {}
  }

  Future<void> _saveFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList('shamma_favs', _favorites.toList());
    } catch (_) {}
  }

  void _toggleFavorite(String id) {
    setState(() {
      if (_favorites.contains(id)) _favorites.remove(id);
      else _favorites.add(id);
    });
    _saveFavorites();
  }

  // ── Sleep timer ───────────────────────────────────────────────────────────
  void _setSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    if (minutes == 0) { setState(() => _sleepRemaining = 0); return; }
    setState(() => _sleepRemaining = minutes * 60);
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) { timer.cancel(); return; }
      setState(() => _sleepRemaining--);
      if (_sleepRemaining <= 0) {
        timer.cancel();
        _player.pause();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('mp_sleep_stop')), duration: const Duration(seconds: 3)),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.black,
      drawer: _hasChannels ? _buildChannelDrawer() : null,
      appBar: AppBar(
        title: Text(_currentTitle ?? t('mini_player'), maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_hasChannels)
            Builder(
              builder: (ctx) => IconButton(
                tooltip: t('mp_channels'),
                icon: const Icon(Icons.list),
                onPressed: () => Scaffold.of(ctx).openDrawer(),
              ),
            ),
          IconButton(
            tooltip: t('mp_external_player'),
            icon: const Icon(Icons.open_in_new),
            onPressed: _openExternal,
          ),
          IconButton(
            tooltip: t('ts_copy'),
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: widget.streamUrl));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(t('ts_copied')), duration: const Duration(seconds: 1)),
              );
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _fatalError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline, color: Colors.redAccent, size: 48),
                          const SizedBox(height: 12),
                          Text(t('mp_error'),
                              style: const TextStyle(color: Colors.redAccent, fontSize: 18, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          SelectableText(_fatalError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white54, fontSize: 12)),
                          const SizedBox(height: 20),
                          FilledButton.icon(
                            icon: const Icon(Icons.open_in_new),
                            label: Text(t('mp_open_vlc')),
                            onPressed: _openExternal,
                          ),
                          const SizedBox(height: 10),
                          Text(t('mp_hint'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white54, fontSize: 11)),
                        ],
                      ),
                    ),
                  )
                : Stack(
                    children: [
                      Video(
                        controller: _controller,
                        controls: null,
                        fit: _videoFit,
                      ),
                      IptvControlsOverlay(
                        player: _player,
                        isLive: _currentType == 'itv',
                        title: _currentTitle ?? '',
                        logoUrl: _currentLogo,
                        epgNow: _epgNow?['name']?.toString(),
                        epgNext: _epgNext?['name']?.toString(),
                        epgProgress: (_epgNow?['progress'] as double?) ?? 0.0,
                        epgNowFull: _epgNow,
                        epgNextFull: _epgNext,
                        channels: (_tabData[_tab]?['channels'] as List?)?.cast<Map>() ?? const [],
                        currentIndex: _currentChIdx,
                        isFavorite: _favorites.contains(_currentCmd),
                        sleepSecs: _sleepRemaining,
                        videoFit: _videoFit,
                        history: _channelHistory,
                        onBack: () => Navigator.pop(context),
                        onZap: _zapToIndex,
                        onFavoriteToggle: () => _toggleFavorite(_currentCmd),
                        onSleepTimer: _setSleepTimer,
                        onFitChange: (f) => setState(() => _videoFit = f),
                        onZapHistory: (ch) => _zapTo(ch),
                      ),
                      if (_zapping)
                        Container(
                          color: Colors.black54,
                          child: const Center(child: CircularProgressIndicator()),
                        ),
                    ],
                  ),
          ),
          // ── Barre EPG (programme en cours) toujours visible sous la vidéo ──
          if (_currentType == 'itv' && (_epgNow != null || _epgLoading))
            Container(
              width: double.infinity,
              color: Colors.black,
              child: _buildEpgBar(),
            ),
        ],
      ),
    );
  }
}

// ── Fiche détail TMDB (bottom sheet) ─────────────────────────────────────────
class _TmdbDetailSheet extends StatefulWidget {
  final Map<String, String> ch;
  final bool isSeries;
  final VoidCallback onPlay;
  final String language;
  const _TmdbDetailSheet({required this.ch, required this.isSeries, required this.onPlay, this.language = 'fr'});

  @override
  State<_TmdbDetailSheet> createState() => _TmdbDetailSheetState();
}

class _TmdbDetailSheetState extends State<_TmdbDetailSheet> {
  String t(String key) => Translations.t(widget.language, key);
  TmdbFullDetails? _details;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    TmdbService.getFullDetails(widget.ch['name'] ?? '', isSeries: widget.isSeries)
        .then((d) { if (mounted) setState(() { _details = d; _loading = false; }); });
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      maxChildSize: 0.95,
      minChildSize: 0.4,
      expand: false,
      builder: (_, scroll) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF0D1A2A),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: _loading
            ? const Center(child: CircularProgressIndicator(color: Colors.cyanAccent))
            : _details == null
                ? _noResult()
                : _content(scroll),
      ),
    );
  }

  Widget _noResult() => Padding(
    padding: const EdgeInsets.all(32),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.search_off, size: 48, color: Colors.grey),
      const SizedBox(height: 12),
      Text(widget.ch['name'] ?? '',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
      const SizedBox(height: 8),
      Text(t('mp_no_tmdb'), style: const TextStyle(color: Colors.grey)),
      const SizedBox(height: 20),
      ElevatedButton.icon(
        icon: const Icon(Icons.play_arrow_rounded, color: Colors.black),
        label: Text(t('mp_watch'), style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
        style: ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent,
            minimumSize: const Size(double.infinity, 48),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
        onPressed: widget.onPlay,
      ),
    ]),
  );

  Widget _content(ScrollController scroll) {
    final d = _details!;
    final posterUrl = d.posterLargeUrl?.isNotEmpty == true
        ? d.posterLargeUrl
        : (widget.ch['logo']?.isNotEmpty == true ? widget.ch['logo'] : null);
    return ListView(controller: scroll, children: [
      Center(child: Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Container(width: 40, height: 4,
            decoration: BoxDecoration(color: Colors.grey.shade700, borderRadius: BorderRadius.circular(2))),
      )),
      // Backdrop
      if (d.backdropUrl != null || posterUrl != null)
        SizedBox(
          height: 170,
          child: Stack(children: [
            Positioned.fill(child: Image.network(
              d.backdropUrl ?? posterUrl!,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(color: const Color(0xFF0A1520)),
            )),
            Positioned.fill(child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Color(0xFF0D1A2A)],
                ),
              ),
            )),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Affiche + méta
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (posterUrl != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(posterUrl, width: 76, height: 112, fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(width: 76, height: 112,
                        color: Colors.white10,
                        child: Icon(widget.isSeries ? Icons.video_library_outlined : Icons.movie_outlined,
                            size: 32, color: Colors.white30))),
              )
            else
              Container(width: 76, height: 112, decoration: BoxDecoration(
                  color: Colors.white10, borderRadius: BorderRadius.circular(8)),
                  child: Icon(widget.isSeries ? Icons.video_library_outlined : Icons.movie_outlined,
                      size: 32, color: Colors.white30)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.title,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 6),
              Wrap(spacing: 10, runSpacing: 2, children: [
                if (d.year.isNotEmpty)
                  Text(d.year, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                if (d.rating > 0)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.star_rounded, color: Colors.amber, size: 13),
                    const SizedBox(width: 2),
                    Text(d.rating.toStringAsFixed(1),
                        style: const TextStyle(color: Colors.amber, fontSize: 12)),
                  ]),
                if (d.runtime != null && d.runtime! > 0)
                  Text('${d.runtime}min', style: const TextStyle(color: Colors.grey, fontSize: 12)),
              ]),
              if (d.genres.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(spacing: 5, runSpacing: 4, children: d.genres.take(3).map((g) =>
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.45)),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(g, style: const TextStyle(color: Colors.cyanAccent, fontSize: 9)),
                  )
                ).toList()),
              ],
            ])),
          ]),
          // Synopsis
          if (d.overview.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(t('mp_synopsis'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
            const SizedBox(height: 6),
            Text(d.overview, style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.5)),
          ],
          // Réalisateur
          if (d.director != null) ...[
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.movie_creation_outlined, color: Colors.white38, size: 14),
              const SizedBox(width: 6),
              Expanded(child: Text('${t('mp_director')} : ${d.director}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12))),
            ]),
          ],
          // Casting
          if (d.cast.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(t('mp_casting'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
            const SizedBox(height: 8),
            SizedBox(
              height: 108,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: d.cast.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, i) {
                  final actor = d.cast[i];
                  return SizedBox(
                    width: 68,
                    child: Column(children: [
                      CircleAvatar(
                        radius: 27,
                        backgroundColor: Colors.white12,
                        backgroundImage: actor.photoUrl != null
                            ? NetworkImage(actor.photoUrl!) : null,
                        child: actor.photoUrl == null
                            ? const Icon(Icons.person, color: Colors.white38, size: 24) : null,
                      ),
                      const SizedBox(height: 5),
                      Text(actor.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                      Text(actor.character, maxLines: 1, overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white38, fontSize: 9)),
                    ]),
                  );
                },
              ),
            ),
          ],
          const SizedBox(height: 18),
          ElevatedButton.icon(
            icon: const Icon(Icons.play_arrow_rounded, color: Colors.black),
            label: Text(t('mp_watch'),
                style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyanAccent,
              minimumSize: const Size(double.infinity, 48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: widget.onPlay,
          ),
        ]),
      ),
    ]);
  }
}
