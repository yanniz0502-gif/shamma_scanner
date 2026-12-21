import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Overlay IPTV complet : OSD chaîne, barre de contrôles auto-hide,
/// sidebar chaînes, gestes volume/luminosité, seek double-tap.
/// Partagé par MiniPlayerScreen (mode test serveur) et PlayerScreen (plein écran).
class IptvControlsOverlay extends StatefulWidget {
  final Player player;
  final bool isLive;
  final String title;
  final String logoUrl;
  final String? epgNow;
  final String? epgNext;
  final double epgProgress;
  final List<Map> channels;
  final int currentIndex;
  final bool isFavorite;
  final int sleepSecs;
  final BoxFit videoFit;
  final bool isLocked;
  final VoidCallback onBack;
  final void Function(int) onZap;
  final VoidCallback onFavoriteToggle;
  final void Function(int)? onZapFavorite;
  final VoidCallback? onCapture;
  final VoidCallback? onShareStream;
  final void Function(int) onSleepTimer;
  final void Function(BoxFit) onFitChange;
  final VoidCallback? onLockToggle;
  final Map<String, dynamic>? epgNowFull;
  final Map<String, dynamic>? epgNextFull;
  final List<Map<String, String>> history;
  final void Function(Map<String, String>)? onZapHistory;

  const IptvControlsOverlay({
    super.key,
    required this.player,
    required this.isLive,
    required this.title,
    this.logoUrl = '',
    this.epgNow,
    this.epgNext,
    this.epgProgress = 0.0,
    required this.channels,
    required this.currentIndex,
    required this.isFavorite,
    required this.sleepSecs,
    required this.videoFit,
    this.isLocked = false,
    required this.onBack,
    required this.onZap,
    required this.onFavoriteToggle,
    this.onZapFavorite,
    this.onCapture,
    this.onShareStream,
    required this.onSleepTimer,
    required this.onFitChange,
    this.onLockToggle,
    this.epgNowFull,
    this.epgNextFull,
    this.history = const [],
    this.onZapHistory,
  });

  @override
  State<IptvControlsOverlay> createState() => _IptvControlsOverlayState();
}

// Sur Desktop (Windows/Linux/macOS) les contrôles restent toujours visibles
bool get _isDesktop =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

class _IptvControlsOverlayState extends State<IptvControlsOverlay> {
  late bool _visible;
  bool _sidebarOpen = false;
  bool _osdVisible = false;
  String? _feedbackLabel;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  List<AudioTrack> _audioTracks = [];
  List<SubtitleTrack> _subtitleTracks = [];
  AudioTrack? _currentAudio;
  SubtitleTrack? _currentSub;
  double _speed = 1.0;

  Timer? _hideTimer;
  Timer? _mouseLeaveTimer; // Desktop : cache les contrôles 2s après que la souris quitte
  Timer? _osdTimer;
  Timer? _feedbackTimer;
  StreamSubscription? _playingSub;
  StreamSubscription? _posSub;
  StreamSubscription? _durSub;
  StreamSubscription? _tracksSub;
  StreamSubscription? _trackSub;

  double _dragStartBrightness = 0.5;
  double _dragStartVolume = 1.0;
  double _dragStartY = 0;
  bool _dragIsVolume = false;

  // Opacité des fonds de l'overlay (0.0 = transparent, 1.0 = opaque)
  double _bgOpacity = 0.85;
  static const _kOpacityKey = 'iptv_overlay_opacity';

  static const _fits = [BoxFit.contain, BoxFit.fill, BoxFit.cover];
  static const _fitLabels = ['Normal', 'Étirer', 'Zoom'];
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  @override
  void initState() {
    super.initState();
    _visible = _isDesktop; // Desktop : toujours visible ; Mobile : caché jusqu'au premier tap
    _playing = widget.player.state.playing;
    _position = widget.player.state.position;
    _duration = widget.player.state.duration;
    _speed = widget.player.state.rate;
    ScreenBrightness.instance.current
        .then((v) { if (mounted) _dragStartBrightness = v; })
        .catchError((_) {});
    SharedPreferences.getInstance().then((p) {
      final saved = p.getDouble(_kOpacityKey);
      if (saved != null && mounted) setState(() => _bgOpacity = saved);
    });
    _playingSub = widget.player.stream.playing.listen((v) {
      if (mounted) setState(() => _playing = v);
    });
    _posSub = widget.player.stream.position.listen((v) {
      if (mounted) setState(() => _position = v);
    });
    _durSub = widget.player.stream.duration.listen((v) {
      if (mounted) setState(() => _duration = v);
    });
    _tracksSub = widget.player.stream.tracks.listen((t) {
      if (!mounted) return;
      setState(() { _audioTracks = t.audio; _subtitleTracks = t.subtitle; });
    });
    _trackSub = widget.player.stream.track.listen((t) {
      if (!mounted) return;
      setState(() { _currentAudio = t.audio; _currentSub = t.subtitle; });
    });
    _showOsd();
  }

  @override
  void didUpdateWidget(IptvControlsOverlay old) {
    super.didUpdateWidget(old);
    if (old.title != widget.title) _showOsd();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _mouseLeaveTimer?.cancel();
    _osdTimer?.cancel();
    _feedbackTimer?.cancel();
    _playingSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _tracksSub?.cancel();
    _trackSub?.cancel();
    super.dispose();
  }

  // ── Timers ────────────────────────────────────────────────────────────────

  void _showControls() {
    _hideTimer?.cancel();
    _mouseLeaveTimer?.cancel();
    setState(() => _visible = true);
    // Sur Desktop, l'auto-hide est géré par MouseRegion (onExit)
    if (!_isDesktop) {
      _hideTimer = Timer(const Duration(seconds: 4), () {
        if (mounted && !_sidebarOpen) setState(() => _visible = false);
      });
    }
  }

  void _toggleControls() {
    if (_isDesktop) return; // Desktop : géré uniquement par hover
    if (_visible) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _showControls();
    }
  }

  // ── Hover souris (Desktop uniquement) ───────────────────────────────────────
  void _onMouseEnter(PointerEvent _) {
    _mouseLeaveTimer?.cancel();
    if (!_visible) setState(() => _visible = true);
  }

  void _onMouseExit(PointerEvent _) {
    if (_sidebarOpen) return;
    _mouseLeaveTimer?.cancel();
    _mouseLeaveTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && !_sidebarOpen) setState(() => _visible = false);
    });
  }

  void _showOsd() {
    _osdTimer?.cancel();
    setState(() => _osdVisible = true);
    _osdTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _osdVisible = false);
    });
  }

  void _feedback(String label) {
    _feedbackTimer?.cancel();
    setState(() => _feedbackLabel = label);
    _feedbackTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _feedbackLabel = null);
    });
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  String get _clockNow {
    final t = DateTime.now();
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  // ── Bottom sheets ─────────────────────────────────────────────────────────

  void _pickAudio() {
    if (_audioTracks.length <= 1) return;
    _sheet('Piste audio', [
      ..._audioTracks.map((t) => _tile(_trkLabel(t.language, t.title),
          t.id == _currentAudio?.id, () {
        widget.player.setAudioTrack(t);
        setState(() => _currentAudio = t);
      })),
    ]);
  }

  void _pickSubtitle() {
    _sheet('Sous-titres', [
      _tile('Désactivés', _currentSub?.id == SubtitleTrack.no().id, () {
        widget.player.setSubtitleTrack(SubtitleTrack.no());
        setState(() => _currentSub = SubtitleTrack.no());
      }),
      ..._subtitleTracks.map((t) => _tile(_trkLabel(t.language, t.title),
          t.id == _currentSub?.id, () {
        widget.player.setSubtitleTrack(t);
        setState(() => _currentSub = t);
      })),
    ]);
  }

  void _pickSleep() {
    const opts = [15, 30, 45, 60, 90, 120];
    _sheet('Arrêt auto', [
      _tile('Désactivé', widget.sleepSecs == 0, () => widget.onSleepTimer(0)),
      ...opts.map((m) => _tile('$m minutes',
          widget.sleepSecs > 0 && (widget.sleepSecs / 60).round() == m,
          () => widget.onSleepTimer(m))),
    ]);
  }

  void _pickRatio() {
    _sheet('Format image', [
      ..._fits.asMap().entries.map((e) => _tile(
          _fitLabels[e.key], widget.videoFit == e.value,
          () => widget.onFitChange(e.value))),
    ]);
  }

  void _pickSpeed() {
    _sheet('Vitesse de lecture', [
      ..._speeds.map((s) {
        final label = s == s.truncate() ? '×${s.toInt()}' : '×$s';
        return _tile(label, _speed == s, () {
          widget.player.setRate(s);
          setState(() => _speed = s);
        });
      }),
    ]);
  }

  void _showEpgInfo() {
    final now = widget.epgNowFull;
    final next = widget.epgNextFull;
    if (now == null) return;
    final name = now['name']?.toString() ?? '';
    final timeFrom = now['timeFrom']?.toString() ?? '';
    final timeTo = now['timeTo']?.toString() ?? '';
    final progress = (now['progress'] as double?) ?? 0.0;
    _sheet('Programme en cours', [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name.isNotEmpty ? name : 'Programme inconnu',
              style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
          if (timeFrom.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('$timeFrom – $timeTo',
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
          ],
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              backgroundColor: Colors.white24,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          if (next != null && next['name']?.toString().isNotEmpty == true) ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: Colors.white12),
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.play_arrow, size: 14, color: Colors.white38),
              const SizedBox(width: 4),
              Expanded(child: Text(next['name']?.toString() ?? '',
                  style: const TextStyle(color: Colors.white60, fontSize: 12))),
              if (next['timeFrom']?.toString().isNotEmpty == true)
                Text(next['timeFrom']!.toString(),
                    style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ]),
          ],
          const SizedBox(height: 6),
        ]),
      ),
    ]);
  }

  void _pickHistory() {
    if (widget.history.isEmpty) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1B2A),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.4,
        maxChildSize: 0.7,
        builder: (_, scroll) => Column(
          children: [
            Container(
              width: 36, height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 4),
              decoration: BoxDecoration(
                  color: Colors.white24, borderRadius: BorderRadius.circular(2)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text('Historique',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
            ),
            const Divider(height: 1, color: Colors.white12),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemCount: widget.history.length,
                itemBuilder: (_, i) {
                  final ch = widget.history[i];
                  final logo = ch['stream_icon']?.toString().isNotEmpty == true
                      ? ch['stream_icon'].toString()
                      : ch['logo']?.toString() ?? '';
                  return ListTile(
                    dense: true,
                    leading: logo.isNotEmpty
                        ? Image.network(logo, width: 32, height: 22, fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Icon(Icons.live_tv, size: 18, color: Colors.white38))
                        : const Icon(Icons.live_tv, size: 18, color: Colors.white38),
                    title: Text(ch['name'] ?? '',
                        style: const TextStyle(color: Colors.white, fontSize: 13)),
                    onTap: () {
                      Navigator.pop(context);
                      widget.onZapHistory?.call(ch);
                    },
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // Calcule une couleur noire avec alpha pondéré par _bgOpacity
  Color _bg(double baseAlpha) =>
      Colors.black.withValues(alpha: (baseAlpha * _bgOpacity).clamp(0.0, 1.0));

  Future<void> _saveOpacity(double v) async {
    setState(() => _bgOpacity = v);
    final p = await SharedPreferences.getInstance();
    await p.setDouble(_kOpacityKey, v);
  }

  void _pickOpacity() {
    double tempVal = _bgOpacity;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1B2A),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 36, height: 4,
            margin: const EdgeInsets.only(top: 10, bottom: 4),
            decoration: BoxDecoration(
                color: Colors.white24, borderRadius: BorderRadius.circular(2)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Transparence overlay',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
          ),
          const Divider(height: 1, color: Colors.white12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(children: [
              const Icon(Icons.invert_colors_off, color: Colors.white38, size: 18),
              Expanded(
                child: Slider(
                  value: tempVal,
                  min: 0.0, max: 1.0, divisions: 20,
                  activeColor: Theme.of(context).colorScheme.primary,
                  inactiveColor: Colors.white24,
                  onChanged: (v) => setSheet(() => tempVal = v),
                  onChangeEnd: _saveOpacity,
                ),
              ),
              const Icon(Icons.layers, color: Colors.white70, size: 18),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _presetBtn('Transparent', 0.0, tempVal, (v) { setSheet(() => tempVal = v); _saveOpacity(v); }),
              _presetBtn('Semi', 0.5, tempVal, (v) { setSheet(() => tempVal = v); _saveOpacity(v); }),
              _presetBtn('Opaque', 1.0, tempVal, (v) { setSheet(() => tempVal = v); _saveOpacity(v); }),
            ]),
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  Widget _presetBtn(String label, double val, double current, void Function(double) onTap) {
    final sel = (current - val).abs() < 0.05;
    return GestureDetector(
      onTap: () => onTap(val),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: sel ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15) : Colors.transparent,
          border: Border.all(color: sel ? Theme.of(context).colorScheme.primary : Colors.white24),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(label,
            style: TextStyle(
                color: sel ? Theme.of(context).colorScheme.primary : Colors.white60,
                fontSize: 12,
                fontWeight: sel ? FontWeight.bold : FontWeight.normal)),
      ),
    );
  }

  void _sheet(String title, List<Widget> items) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0D1B2A),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 36, height: 4,
          margin: const EdgeInsets.only(top: 10, bottom: 4),
          decoration: BoxDecoration(
              color: Colors.white24, borderRadius: BorderRadius.circular(2)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text(title,
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15)),
        ),
        const Divider(height: 1, color: Colors.white12),
        ...items,
        const SizedBox(height: 8),
      ]),
    );
  }

  Widget _tile(String label, bool selected, VoidCallback onTap) {
    return ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? Theme.of(context).colorScheme.primary : Colors.white38,
        size: 20,
      ),
      title: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
      onTap: () { Navigator.pop(context); onTap(); },
    );
  }

  String _trkLabel(String? lang, String? title) {
    final p = [
      if (lang?.isNotEmpty == true) lang!.toUpperCase(),
      if (title?.isNotEmpty == true && title != lang) title!,
    ];
    return p.isEmpty ? 'Piste' : p.join(' – ');
  }

  Widget _btn(IconData icon, VoidCallback? fn,
      {Color? color, double size = 22}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: fn,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon,
              size: size,
              color: fn != null ? (color ?? Colors.white) : Colors.white30),
        ),
      ),
    );
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final sw = MediaQuery.of(context).size.width;
    final sh = MediaQuery.of(context).size.height;

    // Écran verrouillé : affiche uniquement le message de déverrouillage
    if (widget.isLocked) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onLockToggle,
        child: Container(
          color: Colors.transparent,
          alignment: Alignment.bottomCenter,
          padding: const EdgeInsets.only(bottom: 24),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(30),
            ),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.lock, color: Colors.orangeAccent, size: 18),
              SizedBox(width: 8),
              Text('Écran verrouillé — Appuyer pour déverrouiller',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
            ]),
          ),
        ),
      );
    }

    return MouseRegion(
      onEnter: _isDesktop ? _onMouseEnter : null,
      onExit: _isDesktop ? _onMouseExit : null,
      onHover: _isDesktop ? (_) {
        // Réafficher si la souris bouge alors que l'overlay est caché
        _mouseLeaveTimer?.cancel();
        if (!_visible) setState(() => _visible = true);
      } : null,
      child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleControls,
      onDoubleTapDown: (d) {
        if (!widget.isLive && _duration > Duration.zero) {
          if (d.localPosition.dx < sw / 2) {
            widget.player.seek(_position - const Duration(seconds: 10));
            _feedback('◀◀ 10s');
          } else {
            widget.player.seek(_position + const Duration(seconds: 10));
            _feedback('10s ▶▶');
          }
          _showControls();
        }
      },
      onDoubleTap: () {},
      onVerticalDragStart: (d) {
        _dragIsVolume = d.localPosition.dx > sw / 2;
        _dragStartY = d.localPosition.dy;
        if (!_dragIsVolume) {
          ScreenBrightness.instance.current
              .then((v) => _dragStartBrightness = v)
              .catchError((_) => 0.0);
        } else {
          _dragStartVolume = widget.player.state.volume / 100.0;
        }
      },
      onVerticalDragUpdate: (d) {
        final delta = (_dragStartY - d.localPosition.dy) / (sh * 0.5);
        _dragStartY = d.localPosition.dy;
        if (_dragIsVolume) {
          final v = (_dragStartVolume + delta).clamp(0.0, 1.0);
          _dragStartVolume = v;
          widget.player.setVolume(v * 100);
          _feedback('🔊 ${(v * 100).round()}%');
        } else {
          final b = (_dragStartBrightness + delta).clamp(0.05, 1.0);
          _dragStartBrightness = b;
          ScreenBrightness.instance
              .setApplicationScreenBrightness(b)
              .catchError((_) => 0.0);
          _feedback('☀️ ${(b * 100).round()}%');
        }
      },
      child: Stack(children: [
        // ── Dégradés haut + bas ───────────────────────────────────────────
        AnimatedOpacity(
          opacity: _visible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 200),
          child: Stack(children: [
            Positioned(
              top: 0, left: 0, right: 0, height: 120,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [_bg(0.80), Colors.transparent],
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 0, left: 0, right: 0, height: 160,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter, end: Alignment.topCenter,
                    colors: [_bg(0.80), Colors.transparent],
                  ),
                ),
              ),
            ),
          ]),
        ),

        // ── TOP BAR ───────────────────────────────────────────────────────
        AnimatedPositioned(
          duration: const Duration(milliseconds: 200),
          top: _visible ? 0 : -100, left: 0, right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
              child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                _btn(Icons.arrow_back_ios_new, widget.onBack, size: 20),
                if (widget.logoUrl.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: Image.network(
                        widget.logoUrl, width: 44, height: 28,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14,
                              fontWeight: FontWeight.bold,
                              shadows: [Shadow(blurRadius: 6, color: Colors.black)])),
                      if (widget.epgNow?.isNotEmpty == true)
                        Text(widget.epgNow!,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white60, fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (widget.onLockToggle != null)
                  _btn(Icons.lock_outline, widget.onLockToggle),
                Text(_clockNow,
                    style: const TextStyle(color: Colors.white60, fontSize: 12)),
              ]),
            ),
          ),
        ),

        // ── FEEDBACK (seek / luminosité / volume) ─────────────────────────
        if (_feedbackLabel != null)
          Center(
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                decoration: BoxDecoration(
                    color: _bg(0.65),
                    borderRadius: BorderRadius.circular(10)),
                child: Text(_feedbackLabel!,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w600)),
              ),
            ),
          ),

        // ── PLAY / PAUSE central ──────────────────────────────────────────
        if (_visible && _feedbackLabel == null)
          Center(
            child: GestureDetector(
              onTap: () {
                _playing ? widget.player.pause() : widget.player.play();
                _showControls();
              },
              child: Container(
                width: 60, height: 60,
                decoration: BoxDecoration(
                    color: _bg(0.55),
                    borderRadius: BorderRadius.circular(30)),
                child: Icon(
                    _playing ? Icons.pause : Icons.play_arrow,
                    color: Colors.white, size: 32),
              ),
            ),
          ),

        // ── BOTTOM BAR ────────────────────────────────────────────────────
        AnimatedPositioned(
          duration: const Duration(milliseconds: 200),
          bottom: _visible ? 0 : -130, left: 0, right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                // Barre de seek (VOD uniquement)
                if (!widget.isLive && _duration > Duration.zero)
                  Row(children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Text(_fmt(_position),
                          style: const TextStyle(color: Colors.white60, fontSize: 10)),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderThemeData(
                          trackHeight: 2.5,
                          thumbShape:
                              const RoundSliderThumbShape(enabledThumbRadius: 5),
                          overlayShape:
                              RoundSliderOverlayShape(overlayRadius: 10),
                          activeTrackColor: Theme.of(context).colorScheme.primary,
                          inactiveTrackColor: Colors.white24,
                          thumbColor: Theme.of(context).colorScheme.primary,
                          overlayColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.15),
                        ),
                        child: Slider(
                          value: _position.inMilliseconds
                              .clamp(0, _duration.inMilliseconds)
                              .toDouble(),
                          max: _duration.inMilliseconds
                              .toDouble()
                              .clamp(1, double.infinity),
                          onChanged: (v) => widget.player
                              .seek(Duration(milliseconds: v.round())),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(_fmt(_duration),
                          style: const TextStyle(color: Colors.white60, fontSize: 10)),
                    ),
                  ]),
                // Boutons
                Row(children: [
                  _btn(Icons.skip_previous_rounded,
                      widget.currentIndex > 0
                          ? () => widget.onZap(widget.currentIndex - 1)
                          : null,
                      size: 26),
                  _btn(
                      _playing
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      () {
                        _playing
                            ? widget.player.pause()
                            : widget.player.play();
                        _showControls();
                      },
                      size: 32),
                  _btn(Icons.skip_next_rounded,
                      widget.currentIndex < widget.channels.length - 1
                          ? () => widget.onZap(widget.currentIndex + 1)
                          : null,
                      size: 26),
                  const Spacer(),
                  _btn(Icons.audiotrack,
                      _audioTracks.length > 1 ? _pickAudio : null,
                      color: _audioTracks.length > 1 ? Colors.white : null),
                  _btn(Icons.subtitles,
                      _subtitleTracks.isNotEmpty ? _pickSubtitle : null,
                      color: _subtitleTracks.isNotEmpty ? Colors.white : null),
                  if (!widget.isLive) _btn(Icons.speed, _pickSpeed),
                  if (widget.isLive)
                    _btn(Icons.info_outline,
                        widget.epgNowFull != null ? _showEpgInfo : null,
                        color: widget.epgNowFull != null ? Theme.of(context).colorScheme.primary : null),
                  _btn(Icons.history,
                      widget.history.isNotEmpty ? _pickHistory : null,
                      color: widget.history.isNotEmpty ? Colors.white70 : null),
                  _btn(Icons.aspect_ratio, _pickRatio),
                  _btn(Icons.layers_outlined, _pickOpacity,
                      color: _bgOpacity < 0.3 ? Theme.of(context).colorScheme.primary : Colors.white),
                  // ── Favoris ★< ★ ★> ─────────────────────────────────
                  if (widget.onZapFavorite != null)
                    _btn(Icons.star_border_outlined,
                        () => widget.onZapFavorite!(-1),
                        size: 18, color: Colors.amber.withValues(alpha: 0.6)),
                  _btn(
                    widget.isFavorite ? Icons.star : Icons.star_border,
                    widget.onFavoriteToggle,
                    color: widget.isFavorite ? Colors.amber : null,
                  ),
                  if (widget.onZapFavorite != null)
                    _btn(Icons.star_outlined,
                        () => widget.onZapFavorite!(1),
                        size: 18, color: Colors.amber.withValues(alpha: 0.6)),
                  // ── Capture + Partage ────────────────────────────────
                  if (widget.onCapture != null)
                    _btn(Icons.camera_alt_outlined, widget.onCapture),
                  if (widget.onShareStream != null)
                    _btn(Icons.ios_share_outlined, widget.onShareStream),
                  _btn(Icons.bedtime_outlined, _pickSleep,
                      color: widget.sleepSecs > 0 ? Colors.orangeAccent : null),
                  _btn(Icons.format_list_bulleted, () {
                    setState(() => _sidebarOpen = !_sidebarOpen);
                    if (_sidebarOpen) {
                      _hideTimer?.cancel();
                    } else {
                      _showControls();
                    }
                  }),
                ]),
              ]),
            ),
          ),
        ),

        // ── OSD BANDEAU (affiché quand contrôles cachés) ──────────────────
        AnimatedPositioned(
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          bottom: (_osdVisible && !_visible) ? 16 : -100,
          left: 12, right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
                color: _bg(0.80),
                borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              if (widget.logoUrl.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Image.network(widget.logoUrl, width: 44, height: 28,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(widget.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.bold)),
                    if (widget.epgNow?.isNotEmpty == true) ...[
                      Row(children: [
                        Expanded(
                          child: Text(widget.epgNow!,
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70, fontSize: 11,
                                  fontWeight: FontWeight.w500)),
                        ),
                        if (widget.epgNowFull?['timeFrom']?.toString().isNotEmpty == true) ...[
                          Text(
                            '${widget.epgNowFull!['timeFrom']}–${widget.epgNowFull!['timeTo']}',
                            style: const TextStyle(color: Colors.white38, fontSize: 10),
                          ),
                          // Temps restant
                          Builder(builder: (_) {
                            final toStr = widget.epgNowFull?['timeTo']?.toString() ?? '';
                            if (toStr.length >= 5) {
                              final parts = toStr.split(':');
                              if (parts.length >= 2) {
                                final now = DateTime.now();
                                final end = DateTime(now.year, now.month, now.day,
                                    int.tryParse(parts[0]) ?? 0, int.tryParse(parts[1]) ?? 0);
                                final diff = end.difference(now);
                                if (diff.inMinutes > 0 && diff.inMinutes < 240) {
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Text('-${diff.inMinutes}min',
                                        style: TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 10)),
                                  );
                                }
                              }
                            }
                            return const SizedBox.shrink();
                          }),
                        ],
                      ]),
                      if (widget.epgProgress > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              value: widget.epgProgress,
                              minHeight: 2,
                              backgroundColor: Colors.white24,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                      // Description du programme
                      if (widget.epgNowFull?['desc']?.toString().isNotEmpty == true)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            widget.epgNowFull!['desc'].toString(),
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white38, fontSize: 10,
                                fontStyle: FontStyle.italic),
                          ),
                        ),
                    ],
                    if (widget.epgNext?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('▶ ${widget.epgNext!}',
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white38, fontSize: 10)),
                      ),
                  ],
                ),
              ),
              if (widget.currentIndex >= 0)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text('${widget.currentIndex + 1}',
                      style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 20,
                          fontWeight: FontWeight.bold)),
                ),
            ]),
          ),
        ),

        // ── SIDEBAR (liste chaînes) ────────────────────────────────────────
        AnimatedPositioned(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
          right: _sidebarOpen ? 0 : -300,
          top: 0, bottom: 0, width: 280,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              color: Color.fromRGBO(0, 12, 26, (0.93 * _bgOpacity).clamp(0.0, 1.0)),
              child: Column(children: [
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 4, 6),
                    child: Row(children: [
                      Icon(Icons.playlist_play,
                          color: Theme.of(context).colorScheme.primary, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('${widget.channels.length} chaînes',
                            style: const TextStyle(
                                color: Colors.white70,
                                fontWeight: FontWeight.bold,
                                fontSize: 13)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close,
                            color: Colors.white38, size: 20),
                        onPressed: () {
                          setState(() => _sidebarOpen = false);
                          _showControls();
                        },
                      ),
                    ]),
                  ),
                ),
                const Divider(height: 1, color: Colors.white10),
                Expanded(
                  child: ListView.builder(
                    itemCount: widget.channels.length,
                    itemBuilder: (_, i) {
                      final ch = widget.channels[i];
                      final sel = i == widget.currentIndex;
                      final logo = ch['stream_icon']?.toString().isNotEmpty == true
                          ? ch['stream_icon'].toString()
                          : ch['logo']?.toString() ?? '';
                      final name = ch['name']?.toString() ?? '';
                      return InkWell(
                        onTap: () {
                          setState(() => _sidebarOpen = false);
                          widget.onZap(i);
                          _showControls();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 7),
                          color: sel
                              ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.1)
                              : Colors.transparent,
                          child: Row(children: [
                            SizedBox(
                              width: 26,
                              child: Text('${i + 1}',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: sel
                                          ? Theme.of(context).colorScheme.primary
                                          : Colors.white30)),
                            ),
                            SizedBox(
                              width: 32,
                              child: logo.isNotEmpty
                                  ? Image.network(logo,
                                      width: 32, height: 22,
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, __, ___) => Icon(
                                          Icons.live_tv,
                                          size: 15,
                                          color: sel
                                              ? Theme.of(context).colorScheme.primary
                                              : Colors.white24))
                                  : Icon(Icons.live_tv,
                                      size: 15,
                                      color: sel
                                          ? Theme.of(context).colorScheme.primary
                                          : Colors.white24),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: sel
                                          ? Theme.of(context).colorScheme.primary
                                          : Colors.white,
                                      fontWeight: sel
                                          ? FontWeight.bold
                                          : FontWeight.normal)),
                            ),
                            if (sel)
                              Icon(Icons.play_arrow,
                                  size: 13, color: Theme.of(context).colorScheme.primary),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
              ]),
            ),
          ),
        ),

        // Zone de tap pour fermer la sidebar (côté gauche)
        if (_sidebarOpen)
          Positioned(
            left: 0, top: 0, bottom: 0, right: 280,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                setState(() => _sidebarOpen = false);
                _showControls();
              },
              child: const SizedBox.expand(),
            ),
          ),

        // ── BADGE SLEEP TIMER (toujours visible quand actif) ──────────────
        if (widget.sleepSecs > 0 && !_visible)
          Positioned(
            top: 8, right: 8,
            child: SafeArea(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.bedtime_outlined,
                      size: 13, color: Colors.orangeAccent),
                  const SizedBox(width: 4),
                  Text(_fmtSleep(widget.sleepSecs),
                      style: const TextStyle(
                          fontSize: 11, color: Colors.orangeAccent)),
                ]),
              ),
            ),
          ),
      ]),
    ), // GestureDetector
    ); // MouseRegion
  }

  String _fmtSleep(int s) {
    final m = s ~/ 60;
    final sec = s % 60;
    return m > 0 ? '${m}m${sec.toString().padLeft(2, '0')}' : '${sec}s';
  }
}
