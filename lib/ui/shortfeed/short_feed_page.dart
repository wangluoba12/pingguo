import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../player/audio_artwork.dart';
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
  bool _more = false;
  String _error = '';
  int _active = 0;
  int _nextPage = 1;
  String? _sourceId;

  String get _source {
    if (_sourceId != null) return _sourceId!;
    if (SourceSite.isAvailable(hongguoSourceId)) return hongguoSourceId;
    final sites = SourceSite.values;
    return sites.isEmpty ? '' : sites.first.id;
  }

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

  String get _source {
    if (SourceSite.isAvailable(hongguoSourceId)) return hongguoSourceId;
    final sites = SourceSite.values;
    return sites.isEmpty ? '' : sites.first.id;
  }

  Future<void> _load({bool more = false}) async {
    if (_loading || (_more && !more)) return;
    setState(() {
      if (more) {
        _more = true;
      } else {
        _loading = true;
        _error = '';
      }
    });
    try {
      final source = _source;
      if (source.isEmpty) {
        setState(() => _error = tr('暂无可用站源'));
        return;
      }
      _sourceId = source;
      final result = await _repo.catalog(source, page: more ? _nextPage : 1, force: !more);
      if (!mounted) return;
      setState(() {
        if (more) {
          for (final item in result.items) {
            if (!_items.any((d) => d.id == item.id)) _items.add(item);
          }
        } else {
          _items
            ..clear()
            ..addAll(result.items);
        }
        _more = result.hasMore;
        _nextPage = result.page + 1;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onPageChanged(int index) {
    setState(() => _active = index);
    if (index >= _items.length - 3 && _more) _load(more: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_items.isEmpty)
            _empty()
          else
            PageView.builder(
              controller: _pager,
              scrollDirection: Axis.vertical,
              itemCount: _items.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) => _ShortItem(
                key: ValueKey(_items[index].id),
                drama: _items[index],
                repo: _repo,
                active: index == _active,
              ),
            ),
          Positioned(top: 0, left: 0, right: 0, child: _topBar()),
        ],
      ),
    );
  }

  Widget _topBar() => Container(
        height: 56,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x99000000), Colors.transparent],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Text(
                  tr('短剧'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _empty() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    if (_error.isNotEmpty) {
      return Center(
        child: StatusView(
          title: tr('短剧'),
          message: _error,
          action: tr('重试'),
          onAction: () => _load(),
        ),
      );
    }
    return Center(child: StatusView(title: tr('短剧'), message: tr('暂无短剧')));
  }
}

class _ShortItem extends StatefulWidget {
  const _ShortItem({
    super.key,
    required this.drama,
    required this.repo,
    required this.active,
  });
  final Drama drama;
  final AppRepository repo;
  final bool active;

  @override
  State<_ShortItem> createState() => _ShortItemState();
}

class _ShortItemState extends State<_ShortItem> {
  Player? _player;
  VideoController? _controller;
  StreamSubscription? _endSub;
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.active) _prepare();
  }

  @override
  void didUpdateWidget(covariant _ShortItem old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _prepare();
    } else if (!widget.active && old.active) {
      _player?.pause();
    }
  }

  @override
  void dispose() {
    _endSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    if (_player != null) {
      await _player!.play();
      return;
    }
    try {
      final detail = await widget.repo.detail(widget.drama);
      if (!mounted || detail.episodes.isEmpty) {
        if (mounted) setState(() => _error = tr('暂无可播放剧集'));
        return;
      }
      final episode = detail.episodes.first;
      final plan = await widget.repo.resolve(widget.drama, episode);
      if (!mounted || plan.url.isEmpty) {
        if (mounted) setState(() => _error = tr('播放地址不可用'));
        return;
      }
      final player = Player(configuration: const PlayerConfiguration());
      final controller = VideoController(player);
      _player = player;
      _controller = controller;
      _endSub = player.stream.completed.listen((completed) {
        if (completed) player.seek(const Duration(seconds: 0));
      });
      await player.open(Media(plan.url, httpHeaders: plan.headers));
      await player.setPlaylistMode(PlaylistMode.loop);
      if (!mounted) return;
      setState(() => _ready = true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = _controller != null && _error == null
        ? SizedBox.expand(
            child: Video(
              controller: _controller!,
              controls: NoVideoControls,
              fill: Colors.black,
              fit: BoxFit.cover,
              pauseUponEnteringBackgroundMode: true,
            ),
          )
        : AudioArtwork(drama: widget.drama);

    return GestureDetector(
      onTap: () {
        final player = _player;
        if (player == null) return;
        if (player.state.playing) {
          player.pause();
        } else {
          player.play();
        }
        setState(() {});
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          video,
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ),
            )
          else if (!_ready)
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          _info(),
        ],
      ),
    );
  }

  Widget _info() => Positioned(
        left: 16,
        right: 16,
        bottom: 28,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.drama.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
              ),
            ),
            const SizedBox(height: 6),
            if (widget.drama.description.isNotEmpty)
              Text(
                widget.drama.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                ),
              ),
          ],
        ),
      );
}
