import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/translations.dart';
import '../services/scanner_service.dart';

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
  double _rate = 1.0;

  Future<void> _seekBy(int seconds) async {
    var target = _player.state.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    await _player.seek(target);
  }

  void _cycleRate() {
    const rates = [1.0, 1.5, 2.0, 0.5];
    final i = (rates.indexOf(_rate) + 1) % rates.length;
    _rate = rates[i];
    _player.setRate(_rate);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${_rate}x'), duration: const Duration(milliseconds: 900)),
      );
    }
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
    _openUrl(widget.streamUrl);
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
    Navigator.of(context).maybePop(); // ferme le drawer
    setState(() {
      _zapping = true;
      _currentTitle = ch['name'];
      _currentType = ch['type'] ?? 'itv';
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
      }
    } finally {
      if (mounted) setState(() => _zapping = false);
    }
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
                    title: Text(ep['name'] ?? 'Episode', maxLines: 1, overflow: TextOverflow.ellipsis),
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
      final cat = ch['category'] ?? 'Autres';
      byCat.putIfAbsent(cat, () => []).add(ch);
    }
    final cats = tabCategories.isNotEmpty
        ? tabCategories.where(byCat.containsKey).toList()
        : byCat.keys.toList();

    final accent = Theme.of(context).colorScheme.primary;

    // Filtre les groupes masques par l'utilisateur.
    final hidden = _hidden;
    final visibleCats = cats.where((c) => !hidden.contains(c)).toList();

    // Groupes = "Tout" + categories visibles du portail.
    final groups = <String>[t('mp_all'), ...visibleCats];
    final currentGroup = _selectedCat ?? t('mp_all');
    // "Tout" exclut les chaines des groupes masques.
    final shown = (_selectedCat == null)
        ? chans.where((c) => !hidden.contains(c['category'] ?? 'Autres')).toList()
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
    Widget channelRow(Map<String, String> ch, int index) {
      final selected = ch['name'] == _currentTitle;
      // Une serie (dossier d'episodes) : fleche ">" et ouvre les episodes.
      final isSerie = ch['type'] == 'series' && (ch['seriesId']?.isNotEmpty ?? false);
      return InkWell(
        onTap: () => isSerie ? _openEpisodes(ch) : _zapTo(ch),
        child: Container(
          color: selected ? accent.withValues(alpha: 0.12) : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              SizedBox(width: 30,
                  child: selected
                      ? Icon(Icons.play_arrow, size: 18, color: accent)
                      : Text('${index + 1}',
                          style: const TextStyle(fontSize: 12, color: Colors.grey))),
              Expanded(
                child: Text(ch['name'] ?? 'Chaine', maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5,
                        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                        color: selected ? accent : null)),
              ),
              if (isSerie) const Icon(Icons.chevron_right, size: 18, color: Colors.grey),
            ],
          ),
        ),
      );
    }

    final w = MediaQuery.of(context).size.width;
    return Drawer(
      width: w * 0.92 > 460 ? 460 : w * 0.92,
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
    );
  }

  // Controles du lecteur, selon le type de contenu :
  //  - live (itv) : pas de barre de progression (supprime la "ligne verte").
  //  - film/serie (vod/series) : barre + saut -10s/+10s + vitesse.
  MaterialVideoControlsThemeData _controlsTheme({required bool live}) {
    if (live) {
      return const MaterialVideoControlsThemeData(
        displaySeekBar: false,
        automaticallyImplySkipNextButton: false,
        automaticallyImplySkipPreviousButton: false,
        bottomButtonBar: [
          MaterialPlayOrPauseButton(),
          Spacer(),
          MaterialFullscreenButton(),
        ],
      );
    }
    final accent = Theme.of(context).colorScheme.primary;
    return MaterialVideoControlsThemeData(
      automaticallyImplySkipNextButton: false,
      automaticallyImplySkipPreviousButton: false,
      seekOnDoubleTap: true,
      // Barre de progression facon Netflix, bien visible.
      displaySeekBar: true,
      seekBarHeight: 4.5,
      seekBarMargin: const EdgeInsets.fromLTRB(16, 0, 16, 2),
      seekBarThumbSize: 16,
      seekBarThumbColor: accent,
      seekBarColor: Colors.white24,
      seekBarPositionColor: accent,
      seekBarBufferColor: Colors.white38,
      // Boutons centraux : -10s / play-pause / +10s (au lieu de prec/suiv).
      primaryButtonBar: [
        const Spacer(),
        MaterialCustomButton(
          onPressed: () => _seekBy(-10),
          icon: const Icon(Icons.replay_10, size: 34),
        ),
        const SizedBox(width: 24),
        const MaterialPlayOrPauseButton(iconSize: 52),
        const SizedBox(width: 24),
        MaterialCustomButton(
          onPressed: () => _seekBy(10),
          icon: const Icon(Icons.forward_10, size: 34),
        ),
        const Spacer(),
      ],
      bottomButtonBar: [
        const MaterialPositionIndicator(),
        const Spacer(),
        MaterialCustomButton(
          onPressed: _cycleRate,
          icon: const Icon(Icons.speed),
        ),
        const MaterialFullscreenButton(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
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
      body: Stack(
        children: [
          Center(
            child: _fatalError != null
                ? Padding(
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
                        const SizedBox(height: 16),
                        Text(t('mp_hint'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                  )
                : MaterialVideoControlsTheme(
                    normal: _controlsTheme(live: _currentType == 'itv'),
                    fullscreen: _controlsTheme(live: _currentType == 'itv'),
                    child: Video(
                      controller: _controller,
                      controls: MaterialVideoControls,
                      fit: BoxFit.contain,
                    ),
                  ),
          ),
          if (_zapping)
            Container(
              color: Colors.black54,
              child: const Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }
}
