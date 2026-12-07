import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../explore/source_actions.dart';
import '../shell/app_shell.dart';
import '../widgets/cover_backdrop.dart';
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
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    unawaited(_load());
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
      final result = await _repo.recommendations(
        'hongguo',
        'home_feed',
        more: more,
        force: !more,
      );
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
      if (mounted) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible =
        ShellTabActivity.of(context) &&
        ShellForeground.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xff1b1b1d),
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
      ),
    );
  }

  Widget _empty() {
    if (_loading) return const Center(child: _ShortLoading());
    return Center(
      child: StatusView(
        title: tr('短剧'),
        message: _error.isEmpty ? tr('暂无短剧') : _error,
        action: _error.isEmpty ? null : tr('重试'),
        onAction: _error.isEmpty ? null : () => _load(),
      ),
    );
  }
}

class _ShortItem extends StatefulWidget {
  const _ShortItem({
    super.key,
    required this.drama,
    required this.repo,
    required this.store,
    required this.active,
  });
  final Drama drama;
  final AppRepository repo;
  final LocalStore store;
  final bool active;

  @override
  State<_ShortItem> createState() => _ShortItemState();
}

class _ShortItemState extends State<_ShortItem> with WidgetsBindingObserver {
  static const _surface = Color(0xff202024);
  static const _gold = Color(0xfff2cb74);
  static const _tailTolerance = Duration(seconds: 2);
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _playClock = Stopwatch();
  Player? _player;
  VideoController? _controller;
  PlaybackPlan? _plan;
  DramaDetail? _detail;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _seekAnchor = Duration.zero;
  double? _scrub;
  bool _playing = false;
  bool _loading = false;
  bool _buffering = true;
  bool _hasFrame = false;
  bool _ended = false;
  bool _appActive = true;
  bool _userPaused = false;
  bool _muted = false;
  bool _fill = false;
  bool _fullscreen = false;
  bool _retried = false;
  int _episodeIndex = 0;
  int _quality = 0;
  int _generation = 0;
  String? _error;

  bool get _visible => widget.active || _fullscreen;
  bool get _shouldPlay => _visible && _appActive && !_userPaused && !_ended;
  bool get _busy =>
      _loading ||
      (!_ended &&
          _error == null &&
          (!_userPaused && (!_hasFrame || _buffering)));
  bool get _seekable =>
      !_loading && _error == null && _hasFrame && _duration > Duration.zero;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appActive =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (widget.active) unawaited(_prepare());
  }

  @override
  void didUpdateWidget(covariant _ShortItem old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active && _player == null && !_loading && _error == null) {
      unawaited(_prepare());
    } else {
      _syncPlay();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncPlay();
  }

  void _syncPlay() {
    final player = _player;
    if (player == null || _loading || _error != null) return;
    unawaited(
      (_shouldPlay ? player.play() : player.pause()).catchError((Object _) {}),
    );
  }

  Future<void> _release(PlaybackPlan? plan) async {
    final session = plan?.session ?? '';
    if (session.isNotEmpty) {
      await widget.repo.release(session).catchError((Object _) {});
    }
  }

  Future<void> _detachPlayer() async {
    final player = _player;
    final plan = _plan;
    _player = null;
    _controller = null;
    _plan = null;
    final subscriptions = _subscriptions.toList();
    _subscriptions.clear();
    try {
      await Future.wait(subscriptions.map((sub) => sub.cancel()));
      if (player != null) await player.dispose();
    } finally {
      await _release(plan);
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_detachPlayer().catchError((Object _) {}));
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;

  Future<void> _prepare({
    int? episode,
    Duration start = Duration.zero,
    bool retry = false,
  }) async {
    if (_loading) return;
    _retried = retry;
    final generation = ++_generation;
    setState(() {
      _episodeIndex = episode ?? _episodeIndex;
      _loading = true;
      _hasFrame = false;
      _buffering = true;
      _playing = false;
      _ended = false;
      _error = null;
      _position = _seekAnchor = start;
      _duration = Duration.zero;
      _scrub = null;
    });
    _playClock
      ..stop()
      ..reset();
    try {
      await _detachPlayer();
      if (!_current(generation)) return;
      final detail = _detail ?? await widget.repo.detail(widget.drama);
      if (!_current(generation)) return;
      if (detail.episodes.isEmpty) throw StateError(tr('暂无可播放剧集'));
      setState(() => _detail = detail);
      final plan = await widget.repo.resolve(
        widget.drama,
        detail.episodes[_episodeIndex],
        quality: _quality,
      );
      if (!_current(generation)) {
        await _release(plan);
        return;
      }
      _plan = plan;
      if (plan.url.isEmpty) throw StateError(tr('播放地址不可用'));
      final player = Player(configuration: const PlayerConfiguration());
      final controller = VideoController(player);
      setState(() {
        _player = player;
        _controller = controller;
      });
      _bind(player, generation);
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty(
          'demuxer-lavf-o',
          [
            'seg_max_retry=3',
            'strict=experimental',
            'allowed_extensions=ALL',
            plan.local
                ? 'protocol_whitelist=[file,crypto,data]'
                : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
            if (plan.decryptionKey.isNotEmpty)
              'decryption_key=${plan.decryptionKey}',
          ].join(','),
        );
        if (!_current(generation)) return;
      }
      await player.setVolume(_muted ? 0 : 100);
      if (!_current(generation)) return;
      await player.open(
        Media(plan.url, httpHeaders: plan.headers, start: start),
        play: false,
      );
      if (!_current(generation)) return;
      setState(() => _loading = false);
      unawaited(
        controller.waitUntilFirstFrameRendered
            .then((_) {
              if (_current(generation) && !_hasFrame) {
                setState(() => _hasFrame = true);
              }
            })
            .catchError((Object _) {}),
      );
      if (_error == null) _syncPlay();
    } catch (e) {
      if (_current(generation)) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
        await _detachPlayer().catchError((Object _) {});
      }
    }
  }

  void _bind(Player player, int generation) {
    _subscriptions.addAll([
      player.stream.position.listen((value) {
        if (_current(generation) && !_loading && !_ended && _error == null) {
          setState(() => _position = value);
        }
      }),
      player.stream.duration.listen((value) {
        if (_current(generation)) setState(() => _duration = value);
      }),
      player.stream.playing.listen((value) {
        if (!_current(generation)) return;
        if (value && !_buffering) {
          _playClock.start();
        } else {
          _playClock.stop();
        }
        setState(() => _playing = value);
      }),
      player.stream.buffering.listen((value) {
        if (!_current(generation)) return;
        if (!value && _playing) {
          _playClock.start();
        } else {
          _playClock.stop();
        }
        setState(() => _buffering = value);
      }),
      player.stream.error.listen((_) {
        if (!_current(generation) || _ended) return;
        setState(() => _error = tr('视频加载失败'));
        unawaited(player.pause().catchError((Object _) {}));
      }),
      player.stream.completed.listen((completed) {
        if (!completed ||
            !_current(generation) ||
            _loading ||
            _ended ||
            _error != null) {
          return;
        }
        final expected = _seekAnchor + _playClock.elapsed + _tailTolerance;
        final position = player.state.position > _position
            ? player.state.position
            : _position;
        if (!_hasFrame ||
            _duration <= Duration.zero ||
            position + _tailTolerance < _duration ||
            expected < _duration) {
          unawaited(
            widget.repo.recordVideoDiagnostic(
              'shortfeed premature EOF episode=${_episodeIndex + 1} '
              'position=${position.inMilliseconds} duration=${_duration.inMilliseconds} '
              'played=${_playClock.elapsedMilliseconds} firstFrame=$_hasFrame',
            ),
          );
          if (!_retried && _shouldPlay && !_fullscreen) {
            final playedUntil = _seekAnchor + _playClock.elapsed;
            final resume = playedUntil < position ? playedUntil : position;
            unawaited(_prepare(start: resume, retry: true));
            return;
          }
          setState(() {
            _playing = false;
            _position = _seekAnchor + _playClock.elapsed;
            _error = tr('视频提前结束');
          });
          return;
        }
        setState(() {
          _ended = true;
          _playing = false;
          _position = _duration;
        });
        if (_shouldAdvance) unawaited(_prepare(episode: _episodeIndex + 1));
      }),
    ]);
  }

  bool get _shouldAdvance =>
      widget.active &&
      !_fullscreen &&
      _appActive &&
      !_userPaused &&
      _episodeIndex + 1 < (_detail?.episodes.length ?? 0);

  void _togglePlay() {
    if (_loading) return;
    if (_error != null || _ended) {
      _userPaused = false;
      unawaited(_prepare());
      return;
    }
    if (_player == null) return;
    _userPaused = !_userPaused;
    setState(() {});
    _syncPlay();
  }

  Future<void> _seek(double fraction) async {
    final player = _player;
    if (player == null || !_seekable) return;
    final generation = _generation;
    final target = Duration(
      milliseconds: (_duration.inMilliseconds * fraction).round(),
    );
    setState(() {
      _scrub = null;
      _position = target;
      _ended = false;
    });
    _seekAnchor = target;
    _playClock.reset();
    try {
      await player.seek(target);
    } catch (_) {
      if (_current(generation)) {
        _seekAnchor = player.state.position;
        setState(() => _position = _seekAnchor);
      }
    }
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    unawaited(_player?.setVolume(_muted ? 0 : 100).catchError((Object _) {}));
  }

  Future<void> _showFullScreen() async {
    final controller = _controller;
    if (controller == null || _loading || _error != null || _fullscreen) return;
    final generation = _generation;
    setState(() => _fullscreen = true);
    try {
      await Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute(
          builder: (context) => AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: Stack(
                fit: StackFit.expand,
                children: [
                  Video(
                    controller: controller,
                    controls: NoVideoControls,
                    pauseUponEnteringBackgroundMode: false,
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (_generation != generation ||
                          _ended ||
                          _error != null) {
                        return;
                      }
                      _togglePlay();
                    },
                  ),
                  Align(
                    alignment: Alignment.topLeft,
                    child: SafeArea(
                      child: BackButton(
                        color: Colors.white,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _fullscreen = false);
        _syncPlay();
      }
    }
  }

  Future<void> _episodes() async {
    final detail = _detail;
    if (detail == null || _loading) return;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: _surface,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .58,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.drama.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('共 {0} 集', [detail.episodes.length]),
                  style: const TextStyle(color: Colors.white70),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: GridView.builder(
                    shrinkWrap: true,
                    itemCount: detail.episodes.length,
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 80,
                          mainAxisExtent: 44,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemBuilder: (context, index) => Material(
                      color: index == _episodeIndex ? _gold : Colors.white12,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.pop(context, index),
                        child: Center(
                          child: Text(
                            detail.episodes[index].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: index == _episodeIndex
                                  ? Colors.black
                                  : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted && selected != null && selected != _episodeIndex) {
      _userPaused = false;
      await _prepare(episode: selected);
    }
  }

  Future<void> _pickQuality() async {
    final plan = _plan;
    if (plan == null || plan.qualities.length < 2 || _loading) return;
    final position = _position;
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final quality in plan.qualities)
              ListTile(
                title: Text('${quality}P'),
                selected: quality == plan.quality,
                onTap: () => Navigator.pop(context, quality),
              ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null || selected == plan.quality) return;
    _quality = selected;
    await _prepare(start: _ended ? Duration.zero : position);
  }

  void _openDetail() => unawaited(
    openPage<void>(
      context,
      (_) => DetailPage(store: widget.store, drama: widget.drama),
    ),
  );

  Future<void> _more() async {
    final detail = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: Text(tr('查看详情')),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: Text(tr('复制剧名')),
              onTap: () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (!mounted || detail == null) return;
    if (detail) {
      _openDetail();
    } else {
      await Clipboard.setData(ClipboardData(text: widget.drama.title));
    }
  }

  Future<void> _favorite() async {
    try {
      await widget.store.toggleFavorite(widget.drama);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final detail = _detail;
    final drama = detail == null
        ? widget.drama
        : widget.drama.merge(detail.drama);
    final episodeCount = detail?.episodes.length ?? drama.episodes;
    final durationMs = _duration.inMilliseconds;
    final fraction =
        _scrub ??
        (durationMs > 0
            ? (_position.inMilliseconds / durationMs).clamp(0.0, 1.0).toDouble()
            : 0.0);
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0xff1b1b1d)),
        RepaintBoundary(
          child: CoverBackdrop(
            drama: drama,
            sigma: 36,
            opacity: .72,
            overlay: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xaa141416), Color(0x551b1b1d), Color(0xdd1b1b1d)],
            ),
          ),
        ),
        if (_controller != null && !_fullscreen)
          Video(
            controller: _controller!,
            controls: NoVideoControls,
            fill: Colors.transparent,
            fit: _fill ? BoxFit.cover : BoxFit.contain,
            pauseUponEnteringBackgroundMode: false,
          ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _togglePlay,
          ),
        ),
        if (_error != null)
          Center(
            child: TextButton.icon(
              onPressed: _togglePlay,
              icon: const Icon(Icons.refresh_rounded, color: Colors.white),
              label: Text(
                tr('重试'),
                style: const TextStyle(color: Colors.white),
              ),
            ),
          )
        else if (_busy && widget.active)
          const Center(child: IgnorePointer(child: _ShortLoading()))
        else if (!_playing && (_hasFrame || _userPaused))
          const Center(
            child: IgnorePointer(
              child: Icon(
                Icons.play_arrow_rounded,
                size: 60,
                color: Colors.white70,
              ),
            ),
          ),
        if (plan != null && plan.quality > 0)
          Positioned(
            top: 0,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: _chip(
                label: plan.quality >= 1080
                    ? 'FHD'
                    : plan.quality >= 720
                    ? 'HD'
                    : 'SD',
                onTap: plan.qualities.length > 1 ? _pickQuality : null,
              ),
            ),
          ),
        Positioned(
          left: 16,
          right: 80,
          bottom: 112,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: _openDetail,
                child: Text(
                  drama.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    shadows: [Shadow(color: Colors.black87, blurRadius: 5)],
                  ),
                ),
              ),
              if (detail != null) ...[
                const SizedBox(height: 4),
                Text(
                  detail.episodes[_episodeIndex].label,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
              if (drama.tags.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final tag in drama.tags.take(4))
                      GestureDetector(
                        onTap: () => openSearch(
                          context,
                          widget.store,
                          SourceSite.byId(drama.source),
                          query: tag,
                        ),
                        child: Text(
                          '# $tag',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ] else if (drama.description.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  drama.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        Positioned(
          right: 12,
          bottom: 105,
          child: AnimatedBuilder(
            animation: widget.store,
            builder: (context, _) {
              final favorite = widget.store.isFavorite(widget.drama.id);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _action(
                    favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    favorite ? tr('已追') : tr('追剧'),
                    _favorite,
                    color: favorite ? _gold : Colors.white,
                  ),
                  const SizedBox(height: 8),
                  _action(Icons.more_horiz_rounded, tr('更多'), _more),
                ],
              );
            },
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 10,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_scrub case final preview?)
                Text(
                  '${_time(Duration(milliseconds: (durationMs * preview).round()))} / ${_time(_duration)}',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              SizedBox(
                height: 34,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 1.5,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 3.5,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 12,
                    ),
                  ),
                  child: Slider(
                    value: fraction,
                    onChanged: _seekable
                        ? (value) => setState(() => _scrub = value)
                        : null,
                    onChangeEnd: _seekable
                        ? (value) => unawaited(_seek(value))
                        : null,
                    activeColor: Colors.white,
                    inactiveColor: Colors.white24,
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: _chip(
                      icon: Icons.format_list_bulleted_rounded,
                      label: episodeCount > 0
                          ? tr('选集 · 全{0}集', [episodeCount])
                          : tr('选集'),
                      endIcon: Icons.keyboard_arrow_up_rounded,
                      onTap: detail != null && !_loading ? _episodes : null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _chip(
                    icon: _muted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    tooltip: _muted ? tr('开启声音') : tr('静音'),
                    onTap: _toggleMute,
                  ),
                  const SizedBox(width: 8),
                  _chip(
                    icon: Icons.swap_vert_rounded,
                    tooltip: _fill ? tr('完整显示') : tr('铺满画面'),
                    color: _fill ? _gold : Colors.white,
                    onTap: () => setState(() => _fill = !_fill),
                  ),
                  const SizedBox(width: 8),
                  _chip(
                    icon: Icons.fullscreen_rounded,
                    tooltip: tr('全屏'),
                    onTap: _hasFrame && !_loading ? _showFullScreen : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _time(Duration value) {
    final seconds = value.inSeconds;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _action(
    IconData icon,
    String label,
    VoidCallback onTap, {
    Color color = Colors.white,
  }) => Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 57,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 26,
              color: color,
              shadows: const [Shadow(color: Colors.black87, blurRadius: 4)],
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _chip({
    IconData? icon,
    String? label,
    String? tooltip,
    IconData? endIcon,
    Color color = Colors.white,
    VoidCallback? onTap,
  }) {
    final border = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(15),
      side: const BorderSide(color: Colors.white24),
    );
    final action = Material(
      color: const Color(0xb9212125),
      shape: border,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 44,
          width: label == null ? 44 : null,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) Icon(icon, size: 20, color: color),
                if (icon != null && label != null) const SizedBox(width: 8),
                if (label != null && endIcon == null)
                  Text(
                    label,
                    style: TextStyle(
                      color: color,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (label != null && endIcon != null)
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                if (endIcon != null) Icon(endIcon, size: 18, color: color),
              ],
            ),
          ),
        ),
      ),
    );
    return tooltip == null ? action : Tooltip(message: tooltip, child: action);
  }
}

class _ShortLoading extends StatefulWidget {
  const _ShortLoading();

  @override
  State<_ShortLoading> createState() => _ShortLoadingState();
}

class _ShortLoadingState extends State<_ShortLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  )..repeat();

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: tr('正在加载'),
    child: AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              width: 5,
              height: 5,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(
                  alpha:
                      .25 +
                      .75 *
                          (1 -
                              ((_pulse.value * 3 - i) % 3 - 1)
                                  .abs()
                                  .clamp(0.0, 1.0)
                                  .toDouble()),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
