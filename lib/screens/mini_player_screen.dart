import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import '../services/translations.dart';

/// Mini lecteur integre : lit un flux direct (sans proxy).
/// Utilise pour verifier visuellement qu'un hit MAG joue bien.
class MiniPlayerScreen extends StatefulWidget {
  final String streamUrl;
  final String language;
  final String? title;

  const MiniPlayerScreen({
    super.key,
    required this.streamUrl,
    required this.language,
    this.title,
  });

  @override
  State<MiniPlayerScreen> createState() => _MiniPlayerScreenState();
}

class _MiniPlayerScreenState extends State<MiniPlayerScreen> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final c = VideoPlayerController.networkUrl(
        Uri.parse(widget.streamUrl),
        httpHeaders: const {
          'User-Agent':
              'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG250 stbapp ver: 4',
        },
      );
      _controller = c;
      await c.initialize();
      await c.play();
      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  String t(String key) => Translations.t(widget.language, key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.title ?? t('mini_player')),
        actions: [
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
      body: Center(
        child: _loading
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(t('mp_loading'), style: const TextStyle(color: Colors.white70)),
                ],
              )
            : _error != null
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
                        SelectableText(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white54, fontSize: 12)),
                        const SizedBox(height: 16),
                        Text(t('mp_hint'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                  )
                : AspectRatio(
                    aspectRatio: _controller!.value.aspectRatio == 0
                        ? 16 / 9
                        : _controller!.value.aspectRatio,
                    child: Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        VideoPlayer(_controller!),
                        VideoProgressIndicator(_controller!, allowScrubbing: false),
                      ],
                    ),
                  ),
      ),
      floatingActionButton: (_controller != null && _error == null && !_loading)
          ? FloatingActionButton(
              onPressed: () {
                setState(() {
                  _controller!.value.isPlaying ? _controller!.pause() : _controller!.play();
                });
              },
              child: Icon(_controller!.value.isPlaying ? Icons.pause : Icons.play_arrow),
            )
          : null,
    );
  }
}
