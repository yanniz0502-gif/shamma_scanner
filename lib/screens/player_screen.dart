// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../services/scanner_service.dart';
import '../services/translations.dart';
import '../services/xtream_service.dart';
import '../utils/format_utils.dart';
import '../services/tmdb_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import '../widgets/iptv_controls_overlay.dart';
import '../services/account_library_service.dart';
import '../services/recording_service.dart';
import 'epg_grid_screen.dart';
import '../services/watch_progress_service.dart';
import 'epg_guide_screen.dart';
import 'vod_detail_screen.dart';

class PlayerScreen extends StatefulWidget {
  final Map<String, dynamic> hit;
  final String language;
  const PlayerScreen({super.key, required this.hit, this.language = 'fr'});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin {
  String t(String key) => Translations.t(widget.language, key);
  late final Player _player;
  late final VideoController _ctrl;
  // v6.9.93 — Mini-player de preview au hover/focus sur une vignette (façon Wavio)
  Player? _hoverPlayer;
  VideoController? _hoverCtrl;
  String? _hoverChannelName;
  // v6.9.97 — Rail du haut : par défaut = tout le bouquet, togglable vers 20 populaires.
  bool _railShowAll = true;
  Timer? _hoverDebounce;
  late final TabController _tab;
  final _scanner = ScannerService();

  bool _loading = false;
  bool _loadingItems = false;
  String? _currentTitle;
  bool _isLive = true; // true=live, false=vod (pour seek bar)
  List<Map> _epg = [];

  // Categories
  List<Map> _liveCats = [], _vodCats = [], _seriesCats = [];
  String? _liveCatSel, _vodCatSel, _seriesCatSel;
  String _vodSearch = '', _seriesSearch = '', _liveSearch = '';
  final _vodSearchCtrl = TextEditingController();
  final _seriesSearchCtrl = TextEditingController();
  final _liveSearchCtrl = TextEditingController();
  // v6.9.45 — Tri des listes Live/VOD/Séries
  // 'default' = ordre serveur ; 'az' = A-Z ; 'za' = Z-A
  String _liveSort = 'default', _vodSort = 'default', _seriesSort = 'default';

  // v6.9.48 — Liste des comptes de la bibliothèque pour la colonne « serveurs »
  // à gauche des bouquets (switch d'un compte à l'autre sans quitter le lecteur).
  List<SavedAccount> _savedAccounts = [];

  // Items
  List<Map> _liveItems = [], _vodItems = [], _seriesItems = [];

  // MAG session
  String? _magToken, _magHost, _magServ;

  // Xtream service
  XtreamService? _xtream;

  // Cache EPG lazy par chaîne (clé = id ou stream_id)
  final Map<String, Future<Map<String, dynamic>>> _epgCache = {};

  // EPG MAG courant (programme actuel + suivant)
  Map<String, dynamic>? _magEpgNow;
  Map<String, dynamic>? _magEpgNext;

  // ── Gestes lecteur ─────────────────────────────────────────────────────────
  double _volume = 1.0;
  double _brightness = 1.0;
  String? _gestureLabel;
  Timer? _gestureTimer;
  bool _dragIsVolume = false;
  int _currentChannelIndex = -1;
  // v6.9.78 — vignette flash de zapping (haut-droite, 2 s) : logo + nom + n°
  Map<String, dynamic>? _zapVignette;
  Timer? _zapVignetteTimer;

  // v6.9.87 — badge stats permanent (résolution/codec/FPS) dans le coin du lecteur
  bool _showStatsOverlay = false;
  Timer? _statsRefreshTimer;

  // ── Plein écran ────────────────────────────────────────────────────────────
  bool _fullscreen = false;
  bool _controlsVisible = true;
  Timer? _controlsTimer;

  // ── VOD seek ───────────────────────────────────────────────────────────────
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  StreamSubscription? _posSub;
  StreamSubscription? _durSub;
  StreamSubscription? _tracksSub;

  // ── Vitesse lecture ────────────────────────────────────────────────────────
  double _playbackSpeed = 1.0;
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  // ── Lock screen ────────────────────────────────────────────────────────────
  bool _locked = false;

  // ── Overlay IPTV ─────────────────────────────────────────────────────────
  BoxFit _videoFit = BoxFit.contain;
  String _currentLogo = '';

  // ── Favoris persistants par serveur ───────────────────────────────────────
  final Set<String> _favorites = {};
  bool _favFirst = true; // Favoris remontés en tête de liste LIVE
  String get _favKey {
    final host = widget.hit['host']?.toString() ?? widget.hit['server']?.toString() ?? '';
    final clean = Uri.tryParse(host)?.host ?? host;
    return 'shamma_chan_favs_$clean';
  }

  Future<void> _loadFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      final list = p.getStringList(_favKey) ?? [];
      if (mounted) setState(() { _favorites.clear(); _favorites.addAll(list); });
    } catch (_) {}
  }

  // v6.9.48 — Charge les comptes sauvegardés pour la colonne « serveurs ».
  // Ne bloque rien si la biblio est vide : la colonne ne s'affiche tout
  // simplement pas quand il y a moins de 2 comptes.
  Future<void> _loadSavedAccounts() async {
    try {
      final list = await AccountLibraryService.list();
      if (mounted) setState(() => _savedAccounts = list);
    } catch (_) {}
  }

  // v6.9.48 — Switcher de compte : remplace la page par un nouveau PlayerScreen
  // pour le compte choisi. Approche propre : pas de switch à chaud complexe,
  // le nouveau screen recharge tout de zéro (session MAG, catalogue Xtream, EPG).
  void _switchAccount(SavedAccount a) {
    if (a.server == widget.hit['server']?.toString()) return; // déjà sur ce compte
    AccountLibraryService.markUsed(a.id);
    Navigator.pushReplacement(context, MaterialPageRoute(
      builder: (_) => PlayerScreen(hit: a.toHit(), language: widget.language),
    ));
  }

  Future<void> _saveFavorites() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_favKey, _favorites.toList());
    } catch (_) {}
  }

  void _toggleFavorite(String name) {
    setState(() {
      if (_favorites.contains(name)) _favorites.remove(name);
      else _favorites.add(name);
    });
    _saveFavorites();
  }

  void _zapFavorite(int dir) {
    final allLive = _isMag ? _filteredLiveMag : _liveItems;
    final favs = allLive.where((c) => _favorites.contains(c['name']?.toString() ?? '')).toList();
    if (favs.isEmpty) return;
    final curIdx = favs.indexWhere((c) => c['name']?.toString() == _currentTitle);
    final nextIdx = (curIdx + dir).clamp(0, favs.length - 1);
    if (nextIdx == curIdx && curIdx >= 0) return;
    final item = curIdx < 0 ? favs[0] : favs[nextIdx];
    final realIdx = allLive.indexWhere((c) => c['name'] == item['name']);
    _currentChannelIndex = realIdx;
    _isMag ? _playMagChannel(item) : _playXtreamLive(item);
  }

  Future<void> _captureScreenshot() async {
    try {
      final Uint8List? data = await _player.screenshot();
      if (data == null || !mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t('pl_capture_unavail'))));
        return;
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/shamma_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(data);
      await Share.shareXFiles([XFile(file.path)],
          text: 'Capture — ${_currentTitle ?? ''}');
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('pl_capture_fail'))));
    }
  }

  Future<void> _shareStream() async {
    final url = _currentUrl ?? '';
    if (url.isEmpty) return;
    await Share.share('$url\n\n${_currentTitle ?? ''}', subject: _currentTitle ?? '');
  }

  // ── PiP ───────────────────────────────────────────────────────────────────
  static const _pipChannel   = MethodChannel('com.shamma.scanner/pip');
  static const _pipEvents    = EventChannel('com.shamma.scanner/pip_events');
  static const _pipActions   = MethodChannel('com.shamma.scanner/pip_actions');
  bool _inPip = false;
  StreamSubscription? _pipSub;

  // ── TMDB poster cache ──────────────────────────────────────────────────────
  final Map<String, Future<String?>> _posterFutures = {};
  Future<String?> _poster(String name, {bool isSeries = false}) =>
      _posterFutures.putIfAbsent('${isSeries ? 'tv' : 'mv'}:$name',
          () => TmdbService.posterUrl(name, isSeries: isSeries));

  // ── Watchdog anti-gel (deux niveaux, inspiré WAVIO) ───────────────────────
  String? _currentUrl;
  bool _reconnecting = false;
  Timer? _playbackWatchdogTimer;  // vérifie la position toutes les 3s
  Timer? _bufferWatchdogTimer;    // se déclenche sur un buffering prolongé
  Timer? _watchSaveTimer;         // sauve la position VOD toutes les 10 s
  StreamSubscription? _bufferSub;
  Duration _lastWatchdogPos = Duration.zero;
  int _stallCount = 0;             // nombre de checks consécutifs sans avancement

  // ── INIT ───────────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    ScannerService.playerActive = true; // suspend le scan pendant la lecture
    _pipChannel.invokeMethod('enable').catchError((_) {});
    _pipSub = _pipEvents.receiveBroadcastStream().listen((v) {
      if (mounted) setState(() => _inPip = v as bool);
    }, onError: (_) {});
    _pipActions.setMethodCallHandler((call) async {
      if (call.method == 'zap' && mounted) {
        final dir = call.arguments as int? ?? 0;
        _zapChannel(dir);
      }
    });
    _player = Player();
    _ctrl = VideoController(_player);
    _hoverPlayer = Player();
    _hoverCtrl = VideoController(_hoverPlayer!);
    _hoverPlayer!.setVolume(100);
    _tab = TabController(length: 4, vsync: this);
    _tab.addListener(_onTabChange);
    _loadFavorites();
    _loadSavedAccounts();  // v6.9.48 — pour la colonne « serveurs » du switcher
    // Options de base anti-gel appliquées dès l'init (avant tout open)
    Future.microtask(() => _applyMpvCacheOptions(true));
    _posSub = _player.stream.position.listen((p) {
      if (mounted) setState(() => _position = p);
    });
    _durSub = _player.stream.duration.listen((d) {
      if (mounted) setState(() => _duration = d);
    });
    // Rafraîchit l'UI dès que les pistes (codec/résolution/fps) sont connues
    _tracksSub = _player.stream.tracks.listen((_) {
      if (mounted) setState(() {});
    });
    // Buffer watchdog : démarre le timer quand le buffering commence, annule quand il s'arrête
    _bufferSub = _player.stream.buffering.listen((buffering) {
      if (buffering) {
        _bufferWatchdogTimer ??= Timer(
          Duration(seconds: _isLive ? 10 : 14),
          () {
            if (_player.state.buffering && !_reconnecting) _reconnect();
          },
        );
      } else {
        _bufferWatchdogTimer?.cancel();
        _bufferWatchdogTimer = null;
      }
    });
    _initContent();
    // v6.9.87 — restaure la préférence du badge stats
    SharedPreferences.getInstance().then((p) {
      final v = p.getBool('show_stats_overlay') ?? false;
      if (!mounted) return;
      if (v) {
        setState(() => _showStatsOverlay = true);
        _startStatsRefresh();
      }
    });
  }

  @override
  void dispose() {
    ScannerService.playerActive = false; // reprend le scan à la fermeture
    _pipChannel.invokeMethod('disable').catchError((_) {});
    _pipSub?.cancel();
    _tab.removeListener(_onTabChange);
    _tab.dispose();
    _posSub?.cancel();
    _durSub?.cancel();
    _tracksSub?.cancel();
    _bufferSub?.cancel();
    _gestureTimer?.cancel();
    _zapVignetteTimer?.cancel();
    _statsRefreshTimer?.cancel();
    _controlsTimer?.cancel();
    _playbackWatchdogTimer?.cancel();
    _bufferWatchdogTimer?.cancel();
    _watchSaveTimer?.cancel();
    _saveWatchProgress(); // ultime sauvegarde avant fermeture
    _vodSearchCtrl.dispose();
    _seriesSearchCtrl.dispose();
    _liveSearchCtrl.dispose();
    for (final c in _railCtrls.values) { c.dispose(); }
    _player.dispose();
    _hoverDebounce?.cancel();
    _hoverPlayer?.dispose();
    if (_fullscreen) _exitFullscreen();
    // v6.9.50 — Restaure le mode d'affichage système par défaut en sortant du
    // lecteur. Sans ça, l'app reste en edgeToEdge (hérité de _exitFullscreen)
    // et les écrans suivants (ex : scan setup) voient leurs boutons bas passer
    // sous la barre de navigation Android.
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
          overlays: SystemUiOverlay.values);
      SystemChrome.setPreferredOrientations([]);
    }
    super.dispose();
  }

  void _onTabChange() {
    if (!_tab.indexIsChanging) return;
    if (_tab.index == 3) return; // onglet Favoris = pas de chargement réseau
    if (_isMag) {
      _loadMagTab(_tab.index);
    } else {
      _loadXtreamCats(_tab.index);
    }
  }

  bool get _isMag => widget.hit['type'] == 'mag';

  void _initContent() {
    if (_isMag) {
      _initMagSession();
    } else {
      _xtream = XtreamService(
        base: widget.hit['host'] ?? '',
        user: widget.hit['user'] ?? '',
        pass: widget.hit['pass'] ?? '',
      );
      _loadXtreamCats(0);
    }
  }

  // ── MAG ────────────────────────────────────────────────────────────────────
  Future<void> _initMagSession() async {
    setState(() => _loading = true);
    final r = await _scanner.getMagChannelList(
      widget.hit['host'] ?? '',
      widget.hit['mac'] ?? '',
    );
    if (!mounted) return;
    if (r['ok'] == true) {
      _magToken = r['token']?.toString();
      _magHost = r['host']?.toString();
      _magServ = r['serv']?.toString();
      final channels = (r['channels'] as List).cast<Map<String, String>>();
      final cats = (r['categories'] as List).cast<String>();
      setState(() {
        _liveCats = cats.map((c) => {'category_id': c, 'category_name': c}).toList();
        _liveItems = channels.cast<Map>();
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(t('pl_mag_conn_fail'))));
      }
    }
  }

  Future<void> _loadMagTab(int tab) async {
    if (_magToken == null) return;
    if (tab == 0) return;
    final type = tab == 1 ? 'vod' : 'series';
    final alreadyLoaded = tab == 1 ? _vodCats.isNotEmpty : _seriesCats.isNotEmpty;
    if (alreadyLoaded) return;
    setState(() => _loading = true);
    final r = await _scanner.getMagCategoryList(
      host: _magHost!,
      serv: _magServ!,
      mac: widget.hit['mac'] ?? '',
      token: _magToken!,
      type: type,
    );
    if (!mounted) return;
    if (r['ok'] == true) {
      final items = (r['channels'] as List).cast<Map<String, String>>();
      final cats = (r['categories'] as List).cast<String>();
      final catMaps = cats.map((c) => {'category_id': c, 'category_name': c}).toList();
      setState(() {
        if (tab == 1) { _vodCats = catMaps; _vodItems = items.cast<Map>(); }
        else { _seriesCats = catMaps; _seriesItems = items.cast<Map>(); }
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
    }
  }

  Future<void> _playMagChannel(Map item) async {
    if (_magToken == null) return;
    _currentLogo = item['logo']?.toString() ?? '';
    setState(() { _currentTitle = '⏳ ${item['name']}'; _isLive = true; });
    final url = await _scanner.createMagStreamUrl(
      host: _magHost!,
      serv: _magServ!,
      mac: widget.hit['mac'] ?? '',
      token: _magToken!,
      cmd: item['cmd']?.toString() ?? '',
      type: item['type']?.toString() ?? 'itv',
      episode: item['episode']?.toString() ?? '',
    );
    if (url != null) {
      await _playUrl(url, item['name']?.toString() ?? t('pl_tab_live'), live: true);
      // Fetch EPG MAG en arrière-plan
      final chId = item['id']?.toString() ?? '';
      if (chId.isNotEmpty) {
        _scanner.getMagEpg(
          host: _magHost!,
          serv: _magServ ?? '',
          mac: widget.hit['mac'] ?? '',
          token: _magToken!,
          chId: chId,
        ).then((data) {
          if (mounted && data.isNotEmpty) {
            setState(() {
              _magEpgNow = data['now'] as Map<String, dynamic>?;
              _magEpgNext = data['next'] as Map<String, dynamic>?;
            });
          }
        });
      }
    } else {
      if (mounted) setState(() => _currentTitle = null);
    }
  }

  /// Fiche TMDB style Netflix pour un film MAG (VOD), avec boutons Lire/Enregistrer.
  Future<void> _showMagVodDetail(Map item) async {
    final name = item['name']?.toString() ?? t('pl_film');
    final poster = item['stream_icon']?.toString() ?? item['logo']?.toString();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => VodDetailScreen(
      title: name,
      language: widget.language,
      serverPoster: poster,
      onPlay: () { Navigator.pop(context); _playMagChannel(item); },
      resolveStreamUrl: () async {
        return await _scanner.createMagStreamUrl(
          host: _magHost ?? '', serv: _magServ ?? '',
          mac: widget.hit['mac'] ?? '', token: _magToken ?? '',
          cmd: item['cmd']?.toString() ?? '',
          type: item['type']?.toString() ?? 'vod',
        );
      },
    )));
  }

  Future<void> _showMagSeriesDetail(Map item) async {
    final seriesId = item['seriesId']?.toString() ?? '';
    if (seriesId.isEmpty) { await _playMagChannel(item); return; }
    setState(() => _loading = true);
    final r = await _scanner.getMagSeriesEpisodes(
      host: _magHost!,
      serv: _magServ!,
      mac: widget.hit['mac'] ?? '',
      token: _magToken!,
      seriesId: seriesId,
      catId: item['catId']?.toString() ?? '',
    );
    setState(() => _loading = false);
    if (!mounted) return;
    final episodes = (r['episodes'] as List? ?? []).cast<Map>();
    final name = item['name']?.toString() ?? t('pl_serie');
    final poster = item['cover']?.toString()
        ?? item['stream_icon']?.toString() ?? item['logo']?.toString();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => VodDetailScreen(
      title: name,
      language: widget.language,
      isSeries: true,
      serverPoster: poster,
      episodes: episodes,
      onPlay: () {
        if (episodes.isEmpty) return;
        Navigator.pop(context);
        _playMagChannel(episodes.first);
      },
      onPlayEpisode: (ep) { Navigator.pop(context); _playMagChannel(ep); },
    )));
  }

  // ── XTREAM ─────────────────────────────────────────────────────────────────
  Future<void> _loadXtreamCats(int tab) async {
    if (_xtream == null) return;
    setState(() => _loading = true);
    List<Map> cats = [];
    if (tab == 0) {
      cats = await _xtream!.getLiveCategories();
      if (!mounted) return;
      setState(() { _liveCats = cats; _loading = false; });
      if (cats.isNotEmpty) _loadXtreamItems(0, cats.first['category_id']?.toString());
    } else if (tab == 1) {
      if (_vodCats.isNotEmpty) { setState(() => _loading = false); return; }
      cats = await _xtream!.getVodCategories();
      if (!mounted) return;
      setState(() { _vodCats = cats; _loading = false; });
      if (cats.isNotEmpty) _loadXtreamItems(1, cats.first['category_id']?.toString());
    } else {
      if (_seriesCats.isNotEmpty) { setState(() => _loading = false); return; }
      cats = await _xtream!.getSeriesCategories();
      if (!mounted) return;
      setState(() { _seriesCats = cats; _loading = false; });
      // Si pas de catégories : charger toutes les séries sans filtre (serveur non-standard)
      _loadXtreamItems(2, cats.isNotEmpty ? cats.first['category_id']?.toString() : null);
    }
  }

  Future<void> _loadXtreamItems(int tab, String? catId) async {
    if (_xtream == null) return;
    setState(() => _loadingItems = true);
    if (tab == 0) {
      final items = await _xtream!.getLiveStreams(categoryId: catId);
      if (!mounted) return;
      setState(() { _liveItems = items; _liveCatSel = catId; _loadingItems = false; });
    } else if (tab == 1) {
      final items = await _xtream!.getVodStreams(categoryId: catId);
      if (!mounted) return;
      setState(() { _vodItems = items; _vodCatSel = catId; _loadingItems = false; });
    } else {
      final items = await _xtream!.getSeries(categoryId: catId);
      if (!mounted) return;
      setState(() { _seriesItems = items; _seriesCatSel = catId; _loadingItems = false; });
    }
  }

  /// Pour l'EPG : si MAG, on passe _liveItems tel quel. Si Xtream, on normalise
  /// chaque chaîne vers {id, name, logo} attendu par EpgGuideScreen.
  List<Map<String, String>> _xtreamChannelsForEpg() {
    if (_isMag) return _liveItems.cast<Map<String, String>>();
    return _liveItems.map((c) => <String, String>{
      'id': c['stream_id']?.toString() ?? '',
      'stream_id': c['stream_id']?.toString() ?? '',
      'name': c['name']?.toString() ?? '',
      'logo': c['stream_icon']?.toString() ?? '',
      'stream_icon': c['stream_icon']?.toString() ?? '',
    }).where((c) => c['id']!.isNotEmpty).toList();
  }

  /// Fetcher EPG Xtream : get_short_epg (base64) → format {now, next, all}.
  Future<Map<String, dynamic>> _xtreamFetchEpg(String chId, int count) async {
    if (_xtream == null) return {};
    final list = await _xtream!.getShortEpg(chId, limit: count);
    if (list.isEmpty) return {};
    final parsed = <Map<String, dynamic>>[];
    for (final p in list) {
      final title = _xtDecodeB64(p['title']?.toString() ?? '');
      final descr = _xtDecodeB64(p['description']?.toString() ?? '');
      // 'start' et 'end' sont au format "YYYY-MM-DD HH:MM:SS" (heure locale serveur)
      final ts = _parseEpgTs(p['start']?.toString() ?? p['start_timestamp']?.toString() ?? '');
      final te = _parseEpgTs(p['end']?.toString() ?? p['stop_timestamp']?.toString() ?? '');
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final progress = (ts > 0 && te > ts)
          ? ((now - ts) / (te - ts)).clamp(0.0, 1.0) : 0.0;
      String fmt(int t) {
        if (t == 0) return '';
        final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
        return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
      }
      parsed.add({
        'name': title, 'descr': descr,
        'timeFrom': fmt(ts), 'timeTo': fmt(te),
        'progress': progress.toDouble(),
        'startTs': ts, 'durationMin': te > ts ? (te - ts) ~/ 60 : 0,
      });
    }
    return {
      'now': parsed.isNotEmpty ? parsed[0] : null,
      'next': parsed.length > 1 ? parsed[1] : null,
      'all': parsed,
    };
  }

  String _xtDecodeB64(String s) {
    if (s.isEmpty) return s;
    try { return utf8.decode(base64.decode(s)); } catch (_) { return s; }
  }

  /// Replay Xtream : construit l'URL timeshift et lance la lecture VOD.
  void _xtreamReplay(Map<String, String> ch, Map<String, dynamic> program) {
    if (_xtream == null) return;
    final sid = ch['stream_id'] ?? ch['id'] ?? '';
    final ts = (program['startTs'] as int?) ?? 0;
    final dur = (program['durationMin'] as int?) ?? 60;
    if (sid.isEmpty || ts == 0 || dur <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pl_replay_unavailable')),
        backgroundColor: Colors.orangeAccent));
      return;
    }
    final start = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final url = _xtream!.timeshiftUrl(sid, start, dur);
    final title = '⏪ ${program['name'] ?? ch['name']}';
    _currentLogo = ch['logo'] ?? ch['stream_icon'] ?? '';
    _playUrl(url, title, live: false);
  }

  int _parseEpgTs(String raw) {
    if (raw.isEmpty) return 0;
    final asInt = int.tryParse(raw);
    if (asInt != null) return asInt;
    try {
      // "YYYY-MM-DD HH:MM:SS" → timestamp en UTC (approche serveur)
      final d = DateTime.parse(raw.replaceFirst(' ', 'T'));
      return d.millisecondsSinceEpoch ~/ 1000;
    } catch (_) { return 0; }
  }

  Future<void> _playXtreamLive(Map item) async {
    _currentLogo = item['stream_icon']?.toString() ?? item['logo']?.toString() ?? '';
    final id = item['stream_id'];
    final name = item['name']?.toString() ?? t('pl_tab_live');
    await _playUrl(_xtream!.liveUrl(id), name, live: true);
    final epg = await _xtream!.getShortEpg(id);
    if (mounted) setState(() => _epg = epg);
  }

  Future<void> _playXtreamVod(Map item) async {
    final id = item['stream_id'];
    final ext = item['container_extension']?.toString() ?? 'mp4';
    setState(() => _loadingItems = true);
    final info = await _xtream!.getVodInfo(id);
    if (!mounted) return;
    setState(() => _loadingItems = false);
    _showVodSheet(item, info, () => _playUrl(_xtream!.vodUrl(id, ext), item['name']?.toString() ?? t('pl_film'), live: false));
  }

  Future<void> _showXtreamSeries(Map item) async {
    final id = item['series_id'];
    setState(() => _loadingItems = true);
    final info = await _xtream!.getSeriesInfo(id);
    if (!mounted) return;
    setState(() => _loadingItems = false);
    _showSeriesSheet(item, info);
  }

  // ── PLAYER ─────────────────────────────────────────────────────────────────
  Future<void> _playUrl(String url, String title, {bool live = true}) async {
    _currentUrl = url;
    _bufferWatchdogTimer?.cancel();
    _bufferWatchdogTimer = null;
    setState(() { _currentTitle = title; _epg = []; _magEpgNow = null; _magEpgNext = null; _isLive = live; _reconnecting = false; _stallCount = 0; });
    final list = _currentLiveList;
    if (list.isNotEmpty) {
      final idx = list.indexWhere((c) => c['name']?.toString() == title);
      if (idx >= 0) _currentChannelIndex = idx;
    }
    // Options mpv appliquées AVANT open() pour qu'elles s'appliquent au flux
    await _applyMpvCacheOptions(live);
    await _player.open(Media(url));
    await _player.setRate(_playbackSpeed);
    _startWatchdog();
    // Reprise lecture : pour VOD/épisode uniquement, chercher une position sauvée
    _watchSaveTimer?.cancel();
    if (!live) {
      final saved = await WatchProgressService.getPosition(url);
      if (mounted && saved != null && saved > 10) {
        await Future.delayed(const Duration(milliseconds: 600));
        try { await _player.seek(Duration(seconds: saved)); } catch (_) {}
        final mm = (saved ~/ 60).toString().padLeft(2, '0');
        final ss = (saved % 60).toString().padLeft(2, '0');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('▶ Reprise à $mm:$ss'),
          backgroundColor: Colors.cyanAccent, duration: const Duration(seconds: 2)));
      }
      // Sauvegarde périodique (toutes les 10s) pendant la lecture
      _watchSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) => _saveWatchProgress());
    }
  }

  void _saveWatchProgress() {
    if (_isLive) return;
    final url = _currentUrl;
    final title = _currentTitle;
    if (url == null || url.isEmpty || title == null) return;
    final pos = _position.inSeconds;
    final dur = _duration.inSeconds;
    if (pos < 10) return;
    WatchProgressService.save(
      url: url, title: title,
      positionSec: pos, durationSec: dur,
      posterUrl: _currentLogo,
    );
  }

  // ── OPTIONS MPV CACHE (par type de flux) ───────────────────────────────────
  // La "barre 20s" = demuxer-seekable-cache actif → désactivé sur LIVE.
  // cache-pause=no : mpv ne gèle plus en attendant le buffer, le watchdog prend le relais.
  Future<void> _applyMpvCacheOptions(bool live) async {
    if (_player.platform is! NativePlayer) return;
    final np = _player.platform as NativePlayer;
    if (live) {
      await np.setProperty('demuxer-max-bytes',      '16777216');  // 16 MB forward
      await np.setProperty('demuxer-max-back-bytes', '1048576');   // 1 MB backward (élimine la barre 20s)
      await np.setProperty('cache-secs',             '20');        // 20s de cache forward
      await np.setProperty('cache-pause',            'no');        // NE JAMAIS GELER — watchdog reprend
      await np.setProperty('demuxer-seekable-cache', 'no');        // désactive la fenêtre seekable live
      await np.setProperty('network-timeout',        '10');        // 10s timeout réseau
    } else {
      await np.setProperty('demuxer-max-bytes',      '67108864');  // 64 MB forward (VOD)
      await np.setProperty('demuxer-max-back-bytes', '33554432');  // 32 MB backward (seek)
      await np.setProperty('cache-secs',             '60');        // 60s buffer VOD
      await np.setProperty('cache-pause',            'yes');       // OK de pauser si buffer vide VOD
      await np.setProperty('demuxer-seekable-cache', 'yes');       // seek dans le cache VOD
      await np.setProperty('network-timeout',        '15');        // 15s timeout VOD
    }
  }

  // ── WATCHDOG LECTURE (WAVIO-style) ────────────────────────────────────────
  // Toutes les 3s, vérifie si la position a avancé d'au moins 250ms (tolérance
  // hardware). Deux checks consécutifs sans avancement (~6s) → reconnexion.
  // Le buffer watchdog couvre en parallèle les blocages en état buffering (10-14s).
  void _startWatchdog() {
    _playbackWatchdogTimer?.cancel();
    _bufferWatchdogTimer?.cancel();
    _bufferWatchdogTimer = null;
    _stallCount = 0;
    _lastWatchdogPos = Duration.zero;
    _playbackWatchdogTimer = Timer.periodic(const Duration(seconds: 3), (_) => _checkStall());
  }

  void _checkStall() {
    if (!mounted || _reconnecting || _currentUrl == null) return;
    final playing = _player.state.playing;
    final buffering = _player.state.buffering;
    // Si buffering ou pas censé jouer : reset (le buffer watchdog gère le buffering)
    if (!playing || buffering) {
      _stallCount = 0;
      _lastWatchdogPos = _position;
      return;
    }
    // Tolérance 250ms : évite les faux positifs des décodeurs hardware qui avancent par paliers
    final advanced = (_position - _lastWatchdogPos).abs() > const Duration(milliseconds: 250);
    if (advanced) {
      _stallCount = 0;
      _lastWatchdogPos = _position;
    } else {
      _stallCount++;
      if (_stallCount >= 2) _reconnect(); // 2 checks × 3s = ~6s de gel → reconnexion
    }
  }

  Future<void> _reconnect() async {
    if (_currentUrl == null || _reconnecting) return;
    _playbackWatchdogTimer?.cancel();
    _bufferWatchdogTimer?.cancel();
    _bufferWatchdogTimer = null;
    if (mounted) setState(() => _reconnecting = true);
    // Pour VOD : sauvegarder la position pour reprendre après relance
    final resumePos = !_isLive ? _position : Duration.zero;
    try {
      await _player.open(Media(_currentUrl!));
      if (!_isLive && resumePos > const Duration(seconds: 2)) {
        await Future.delayed(const Duration(milliseconds: 800));
        await _player.seek(resumePos);
      }
    } catch (_) {}
    await Future.delayed(const Duration(seconds: 2));
    if (mounted) {
      setState(() { _reconnecting = false; _stallCount = 0; });
      _startWatchdog();
    }
  }

  // ── PLEIN ÉCRAN ────────────────────────────────────────────────────────────
  void _enterPip() {
    _pipChannel.invokeMethod('enter').catchError((_) {});
  }

  void _enterFullscreen() {
    setState(() { _fullscreen = true; _controlsVisible = true; });
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    _resetControlsTimer();
  }

  void _exitFullscreen() {
    setState(() { _fullscreen = false; _controlsVisible = true; });
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    _controlsTimer?.cancel();
  }

  void _resetControlsTimer() {
    _controlsTimer?.cancel();
    if (_fullscreen) {
      _controlsTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _controlsVisible = false);
      });
    }
  }

  void _toggleControls() {
    if (_locked) return;
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _resetControlsTimer();
  }

  // ── GESTES ─────────────────────────────────────────────────────────────────
  void _showGestureOverlay(String label) {
    _gestureTimer?.cancel();
    setState(() => _gestureLabel = label);
    _gestureTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _gestureLabel = null);
    });
  }

  void _onDragStart(DragStartDetails d, double playerWidth) {
    _dragIsVolume = d.localPosition.dx > playerWidth / 2;
  }

  void _onDragUpdate(DragUpdateDetails d) {
    final delta = -d.delta.dy / 150.0;
    if (_dragIsVolume) {
      _volume = (_volume + delta).clamp(0.0, 1.0);
      _player.setVolume(_volume * 100);
      _showGestureOverlay('🔊 ${_bars((_volume * 100).round())} ${(_volume * 100).round()}%');
    } else {
      _brightness = (_brightness + delta).clamp(0.1, 1.0);
      _showGestureOverlay('☀️ ${_bars((_brightness * 100).round())} ${(_brightness * 100).round()}%');
      setState(() {});
    }
  }

  String _bars(int pct) {
    final f = (pct / 10).round().clamp(0, 10);
    return '█' * f + '░' * (10 - f);
  }

  List<Map> get _currentLiveList =>
      _tab.index == 0 ? (_isMag ? _filteredLiveMag : _liveItems) : [];

  void _zapChannel(int direction) {
    final list = _currentLiveList;
    if (list.isEmpty || _tab.index != 0) return;
    if (_currentChannelIndex < 0 || _currentChannelIndex >= list.length) {
      _currentChannelIndex = list.indexWhere((c) => c['name']?.toString() == _currentTitle);
    }
    final next = (_currentChannelIndex + direction).clamp(0, list.length - 1);
    if (next == _currentChannelIndex) return;
    _currentChannelIndex = next;
    final item = list[next];
    _showZapVignette(item, next, list.length, direction);
    if (_isMag) _playMagChannel(item); else _playXtreamLive(item);
  }

  /// v6.9.78 — vignette flash « STB-style » affichée 2 s en haut-droite :
  /// logo + nom + « N° X/Y » + flèche de direction. Remplace l'ancien
  /// _showGestureOverlay texte-seul pour le zapping.
  void _showZapVignette(Map item, int index, int total, int direction) {
    _zapVignetteTimer?.cancel();
    setState(() {
      _zapVignette = {
        'name': item['name']?.toString() ?? '',
        'logo': (item['stream_icon']?.toString().isNotEmpty == true
                ? item['stream_icon'].toString()
                : item['logo']?.toString()) ?? '',
        'index': index + 1,
        'total': total,
        'dir': direction,
      };
    });
    _zapVignetteTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() => _zapVignette = null);
    });
  }

  void _zapToIndexFullscreen(int i) {
    final list = _currentLiveList;
    if (i < 0 || i >= list.length) return;
    _currentChannelIndex = i;
    final item = list[i];
    _isMag ? _playMagChannel(item) : _playXtreamLive(item);
  }

  String _decodeEpgTitle(String raw) {
    if (raw.isEmpty) return raw;
    try {
      final decoded = utf8.decode(base64.decode(raw));
      if (decoded.isNotEmpty && decoded.codeUnits.every((c) => c >= 32)) return decoded;
    } catch (_) {}
    return raw;
  }

  double _epgProgress() {
    if (_epg.isEmpty) return 0.0;
    final e = _epg.first;
    final start = e['start'] != null ? DateTime.tryParse(e['start'].toString())?.toLocal() : null;
    final end = e['stop'] != null ? DateTime.tryParse(e['stop'].toString())?.toLocal() : null;
    if (start == null || end == null || !end.isAfter(start)) return 0.0;
    final total = end.difference(start).inSeconds;
    final elapsed = DateTime.now().difference(start).inSeconds;
    return (elapsed / total).clamp(0.0, 1.0);
  }

  // ── SEEK (VOD) ─────────────────────────────────────────────────────────────
  void _seekRelative(int seconds) {
    if (_isLive) return;
    final target = _position + Duration(seconds: seconds);
    final clamped = target.isNegative ? Duration.zero
        : (_duration > Duration.zero && target > _duration ? _duration : target);
    _player.seek(clamped);
    _showGestureOverlay(seconds > 0 ? '+${seconds}s ▶▶' : '${seconds}s ◀◀');
  }

  // ── SHARE ─────────────────────────────────────────────────────────────────
  bool _isCurrentRecording() {
    final name = _currentTitle;
    if (name == null) return false;
    return RecordingService.isRecording(name);
  }

  Future<void> _toggleRecording() async {
    final name = _currentTitle;
    if (name == null) return;
    final activeId = RecordingService.activeIdFor(name);
    if (activeId != null) {
      await RecordingService.stop(activeId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('⏹ Enregistrement arrêté'), backgroundColor: Colors.redAccent));
      setState(() {});
      return;
    }
    // Démarrer un nouvel enregistrement sur l'URL courante
    final url = _currentUrl;
    if (url == null || url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pl_no_active_stream')), backgroundColor: Colors.orangeAccent));
      return;
    }
    final id = await RecordingService.start(streamUrl: url, channelName: name);
    if (!mounted) return;
    if (id != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('● Enregistrement démarré : $name'),
        backgroundColor: Colors.redAccent, duration: const Duration(seconds: 2)));
      setState(() {});
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pl_rec_start_fail')), backgroundColor: Colors.redAccent));
    }
  }

  Future<void> _saveToLibrary() async {
    try {
      final acc = SavedAccount.fromHit(Map<String, dynamic>.from(widget.hit));
      final added = await AccountLibraryService.add(acc);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(added ? '✓ Sauvegardé dans ma bibliothèque' : '⚠ Déjà présent dans la bibliothèque'),
        backgroundColor: added ? Colors.greenAccent[700] : Colors.orangeAccent[700],
        duration: const Duration(seconds: 2),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${t('pl_save_error')}$e'), backgroundColor: Colors.redAccent));
    }
  }

  void _shareCredentials() {
    final hit = widget.hit;
    String text;
    if (_isMag) {
      text = 'URL: ${hit['host']}\nMAC: ${hit['mac']}';
    } else {
      text = 'URL: ${hit['host']}\nUser: ${hit['user']}\nPass: ${hit['pass']}';
    }
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(t('pl_creds_copied')), duration: const Duration(seconds: 2)));
  }

  // ── v6.9.87 — Badge stats permanent (toggle) ───────────────────────────────
  void _toggleStatsOverlay() {
    setState(() => _showStatsOverlay = !_showStatsOverlay);
    SharedPreferences.getInstance().then((p) => p.setBool('show_stats_overlay', _showStatsOverlay));
    if (_showStatsOverlay) _startStatsRefresh(); else _stopStatsRefresh();
  }

  void _startStatsRefresh() {
    _statsRefreshTimer?.cancel();
    _statsRefreshTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted) setState(() {});
    });
  }

  void _stopStatsRefresh() {
    _statsRefreshTimer?.cancel();
    _statsRefreshTimer = null;
  }

  /// Récupère un petit résumé une-ligne : résolution · codec vidéo · FPS · codec audio.
  String _streamStatsOneLine() {
    try {
      final tracks = _player.state.tracks;
      final vp = _player.state.videoParams;
      final video = tracks.video.where((t) => t.id != 'no').toList();
      final audio = tracks.audio.where((t) => t.id != 'no').toList();
      final curAud = _player.state.track.audio;
      final parts = <String>[];
      final w = vp.dw ?? vp.w ?? (video.isNotEmpty ? video.first.w : null);
      final h = vp.dh ?? vp.h ?? (video.isNotEmpty ? video.first.h : null);
      if (w != null && h != null) parts.add('${w}×$h');
      if (video.isNotEmpty) {
        final c = video.first.codec ?? '';
        if (c.isNotEmpty) parts.add(c.toUpperCase());
        final f = video.first.fps;
        if (f != null && f > 0) parts.add('${f.toStringAsFixed(0)} fps');
      }
      if (audio.isNotEmpty) {
        final act = audio.firstWhere((t) => t.id == curAud.id, orElse: () => audio.first);
        final c = act.codec ?? '';
        if (c.isNotEmpty) parts.add(c.toUpperCase());
      }
      return parts.isEmpty ? '…' : parts.join(' · ');
    } catch (_) { return '…'; }
  }

  Widget _buildStatsBadge() {
    if (!_showStatsOverlay) return const SizedBox.shrink();
    return Positioned(
      top: 8, left: 8,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.white12, width: 0.5),
          ),
          child: Text(_streamStatsOneLine(),
              style: const TextStyle(color: Colors.white, fontSize: 11, fontFamily: 'monospace', letterSpacing: 0.5)),
        ),
      ),
    );
  }

  // ── v6.9.87 — Menu « Hits récents » (zapping inter-comptes) ────────────────
  Future<void> _showRecentHitsMenu() async {
    final prefs = await SharedPreferences.getInstance();
    final items = <Map<String, dynamic>>[];
    for (final key in prefs.getKeys()) {
      if (!key.startsWith('hits_')) continue;
      final lines = prefs.getStringList(key) ?? const [];
      for (final s in lines.reversed) {
        final parts = s.split('\x1F');
        if (parts.length < 9) continue;
        items.add({
          'type': parts[0], 'user': parts[1], 'pass': parts[2],
          'mac': parts[3], 'live': parts[4], 'vod': parts[5],
          'series': parts[6], 'exp': parts.length > 7 ? parts[7] : '',
          'host': parts.length > 8 ? parts[8] : '',
          'server': parts.length > 8 ? parts[8] : '',
        });
      }
    }
    if (items.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('pl_no_hit_saved')), duration: const Duration(seconds: 2)));
      return;
    }
    final last = items.take(20).toList();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context, backgroundColor: const Color(0xFF0C0C1A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(14))),
      builder: (_) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(children: [
            const Icon(Icons.history, color: Colors.cyanAccent, size: 18),
            const SizedBox(width: 8),
            Text(t('pl_recents_title'), style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold)),
          ])),
        const Divider(height: 1, color: Colors.white12),
        Flexible(child: ListView.builder(
          shrinkWrap: true,
          itemCount: last.length,
          itemBuilder: (_, i) {
            final h = last[i];
            final isMag = h['type'] == 'mag';
            final host = (h['host'] ?? '').toString();
            final shortHost = host.replaceFirst(RegExp(r'^https?://'), '').split('/').first;
            final sub = isMag
                ? 'MAG · ${(h['mac'] ?? '').toString().toUpperCase()}'
                : 'XTR · ${h['user']}';
            final counts = 'L:${h['live']} · V:${h['vod']} · S:${h['series']}';
            final current = host == (widget.hit['host'] ?? widget.hit['server']) &&
                            h['mac'] == widget.hit['mac'] &&
                            h['user'] == widget.hit['user'];
            return ListTile(
              dense: true,
              leading: Icon(isMag ? Icons.settings_input_antenna : Icons.cloud,
                color: current ? Colors.amberAccent : Colors.cyanAccent, size: 20),
              title: Text(shortHost,
                style: TextStyle(color: Colors.white, fontSize: 12,
                  fontWeight: current ? FontWeight.bold : FontWeight.normal),
                maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('$sub · $counts',
                style: const TextStyle(color: Colors.white54, fontSize: 10, fontFamily: 'monospace'),
                maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: current
                ? const Icon(Icons.radio_button_checked, color: Colors.amberAccent, size: 16)
                : const Icon(Icons.chevron_right, color: Colors.white38, size: 18),
              onTap: () {
                Navigator.pop(context);
                if (current) return;
                Navigator.pushReplacement(context, MaterialPageRoute(
                  builder: (_) => PlayerScreen(hit: h, language: widget.language),
                ));
              },
            );
          },
        )),
      ])),
    );
  }

  // ── STREAM INFO ────────────────────────────────────────────────────────────
  void _showStreamInfoSheet() {
    final tracks = _player.state.tracks;
    final vp     = _player.state.videoParams;    // résolution réelle après décodage
    final video  = tracks.video.where((t) => t.id != 'no').toList();
    final audio  = tracks.audio.where((t) => t.id != 'no').toList();
    final curAud = _player.state.track.audio;

    // Construction de la ligne vidéo
    String videoLine = '—';
    {
      final codec = video.isNotEmpty ? (video.first.codec ?? '') : '';
      final w = vp.dw ?? vp.w ?? (video.isNotEmpty ? video.first.w : null);
      final h = vp.dh ?? vp.h ?? (video.isNotEmpty ? video.first.h : null);
      final fps = video.isNotEmpty ? video.first.fps : null;
      final parts = <String>[];
      if (codec.isNotEmpty) parts.add(codec.toUpperCase());
      if (w != null && h != null) parts.add('${w}×$h');
      if (fps != null && fps > 0) parts.add('${fps.toStringAsFixed(0)} fps');
      if (parts.isNotEmpty) videoLine = parts.join('  ·  ');
    }

    // Construction de la ligne audio
    String audioLine = '—';
    {
      final active = audio.firstWhere((t) => t.id == curAud.id,
          orElse: () => audio.isNotEmpty ? audio.first : curAud);
      final codec = active.codec ?? '';
      final lang  = active.language ?? active.title ?? '';
      final parts = <String>[];
      if (codec.isNotEmpty) parts.add(codec.toUpperCase());
      if (lang.isNotEmpty && lang != 'auto' && lang != 'und') parts.add(lang);
      if (audio.length > 1) parts.add('(${audio.length} ${t('pl_pistes')})');
      if (parts.isNotEmpty) audioLine = parts.join('  ·  ');
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t('pl_stream_info_title'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 15)),
          const SizedBox(height: 14),
          _infoRow(t('pl_lbl_video'), videoLine),
          _infoRow(t('pl_lbl_audio'), audioLine),
          _infoRow(t('pl_lbl_title'), _currentTitle ?? '—'),
          _infoRow(t('lbl_type'), _isLive ? 'LIVE' : 'VOD'),
          if (!_isLive && _duration > Duration.zero)
            _infoRow(t('pl_lbl_duration'), fmtDuration(_duration)),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [
      SizedBox(width: 60, child: Text(label, style: const TextStyle(color: Colors.white38, fontSize: 12))),
      const SizedBox(width: 10),
      Expanded(child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 13))),
    ]),
  );

  // ── AUDIO TRACKS ──────────────────────────────────────────────────────────
  void _showAudioTracksSheet() {
    final tracks = _player.state.tracks.audio;
    if (tracks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('pl_no_audio'))));
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: EdgeInsets.all(14),
          child: Text(t('pl_audio_title'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 15)),
        ),
        ...tracks.map((t) => ListTile(
          dense: true,
          title: Text(t.title ?? t.language ?? '${this.t('pl_track')} ${t.id}',
              style: const TextStyle(color: Colors.white, fontSize: 13)),
          subtitle: t.codec != null ? Text(t.codec!, style: const TextStyle(color: Colors.white38, fontSize: 11)) : null,
          trailing: _player.state.track.audio.id == t.id
              ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary, size: 18) : null,
          onTap: () { _player.setAudioTrack(t); Navigator.pop(context); },
        )),
        const SizedBox(height: 8),
      ]),
    );
  }

  // ── SUBTITLE TRACKS ────────────────────────────────────────────────────────
  void _showSubtitleTracksSheet() {
    final tracks = _player.state.tracks.subtitle;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: EdgeInsets.all(14),
          child: Text(t('pl_subtitle_title'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 15)),
        ),
        ListTile(
          dense: true,
          title: Text(t('pl_subtitles_off'), style: const TextStyle(color: Colors.white, fontSize: 13)),
          trailing: _player.state.track.subtitle.id == 'no'
              ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary, size: 18) : null,
          onTap: () { _player.setSubtitleTrack(SubtitleTrack.no()); Navigator.pop(context); },
        ),
        ...tracks.map((t) => ListTile(
          dense: true,
          title: Text(t.title ?? t.language ?? '${this.t('pl_subtitle_num')} ${t.id}',
              style: const TextStyle(color: Colors.white, fontSize: 13)),
          trailing: _player.state.track.subtitle.id == t.id
              ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary, size: 18) : null,
          onTap: () { _player.setSubtitleTrack(t); Navigator.pop(context); },
        )),
        const SizedBox(height: 8),
      ]),
    );
  }

  // ── VITESSE ────────────────────────────────────────────────────────────────
  void _showSpeedSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1A2A),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: EdgeInsets.all(14),
          child: Text(t('pl_speed_title'), style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 15)),
        ),
        ..._speeds.map((s) => ListTile(
          dense: true,
          title: Text('×${s.toStringAsFixed(2).replaceAll('.00', '').replaceAll('0', s == 0.5 ? '0.5' : '0')}',
              style: const TextStyle(color: Colors.white, fontSize: 14)),
          trailing: _playbackSpeed == s
              ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary, size: 18) : null,
          onTap: () {
            setState(() => _playbackSpeed = s);
            _player.setRate(s);
            Navigator.pop(context);
          },
        )),
        const SizedBox(height: 8),
      ]),
    );
  }

  // ── SHEETS ─────────────────────────────────────────────────────────────────
  void _showVodSheet(Map item, Map? info, VoidCallback onPlay) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EnrichedVodSheet(
        item: item,
        serverInfo: info,
        language: widget.language,
        onPlay: () { Navigator.pop(context); onPlay(); },
      ),
    );
  }

  void _showSeriesSheet(Map item, Map? info) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EnrichedSeriesSheet(
        item: item,
        serverInfo: info,
        language: widget.language,
        onPlayEpisode: (epId, ext, epTitle) {
          Navigator.pop(context);
          _playUrl(_xtream!.seriesUrl(epId, ext), epTitle, live: false);
        },
      ),
    );
  }

  // ── HELPERS ────────────────────────────────────────────────────────────────
  List<Map> get _filteredLiveMag {
    if (_liveCatSel == null) return _liveItems;
    return _liveItems.where((c) => c['category'] == _liveCatSel).toList();
  }

  List<Map> get _filteredVodMag {
    var list = _vodCatSel == null ? _vodItems
        : _vodItems.where((c) => c['category'] == _vodCatSel).toList();
    if (_vodSearch.isNotEmpty) {
      final q = _vodSearch.toLowerCase();
      list = list.where((c) => (c['name']?.toString() ?? '').toLowerCase().contains(q)).toList();
    }
    return list;
  }

  List<Map> get _filteredSeriesMag {
    var list = _seriesCatSel == null ? _seriesItems
        : _seriesItems.where((c) => c['category'] == _seriesCatSel).toList();
    if (_seriesSearch.isNotEmpty) {
      final q = _seriesSearch.toLowerCase();
      list = list.where((c) => (c['name']?.toString() ?? '').toLowerCase().contains(q)).toList();
    }
    return list;
  }

  List<Map> get _filteredVodXtream {
    if (_vodSearch.isEmpty) return _vodItems;
    final q = _vodSearch.toLowerCase();
    return _vodItems.where((c) => (c['name']?.toString() ?? '').toLowerCase().contains(q)).toList();
  }

  List<Map> get _filteredSeriesXtream {
    if (_seriesSearch.isEmpty) return _seriesItems;
    final q = _seriesSearch.toLowerCase();
    return _seriesItems.where((c) => (c['name']?.toString() ?? '').toLowerCase().contains(q)).toList();
  }

  Future<Map<String, dynamic>> _fetchEpg(Map item) {
    final key = (item['id'] ?? item['stream_id'] ?? '').toString();
    if (key.isEmpty) return Future.value({});
    return _epgCache.putIfAbsent(key, () async {
      if (_isMag && _magHost != null) {
        return _scanner.getMagEpg(
          host: _magHost!,
          serv: _magServ ?? '',
          mac: widget.hit['mac'] ?? '',
          token: _magToken ?? '',
          chId: key,
        );
      } else if (_xtream != null) {
        final list = await _xtream!.getShortEpg(key, limit: 2);
        if (list.isEmpty) return {};
        final now = list[0];
        final next = list.length > 1 ? list[1] : null;
        // Xtream envoie start_timestamp/stop_timestamp (strings) OU start/stop (strings datetime ou int)
        int? _ts(Map e, String tsKey, String dtKey) {
          final ts = e[tsKey];
          if (ts != null) {
            final v = ts is int ? ts : int.tryParse(ts.toString());
            if (v != null && v > 0) return v;
          }
          final dt = e[dtKey]?.toString() ?? '';
          if (dt.isNotEmpty) {
            final parsed = DateTime.tryParse(dt)?.toLocal();
            if (parsed != null) return parsed.millisecondsSinceEpoch ~/ 1000;
          }
          return null;
        }
        String _fmt(int? ts) {
          if (ts == null) return '';
          final dt = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
          return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
        }
        final start = _ts(now, 'start_timestamp', 'start');
        final end   = _ts(now, 'stop_timestamp',  'end') ?? _ts(now, 'stop_timestamp', 'stop');
        final nowMap = {
          'name': _decodeEpgTitle(now['title']?.toString() ?? ''),
          'timeFrom': _fmt(start),
          'timeTo': _fmt(end),
          'progress': (start != null && end != null && end > start)
              ? ((DateTime.now().millisecondsSinceEpoch / 1000 - start) / (end - start)).clamp(0.0, 1.0)
              : 0.0,
        };
        final nextStart = next != null ? _ts(next, 'start_timestamp', 'start') : null;
        final nextMap = next != null ? {
          'name': _decodeEpgTitle(next['title']?.toString() ?? ''),
          'timeFrom': _fmt(nextStart),
        } : null;
        return {'now': nowMap, if (nextMap != null) 'next': nextMap};
      }
      return {};
    });
  }

  String _fmtTime(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    try {
      final dt = DateTime.parse(raw).toLocal();
      return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {}
    return raw.length > 7 ? raw.substring(raw.length - 8, raw.length - 3) : '';
  }

  String get _serverLabel {
    if (_isMag) return 'MAG — ${(widget.hit['mac'] ?? '').toString().toUpperCase()}';
    final host = widget.hit['host']?.toString() ?? '';
    try {
      final uri = Uri.parse(host);
      return uri.host.isNotEmpty ? uri.host : host;
    } catch (_) {
      return host;
    }
  }

  // ── BUILD ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    if (_inPip) {
      final epgTitle = _epg.isNotEmpty
          ? _decodeEpgTitle((_epg.first['title'] ?? '').toString())
          : null;
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          Video(controller: _ctrl, controls: null),
          Positioned(
            bottom: 0, left: 0, right: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              color: Colors.black.withValues(alpha: 0.65),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_currentTitle != null)
                    Text(_currentTitle!,
                        style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (epgTitle != null && epgTitle.isNotEmpty)
                    Text(epgTitle,
                        style: const TextStyle(color: Colors.white60, fontSize: 8),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ),
        ]),
      );
    }
    if (_fullscreen) return _buildFullscreenPlayer();
    return _withKeyboardShortcuts(_buildNormalScaffold());
  }

  Widget _withKeyboardShortcuts(Widget child) {
    // v6.9.78 — on active aussi les raccourcis sur Android (clavier BT / télécommande)
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final k = event.logicalKey;
        // ↑ / ↓ / Page Up / Page Down : zapper
        if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.pageUp) {
          _zapChannel(-1); return KeyEventResult.handled;
        }
        if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.pageDown) {
          _zapChannel(1); return KeyEventResult.handled;
        }
        // Espace : pause/lecture
        if (k == LogicalKeyboardKey.space) {
          _player.playOrPause(); return KeyEventResult.handled;
        }
        // F : plein écran
        if (k == LogicalKeyboardKey.keyF || k == LogicalKeyboardKey.f11) {
          _enterFullscreen(); return KeyEventResult.handled;
        }
        // M : mute
        if (k == LogicalKeyboardKey.keyM) {
          _volume = _volume > 0 ? 0 : 1.0;
          _player.setVolume(_volume * 100);
          setState(() {});
          return KeyEventResult.handled;
        }
        // I : toggle stats overlay (v6.9.87)
        if (k == LogicalKeyboardKey.keyI) {
          _toggleStatsOverlay();
          return KeyEventResult.handled;
        }
        // ← / → : seek -10s / +10s (VOD seulement)
        if (!_isLive && k == LogicalKeyboardKey.arrowLeft) {
          _seekRelative(-10); return KeyEventResult.handled;
        }
        if (!_isLive && k == LogicalKeyboardKey.arrowRight) {
          _seekRelative(10); return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }

  Widget _buildNormalScaffold() {
    return Scaffold(      appBar: AppBar(        title: Text(_serverLabel,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: Colors.white70),
            overflow: TextOverflow.ellipsis),
        actions: [
          if (_liveItems.isNotEmpty)
            IconButton(
              icon: Icon(Icons.calendar_today, color: Theme.of(context).colorScheme.primary, size: 20),
              tooltip: t('pl_guide'),
              onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => EpgGuideScreen(
                  channels: _xtreamChannelsForEpg(),
                  host: _magHost ?? '', serv: _magServ ?? '',
                  mac: widget.hit['mac'] ?? '', token: _magToken ?? '',
                  scanner: _isMag ? _scanner : null,
                  language: widget.language,
                  onPlay: (ch) => _isMag ? _playMagChannel(ch) : _playXtreamLive(ch),
                  fetchEpg: _isMag ? null : _xtreamFetchEpg,
                  onReplay: _isMag ? null : _xtreamReplay,
                ),
              )),
            ),
          if (Platform.isAndroid)
          IconButton(
            icon: Icon(Icons.picture_in_picture_alt, color: Theme.of(context).colorScheme.primary, size: 20),
            tooltip: t('pl_pip'),
            onPressed: _enterPip,
          ),
          IconButton(
            icon: const Icon(Icons.bookmark_add_outlined, color: Colors.amberAccent, size: 20),
            tooltip: t('save_to_library'),
            onPressed: _saveToLibrary,
          ),
          IconButton(
            icon: Icon(Icons.history, color: Colors.cyanAccent.withValues(alpha: 0.9), size: 20),
            tooltip: t('pl_recents_title'),
            onPressed: _showRecentHitsMenu,
          ),
          IconButton(
            icon: Icon(_showStatsOverlay ? Icons.insights : Icons.insights_outlined,
                color: _showStatsOverlay ? Colors.greenAccent : Colors.white54, size: 20),
            tooltip: _showStatsOverlay ? t('pl_stats_hide') : t('pl_stats_show'),
            onPressed: _toggleStatsOverlay,
          ),
          if (_isLive) IconButton(
            icon: Icon(_isCurrentRecording() ? Icons.stop_circle : Icons.fiber_manual_record,
                       color: _isCurrentRecording() ? Colors.redAccent : Colors.white54, size: 20),
            tooltip: _isCurrentRecording() ? t('pl_rec_stop') : t('pl_rec_start'),
            onPressed: _toggleRecording,
          ),
          IconButton(
            icon: const Icon(Icons.share, color: Colors.white54, size: 20),
            tooltip: t('pl_copy_creds'),
            onPressed: _shareCredentials,
          ),
        ],
        bottom: TabBar(
          controller: _tab,
          indicatorColor: Theme.of(context).colorScheme.primary,
          labelColor: Theme.of(context).colorScheme.primary,
          unselectedLabelColor: Colors.grey,
          tabs: [
            Tab(icon: const Icon(Icons.live_tv, size: 18), text: t('pl_tab_live')),
            Tab(icon: const Icon(Icons.movie, size: 18), text: t('pl_tab_films')),
            Tab(icon: const Icon(Icons.video_library, size: 18), text: t('pl_tab_series')),
            Tab(
              icon: Badge(
                isLabelVisible: _favorites.isNotEmpty,
                label: Text('${_favorites.length}', style: const TextStyle(fontSize: 9)),
                backgroundColor: Colors.amber,
                child: const Icon(Icons.star, size: 18),
              ),
              text: t('pl_tab_favs'),
            ),
          ],
        ),
      ),
      body: LayoutBuilder(builder: (ctx, box) {
        // Sur écran large (Windows desktop), split horizontal : player à gauche, liste à droite.
        // Évite que le player 16/9 mange tout l'espace vertical et masque la liste.
        final wideScreen = box.maxWidth >= 1100 && _currentTitle != null;
        final listView = _loading
            ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
            : TabBarView(
                controller: _tab,
                children: [
                  _buildLiveTab(),
                  _buildVodTab(),
                  _buildSeriesTab(),
                  _buildFavsTab(),
                ],
              );
        if (wideScreen) {
          // Player prend ~60% de la largeur, liste ~40%
          return Row(children: [
            Expanded(flex: 6, child: Container(
              color: Colors.black,
              child: Column(children: [
                _buildPlayerWidget(),
                const Spacer(),
              ]),
            )),
            const VerticalDivider(width: 1, color: Color(0xFF1a1a3a)),
            Expanded(flex: 4, child: listView),
          ]);
        }
        return Column(children: [
          if (_currentTitle != null) _buildPlayerWidget(),
          Expanded(child: listView),
        ]);
      }),
    );
  }

  // ── PLAYER WIDGET (mode normal) ────────────────────────────────────────────
  Widget _buildPlayerWidget() {
    return Container(
      color: Colors.black,
      child: Column(children: [
        LayoutBuilder(builder: (ctx, box) {
          final w = box.maxWidth;
          return GestureDetector(
            onTap: _toggleControls,
            onDoubleTapDown: (d) {
              if (_isLive) return;
              _seekRelative(d.localPosition.dx < w / 2 ? -10 : 10);
            },
            onDoubleTap: () {}, // absorber le double-tap
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v.abs() < 200) return;
              _zapChannel(v < 0 ? 1 : -1);
            },
            onVerticalDragStart: (d) => _onDragStart(d, w),
            onVerticalDragUpdate: _onDragUpdate,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(children: [
                ColorFiltered(
                  colorFilter: ColorFilter.matrix([
                    _brightness, 0, 0, 0, 0,
                    0, _brightness, 0, 0, 0,
                    0, 0, _brightness, 0, 0,
                    0, 0, 0, 1, 0,
                  ]),
                  child: Video(controller: _ctrl, controls: null),
                ),
                // Overlay geste
                if (_gestureLabel != null)
                  Center(child: _GestureOverlay(_gestureLabel!)),
                // v6.9.78 — Vignette flash zapping (haut-droite, 2 s)
                if (_zapVignette != null)
                  Positioned(
                    top: 10, right: 10,
                    child: _ZapVignette(data: _zapVignette!),
                  ),
                // v6.9.87 — Badge stats permanent (toggle)
                _buildStatsBadge(),
                // Overlay reconnexion watchdog
                if (_reconnecting)
                  Container(
                    color: Colors.black.withValues(alpha: 0.72),
                    child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      CircularProgressIndicator(color: Theme.of(context).colorScheme.primary, strokeWidth: 2),
                      const SizedBox(height: 10),
                      Text(t('pl_reconnecting'), style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                    ])),
                  ),
                // Overlay EPG en bas de la vidéo (mode normal)
                if (_isLive && (_epg.isNotEmpty || (_isMag && _magEpgNow != null)))
                  Positioned(
                    left: 0, right: 0, bottom: 0,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 0.0 : 1.0,
                      duration: const Duration(milliseconds: 300),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Color(0xCC000000), Colors.transparent],
                          ),
                        ),
                        child: _buildEpgOverlayLine(),
                      ),
                    ),
                  ),
                // Boutons coin bas : PiP Android uniquement + Plein écran
                if (Platform.isAndroid)
                Positioned(left: 8, bottom: 8,
                  child: _ZapButton(icon: Icons.picture_in_picture_alt, onTap: _enterPip)),
                Positioned(right: 8, bottom: 8,
                  child: _ZapButton(icon: Icons.fullscreen, onTap: _enterFullscreen)),
              ]),
            ),
          );
        }),
        // Barre de progression VOD
        if (!_isLive && _duration > Duration.zero)
          _buildSeekBar(),
        // Barre titre + contrôles Wavio
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 1),
              child: Text(_currentTitle ?? '',
                  style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 11, fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis),
            ),
            Row(children: [
              if (_isLive) ...[
                IconButton(icon: const Icon(Icons.skip_previous_rounded, size: 22),
                    color: Colors.white70, padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(), onPressed: () => _zapChannel(-1)),
              ],
              if (!_isLive) ...[
                IconButton(icon: const Icon(Icons.replay_10, size: 22),
                    color: Colors.white70, padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(), onPressed: () => _seekRelative(-10)),
              ],
              StreamBuilder<bool>(
                stream: _player.stream.playing,
                initialData: _player.state.playing,
                builder: (_, snap) => IconButton(
                  icon: Icon(snap.data == true ? Icons.pause_circle_filled : Icons.play_circle_filled,
                      size: 30, color: Theme.of(context).colorScheme.primary),
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(),
                  onPressed: () => snap.data == true ? _player.pause() : _player.play(),
                ),
              ),
              if (_isLive) ...[
                IconButton(icon: const Icon(Icons.skip_next_rounded, size: 22),
                    color: Colors.white70, padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(), onPressed: () => _zapChannel(1)),
              ],
              if (!_isLive) ...[
                IconButton(icon: const Icon(Icons.forward_10, size: 22),
                    color: Colors.white70, padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(), onPressed: () => _seekRelative(10)),
              ],
              const Spacer(),
              _ToolButton(icon: Icons.audiotrack, tooltip: t('pl_tooltip_audio'), onTap: _showAudioTracksSheet),
              _ToolButton(icon: Icons.subtitles_outlined, tooltip: t('pl_tooltip_subtitles'), onTap: _showSubtitleTracksSheet),
              if (!_isLive)
                _ToolButton(icon: Icons.speed, tooltip: t('pl_tooltip_speed'), onTap: _showSpeedSheet),
              _ToolButton(icon: Icons.info_outline, tooltip: t('pl_tooltip_stream_info'), onTap: _showStreamInfoSheet),
              _ToolButton(icon: Icons.picture_in_picture_alt, tooltip: t('pl_tooltip_pip'), onTap: _enterPip),
              _ToolButton(icon: Icons.fullscreen, tooltip: t('pl_tooltip_fullscreen'), onTap: _enterFullscreen),
            ]),
            if (_epg.isNotEmpty || (_isMag && _magEpgNow != null)) _buildEpgBar(),
          ]),
        ),
      ]),
    );
  }

  Widget _buildSeekBar() {
    final pos = _position.inSeconds.toDouble();
    final dur = _duration.inSeconds.toDouble();
    final pct = dur > 0 ? pos / dur : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        Text(fmtDuration(_position),
            style: const TextStyle(color: Colors.white54, fontSize: 10)),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: RoundSliderOverlayShape(overlayRadius: 12),
              activeTrackColor: Theme.of(context).colorScheme.primary,
              inactiveTrackColor: Colors.white12,
              thumbColor: Theme.of(context).colorScheme.primary,
            ),
            child: Slider(
              value: pct.clamp(0.0, 1.0),
              onChanged: (v) {
                final target = Duration(seconds: (v * dur).round());
                _player.seek(target);
              },
            ),
          ),
        ),
        Text(fmtDuration(_duration),
            style: const TextStyle(color: Colors.white54, fontSize: 10)),
      ]),
    );
  }

  Widget _buildEpgOverlayLine() {
    // v6.9.77 — mini-EPG permanent façon TiviMate :
    // ligne 1 : En cours (titre + plage horaire)
    // ligne 2 : barre de progression
    // ligne 3 : Suivant (heure + titre)
    String nowName = '';
    String timeRange = '';
    double progress = 0.0;
    String nextName = '';
    String nextTime = '';
    if (_isMag && _magEpgNow != null) {
      nowName = _magEpgNow!['name']?.toString() ?? '';
      final tf = _magEpgNow!['timeFrom']?.toString() ?? '';
      final tt = _magEpgNow!['timeTo']?.toString() ?? '';
      timeRange = tf.isNotEmpty ? '$tf – $tt' : '';
      progress = (_magEpgNow!['progress'] as double?) ?? 0.0;
      if (_magEpgNext != null) {
        nextName = _magEpgNext!['name']?.toString() ?? '';
        nextTime = _magEpgNext!['timeFrom']?.toString() ?? '';
      }
    } else if (_epg.isNotEmpty) {
      final e = _epg.first;
      nowName = _decodeEpgTitle((e['title'] ?? '').toString());
      final start = e['start'] != null ? DateTime.tryParse(e['start'].toString())?.toLocal() : null;
      final end = e['stop'] != null ? DateTime.tryParse(e['stop'].toString())?.toLocal() : null;
      if (start != null) timeRange = '${_fmtTime(e['start']?.toString())} – ${_fmtTime(e['stop']?.toString())}';
      if (start != null && end != null && end.isAfter(start)) {
        final total = end.difference(start).inSeconds;
        final elapsed = DateTime.now().difference(start).inSeconds;
        progress = (elapsed / total).clamp(0.0, 1.0);
      }
      if (_epg.length > 1) {
        final n = _epg[1];
        nextName = _decodeEpgTitle((n['title'] ?? '').toString());
        nextTime = _fmtTime(n['start']?.toString());
      }
    }
    if (nowName.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Icon(Icons.tv, color: Theme.of(context).colorScheme.primary, size: 12),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            timeRange.isNotEmpty ? '$timeRange  $nowName' : nowName,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
          ),
        ),
      ]),
      const SizedBox(height: 3),
      ClipRRect(
        borderRadius: BorderRadius.circular(1),
        child: LinearProgressIndicator(
          value: progress, minHeight: 2,
          backgroundColor: Colors.white24,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
      if (nextName.isNotEmpty) ...[
        const SizedBox(height: 3),
        Row(children: [
          Icon(Icons.skip_next, color: Colors.white54, size: 11),
          const SizedBox(width: 3),
          Expanded(
            child: Text(
              nextTime.isNotEmpty
                  ? '${t('pl_next')} $nextTime  $nextName'
                  : '${t('pl_next')} $nextName',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w400),
            ),
          ),
        ]),
      ],
    ]);
  }

  Widget _buildEpgBar() {
    // Affichage EPG MAG
    if (_isMag && _magEpgNow != null) {
      final nowName = _magEpgNow!['name']?.toString() ?? '';
      final timeFrom = _magEpgNow!['timeFrom']?.toString() ?? '';
      final timeTo = _magEpgNow!['timeTo']?.toString() ?? '';
      final progress = (_magEpgNow!['progress'] as double?) ?? 0.0;
      final nextName = _magEpgNext?['name']?.toString() ?? '';
      final nextTime = _magEpgNext?['timeFrom']?.toString() ?? '';
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          timeFrom.isNotEmpty ? '$timeFrom — $timeTo  $nowName' : nowName,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
          overflow: TextOverflow.ellipsis,
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: progress, minHeight: 2,
            backgroundColor: Colors.white12,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        if (nextName.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              nextTime.isNotEmpty ? '${t('pl_next')} $nextTime : $nextName' : '${t('pl_next')} : $nextName',
              style: const TextStyle(color: Colors.white30, fontSize: 10),
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ]);
    }
    // Affichage EPG Xtream
    final now = DateTime.now();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ..._epg.take(2).map((e) {
        final start = e['start'] != null ? DateTime.tryParse(e['start'].toString())?.toLocal() : null;
        final end = e['stop'] != null ? DateTime.tryParse(e['stop'].toString())?.toLocal() : null;
        final title = _decodeEpgTitle((e['title'] ?? '').toString());
        double? pct;
        if (start != null && end != null && end.isAfter(start)) {
          final total = end.difference(start).inSeconds;
          final elapsed = now.difference(start).inSeconds;
          pct = (elapsed / total).clamp(0.0, 1.0);
        }
        final timeStr = start != null ? '${_fmtTime(e['start']?.toString())} — ${_fmtTime(e['stop']?.toString())}' : '';
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$timeStr  $title',
                style: const TextStyle(color: Colors.white54, fontSize: 11),
                overflow: TextOverflow.ellipsis),
            if (pct != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: pct,
                  minHeight: 2,
                  backgroundColor: Colors.white12,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
          ]),
        );
      }),
    ]);
  }

  // ── PLEIN ÉCRAN ────────────────────────────────────────────────────────────
  Widget _buildFullscreenPlayer() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        ColorFiltered(
          colorFilter: ColorFilter.matrix([
            _brightness, 0, 0, 0, 0,
            0, _brightness, 0, 0, 0,
            0, 0, _brightness, 0, 0,
            0, 0, 0, 1, 0,
          ]),
          child: Video(controller: _ctrl, controls: null, fit: _videoFit),
        ),
        // v6.9.87 — badge stats aussi en plein écran
        _buildStatsBadge(),
        IptvControlsOverlay(
          player: _player,
          isLive: _isLive,
          title: _currentTitle ?? '',
          logoUrl: _currentLogo,
          epgNow: _epg.isNotEmpty ? _decodeEpgTitle((_epg.first['title'] ?? '').toString()) : null,
          epgNext: _epg.length > 1 ? _decodeEpgTitle((_epg[1]['title'] ?? '').toString()) : null,
          epgProgress: _epgProgress(),
          channels: _currentLiveList,
          currentIndex: _currentChannelIndex,
          isFavorite: _favorites.contains(_currentTitle ?? ''),
          sleepSecs: 0,
          videoFit: _videoFit,
          isLocked: _locked,
          onBack: _exitFullscreen,
          onZap: _zapToIndexFullscreen,
          onFavoriteToggle: () => _toggleFavorite(_currentTitle ?? ''),
          onZapFavorite: _favorites.isNotEmpty ? _zapFavorite : null,
          onCapture: _captureScreenshot,
          onShareStream: _shareStream,
          onSleepTimer: (_) {},
          onFitChange: (f) => setState(() => _videoFit = f),
          onLockToggle: () => setState(() => _locked = !_locked),
        ),
        if (_reconnecting)
          Container(
            color: Colors.black.withValues(alpha: 0.72),
            child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              CircularProgressIndicator(color: Theme.of(context).colorScheme.primary, strokeWidth: 2),
              const SizedBox(height: 12),
              Text(t('pl_reconnecting'), style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
            ])),
          ),
        // v6.9.78 — Vignette flash zapping aussi en plein écran
        if (_zapVignette != null)
          Positioned(
            top: 16, right: 16,
            child: _ZapVignette(data: _zapVignette!),
          ),
      ]),
    );
  }

  // ── LIVE TAB ───────────────────────────────────────────────────────────────
  Widget _buildLiveTab() {
    final cats = _liveCats;
    var rawItems = _isMag ? _filteredLiveMag : _liveItems;
    // v6.9.45 — Recherche Live
    if (_liveSearch.isNotEmpty) {
      final q = _liveSearch.toLowerCase();
      rawItems = rawItems.where((c) =>
          (c['name']?.toString() ?? '').toLowerCase().contains(q)).toList();
    }
    // v6.9.45 — Tri A-Z / Z-A (défaut = ordre serveur, inchangé)
    rawItems = _sortedBy(rawItems, _liveSort);
    // Favoris en tête si option activée
    final items = _favFirst && _favorites.isNotEmpty
        ? [...rawItems.where((c) => _favorites.contains(c['name']?.toString() ?? '')),
           ...rawItems.where((c) => !_favorites.contains(c['name']?.toString() ?? ''))]
        : rawItems;

    // v6.9.47 — Layout 2 colonnes « bouquet | chaînes » façon TiviMate
    // dès que l'écran est assez large (≥ 700 px). Le panneau bouquets à
    // gauche est une liste verticale, la liste chaînes prend tout le reste.
    // Sur mobile portrait, on garde l'ancien layout horizontal au-dessus.
    final toolsRow = Row(children: [
      // v6.9.52 — Bouton Guide TV (grille EPG style TiviMate)
      Tooltip(
        message: 'Guide TV',
        child: IconButton(
          icon: Icon(Icons.grid_view_rounded,
              color: Theme.of(context).colorScheme.primary, size: 20),
          onPressed: () => _openEpgGrid(items),
        ),
      ),
      _sortButton(_liveSort, (v) => setState(() => _liveSort = v)),
      if (_favorites.isNotEmpty)
        Tooltip(
          message: _favFirst ? t('pl_order_normal') : t('pl_favs_first'),
          child: IconButton(
            icon: Icon(Icons.star_half_rounded,
                color: _favFirst ? Colors.amber : Colors.white38, size: 20),
            onPressed: () => setState(() => _favFirst = !_favFirst),
          ),
        ),
    ]);

    final channelList = _loadingItems
        ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
        : _buildChannelListView(items);

    // v6.9.92 — rail des 20 premières chaînes en haut.
    final channelRail = _buildChannelRail(items);

    // v6.9.49 — Unifié via _wrapWithSideColumns.
    return _wrapWithSideColumns(
      cats: cats,
      selCat: _liveCatSel,
      onCatTap: (selKey) {
        if (_isMag) setState(() => _liveCatSel = selKey);
        else {
          setState(() => _liveCatSel = selKey);
          if (selKey != null) _loadXtreamItems(0, selKey);
        }
      },
      wideContent: Column(children: [
        channelRail,
        Row(children: [
          Expanded(child: _searchBar(t('pl_search_live'), _liveSearchCtrl,
              (v) => setState(() => _liveSearch = v))),
          toolsRow,
        ]),
        Expanded(child: channelList),
      ]),
      narrow: Column(children: [
        channelRail,
        Row(children: [
          Expanded(child: cats.isNotEmpty
            ? _catBar(cats, _liveCatSel, (id, name) {
                if (_isMag) setState(() => _liveCatSel = name);
                else { setState(() => _liveCatSel = id); _loadXtreamItems(0, id); }
              })
            : const SizedBox.shrink()),
          toolsRow,
        ]),
        _searchBar(t('pl_search_live'), _liveSearchCtrl,
            (v) => setState(() => _liveSearch = v)),
        Expanded(child: channelList),
      ]),
    );
  }

  // v6.9.93 — Démarre le mini-player de preview sur une chaîne (hover/focus).
  // Debouncé 300 ms : évite d'ouvrir le flux si l'utilisateur ne fait que
  // passer la souris en travers. Muette, appelée depuis les vignettes du rail.
  void _startHoverPreview(Map item) {
    final name = item['name']?.toString() ?? '';
    if (name.isEmpty || name == _hoverChannelName) return;
    _hoverDebounce?.cancel();
    _hoverDebounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      try {
        String? url;
        if (_isMag) {
          if (_magToken == null || _magHost == null || _magServ == null) return;
          url = await _scanner.createMagStreamUrl(
            host: _magHost!, serv: _magServ!,
            mac: widget.hit['mac'] ?? '', token: _magToken!,
            cmd: item['cmd']?.toString() ?? '',
            type: item['type']?.toString() ?? 'itv',
          );
        } else if (_xtream != null) {
          url = _xtream!.liveUrl(item['stream_id']);
        }
        if (url == null || !mounted) return;
        // Mute le grand lecteur pendant le hover pour éviter la cacophonie.
        try { await _player.setVolume(0); } catch (_) {}
        setState(() => _hoverChannelName = name);
        await _hoverPlayer?.open(Media(url));
      } catch (_) {}
    });
  }

  void _stopHoverPreview() {
    _hoverDebounce?.cancel();
    if (_hoverChannelName == null) return;
    setState(() => _hoverChannelName = null);
    _hoverPlayer?.stop();
    // Restaure le son du grand lecteur.
    try { _player.setVolume(100); } catch (_) {}
  }

  // v6.9.92 — Rail horizontal des 20 premières chaînes (vignettes carrées).
  // Clic = joue la chaîne dans le player preview (haut tablet / gauche Windows).
  Widget _buildChannelRail(List<Map> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    // v6.9.97 — tout le bouquet par défaut, avec toggle vers 20 populaires.
    final rail = _railShowAll ? items : items.take(20).toList();
    final ctrl = _railController('live_channels');
    final titleKey = _railShowAll ? 'pl_rail_bouquet' : 'pl_rail_channels';
    final titleIcon = _railShowAll ? '📺' : '⭐';
    return Container(
      height: 150,
      margin: const EdgeInsets.only(top: 6, bottom: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, right: 12, bottom: 4),
          child: Row(children: [
            Expanded(
              child: Text('$titleIcon  ${t(titleKey)}  (${rail.length})',
                  style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.8)),
            ),
            // Toggle 📺 tout / ⭐ populaires
            Material(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _railShowAll = !_railShowAll),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  child: Text(_railShowAll ? '⭐ ${t('pl_rail_popular_short')}' : '📺 ${t('pl_rail_all_short')}',
                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ]),
        ),
        Expanded(child: Stack(children: [
          Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) {
                final dy = e.scrollDelta.dy;
                final dx = e.scrollDelta.dx;
                final delta = dx.abs() > dy.abs() ? dx : dy;
                _railNudge(ctrl, delta * 2);
              }
            },
            child: ScrollConfiguration(
              behavior: const _DragScrollBehavior(),
              child: ListView.builder(
                controller: ctrl,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: rail.length,
                itemBuilder: (_, i) {
                  final item = rail[i];
                  final name = item['name']?.toString() ?? '';
                  final isPlaying = _currentTitle == name;
                  final logo = item['stream_icon']?.toString().isNotEmpty == true
                      ? item['stream_icon'].toString()
                      : item['logo']?.toString() ?? '';
                  final isHovering = _hoverChannelName == name;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: MouseRegion(
                      onEnter: (_) => _startHoverPreview(item),
                      onExit: (_) => _stopHoverPreview(),
                      child: GestureDetector(
                        onTap: () {
                          // Mobile/tablette : premier tap = preview, deuxième = lecture
                          if (_hoverChannelName == name) {
                            _stopHoverPreview();
                            _currentChannelIndex = items.indexOf(item);
                            _isMag ? _playMagChannel(item) : _playXtreamLive(item);
                          } else {
                            _startHoverPreview(item);
                          }
                        },
                        onDoubleTap: () {
                          _stopHoverPreview();
                          _currentChannelIndex = items.indexOf(item);
                          _isMag ? _playMagChannel(item) : _playXtreamLive(item);
                        },
                        child: SizedBox(
                            width: 100,
                            child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
                              Container(
                                width: 100, height: 100,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: isPlaying
                                      ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15)
                                      : const Color(0xFF14142A),
                                  border: Border.all(
                                    color: isPlaying
                                        ? Theme.of(context).colorScheme.primary
                                        : (isHovering ? Colors.cyanAccent : Colors.white12),
                                    width: (isPlaying || isHovering) ? 2 : 1,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: isHovering && _hoverCtrl != null
                                    ? Video(controller: _hoverCtrl!, controls: null, fit: BoxFit.cover)
                                    : Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: logo.isNotEmpty
                                            ? Image.network(logo, fit: BoxFit.contain,
                                                errorBuilder: (_, __, ___) => Icon(Icons.live_tv,
                                                    color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white38, size: 36))
                                            : Icon(Icons.live_tv,
                                                color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white38, size: 36),
                                      ),
                              ),
                              const SizedBox(height: 4),
                              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 10,
                                      color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white,
                                      fontWeight: isPlaying ? FontWeight.bold : FontWeight.normal)),
                            ]),
                          ),
                        ),
                      ),
                  );
                },
              ),
            ),
          ),
          Positioned(left: 0, top: 0, bottom: 0, child: Center(
            child: Material(color: Colors.black.withValues(alpha: 0.55), shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _railNudge(ctrl, -300),
                child: const Padding(padding: EdgeInsets.all(6),
                  child: Icon(Icons.chevron_left, color: Colors.white, size: 22)),
              ),
            ),
          )),
          Positioned(right: 0, top: 0, bottom: 0, child: Center(
            child: Material(color: Colors.black.withValues(alpha: 0.55), shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _railNudge(ctrl, 300),
                child: const Padding(padding: EdgeInsets.all(6),
                  child: Icon(Icons.chevron_right, color: Colors.white, size: 22)),
              ),
            ),
          )),
        ])),
      ]),
    );
  }

  /// v6.9.52 — Ouvre le Guide TV en grille (style TiviMate) pour la liste
  /// de chaînes courante. Le fetcher est un adaptateur qui normalise MAG et
  /// Xtream vers le même format {name, startTs, endTs, descr}.
  void _openEpgGrid(List<Map> channels) {
    Future<List<Map<String, dynamic>>> fetcher(Map c) async {
      final chId = (c['id'] ?? c['stream_id'] ?? '').toString();
      if (chId.isEmpty) return const [];
      if (_isMag && _magHost != null) {
        // getMagEpg renvoie {now, next, all} ; all = liste de programmes
        final res = await _scanner.getMagEpg(
          host: _magHost!,
          serv: _magServ ?? '',
          mac: widget.hit['mac'] ?? '',
          token: _magToken ?? '',
          chId: chId,
          count: 48,
        );
        final all = res['all'];
        if (all is! List) return const [];
        return all.map<Map<String, dynamic>>((p) {
          final m = p as Map;
          final s = (m['startTs'] as int?) ?? 0;
          final dur = (m['durationMin'] as int?) ?? 0;
          return {
            'name': m['name']?.toString() ?? '',
            'descr': m['descr']?.toString() ?? '',
            'startTs': s,
            'endTs': s + dur * 60,
          };
        }).toList();
      }
      if (_xtream != null) {
        final list = await _xtream!.getSimpleDataTable(chId);
        return list.map<Map<String, dynamic>>((e) {
          final m = Map<String, dynamic>.from(e);
          int? parseTs(dynamic v) {
            if (v == null) return null;
            if (v is int) return v;
            final n = int.tryParse(v.toString());
            if (n != null && n > 0) return n;
            final d = DateTime.tryParse(v.toString())?.toLocal();
            return d != null ? d.millisecondsSinceEpoch ~/ 1000 : null;
          }
          final s = parseTs(m['start_timestamp']) ?? parseTs(m['start']) ?? 0;
          final e2 = parseTs(m['stop_timestamp']) ?? parseTs(m['end']) ?? parseTs(m['stop']) ?? 0;
          return {
            'name': _decodeEpgTitle(m['title']?.toString() ?? ''),
            'descr': _decodeEpgTitle(m['description']?.toString() ?? ''),
            'startTs': s,
            'endTs': e2,
          };
        }).toList();
      }
      return const [];
    }

    Navigator.push(context, MaterialPageRoute(builder: (_) => EpgGridScreen(
      channels: channels,
      fetcher: fetcher,
      playingChannelName: _currentTitle,
      language: widget.language,
      onPlay: (c) {
        final i = channels.indexOf(c);
        if (i >= 0) _currentChannelIndex = i;
        _isMag ? _playMagChannel(c) : _playXtreamLive(c);
      },
    )));
  }

  /// v6.9.49 — Helper : wrap un onglet (VOD/Séries) en layout 3 colonnes
  /// SERVEURS | BOUQUETS | CONTENU quand l'écran est large. Si étroit,
  /// retourne juste le `narrow`. Les paramètres :
  ///  - `cats`        : liste des catégories de l'onglet
  ///  - `selCat`      : clé de la cat sélectionnée (null = Tout)
  ///  - `onCatTap`    : callback quand une cat est cliquée
  ///  - `wideContent` : widget affiché à droite en mode wide (sans la barre
  ///                     de cat, qui est désormais à gauche)
  ///  - `narrow`      : widget rendu en mode étroit (mobile portrait)
  Widget _wrapWithSideColumns({
    required List<Map> cats,
    required String? selCat,
    required void Function(String?) onCatTap,
    required Widget wideContent,
    required Widget narrow,
  }) {
    return LayoutBuilder(builder: (ctx, c) {
      final wide = c.maxWidth >= 700 && cats.isNotEmpty;
      final showServerColumn = wide && c.maxWidth >= 900 && _savedAccounts.length >= 2;
      if (!wide) return narrow;
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (showServerColumn) ...[
          SizedBox(width: 160, child: _buildServersPanel()),
          Container(width: 0.8, color: Colors.white12),
        ],
        SizedBox(width: 200, child: _buildBouquetsPanel(cats, selCat, onCatTap)),
        Container(width: 0.8, color: Colors.white12),
        Expanded(child: wideContent),
      ]);
    });
  }

  /// v6.9.80 — Nom court d'un serveur pour l'affichage (panneau SERVEURS).
  /// Enlève http(s)://, le chemin, et garde le port s'il est non standard.
  String _shortHost(String url) {
    if (url.isEmpty) return '—';
    var s = url.trim();
    s = s.replaceFirst(RegExp(r'^https?://'), '');
    s = s.replaceFirst(RegExp(r'/.*$'), '');
    s = s.replaceFirst(RegExp(r':(80|443)$'), '');
    return s.isEmpty ? url : s;
  }

  /// v6.9.48 — Panneau vertical des COMPTES de la bibliothèque (mode wide
  /// ≥ 900 px). Clic = switch de compte via pushReplacement (nouveau
  /// PlayerScreen qui recharge tout de zéro, pas de fuite).
  Widget _buildServersPanel() {
    final currentServer = widget.hit['server']?.toString() ?? '';
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      color: Colors.black.withValues(alpha: 0.2),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(children: [
            Icon(Icons.dns_outlined, size: 12, color: primary),
            const SizedBox(width: 6),
            Text(t('servers_col'), style: TextStyle(
                color: primary, fontSize: 10, letterSpacing: 1.2,
                fontWeight: FontWeight.bold, fontFamily: 'monospace')),
          ]),
        ),
        Expanded(child: ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 2),
          itemCount: _savedAccounts.length,
          itemBuilder: (_, i) {
            final a = _savedAccounts[i];
            final selected = a.server == currentServer;
            // Icône type : MAG=memory, Xtream=vpn_key, M3U=playlist
            final typeIcon = a.type == 'mag' ? Icons.memory
                : a.type == 'xtream' ? Icons.vpn_key
                : Icons.playlist_play;
            return InkWell(
              onTap: selected ? null : () => _switchAccount(a),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: selected ? primary.withValues(alpha: 0.12) : Colors.transparent,
                  border: Border(left: BorderSide(
                    color: selected ? primary : Colors.transparent, width: 3)),
                ),
                // v6.9.80 — libellé à deux lignes : nom du serveur en gros,
                // identifiant (MAC / user / M3U) en petit dessous. Avant on
                // ne voyait que la MAC, impossible de distinguer les serveurs.
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  Icon(typeIcon, size: 12, color: selected ? primary : Colors.white38),
                  const SizedBox(width: 6),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        a.label?.isNotEmpty == true ? a.label! : _shortHost(a.server),
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected ? Colors.white : Colors.white70,
                          fontSize: 11,
                          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        '${a.type.toUpperCase()} · ${a.mac ?? a.user ?? "—"}',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected ? Colors.white54 : Colors.white38,
                          fontSize: 9,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  )),
                ]),
              ),
            );
          },
        )),
      ]),
    );
  }

  /// v6.9.47 — Panneau vertical des bouquets (mode wide, façon TiviMate).
  /// v6.9.49 — Généralisé avec un callback `onTap(selKey)` pour être réutilisé
  /// dans Live / VOD / Séries. `selId` est la clé courante, `onTap` reçoit la
  /// nouvelle clé (null = « Tout »).
  Widget _buildBouquetsPanel(List<Map> cats, String? selId, void Function(String?) onTap) {
    final bgSel = Theme.of(context).colorScheme.primary.withValues(alpha: 0.12);
    final border = Theme.of(context).colorScheme.primary;
    final rows = <Widget>[
      _bouquetRow('Tout', null, selId == null, bgSel, border, onTap),
      ...cats.map((cat) {
        final id = cat['category_id']?.toString() ?? cat['id']?.toString();
        final name = cat['category_name']?.toString() ?? cat['name']?.toString() ?? '?';
        final key = _isMag ? name : (id ?? name);
        final selected = selId == key;
        return _bouquetRow(name, _isMag ? name : id, selected, bgSel, border, onTap);
      }),
    ];
    return ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: rows);
  }

  Widget _bouquetRow(String name, String? selKey, bool selected, Color bgSel, Color border, void Function(String?) onTap) {
    return InkWell(
      onTap: () => onTap(selKey),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? bgSel : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: selected ? border : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Row(children: [
          Icon(selected ? Icons.folder_open : Icons.folder_outlined,
              size: 14, color: selected ? border : Colors.white38),
          const SizedBox(width: 8),
          Expanded(child: Text(name,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ))),
        ]),
      ),
    );
  }

  /// Helper — extrait la ListView des chaînes pour la réutiliser entre les
  /// deux layouts (wide/narrow).
  Widget _buildChannelListView(List<Map> items) {
    return ListView.builder(
                itemCount: items.length,
                itemBuilder: (_, i) {
                  final item = items[i];
                  final name = item['name']?.toString() ?? '';
                  final isFav = _favorites.contains(name);
                  final isPlaying = _currentTitle == name;
                  final logo = item['stream_icon']?.toString().isNotEmpty == true
                      ? item['stream_icon'].toString()
                      : item['logo']?.toString() ?? '';
                  return InkWell(
                    onTap: () {
                      _currentChannelIndex = i;
                      _isMag ? _playMagChannel(item) : _playXtreamLive(item);
                    },
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      color: isPlaying ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.08) : Colors.transparent,
                      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                        SizedBox(
                          width: 36, height: 24,
                          child: logo.isNotEmpty
                              ? Image.network(logo, fit: BoxFit.contain,
                                  errorBuilder: (_, __, ___) => Icon(Icons.live_tv,
                                      color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white38, size: 18))
                              : Icon(Icons.live_tv,
                                  color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white38, size: 18),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FutureBuilder<Map<String, dynamic>>(
                            future: _fetchEpg(item),
                            builder: (_, snap) {
                              final now = snap.data?['now'] as Map<String, dynamic>?;
                              final nowName = _decodeEpgTitle(now?['name']?.toString() ?? '');
                              final timeFrom = now?['timeFrom']?.toString() ?? '';
                              final progress = (now?['progress'] as double?) ?? 0.0;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 13,
                                          color: isPlaying ? Theme.of(context).colorScheme.primary : Colors.white,
                                          fontWeight: isPlaying ? FontWeight.bold : FontWeight.normal)),
                                  if (snap.connectionState == ConnectionState.waiting)
                                    SizedBox(
                                      height: 2, width: 60,
                                      child: LinearProgressIndicator(
                                        color: Theme.of(context).colorScheme.primary, backgroundColor: Color(0xFF1E2E3E)),
                                    )
                                  else if (nowName.isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      timeFrom.isNotEmpty ? '$timeFrom  $nowName' : nowName,
                                      maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11, color: Colors.white38),
                                    ),
                                    const SizedBox(height: 2),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(1),
                                      child: LinearProgressIndicator(
                                        value: progress, minHeight: 2,
                                        backgroundColor: Color(0xFF1E2E3E),
                                        color: Theme.of(context).colorScheme.primary,
                                      ),
                                    ),
                                  ],
                                ],
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () => _toggleFavorite(name),
                          child: Icon(isFav ? Icons.star : Icons.star_border,
                              color: isFav ? Colors.amber : Colors.white24, size: 18),
                        ),
                      ]),
                    ),
                  );
                },
              );
  }

  // ── VOD TAB ────────────────────────────────────────────────────────────────
  Widget _buildVodTab() {
    // v6.9.45 — Tri appliqué sur le résultat filtré
    final items = _sortedBy(_isMag ? _filteredVodMag : _filteredVodXtream, _vodSort);
    // v6.9.49 — Contenu central (barre recherche + liste), partagé wide/narrow
    final searchRow = Row(children: [
      Expanded(child: _searchBar(t('pl_search_vod'), _vodSearchCtrl,
          (v) => setState(() => _vodSearch = v))),
      _sortButton(_vodSort, (v) => setState(() => _vodSort = v)),
    ]);
    // v6.9.84 — rail d'affiches en haut : grandes pochettes, tap = lance
    final posterRail = _buildPosterRail(
      items: items,
      icon: '📽️',
      label: 'Affiches du compte',
      isSeries: false,
      onTap: (item) => _isMag ? _showMagVodDetail(item) : _playXtreamVod(item),
    );
    final listWidget = _buildVodList(items);
    return _wrapWithSideColumns(
      cats: _vodCats,
      selCat: _vodCatSel,
      onCatTap: (selKey) {
        if (_isMag) setState(() => _vodCatSel = selKey);
        else {
          setState(() => _vodCatSel = selKey);
          if (selKey != null) _loadXtreamItems(1, selKey);
        }
      },
      wideContent: Column(children: [posterRail, searchRow, Expanded(child: listWidget)]),
      narrow: Column(children: [
        posterRail,
        searchRow,
        if (_vodCats.isNotEmpty)
          _catBar(_vodCats, _vodCatSel, (id, name) {
            if (_isMag) setState(() => _vodCatSel = name);
            else { setState(() => _vodCatSel = id); _loadXtreamItems(1, id); }
          }),
        Expanded(child: listWidget),
      ]),
    );
  }

  // ── v6.9.84 — Rail d'affiches horizontal ──────────────────────────────────
  // v6.9.85 — molette souris → scroll horizontal + drag souris + flèches ◀ ▶
  final Map<String, ScrollController> _railCtrls = {};

  ScrollController _railController(String key) =>
      _railCtrls.putIfAbsent(key, () => ScrollController());

  void _railNudge(ScrollController c, double delta) {
    if (!c.hasClients) return;
    final target = (c.offset + delta).clamp(c.position.minScrollExtent, c.position.maxScrollExtent);
    c.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  Widget _buildPosterRail({
    required List<Map> items,
    required String icon,
    required String label,
    required bool isSeries,
    required void Function(Map) onTap,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();
    final rail = items.take(24).toList();
    final ctrl = _railController('${label}_${isSeries ? "s" : "v"}');
    return Container(
      height: 240,
      margin: const EdgeInsets.only(top: 6, bottom: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 4),
          child: Text('$icon  $label',
              style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.8)),
        ),
        Expanded(child: Stack(children: [
          Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) {
                final dy = e.scrollDelta.dy;
                final dx = e.scrollDelta.dx;
                final delta = dx.abs() > dy.abs() ? dx : dy;
                _railNudge(ctrl, delta * 2);
              }
            },
            child: ScrollConfiguration(
              behavior: const _DragScrollBehavior(),
              child: ListView.builder(
                controller: ctrl,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                itemCount: rail.length,
                itemBuilder: (_, i) {
            final item = rail[i];
            final name = item['name']?.toString() ?? '';
            final rating = item['rating']?.toString() ?? '';
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => onTap(item),
                child: SizedBox(
                  width: 110,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    FutureBuilder<String?>(
                      future: _poster(name, isSeries: isSeries),
                      builder: (_, snap) {
                        final url = snap.data?.isNotEmpty == true
                            ? snap.data
                            : (item['cover']?.toString().isNotEmpty == true
                                ? item['cover'].toString()
                                : (item['stream_icon']?.toString().isNotEmpty == true
                                    ? item['stream_icon'].toString() : null));
                        final Widget placeholder = Container(
                          width: 110, height: 150,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1a1a3a),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Center(child: _posterIcon(isSeries)),
                        );
                        if (url == null) return placeholder;
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.network(url, width: 110, height: 150, fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => placeholder),
                        );
                      },
                    ),
                    const SizedBox(height: 4),
                    Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: Colors.white)),
                    if (rating.isNotEmpty && rating != '0')
                      Text('⭐ $rating', style: const TextStyle(fontSize: 10, color: Colors.amber)),
                  ]),
                ),
              ),
            );
                },
              ),
            ),
          ),
          Positioned(left: 0, top: 0, bottom: 0, child: Center(
            child: Material(color: Colors.black.withValues(alpha: 0.55), shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _railNudge(ctrl, -300),
                child: const Padding(padding: EdgeInsets.all(6),
                  child: Icon(Icons.chevron_left, color: Colors.white, size: 22)),
              ),
            ),
          )),
          Positioned(right: 0, top: 0, bottom: 0, child: Center(
            child: Material(color: Colors.black.withValues(alpha: 0.55), shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _railNudge(ctrl, 300),
                child: const Padding(padding: EdgeInsets.all(6),
                  child: Icon(Icons.chevron_right, color: Colors.white, size: 22)),
              ),
            ),
          )),
        ])),
      ]),
    );
  }

  /// v6.9.49 — Sortie de la ListView VOD en helper, partagé wide/narrow.
  Widget _buildVodList(List<Map> items) {
    return _loadingItems
            ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
            : items.isEmpty
                ? Center(child: Text(_loading ? '' : 'Sélectionne une catégorie',
                    style: const TextStyle(color: Colors.grey)))
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final item = items[i];
                      final name = item['name']?.toString() ?? '';
                      final rating = item['rating']?.toString() ?? '';

                      return InkWell(
                        onTap: () => _isMag ? _showMagVodDetail(item) : _playXtreamVod(item),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          child: Row(children: [
                            FutureBuilder<String?>(
                              future: _poster(name),
                              builder: (_, snap) {
                                // Priorité : TMDB → stream_icon serveur → placeholder
                                final url = snap.data?.isNotEmpty == true
                                    ? snap.data
                                    : (item['stream_icon']?.toString().isNotEmpty == true
                                        ? item['stream_icon'].toString() : null);
                                if (url != null) {
                                  return ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Image.network(url, width: 36, height: 54,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => _posterIcon(false)),
                                  );
                                }
                                return _posterIcon(false);
                              },
                            ),
                            const SizedBox(width: 10),
                            Expanded(child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13, color: Colors.white)),
                                if (rating.isNotEmpty && rating != '0')
                                  Text('⭐ $rating', style: const TextStyle(fontSize: 11, color: Colors.amber)),
                              ],
                            )),
                            const Icon(Icons.play_arrow, color: Colors.white24, size: 18),
                          ]),
                        ),
                      );
                    },
                  );
  }

  // ── SERIES TAB ─────────────────────────────────────────────────────────────
  Widget _buildSeriesTab() {
    // v6.9.45 — Tri appliqué sur le résultat filtré
    final items = _sortedBy(_isMag ? _filteredSeriesMag : _filteredSeriesXtream, _seriesSort);
    // v6.9.49 — Idem VOD : 3 colonnes en wide, barre cat historique en narrow
    final searchRow = Row(children: [
      Expanded(child: _searchBar(t('pl_search_series'), _seriesSearchCtrl,
          (v) => setState(() => _seriesSearch = v))),
      _sortButton(_seriesSort, (v) => setState(() => _seriesSort = v)),
    ]);
    // v6.9.84 — rail d'affiches en haut
    final posterRail = _buildPosterRail(
      items: items,
      icon: '📺',
      label: 'Séries du compte',
      isSeries: true,
      onTap: (item) => _isMag ? _showMagSeriesDetail(item) : _showXtreamSeries(item),
    );
    final listWidget = _buildSeriesList(items);
    return _wrapWithSideColumns(
      cats: _seriesCats,
      selCat: _seriesCatSel,
      onCatTap: (selKey) {
        if (_isMag) setState(() => _seriesCatSel = selKey);
        else {
          setState(() => _seriesCatSel = selKey);
          if (selKey != null) _loadXtreamItems(2, selKey);
        }
      },
      wideContent: Column(children: [posterRail, searchRow, Expanded(child: listWidget)]),
      narrow: Column(children: [
        posterRail,
        searchRow,
        if (_seriesCats.isNotEmpty)
          _catBar(_seriesCats, _seriesCatSel, (id, name) {
            if (_isMag) setState(() => _seriesCatSel = name);
            else { setState(() => _seriesCatSel = id); _loadXtreamItems(2, id); }
          }),
        Expanded(child: listWidget),
      ]),
    );
  }

  /// v6.9.49 — ListView Séries en helper.
  Widget _buildSeriesList(List<Map> items) {
    return _loadingItems
            ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
            : items.isEmpty
                ? Center(child: Text(_loading ? '' : (_seriesCatSel != null ? 'Aucune série dans cette catégorie' : 'Sélectionne une catégorie'),
                    style: const TextStyle(color: Colors.grey)))
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final item = items[i];
                      final name = item['name']?.toString() ?? '';
                      return InkWell(
                        onTap: () => _isMag ? _showMagSeriesDetail(item) : _showXtreamSeries(item),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          child: Row(children: [
                            FutureBuilder<String?>(
                              future: _poster(name, isSeries: true),
                              builder: (_, snap) {
                                // Priorité : TMDB → cover serveur → stream_icon → placeholder
                                final url = snap.data?.isNotEmpty == true
                                    ? snap.data
                                    : (item['cover']?.toString().isNotEmpty == true
                                        ? item['cover'].toString()
                                        : (item['stream_icon']?.toString().isNotEmpty == true
                                            ? item['stream_icon'].toString() : null));
                                if (url != null) {
                                  return ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Image.network(url, width: 36, height: 54,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => _posterIcon(true)),
                                  );
                                }
                                return _posterIcon(true);
                              },
                            ),
                            const SizedBox(width: 10),
                            Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, color: Colors.white))),
                            const Icon(Icons.chevron_right, color: Colors.white24, size: 18),
                          ]),
                        ),
                      );
                    },
                  );
  }

  // ── FAVORIS TAB ───────────────────────────────────────────────────────────
  Widget _buildFavsTab() {
    final allLive = _isMag ? _filteredLiveMag : _liveItems;
    final favItems = allLive.where((ch) => _favorites.contains(ch['name']?.toString() ?? '')).toList();

    if (favItems.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.star_border, color: Colors.amber.withValues(alpha: 0.4), size: 56),
          const SizedBox(height: 12),
          Text(t('pl_no_favorites'), style: const TextStyle(color: Colors.white54, fontSize: 15)),
          const SizedBox(height: 6),
          Text(t('pl_no_favorites_hint'),
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white38, fontSize: 12)),
        ]),
      );
    }

    return ListView.builder(
      itemCount: favItems.length,
      itemBuilder: (_, i) {
        final item = favItems[i];
        final name = item['name']?.toString() ?? '';
        final logo = item['stream_icon']?.toString().isNotEmpty == true
            ? item['stream_icon'].toString()
            : item['logo']?.toString() ?? '';
        final isPlaying = _currentTitle == name;
        return InkWell(
          onTap: () {
            final realIdx = allLive.indexWhere((ch) => ch['name'] == name);
            _currentChannelIndex = realIdx;
            _isMag ? _playMagChannel(item) : _playXtreamLive(item);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            color: isPlaying ? Colors.amber.withValues(alpha: 0.08) : Colors.transparent,
            child: Row(children: [
              // Logo
              SizedBox(width: 36, height: 24,
                child: logo.isNotEmpty
                    ? Image.network(logo, fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Icon(Icons.live_tv,
                            color: isPlaying ? Colors.amber : Colors.white38, size: 18))
                    : Icon(Icons.live_tv,
                        color: isPlaying ? Colors.amber : Colors.white38, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FutureBuilder<Map<String, dynamic>>(
                  future: _fetchEpg(item),
                  builder: (_, snap) {
                    final now = snap.data?['now'] as Map<String, dynamic>?;
                    final nowName = _decodeEpgTitle(now?['name']?.toString() ?? '');
                    final progress = (now?['progress'] as double?) ?? 0.0;
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13,
                              color: isPlaying ? Colors.amber : Colors.white,
                              fontWeight: isPlaying ? FontWeight.bold : FontWeight.normal)),
                      if (nowName.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(nowName, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11, color: Colors.white38)),
                        const SizedBox(height: 2),
                        ClipRRect(borderRadius: BorderRadius.circular(1),
                          child: LinearProgressIndicator(value: progress, minHeight: 2,
                              backgroundColor: const Color(0xFF1E2E3E),
                              color: Colors.amber)),
                      ],
                    ]);
                  },
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () => _toggleFavorite(name),
                child: const Icon(Icons.star, color: Colors.amber, size: 18),
              ),
            ]),
          ),
        );
      },
    );
  }

  // ── POSTER PLACEHOLDER ────────────────────────────────────────────────────
  Widget _posterIcon(bool isSeries) => Container(
    width: 36, height: 54,
    decoration: BoxDecoration(
      color: const Color(0xFF1E2E3E),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Icon(isSeries ? Icons.video_library : Icons.movie,
        color: Colors.white24, size: 18),
  );

  // ── TRI (v6.9.45) ─────────────────────────────────────────────────────────
  /// Trie une liste de channels/items selon le mode ('default', 'az', 'za').
  /// 'default' = ordre reçu du serveur (inchangé).
  List<Map> _sortedBy(List<Map> src, String mode) {
    if (mode == 'default' || src.isEmpty) return src;
    final list = List<Map>.from(src);
    list.sort((a, b) {
      final na = (a['name']?.toString() ?? '').toLowerCase();
      final nb = (b['name']?.toString() ?? '').toLowerCase();
      return mode == 'az' ? na.compareTo(nb) : nb.compareTo(na);
    });
    return list;
  }

  /// Petit bouton tri (icône) avec popup 3 choix ; couleur jaune quand actif.
  Widget _sortButton(String currentMode, ValueChanged<String> onChanged) {
    final active = currentMode != 'default';
    return PopupMenuButton<String>(
      initialValue: currentMode,
      tooltip: t('sort_tooltip'),
      color: const Color(0xFF151515),
      icon: Icon(
        currentMode == 'za' ? Icons.sort_by_alpha : Icons.sort,
        color: active ? Colors.amber : Colors.white38,
        size: 20,
      ),
      onSelected: onChanged,
      itemBuilder: (_) => [
        PopupMenuItem(value: 'default',
            child: Text(t('pl_sort_server'), style: const TextStyle(color: Colors.white, fontSize: 12))),
        PopupMenuItem(value: 'az',
            child: Text(t('pl_sort_az'), style: const TextStyle(color: Colors.white, fontSize: 12))),
        PopupMenuItem(value: 'za',
            child: Text(t('pl_sort_za'), style: const TextStyle(color: Colors.white, fontSize: 12))),
      ],
    );
  }

  // ── CATEGORY BAR ──────────────────────────────────────────────────────────
  Widget _searchBar(String hint, TextEditingController ctrl, ValueChanged<String> onChanged) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      child: SizedBox(height: 36, child: TextField(
        style: const TextStyle(color: Colors.white, fontSize: 13),
        controller: ctrl,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search, color: Colors.white38, size: 16),
          suffixIcon: ctrl.text.isEmpty ? null : IconButton(
            icon: const Icon(Icons.clear, color: Colors.white38, size: 16),
            onPressed: () { ctrl.clear(); onChanged(''); },
          ),
          hintText: hint,
          hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
          filled: true, fillColor: const Color(0xFF151515),
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide.none),
          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        ),
        onChanged: onChanged,
      )),
    );
  }

  Widget _catBar(List<Map> cats, String? sel,
      void Function(String? id, String name) onTap) {
    return Container(
      height: 38,
      color: const Color(0xFF111111),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        itemCount: cats.length,
        itemBuilder: (_, i) {
          final c = cats[i];
          final id = c['category_id']?.toString();
          final name = c['category_name']?.toString() ?? '';
          final selected = id == sel || name == sel;
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: InkWell(
              onTap: () => onTap(id, name),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: selected ? Theme.of(context).colorScheme.primary : Color(0xFF1E2E3E),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(name, style: TextStyle(
                  fontSize: 11,
                  color: selected ? Colors.black : Colors.white70,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                )),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ── Widgets helpers ────────────────────────────────────────────────────────────

class _GestureOverlay extends StatelessWidget {
  final String label;
  const _GestureOverlay(this.label);
  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(label, style: const TextStyle(
        color: Colors.white, fontSize: 13,
        fontFamily: 'monospace', fontWeight: FontWeight.bold,
      )),
    ),
  );
}

/// v6.9.78 — Vignette flash de zapping style STB : logo + nom + N°/total + ◀◀/▶▶
class _ZapVignette extends StatelessWidget {
  final Map<String, dynamic> data;
  const _ZapVignette({required this.data});
  @override
  Widget build(BuildContext context) {
    final name = data['name']?.toString() ?? '';
    final logo = data['logo']?.toString() ?? '';
    final idx = data['index'] as int? ?? 0;
    final total = data['total'] as int? ?? 0;
    final dir = data['dir'] as int? ?? 0;
    final arrow = dir > 0 ? '▶▶' : '◀◀';
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 180),
      builder: (_, v, child) => Opacity(opacity: v, child: Transform.translate(
        offset: Offset((1 - v) * 20, 0), child: child,
      )),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        constraints: const BoxConstraints(maxWidth: 240),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(5),
            ),
            alignment: Alignment.center,
            child: logo.isNotEmpty
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.network(logo, width: 34, height: 34, fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(Icons.tv, color: Colors.white54, size: 20)),
                  )
                : const Icon(Icons.tv, color: Colors.white54, size: 20),
          ),
          const SizedBox(width: 10),
          Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Text(arrow, style: const TextStyle(color: Colors.white54, fontSize: 10, fontFamily: 'monospace')),
              const SizedBox(width: 6),
              Text('$idx / $total', style: const TextStyle(color: Colors.white54, fontSize: 10, fontFamily: 'monospace')),
            ]),
            const SizedBox(height: 2),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(name,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _ZapButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _ZapButton({required this.icon, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 36, height: 36,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, color: Colors.white70, size: 22),
    ),
  );
}

class _ToolButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  const _ToolButton({required this.icon, required this.tooltip, required this.onTap});
  @override
  Widget build(BuildContext context) => IconButton(
    icon: Icon(icon, size: 18),
    color: Colors.white54,
    tooltip: tooltip,
    padding: const EdgeInsets.all(6),
    constraints: const BoxConstraints(),
    onPressed: onTap,
  );
}

// ── Fiche enrichie VOD ─────────────────────────────────────────────────────────

class _EnrichedVodSheet extends StatefulWidget {
  final Map item;
  final Map? serverInfo;
  final VoidCallback onPlay;
  final String language;
  const _EnrichedVodSheet({required this.item, this.serverInfo, required this.onPlay, required this.language});
  @override
  State<_EnrichedVodSheet> createState() => _EnrichedVodSheetState();
}

class _EnrichedVodSheetState extends State<_EnrichedVodSheet> {
  String t(String key) => Translations.t(widget.language, key);

  TmdbFullDetails? _tmdb;
  bool _tmdbLoading = true;

  @override
  void initState() {
    super.initState();
    TmdbService.getFullDetails(widget.item['name']?.toString() ?? '', isSeries: false)
        .then((d) { if (mounted) setState(() { _tmdb = d; _tmdbLoading = false; }); });
  }

  @override
  Widget build(BuildContext context) {
    final detail = (widget.serverInfo?['info'] as Map?) ?? {};
    final title = widget.item['name']?.toString() ?? '';
    final overview = (_tmdb?.overview.isNotEmpty == true)
        ? _tmdb!.overview
        : (detail['plot'] ?? '').toString();
    final yearRaw = _tmdb?.year.isNotEmpty == true
        ? _tmdb!.year
        : (detail['releasedate'] ?? detail['release_date'] ?? '').toString();
    final year = yearRaw.length >= 4 ? yearRaw.substring(0, 4) : '';
    final rating = _tmdb?.rating ?? (double.tryParse(detail['rating']?.toString() ?? '') ?? 0.0);
    final genres = (_tmdb?.genres.isNotEmpty == true)
        ? _tmdb!.genres
        : (detail['genre']?.toString().isNotEmpty == true ? [detail['genre'].toString()] : <String>[]);
    final director = _tmdb?.director ??
        (detail['director']?.toString().isNotEmpty == true ? detail['director'].toString() : null);
    final cast = _tmdb?.cast ?? const <TmdbCast>[];
    final posterUrl = (() {
      final p = _tmdb?.posterLargeUrl ?? '';
      if (p.isNotEmpty) return p;
      final si = widget.item['stream_icon']?.toString() ?? '';
      if (si.isNotEmpty) return si;
      return null;
    })();
    final backdropUrl = _tmdb?.backdropUrl;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      maxChildSize: 0.95,
      builder: (_, ctrl) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF0D1A2A),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: ListView(
          controller: ctrl,
          children: [
            Center(child: Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Container(width: 40, height: 4,
                  decoration: BoxDecoration(color: Colors.grey.shade700, borderRadius: BorderRadius.circular(2))),
            )),
            if (backdropUrl != null || (posterUrl != null && posterUrl.isNotEmpty))
              SizedBox(
                height: 170,
                child: Stack(children: [
                  Positioned.fill(child: Image.network(
                    backdropUrl ?? posterUrl!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(color: const Color(0xFF0A1520)),
                  )),
                  Positioned.fill(child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xFF0D1A2A)],
                      ),
                    ),
                  )),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (posterUrl != null && posterUrl.isNotEmpty)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(posterUrl, width: 76, height: 112, fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const _SheetPlaceholder(isSeries: false)),
                    )
                  else
                    const _SheetPlaceholder(isSeries: false),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white),
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    Wrap(spacing: 10, runSpacing: 2, children: [
                      if (year.isNotEmpty)
                        Text(year, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                      if (rating > 0)
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.star_rounded, color: Colors.amber, size: 13),
                          const SizedBox(width: 2),
                          Text(rating.toStringAsFixed(1),
                              style: const TextStyle(color: Colors.amber, fontSize: 12)),
                        ]),
                      if (_tmdb?.runtime != null && _tmdb!.runtime! > 0)
                        Text('${_tmdb!.runtime}min',
                            style: const TextStyle(color: Colors.grey, fontSize: 12)),
                    ]),
                    if (genres.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(spacing: 5, runSpacing: 4, children: genres.take(3).map((g) =>
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.45)),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(g, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 9)),
                        )
                      ).toList()),
                    ],
                  ])),
                ]),
                if (overview.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(t('synopsis'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
                  const SizedBox(height: 6),
                  Text(overview, style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.5)),
                ],
                if (director != null) ...[
                  const SizedBox(height: 10),
                  Row(children: [
                    const Icon(Icons.movie_creation_outlined, color: Colors.white38, size: 14),
                    const SizedBox(width: 6),
                    Expanded(child: Text('${t('pl_director_lbl')} $director',
                        style: const TextStyle(color: Colors.white54, fontSize: 12))),
                  ]),
                ],
                if (cast.isNotEmpty || _tmdbLoading) ...[
                  const SizedBox(height: 14),
                  Text(t('casting'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
                  const SizedBox(height: 8),
                  if (_tmdbLoading)
                    Center(child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary, strokeWidth: 1.5)),
                    ))
                  else
                    SizedBox(
                      height: 108,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: cast.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (_, i) => _ActorCard(actor: cast[i]),
                      ),
                    ),
                ],
                if (!_tmdbLoading && cast.isEmpty && (detail['cast'] ?? '').toString().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(children: [
                    const Icon(Icons.people_outline, color: Colors.white38, size: 14),
                    const SizedBox(width: 6),
                    Expanded(child: Text('${t('pl_cast_prefix')}${detail['cast']}',
                        style: const TextStyle(color: Colors.white54, fontSize: 12), maxLines: 2)),
                  ]),
                ],
                const SizedBox(height: 18),
                ElevatedButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded, color: Colors.black),
                  label: Text(t('watch_btn'),
                      style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    minimumSize: const Size(double.infinity, 48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: widget.onPlay,
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Fiche enrichie Séries ──────────────────────────────────────────────────────

typedef _PlayEpisodeFn = void Function(dynamic epId, String ext, String epTitle);

class _EnrichedSeriesSheet extends StatefulWidget {
  final Map item;
  final Map? serverInfo;
  final _PlayEpisodeFn onPlayEpisode;
  final String language;
  const _EnrichedSeriesSheet({required this.item, this.serverInfo, required this.onPlayEpisode, required this.language});
  @override
  State<_EnrichedSeriesSheet> createState() => _EnrichedSeriesSheetState();
}

class _EnrichedSeriesSheetState extends State<_EnrichedSeriesSheet> {
  String t(String key) => Translations.t(widget.language, key);

  TmdbFullDetails? _tmdb;
  bool _tmdbLoading = true;

  @override
  void initState() {
    super.initState();
    TmdbService.getFullDetails(widget.item['name']?.toString() ?? '', isSeries: true)
        .then((d) { if (mounted) setState(() { _tmdb = d; _tmdbLoading = false; }); });
  }

  @override
  Widget build(BuildContext context) {
    final seriesInfo = (widget.serverInfo?['info'] as Map?) ?? {};
    final episodes = (widget.serverInfo?['episodes'] as Map?) ?? {};
    final title = widget.item['name']?.toString() ?? '';
    final overview = (_tmdb?.overview.isNotEmpty == true)
        ? _tmdb!.overview
        : (seriesInfo['plot'] ?? '').toString();
    final cast = _tmdb?.cast ?? const <TmdbCast>[];
    final year = _tmdb?.year.isNotEmpty == true
        ? _tmdb!.year.substring(0, _tmdb!.year.length.clamp(0, 4))
        : '';
    final rating = _tmdb?.rating ?? 0.0;
    final genres = _tmdb?.genres ?? const <String>[];
    final posterUrl = (() {
      final p = _tmdb?.posterLargeUrl ?? '';
      if (p.isNotEmpty) return p;
      final c = widget.item['cover']?.toString() ?? '';
      if (c.isNotEmpty) return c;
      return null;
    })();
    final backdropUrl = _tmdb?.backdropUrl;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (_, ctrl) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF0D1A2A),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: ListView(
          controller: ctrl,
          children: [
            Center(child: Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Container(width: 40, height: 4,
                  decoration: BoxDecoration(color: Colors.grey.shade700, borderRadius: BorderRadius.circular(2))),
            )),
            if (backdropUrl != null || (posterUrl != null && posterUrl.isNotEmpty))
              SizedBox(
                height: 160,
                child: Stack(children: [
                  Positioned.fill(child: Image.network(
                    backdropUrl ?? posterUrl!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(color: const Color(0xFF0A1520)),
                  )),
                  Positioned.fill(child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xFF0D1A2A)],
                      ),
                    ),
                  )),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (posterUrl != null && posterUrl.isNotEmpty)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(posterUrl, width: 76, height: 112, fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const _SheetPlaceholder(isSeries: true)),
                    )
                  else
                    const _SheetPlaceholder(isSeries: true),
                  const SizedBox(width: 12),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white),
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    Wrap(spacing: 10, runSpacing: 2, children: [
                      if (year.isNotEmpty)
                        Text(year, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                      if (rating > 0)
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.star_rounded, color: Colors.amber, size: 13),
                          const SizedBox(width: 2),
                          Text(rating.toStringAsFixed(1),
                              style: const TextStyle(color: Colors.amber, fontSize: 12)),
                        ]),
                    ]),
                    if (genres.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(spacing: 5, runSpacing: 4, children: genres.take(3).map((g) =>
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.45)),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(g, style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 9)),
                        )
                      ).toList()),
                    ],
                  ])),
                ]),
                if (overview.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(t('synopsis'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
                  const SizedBox(height: 6),
                  Text(overview,
                      style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.5),
                      maxLines: 5, overflow: TextOverflow.ellipsis),
                ],
                if (cast.isNotEmpty || _tmdbLoading) ...[
                  const SizedBox(height: 12),
                  Text(t('casting'), style: const TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
                  const SizedBox(height: 8),
                  if (_tmdbLoading)
                    Center(child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(width: 16, height: 16,
                          child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary, strokeWidth: 1.5)),
                    ))
                  else
                    SizedBox(
                      height: 108,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: cast.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (_, i) => _ActorCard(actor: cast[i]),
                      ),
                    ),
                ],
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(children: [
                Text(t('pl_episodes'),
                    style: TextStyle(color: Colors.white38, fontSize: 10, letterSpacing: 1.0)),
                const SizedBox(width: 10),
                Expanded(child: Container(height: 1, color: Colors.white12)),
              ]),
            ),
            if (episodes.isEmpty)
              Center(child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(t('pl_no_episodes_pl'), style: const TextStyle(color: Colors.grey)),
              )),
            ...(() {
              final sorted = episodes.entries.toList()
                ..sort((a, b) {
                  final an = int.tryParse(a.key) ?? 0;
                  final bn = int.tryParse(b.key) ?? 0;
                  return an.compareTo(bn);
                });
              return sorted.map((entry) {
                final seasonNum = entry.key;
                final epList = (entry.value as List).cast<Map>();
                return Theme(
                  data: ThemeData(dividerColor: Colors.transparent, colorScheme: const ColorScheme.dark()),
                  child: ExpansionTile(
                    title: Text('${t('pl_season')} $seasonNum',
                        style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold, fontSize: 14)),
                    iconColor: Theme.of(context).colorScheme.primary,
                    collapsedIconColor: Colors.grey,
                    children: epList.map((ep) {
                      final epNum = ep['episode_num']?.toString() ?? '';
                      final epTitle = (ep['title'] ?? ep['name'] ?? 'Épisode $epNum').toString();
                      final epId = ep['id'];
                      final ext = ep['container_extension']?.toString() ?? 'mkv';
                      return ListTile(
                        dense: true,
                        title: Text('$epNum. $epTitle',
                            style: TextStyle(color: Colors.white70, fontSize: 13)),
                        trailing: Icon(Icons.play_arrow, color: Theme.of(context).colorScheme.primary, size: 18),
                        onTap: () => widget.onPlayEpisode(epId, ext, epTitle),
                      );
                    }).toList(),
                  ),
                );
              });
            })(),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

// ── Helpers fiches ─────────────────────────────────────────────────────────────

class _SheetPlaceholder extends StatelessWidget {
  final bool isSeries;
  const _SheetPlaceholder({required this.isSeries});
  @override
  Widget build(BuildContext context) => Container(
    width: 76, height: 112,
    decoration: BoxDecoration(
      color: const Color(0xFF1E2E3E),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(isSeries ? Icons.video_library : Icons.movie, color: Colors.white24, size: 28),
  );
}

class _ActorCard extends StatelessWidget {
  final TmdbCast actor;
  const _ActorCard({required this.actor});
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 68,
    child: Column(children: [
      ClipOval(
        child: actor.photoUrl != null
            ? Image.network(actor.photoUrl!, width: 54, height: 54, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => _placeholder())
            : _placeholder(),
      ),
      const SizedBox(height: 4),
      Text(actor.name,
          style: const TextStyle(color: Colors.white, fontSize: 9, height: 1.2),
          maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis),
      if (actor.character.isNotEmpty)
        Text(actor.character,
            style: const TextStyle(color: Colors.grey, fontSize: 8),
            maxLines: 1, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis),
    ]),
  );

  Widget _placeholder() => Container(
    width: 54, height: 54,
    color: const Color(0xFF1A2A3A),
    child: const Icon(Icons.person, color: Colors.white38, size: 24),
  );
}

// v6.9.85 — permet le drag souris sur les ListView horizontales (rails d'affiches)
class _DragScrollBehavior extends MaterialScrollBehavior {
  const _DragScrollBehavior();
  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };
}
