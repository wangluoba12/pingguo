import 'dart:async';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'core_bridge.dart';
import 'models.dart';

/// 启动期预热：在启动页/初始化等待期间并行拉首屏数据并预缓冲首个视频，
/// 让短剧页首次出现时直接命中缓存并复用已缓冲的播放器，实现"启动完即可播"。
class FeedWarmup {
  FeedWarmup._();
  static final FeedWarmup instance = FeedWarmup._();

  CatalogPage? _catalog;
  Player? _player;
  VideoController? _controller;
  PlaybackPlan? _plan;
  DramaDetail? _detail;
  Future<void>? _running;
  bool _consumed = false;

  /// 由 main 在 repository.initialize() 之后 fire-and-forget 调用。
  Future<void> warm(AppRepository repo) {
    final running = _running;
    if (running != null) return running;
    _running = _warm(repo).catchError((Object _) {});
    return _running!;
  }

  Future<void> _warm(AppRepository repo) async {
    // 首屏推荐频道：与短剧页首屏同参数，结果可直接交付，避免重复请求。
    late final CatalogPage page;
    try {
      page = await repo.catalog(
        'hongguo',
        category: '',
        page: 1,
        force: true,
        lane: 'short-feed-推荐',
      );
    } catch (_) {
      return;
    }
    if (page.items.isEmpty) return;
    _catalog = page;

    // 预解析第一剧的第一集，拿 m3u8 后预 open 一个 Player 缓冲首帧。
    final first = page.items.first;
    try {
      final detail = await repo.detail(first);
      if (detail.episodes.isEmpty) return;
      final plan = await repo.resolve(
        first,
        detail.episodes.first,
        quality: 0,
      );
      if (plan.url.isEmpty) return;
      _detail = detail;
      _plan = plan;
      final player = Player(
        configuration: const PlayerConfiguration(bufferSize: 96 * 1024 * 1024),
      );
      final controller = VideoController(player);
      await configureWarmPlayer(player, plan);
      await player.open(
        Media(plan.url, httpHeaders: plan.headers),
        play: false,
      );
      _player = player;
      _controller = controller;
    } catch (_) {
      // 预缓冲失败不影响数据预热结果。
      await disposePlayer();
    }
  }

  /// 等待预热阶段结束（有超时上限），供首屏卡片在取播放器前对齐时序。
  Future<void> ensureReady() {
    final running = _running;
    if (running == null) return Future<void>.value();
    return running.timeout(
      const Duration(seconds: 4),
      onTimeout: () {},
    );
  }

  bool get hasCatalog => _catalog != null;

  /// 短剧页首屏取缓存，只交付一次。
  CatalogPage? takeCatalog() {
    if (_consumed || _catalog == null) return null;
    _consumed = true;
    return _catalog;
  }

  bool get hasPlayer => _player != null;

  /// 首个卡片取预热播放器，同时交出 detail/plan 避免重复解析。
  ({Player player, VideoController controller, PlaybackPlan plan, DramaDetail detail})?
  takePlayer() {
    final player = _player;
    final controller = _controller;
    final plan = _plan;
    final detail = _detail;
    if (player == null || controller == null || plan == null || detail == null) {
      return null;
    }
    _player = null;
    _controller = null;
    return (player: player, controller: controller, plan: plan, detail: detail);
  }

  Future<void> disposePlayer() async {
    final player = _player;
    _player = null;
    _controller = null;
    _plan = null;
    _detail = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {}
    }
  }

  void reset() {
    _catalog = null;
    _consumed = false;
    _running = null;
  }
}

Future<void> configureWarmPlayer(Player player, PlaybackPlan plan) async {
  final platform = player.platform;
  if (platform is! NativePlayer) return;
  try {
    await platform.setProperty('demuxer-lavf-o', [
      'seg_max_retry=3',
      'strict=experimental',
      'allowed_extensions=ALL',
      plan.local
          ? 'protocol_whitelist=[file,crypto,data]'
          : 'protocol_whitelist=[http,https,tcp,tls,crypto,data,file]',
      if (plan.decryptionKey.isNotEmpty)
        'decryption_key=${plan.decryptionKey}',
    ].join(','));
    await platform.setProperty('cache-secs', '30');
    await platform.setProperty('demuxer-readahead-secs', '30');
    await platform.setProperty('cache-backbuffer', '65536');
    await platform.setProperty('hr-seek', 'no');
    await platform.setProperty('hr-seek-framedrop', 'yes');
  } catch (_) {}
}
