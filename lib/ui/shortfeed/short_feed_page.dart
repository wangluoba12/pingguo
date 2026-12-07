import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../shell/app_shell.dart';
import '../widgets/status_view.dart';

class ShortFeedPage extends StatefulWidget {
  const ShortFeedPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<ShortFeedPage> createState() => _ShortFeedPageState();
}

class _ShortFeedPageState extends State<ShortFeedPage> {
  late final AppRepository _repo = AppScope.of(context).repository;
  final PageController _pager = PageController();
  final List<Drama> _items = [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  int _active = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (_loading || _loadingMore || (more && !_hasMore)) return;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = '';
      }
    });
    try {
      if (!SourceSite.isAvailable('hongguo')) {
        throw StateError(tr('红果站源不可用'));
      }
      final result = await _repo.recommendations('hongguo', 'home_feed', more: more, force: !more);
      if (!mounted) return;
      setState(() {
        if (!more) _items.clear();
        for (final item in result.items) {
          if (item.source == 'hongguo' && !_items.any((d) => d.id == item.id)) {
            _items.add(item);
          }
        }
        _hasMore = result.hasMore;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() { _loading = false; _loadingMore = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = ShellTabActivity.of(context) &&
        ShellForeground.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    return Scaffold(
      backgroundColor: const Color(0xff111111),
      body: _items.isEmpty
          ? _empty()
          : PageView.builder(
              controller: _pager,
              scrollDirection: Axis.vertical,
              itemCount: _items.length,
              onPageChanged: (index) {
                setState(() => _active = index);
                if (index >= _items.length - 3 && _hasMore) _load(more: true);
              },
              itemBuilder: (context, index) => _ShortItem(
                key: ValueKey(_items[index].id),
                drama: _items[index],
                repo: _repo,
                store: widget.store,
                active: visible && index == _active,
              ),
            ),
    );
  }

  Widget _empty() {
    if (_loading) return const Center(child: CircularProgressIndicator(color: Colors.white));
    return Center(child: StatusView(
      title: tr('短剧'),
      message: _error.isEmpty ? tr('暂无短剧') : _error,
      action: _error.isEmpty ? null : tr('重试'),
      onAction: _error.isEmpty ? null : () => _load(),
    ));
  }
}

class _ShortItem extends StatefulWidget {
  const _ShortItem({super.key, required this.drama, required this.repo, required this.store, required this.active});
  final Drama drama;
  final AppRepository repo;
  final LocalStore store;
  final bool active;

  @override
  State<_ShortItem> createState() => _ShortItemState();
}

class _ShortItemState extends State<_ShortItem> with WidgetsBindingObserver {
  Player? _player;
  VideoController? _controller;
  DramaDetail? _detail;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _completedSub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _loading = false;
  bool _appActive = true;
  bool _userPaused = false;
  int _episodeIndex = 0;
  int _generation = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appActive = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (widget.active) _prepare();
  }

  @override
  void didUpdateWidget(covariant _ShortItem old) {
    super.didUpdateWidget(old);
    if (widget.active != old.active) {
      if (widget.active) {
        if (_player == null && !_loading) {
          _prepare();
        } else if (!_userPaused && _appActive) {
          _player?.play();
        }
      } else {
        _player?.pause();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    if (!_appActive) {
      _player?.pause();
    } else if (widget.active && !_userPaused) {
      _player?.play();
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _positionSub?.cancel();
    _durationSub?.cancel();
    _playingSub?.cancel();
    _completedSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _prepare({int? episode}) async {
    final generation = ++_generation;
    setState(() { _loading = true; _error = null; });
    try {
      final detail = _detail ?? await widget.repo.detail(widget.drama);
      if (!mounted || generation != _generation) return;
      if (detail.episodes.isEmpty) throw StateError(tr('暂无可播放剧集'));
      final index = episode ?? _episodeIndex;
      final plan = await widget.repo.resolve(widget.drama, detail.episodes[index]);
      if (!mounted || generation != _generation) return;
      if (plan.url.isEmpty) throw StateError(tr('播放地址不可用'));
      _detail = detail;
      _episodeIndex = index;
      var player = _player;
      if (player == null) {
        player = Player(configuration: const PlayerConfiguration());
        _player = player;
        _controller = VideoController(player);
        _positionSub = player.stream.position.listen((value) {
          if (mounted) setState(() => _position = value);
        });
        _durationSub = player.stream.duration.listen((value) {
          if (mounted) setState(() => _duration = value);
        });
        _playingSub = player.stream.playing.listen((value) {
          if (mounted) setState(() => _playing = value);
        });
        _completedSub = player.stream.completed.listen((completed) {
          if (!completed || !mounted || !widget.active || _loading) return;
          if (_episodeIndex + 1 < (_detail?.episodes.length ?? 0)) {
            _prepare(episode: _episodeIndex + 1);
          } else {
            _player?.seek(Duration.zero);
            if (!_userPaused && _appActive) _player?.play();
          }
        });
      }
      await player.open(Media(plan.url, httpHeaders: plan.headers), play: false);
      if (!mounted || generation != _generation) return;
      if (widget.active && _appActive && !_userPaused) await player.play();
      if (mounted && generation == _generation) setState(() => _loading = false);
    } catch (e) {
      if (mounted && generation == _generation) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  void _togglePlay() {
    final player = _player;
    if (player == null) return;
    _userPaused = _playing;
    if (_playing) { player.pause(); } else { player.play(); }
  }

  Future<void> _episodes() async {
    final detail = _detail;
    if (detail == null) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xff222222),
      showDragHandle: true,
      builder: (context) => SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('选集'), style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          Flexible(child: GridView.builder(
            shrinkWrap: true,
            itemCount: detail.episodes.length,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 90, mainAxisExtent: 48, crossAxisSpacing: 8, mainAxisSpacing: 8),
            itemBuilder: (context, index) => Material(
              color: index == _episodeIndex ? const Color(0xffed3853) : const Color(0xff393939),
              borderRadius: BorderRadius.circular(6),
              child: InkWell(onTap: () => Navigator.pop(context, index), child: Center(child: Text(detail.episodes[index].label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white)))),
            ),
          )),
        ]),
      )),
    );
    if (selected != null && selected != _episodeIndex && mounted) {
      _userPaused = false;
      await _prepare(episode: selected);
    }
  }

  String _time(Duration value) {
    final seconds = value.inSeconds;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final duration = _duration.inMilliseconds;
    final position = _position.inMilliseconds.clamp(0, duration > 0 ? duration : 0);
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: Color(0xff111111)),
      if (_controller != null) Center(child: Video(controller: _controller!, controls: NoVideoControls, fill: Colors.transparent, fit: BoxFit.contain, pauseUponEnteringBackgroundMode: true)),
      Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _togglePlay)),
      if (_loading) const Center(child: CircularProgressIndicator(color: Colors.white))
      else if (_error != null) Center(child: TextButton(onPressed: () => _prepare(), child: Text('${_error!}\n${tr('重试')}', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white))))
      else if (!_playing) const Center(child: IgnorePointer(child: Icon(Icons.play_arrow_rounded, size: 64, color: Colors.white70))),
      Positioned(top: 0, left: 0, right: 0, child: SafeArea(bottom: false, child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(tr('短剧'), style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
      ))),
      Positioned(right: 12, bottom: 150, child: AnimatedBuilder(animation: widget.store, builder: (context, _) {
        final favorite = widget.store.isFavorite(widget.drama.id);
        return Column(children: [
          _action(favorite ? Icons.favorite : Icons.favorite_border, favorite ? tr('已追') : tr('追剧'), () async {
            try { await widget.store.toggleFavorite(widget.drama); } catch (e) {
              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
            }
          }, color: favorite ? const Color(0xffed3853) : Colors.white),
          const SizedBox(height: 20),
          _action(Icons.list_rounded, tr('选集'), _detail == null ? null : _episodes),
        ]);
      })),
      Positioned(left: 16, right: 80, bottom: 75, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.drama.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold, shadows: [Shadow(color: Colors.black, blurRadius: 5)])),
        const SizedBox(height: 6),
        if (_detail != null) Text(_detail!.episodes[_episodeIndex].label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
        if (widget.drama.description.isNotEmpty) Text(widget.drama.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ])),
      Positioned(left: 8, right: 8, bottom: 8, child: Row(children: [
        IconButton(onPressed: _togglePlay, icon: Icon(_playing ? Icons.pause : Icons.play_arrow, color: Colors.white)),
        Text(_time(_position), style: const TextStyle(color: Colors.white70, fontSize: 11)),
        Expanded(child: SliderTheme(data: SliderTheme.of(context).copyWith(trackHeight: 2, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5), overlayShape: const RoundSliderOverlayShape(overlayRadius: 12)), child: Slider(value: duration > 0 ? position / duration : 0, onChanged: duration > 0 ? (value) => _player?.seek(Duration(milliseconds: (duration * value).round())) : null, activeColor: const Color(0xffed3853), inactiveColor: Colors.white24))),
        Text(_time(_duration), style: const TextStyle(color: Colors.white70, fontSize: 11)),
      ])),
    ]);
  }

  Widget _action(IconData icon, String label, VoidCallback? action, {Color color = Colors.white}) => Column(children: [
    IconButton(onPressed: action, icon: Icon(icon, color: color, size: 30)),
    Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
  ]);
}
