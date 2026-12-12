import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app_language.dart';
import '../../core_bridge.dart';
import '../../danmaku_controller.dart';
import '../../danmaku_style.dart';
import '../../feed_warmup.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../detail/detail_page.dart';
import '../explore/source_actions.dart';
import '../shell/app_shell.dart';
import '../player/danmaku_overlay.dart';
import '../widgets/cover_backdrop.dart';
import '../widgets/cover_image.dart';
import '../widgets/status_view.dart';

const _headerHeight = 44.0;
const _headerInset = 14.0;

enum _ShortChannel {
  comic('漫剧', 'comic_series', '漫剧'),
  liveAction('真人剧', 'short_play', '真人剧'),
  recommended('推荐', '', '');

  const _ShortChannel(this.title, this.category, this.categoryName);
  final String title;
  final String category;
  final String categoryName;
}

class ShortFeedPage extends StatefulWidget {
  const ShortFeedPage({
    super.key,
    required this.store,
    this.expanded = false,
    this.onExpand,
  });
  final bool expanded;
  final ValueChanged<bool>? onExpand;
  final LocalStore store;

  @override
  ShortFeedPageState createState() => ShortFeedPageState();
}

class ShortFeedPageState extends State<ShortFeedPage> {
  late final AppRepository _repo = AppScope.of(context).repository;
  final PageController _pager = PageController(keepPage: false);
  final _query = TextEditingController();
  Timer? _debounce;
  int _searchRevision = 0;
  bool _searchOpen = false;
  _ShortChannel _channel = _ShortChannel.recommended;
  int _feedRevision = 0;
  int _feedViewRevision = 0;
  int _nextPage = 1;
  final _lastShown = <_ShortChannel, String>{};
  final _channelCache = <_ShortChannel, _ChannelSnapshot>{};
  final _feedPreferences = SharedPreferencesAsync();
  final _openedChannels = <_ShortChannel>{};
  double _headerPullDistance = 0;
  bool _pulling = false;
  bool _refreshing = false;
  double _channelTravel = 0;

  void _switchChannelBySwipe() {
    final travel = _channelTravel;
    setState(() => _channelTravel = 0);
    if (travel.abs() < 48) return;
    final values = _ShortChannel.values;
    final next = (_channel.index + (travel < 0 ? 1 : -1)) % values.length;
    final target = values[(next + values.length) % values.length];
    if (target == _channel) return;
    unawaited(_refreshChannel(target));
  }

  Future<void> refresh() {
    if (_searchOpen) _closeSearch();
    return _refreshChannel(_channel);
  }

  Future<void> _refreshChannel(_ShortChannel channel) async {
    final changed = _channel != channel;
    final isRefresh = !changed;
    await _repo.cancelShortFeed();
    if (!mounted) return;
    if (_active >= 0 && _active < _items.length) {
      _lastShown[_channel] = _items[_active].id;
      if (changed) {
        _channelCache[_channel] = _ChannelSnapshot(
          items: List<Drama>.from(_items),
          index: _active,
          nextPage: _nextPage,
          hasMore: _hasMore,
        );
      }
    }
    final cached = changed ? _channelCache[channel] : null;
    if (cached != null && cached.items.isNotEmpty) {
      setState(() {
        _channel = channel;
        _items
          ..clear()
          ..addAll(cached.items);
        _active = cached.index.clamp(0, _items.length - 1);
        _nextPage = cached.nextPage;
        _hasMore = cached.hasMore;
        _feedViewRevision++;
        _loading = false;
        _loadingMore = false;
        _error = '';
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pager.hasClients) {
          _pager.jumpToPage(_active);
        }
      });
      return;
    }
    setState(() {
      _channel = channel;
      _feedRevision++;
      _loading = false;
      _loadingMore = false;
      if (changed) {
        _active = 0;
        _items.clear();
        _nextPage = 1;
        _hasMore = false;
      }
    });
    final revision = _feedRevision;
    setState(() => _refreshing = true);
    final refreshed = await _load();
    if (mounted) setState(() => _refreshing = false);
    if (!mounted ||
        revision != _feedRevision ||
        !ShellTabActivity.of(context)) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(tr(refreshed ? '已刷新短剧' : '刷新失败，暂未换到新短剧')),
        duration: const Duration(milliseconds: 1500),
      ),
    );
  }

  bool _searchBusy = false;
  bool _searchError = false;
  List<Drama> _matches = const [];

  void _searchChanged(String input) {
    _debounce?.cancel();
    final revision = ++_searchRevision;
    final query = input.trim();
    setState(() {
      _searchBusy = query.isNotEmpty;
      _searchError = false;
      _matches = const [];
    });
    if (query.isNotEmpty) {
      _debounce = Timer(
        const Duration(milliseconds: 120),
        () => unawaited(_search(query, revision)),
      );
    }
  }

  Future<void> _search(String query, int revision) async {
    try {
      final page = await _repo.catalog(
        'hongguo',
        query: query,
        lane: 'short-feed',
      );
      if (!mounted || revision != _searchRevision) return;
      final seen = <String>{};
      setState(() {
        _matches = page.items
            .where((item) => item.source == 'hongguo' && seen.add(item.id))
            .toList();
        _searchBusy = false;
      });
    } catch (_) {
      if (!mounted || revision != _searchRevision) return;
      setState(() {
        _searchError = true;
        _searchBusy = false;
      });
    }
  }

  void _closeSearch() {
    _debounce?.cancel();
    _searchRevision++;
    FocusScope.of(context).unfocus();
    _query.clear();
    setState(() {
      _searchOpen = false;
      _matches = const [];
    });
  }

  void _selectResult(Drama drama) {
    var index = _items.indexWhere((item) => item.id == drama.id);
    if (index < 0) {
      index = _items.length;
      _items.add(drama);
    }
    _active = index;
    _closeSearch();
    // 新增剧集后 PageView 的 itemCount 变了，直接 jumpToPage 常落在旧位置，
    // 需要滑一下才触发渲染。用新 key 重建 PageView 并从选中项开始，保证立即显示。
    setState(() => _feedViewRevision++);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _pager.jumpToPage(index);
      }
    });
  }

  final List<Drama> _items = [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String _error = '';
  bool _moreError = false;
  int _moreFailedPage = 0;
  int _active = 0;
  bool _initialized = false;
  bool _swipeEpisodes = false;
  final _options = _ShortPlaybackOptions();

  void _moveDrama(int direction) {
    final target = _active + direction;
    if (!_pager.hasClients || target < 0 || target >= _items.length) return;
    unawaited(
      _pager.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized || !ShellTabActivity.of(context)) return;
    _initialized = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _pager.dispose();
    super.dispose();
  }

  Future<bool> _load({bool more = false}) async {
    if (_loading || _loadingMore || (more && !_hasMore)) {
      return false;
    }
    final revision = _feedRevision;
    final channel = _channel;
    final page = more ? _nextPage : 1;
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
      Future<CatalogPage> request() => _repo.catalog(
        'hongguo',
        category: channel.category,
        page: page,
        force: !more,
        lane: 'short-feed-${channel.name}',
      );
      CatalogPage result;
      final canUseWarm = !more && channel == _ShortChannel.recommended;
      if (canUseWarm) await FeedWarmup.instance.ensureReady();
      if (!mounted || revision != _feedRevision) return false;
      final warmed = canUseWarm ? FeedWarmup.instance.takeCatalog() : null;
      if (warmed != null && warmed.items.isNotEmpty) {
        result = warmed;
      } else {
        try {
          result = await request();
        } catch (error) {
          if (more || !error.toString().contains('context canceled')) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 350));
          if (!mounted || revision != _feedRevision) return false;
          result = await request();
        }
      }
      if (!mounted || revision != _feedRevision) return false;
      if (!more && _items.isNotEmpty && !result.fresh) return false;
      final seen = <String>{
        if (more)
          for (final item in _items) item.id,
      };
      List<Drama> unique(CatalogPage data) => data.items
          .where((item) => item.source == 'hongguo' && seen.add(item.id))
          .toList();
      final batch = unique(result);
      final preferenceKey = 'short_feed_first_${channel.name}';
      String? previous;
      var nextPage = page + 1;
      if (!more) {
        final firstOpen = !_openedChannels.contains(channel);
        previous = _lastShown[channel];
        if (firstOpen) {
          try {
            previous = await _feedPreferences.getString(preferenceKey);
          } catch (_) {}
        }
        if (!mounted || revision != _feedRevision) return false;
        if (result.hasMore && result.fresh && batch.length < 2) {
          try {
            final moreResult = await _repo.catalog(
              'hongguo',
              category: channel.category,
              page: nextPage,
              lane: 'short-feed-${channel.name}',
            );
            if (!mounted || revision != _feedRevision) return false;
            if (moreResult.fresh) {
              batch.addAll(unique(moreResult));
              result = moreResult;
              nextPage++;
            }
          } catch (_) {}
        }
        if (!mounted || revision != _feedRevision) return false;
        if (batch.isEmpty) {
          if (_items.isEmpty) setState(() => _error = tr('暂无可刷新的短剧，请重试'));
          return false;
        }
        if (_items.isNotEmpty &&
            batch.length == 1 &&
            batch.first.id == previous) {
          return false;
        }
        batch.shuffle();
        if (batch.length > 1 && batch.first.id == previous) {
          batch.add(batch.removeAt(0));
        }
        if (firstOpen) {
          _openedChannels.add(channel);
          unawaited(
            _feedPreferences
                .setString(preferenceKey, batch.first.id)
                .catchError((Object _) {}),
          );
        }
      }
      setState(() {
        if (!more) {
          _items.clear();
          _active = 0;
          _feedViewRevision++;
        }
        _items.addAll(batch);
        _hasMore = result.hasMore;
        _nextPage = nextPage;
        _moreError = false;
      });
      return result.fresh &&
          (more || (batch.isNotEmpty && batch.first.id != previous));
    } catch (_) {
      if (mounted && revision == _feedRevision) {
        setState(() {
          if (more) {
            _moreError = true;
            _moreFailedPage = page;
          } else {
            _error = tr('短剧加载失败，请重试');
          }
        });
      }
      return false;
    } finally {
      if (mounted && revision == _feedRevision) {
        setState(() {
          if (more) {
            _loadingMore = false;
          } else {
            _loading = false;
          }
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
      child: MediaQuery(
        data: MediaQuery.of(context).copyWith(viewInsets: EdgeInsets.zero),
        child: Scaffold(
        resizeToAvoidBottomInset: false,
        backgroundColor: const Color(0xff1b1b1d),
        body: Stack(
          fit: StackFit.expand,
          children: [
            RefreshIndicator(
              onRefresh: refresh,
              notificationPredicate: (notification) =>
                  notification.depth == 0 && !_swipeEpisodes,
              edgeOffset: widget.expanded
                  ? 0
                  : MediaQuery.paddingOf(context).top + _headerHeight,
              color: Colors.white,
              backgroundColor: const Color(0xff242428),
              child: _items.isEmpty
                  ? CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(
                        parent: ClampingScrollPhysics(),
                      ),
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _empty(),
                        ),
                      ],
                    )
                  : GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: widget.expanded
                          ? null
                          : (_) => setState(() => _channelTravel = 0),
                      onHorizontalDragUpdate: widget.expanded
                          ? null
                          : (event) => setState(() {
                              _channelTravel =
                                  (_channelTravel + (event.primaryDelta ?? 0))
                                      .clamp(
                                        -MediaQuery.sizeOf(context).width * .6,
                                        MediaQuery.sizeOf(context).width * .6,
                                      );
                            }),
                      onHorizontalDragEnd: widget.expanded
                          ? null
                          : (_) => _switchChannelBySwipe(),
                      child: AnimatedContainer(
                        duration: _channelTravel == 0
                            ? const Duration(milliseconds: 240)
                            : Duration.zero,
                        curve: Curves.easeOutCubic,
                        transform: Matrix4.translationValues(
                          _channelTravel * .32,
                          0,
                          0,
                        ),
                        child: PageView.builder(
                          key: ValueKey(_feedViewRevision),
                          controller: _pager,
                          scrollDirection: Axis.vertical,
                          physics: _swipeEpisodes
                              ? const NeverScrollableScrollPhysics()
                              : const AlwaysScrollableScrollPhysics(
                                  parent: ClampingScrollPhysics(),
                                ),
                          itemCount: _items.length,
                          onPageChanged: (index) {
                            setState(() => _active = index);
                            if (index < _items.length - 3 || !_hasMore) return;
                            if (_moreError && _moreFailedPage != _nextPage) {
                              setState(() => _moreError = false);
                            }
                            unawaited(_load(more: true));
                          },
                          itemBuilder: (context, index) => _ShortItem(
                            key: ValueKey(_items[index].id),
                            drama: _items[index],
                            repo: _repo,
                            store: widget.store,
                            active: visible && index == _active,
                            expanded: widget.expanded,
                            onExpand: widget.onExpand,
                            swipeEpisodes: _swipeEpisodes,
                            onSwipeMode: () => setState(
                              () => _swipeEpisodes = !_swipeEpisodes,
                            ),
                            onMoveDrama: _moveDrama,
                            onPullRefresh: index == 0 ? refresh : null,
                            loadingMore:
                                index == _items.length - 1 && _loadingMore,
                            footer: index == _items.length - 1
                                ? (_moreError
                                      ? tr('加载失败，上滑重试')
                                      : (_hasMore ? '' : tr('没有更多了')))
                                : '',
                            options: _options,
                            related: _items
                                .where((item) => item.id != _items[index].id)
                                .take(8)
                                .toList(),
                          ),
                        ),
                      ),
                    ),
            ),
            if (!widget.expanded && _searchOpen)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _closeSearch,
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
            if (!widget.expanded)
              Positioned(
                top: 0,
                left: _headerInset,
                right: _headerInset,
                child: SafeArea(
                  bottom: false,
                  child: _searchOpen ? _searchBar() : _channelBar(),
                ),
              ),
            if (!widget.expanded &&
                _searchOpen &&
                _query.text.trim().isNotEmpty)
              Positioned(
                top: MediaQuery.paddingOf(context).top + _headerHeight + 8,
                bottom: 0,
                left: _headerInset,
                right: _headerInset,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _searchPanel(),
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _channelBar() => SizedBox(
    height: _headerHeight,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (_) {
        _headerPullDistance = 0;
        setState(() => _pulling = true);
      },
      onVerticalDragUpdate: (event) {
        final next = (_headerPullDistance + (event.primaryDelta ?? 0)).clamp(
          0.0,
          96.0,
        );
        if (next == _headerPullDistance) return;
        setState(() => _headerPullDistance = next);
      },
      onVerticalDragEnd: (_) {
        final trigger = _headerPullDistance >= 36;
        setState(() {
          _pulling = false;
          _headerPullDistance = 0;
        });
        if (trigger) unawaited(refresh());
      },
      onVerticalDragCancel: () => setState(() {
        _pulling = false;
        _headerPullDistance = 0;
      }),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedContainer(
            duration: _pulling
                ? Duration.zero
                : const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            transform:
                Matrix4.translationValues(0, _headerPullDistance * .55, 0)
                  ..scaleByDouble(
                    1 + _headerPullDistance / 900,
                    1 + _headerPullDistance / 900,
                    1,
                    1,
                  ),
            transformAlignment: Alignment.center,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 48),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 240),
                      child: Row(
                        children: [
                          for (final channel in _ShortChannel.values)
                            Expanded(child: _channelButton(channel)),
                        ],
                      ),
                    ),
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  alignment: Alignment.topCenter,
                  child: _pulling && _headerPullDistance > 0
                      ? Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 9,
                                height: 9,
                                child: CircularProgressIndicator(
                                  value: (_headerPullDistance / 36).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                  strokeWidth: 1.6,
                                  valueColor: AlwaysStoppedAnimation(
                                    _headerPullDistance >= 36
                                        ? Colors.white
                                        : Colors.white60,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _headerPullDistance >= 36
                                    ? tr('松开刷新')
                                    : tr('下拉刷新'),
                                style: TextStyle(
                                  color: _headerPullDistance >= 36
                                      ? Colors.white
                                      : Colors.white60,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  shadows: const [
                                    Shadow(
                                      color: Colors.black87,
                                      blurRadius: 4,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        )
                      : _refreshing
                      ? Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(
                                width: 9,
                                height: 9,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  valueColor: AlwaysStoppedAnimation(
                                    Colors.white70,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                tr('正在刷新'),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  shadows: [
                                    Shadow(color: Colors.black87, blurRadius: 4),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: 48,
              child: IconButton(
                tooltip: tr('搜索红果短剧'),
                onPressed: () => setState(() => _searchOpen = true),
                icon: const Icon(
                  Icons.search_rounded,
                  color: Colors.white,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _channelButton(_ShortChannel channel) {
    final selected = _channel == channel;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: () => unawaited(_refreshChannel(channel)),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        overlayColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.pressed) ? Colors.transparent : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              tr(channel.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white60,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                fontSize: 16,
                shadows: const [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
            ),
            const SizedBox(height: 4),
            Container(
              width: 16,
              height: 2,
              decoration: BoxDecoration(
                color: selected ? Colors.white : Colors.transparent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchBar() => Material(
    color: _searchOpen ? const Color(0xff242428) : const Color(0xb9212125),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: const BorderSide(color: Colors.white30),
    ),
    clipBehavior: Clip.antiAlias,
    child: SizedBox(
      height: _headerHeight,
      child: TextField(
        controller: _query,
        autofocus: true,
        onChanged: _searchChanged,
        onTapOutside: (_) {},
        textInputAction: TextInputAction.search,
        style: const TextStyle(color: Colors.white, fontSize: 14),
        cursorColor: Colors.white,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.only(right: 12),
          hintText: tr('搜索红果短剧'),
          hintStyle: const TextStyle(color: Colors.white70, fontSize: 14),
          prefixIcon: const Icon(
            Icons.search_rounded,
            color: Colors.white,
            size: 20,
          ),
          suffixIcon: _searchOpen
              ? IconButton(
                  onPressed: _closeSearch,
                  tooltip: tr('关闭'),
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white70,
                    size: 18,
                  ),
                )
              : null,
        ),
      ),
    ),
  );

  Widget _searchPanel() => Material(
    color: const Color(0xff242428),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(18),
      side: const BorderSide(color: Colors.white24),
    ),
    clipBehavior: Clip.antiAlias,
    child: _matches.isNotEmpty
        ? ListView.separated(
            padding: EdgeInsets.zero,
            primary: false,
            shrinkWrap: true,
            itemCount: _matches.length,
            separatorBuilder: (_, _) =>
                const Divider(height: 1, color: Colors.white12),
            itemBuilder: (context, index) {
              final item = _matches[index];
              return ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 52,
                    height: 70,
                    child: CoverImage(
                      key: ValueKey('search-${item.id}'),
                      drama: item,
                      repository: _repo,
                      placeholder: const ColoredBox(color: Color(0xff3a3a3e)),
                      retryable: false,
                    ),
                  ),
                ),
                title: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                subtitle: Text(
                  item.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: const Icon(
                  Icons.play_circle_outline_rounded,
                  color: Colors.white70,
                ),
                onTap: () => _selectResult(item),
              );
            },
          )
        : SizedBox(
            width: double.infinity,
            height: 58,
            child: Center(
              child: _searchBusy
                  ? const _ShortLoading()
                  : _searchError
                  ? TextButton(
                      onPressed: () => _searchChanged(_query.text),
                      child: Text(
                        tr('搜索失败，点击重试'),
                        style: const TextStyle(color: Colors.white),
                      ),
                    )
                  : Text(
                      tr('没有找到相关短剧'),
                      style: const TextStyle(color: Colors.white70),
                    ),
            ),
          ),
  );

  Widget _empty() {
    if (_loading) return const Center(child: _ShortLoading());
    return Center(
      child: Theme(
        data: ThemeData.dark(),
        child: StatusView(
          title: tr('短剧'),
          message: _error.isNotEmpty ? _error : tr('暂无短剧'),
          action: _error.isEmpty ? null : tr('重试'),
          onAction: _error.isEmpty ? null : () => _load(),
        ),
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
    required this.expanded,
    required this.onExpand,
    required this.swipeEpisodes,
    required this.onSwipeMode,
    required this.onMoveDrama,
    this.onPullRefresh,
    this.loadingMore = false,
    this.footer = '',
    required this.options,
    required this.related,
  });
  final Drama drama;
  final AppRepository repo;
  final LocalStore store;
  final bool active;
  final bool expanded;
  final ValueChanged<bool>? onExpand;
  final bool swipeEpisodes;
  final VoidCallback onSwipeMode;
  final ValueChanged<int> onMoveDrama;
  final Future<void> Function()? onPullRefresh;
  final bool loadingMore;
  final String footer;
  final _ShortPlaybackOptions options;
  final List<Drama> related;

  @override
  State<_ShortItem> createState() => _ShortItemState();
}

class _ShortItemState extends State<_ShortItem> with WidgetsBindingObserver {
  static const _gold = Color(0xfff2cb74);
  static const _tailTolerance = Duration(seconds: 2);
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _playClock = Stopwatch();
  late final _danmaku = DanmakuController(widget.repo);
  Player? _player;
  VideoController? _controller;
  VideoController? _qualityPreview;
  bool _qualityMenu = false;
  bool _switchingQuality = false;
  bool _sheetOpen = false;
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
  double _verticalTravel = 0;
  double _horizontalTravel = 0;
  double _ratedMillis = 0;
  double _rateBeforeLongPress = 1.0;
  bool _longPressSpeeding = false;
  static const _longPressRate = 1.5;
  int _resurfaceGeneration = 0;
  bool _retried = false;
  int _episodeIndex = 0;
  int _quality = 0;
  int _generation = 0;
  String? _error;

  bool get _visible => widget.active || _sheetOpen;
  Duration get _elapsedMedia => Duration(
    milliseconds:
        (_ratedMillis + _playClock.elapsedMilliseconds * widget.options.rate)
            .round(),
  );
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
    _applyDanmakuSettings();
    if (widget.active) unawaited(_prepare());
  }

  @override
  void didUpdateWidget(covariant _ShortItem old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (!widget.active) _qualityMenu = false;
    _applyDanmakuSettings();
    _syncDanmaku();
    if (widget.active && _player == null && !_loading && _error == null) {
      unawaited(_prepare());
      return;
    }
    if (widget.active && !old.active && _player != null) {
      // 从其它界面切回：surface 重建会先绘出旧帧/半帧（马赛克），
      // 先用封面盖住，等播放器重新输出一帧完整画面后再揭开。
      final generation = ++_resurfaceGeneration;
      final controller = _controller;
      if (controller != null) {
        setState(() => _hasFrame = false);
        unawaited(_revealAfterResurface(controller, generation));
      }
    }
    _syncPlay();
  }

  /// surface 重建后等到真正渲染出新帧再揭开封面。
  Future<void> _revealAfterResurface(
    VideoController controller,
    int generation,
  ) async {
    final player = _player;
    final started = DateTime.now();
    var revealed = false;
    void reveal() {
      if (mounted && !revealed && generation == _resurfaceGeneration) {
        revealed = true;
        setState(() => _hasFrame = true);
        _syncDanmaku();
      }
    }
    // 暂停态下解码器不会主动出帧：短暂播放一小段逼它输出当前画面，再回到暂停。
    if (player != null && !player.state.playing) {
      try {
        await player.play();
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (mounted && generation == _resurfaceGeneration && !_shouldPlay) {
          await player.pause();
        }
      } catch (_) {}
    }
    // 等新帧真正画到屏幕上，最多等 1.5 秒。
    try {
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(milliseconds: 1500),
      );
    } catch (_) {}
    if (!mounted || generation != _resurfaceGeneration) return;
    final elapsed = DateTime.now().difference(started);
    if (elapsed < const Duration(milliseconds: 400)) {
      await Future<void>.delayed(const Duration(milliseconds: 400) - elapsed);
    }
    reveal();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncDanmaku();
    _syncPlay();
  }

  void _applyDanmakuSettings() {
    final prefs = widget.store.playbackPreferences;
    _danmaku.setEnabled(widget.options.danmaku ?? prefs.danmaku);
    _danmaku.setBlockedWords(prefs.danmakuWords);
    _danmaku.setMergeWindow(prefs.danmakuMerge);
  }

  void _syncDanmaku() => _danmaku.update(
    position: _position,
    duration: _duration,
    speed: widget.options.rate,
    playing: _playing && !_userPaused,
    buffering: _buffering || _loading,
    foreground: _visible && _appActive,
    available: _hasFrame && !_ended && _error == null,
  );

  void _toggleDanmaku() {
    final enabled =
        !(widget.options.danmaku ?? widget.store.playbackPreferences.danmaku);
    setState(() => widget.options.danmaku = enabled);
    _applyDanmakuSettings();
    _syncDanmaku();
    if (enabled && _plan != null && !_danmaku.supported) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(tr('本集暂不支持弹幕'))));
    }
  }

  void _recordWatch() {
    final detail = _detail;
    final episodes = detail?.episodes;
    if (episodes == null ||
        episodes.isEmpty ||
        _episodeIndex >= episodes.length) {
      return;
    }
    unawaited(
      widget.store
          .saveWatch(
            WatchEntry(
              drama: widget.drama.merge(detail!.drama),
              episode: episodes[_episodeIndex].number,
              position: 0,
              duration: 0,
              updatedAt: DateTime.now(),
            ),
            quiet: true,
          )
          .catchError((Object _) {}),
    );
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
    _danmaku.setPlan(null);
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
    _danmaku.dispose();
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
    _qualityMenu = false;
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
    _ratedMillis = 0;
    _playClock
      ..stop()
      ..reset();
    try {
      await _detachPlayer();
      if (!_current(generation)) return;
      final canWarm = !retry && _episodeIndex == 0 && start == Duration.zero;
      if (canWarm) await FeedWarmup.instance.ensureReady();
      if (!_current(generation)) return;
      final warmed = canWarm ? FeedWarmup.instance.takePlayer() : null;
      final bool warmedMatches = warmed != null &&
          warmed.detail.episodes.isNotEmpty &&
          warmed.detail.drama.id == widget.drama.id;
      if (warmedMatches) {
        _plan = warmed.plan;
        _detail = warmed.detail;
        _danmaku.setPlan(warmed.plan);
        setState(() {
          _player = warmed.player;
          _controller = warmed.controller;
        });
        _bind(warmed.player, generation);
        await warmed.player.setVolume(_muted ? 0 : 100);
        if (!_current(generation)) return;
        await warmed.player.setRate(widget.options.rate);
        if (!_current(generation)) return;
      } else {
        if (warmed != null) {
          await warmed.player.dispose().catchError((Object _) {});
          await _release(warmed.plan);
        }
        final detail = _detail ?? await widget.repo.detail(widget.drama);
        if (!_current(generation)) return;
        if (detail.episodes.isEmpty) throw StateError(tr('暂无可播放剧集'));
        setState(() => _detail = detail);
        final plan = await widget.repo.resolve(
          widget.drama,
          detail.episodes[_episodeIndex],
          quality: _quality > 0
              ? _quality
              : widget.options.preferHd
              ? 0
              : -1,
        );
        if (!_current(generation)) {
          await _release(plan);
          return;
        }
        _plan = plan;
        _danmaku.setPlan(plan);
        if (plan.url.isEmpty) throw StateError(tr('播放地址不可用'));
        final player = Player(
          configuration: const PlayerConfiguration(bufferSize: 96 * 1024 * 1024),
        );
        final controller = VideoController(player);
        setState(() {
          _player = player;
          _controller = controller;
        });
        _bind(player, generation);
        await _configurePlayer(player, plan);
        if (!_current(generation)) return;
        await player.setVolume(_muted ? 0 : 100);
        if (!_current(generation)) return;
        await player.setRate(widget.options.rate);
        if (!_current(generation)) return;
        await player.open(
          Media(plan.url, httpHeaders: plan.headers, start: start),
          play: false,
        );
      }
      if (!_current(generation)) return;
      setState(() => _loading = false);
      _recordWatch();
      final activeController = _controller;
      if (activeController != null) {
        unawaited(
          activeController.waitUntilFirstFrameRendered
              .then((_) {
                if (_current(generation) && !_hasFrame) {
                  setState(() => _hasFrame = true);
                  _syncDanmaku();
                }
              })
              .catchError((Object _) {}),
        );
        if (warmedMatches) {
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 120)).then((_) {
              if (_current(generation) && !_hasFrame) {
                setState(() => _hasFrame = true);
              }
            }),
          );
        }
      }
      _syncDanmaku();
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

  Future<void> _configurePlayer(Player player, PlaybackPlan plan) async {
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
      // 加载/起播加速：预读更长缓存、增大前瞻、允许更大回看缓冲。
      await platform.setProperty('cache-secs', '30');
      await platform.setProperty('demuxer-readahead-secs', '30');
      await platform.setProperty('cache-backbuffer', '65536');
      await platform.setProperty('hr-seek', 'no');
      await platform.setProperty('hr-seek-framedrop', 'yes');
    }
  }

  void _bind(Player player, int generation) {
    _subscriptions.addAll([
      player.stream.position.listen((value) {
        if (_current(generation) && !_loading && !_ended && _error == null) {
          setState(() => _position = value);
          _syncDanmaku();
        }
      }),
      player.stream.duration.listen((value) {
        if (_current(generation)) {
          setState(() => _duration = value);
          _syncDanmaku();
        }
      }),
      player.stream.playing.listen((value) {
        if (!_current(generation)) return;
        if (value && !_buffering) {
          _playClock.start();
        } else {
          _playClock.stop();
        }
        setState(() => _playing = value);
        _syncDanmaku();
      }),
      player.stream.buffering.listen((value) {
        if (!_current(generation)) return;
        if (!value && _playing) {
          _playClock.start();
        } else {
          _playClock.stop();
        }
        setState(() => _buffering = value);
        _syncDanmaku();
      }),
      player.stream.error.listen((_) {
        if (!_current(generation) || _ended) return;
        setState(() => _error = tr('视频加载失败'));
        _syncDanmaku();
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
        final expected = _seekAnchor + _elapsedMedia + _tailTolerance;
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
          if (!_retried && _shouldPlay) {
            final playedUntil = _seekAnchor + _elapsedMedia;
            final resume = playedUntil < position ? playedUntil : position;
            unawaited(_prepare(start: resume, retry: true));
            return;
          }
          setState(() {
            _playing = false;
            _position = _seekAnchor + _elapsedMedia;
            _error = tr('视频提前结束');
          });
          _syncDanmaku();
          return;
        }
        setState(() {
          _ended = true;
          _playing = false;
          _position = _duration;
        });
        _syncDanmaku();
        if (_shouldAdvance) unawaited(_prepare(episode: _episodeIndex + 1));
      }),
    ]);
  }

  bool get _shouldAdvance =>
      widget.active &&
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
    _syncDanmaku();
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
    _danmaku.beginSeek();
    _seekAnchor = target;
    _ratedMillis = 0;
    _playClock.reset();
    try {
      await player.seek(target);
    } catch (_) {
      if (_current(generation)) {
        _seekAnchor = player.state.position;
        setState(() => _position = _seekAnchor);
      }
    } finally {
      if (_current(generation)) {
        _danmaku.endSeek(_position);
        _syncDanmaku();
      }
    }
  }

  void _toggleMute() {
    setState(() => _muted = !_muted);
    unawaited(_player?.setVolume(_muted ? 0 : 100).catchError((Object _) {}));
  }

  void _toggleSwipeMode() {
    widget.onSwipeMode();
    _hint(
      widget.swipeEpisodes
          ? tr('上下滑动切换剧集，点击左右箭头切换整部剧')
          : tr('上下滑动切换整部剧，点击左右箭头切换剧集'),
    );
  }

  void _hint(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          text,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        duration: const Duration(milliseconds: 1600),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xe6242428),
        margin: const EdgeInsets.fromLTRB(24, 0, 24, 96),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  void _moveEpisode(int direction) {
    if (_loading) return;
    final next = _episodeIndex + direction;
    if (next < 0 || next >= (_detail?.episodes.length ?? 0)) {
      widget.onMoveDrama(direction);
      return;
    }
    _userPaused = false;
    unawaited(_prepare(episode: next));
  }

  void _changeRate(double rate) {
    if (rate == widget.options.rate) return;
    _ratedMillis += _playClock.elapsedMilliseconds * widget.options.rate;
    _playClock.reset();
    setState(() => widget.options.rate = rate);
    _syncDanmaku();
    unawaited(_player?.setRate(rate).catchError((Object _) {}));
  }

  void _startLongPressSpeed() {
    if (_longPressSpeeding || _loading || _error != null || _ended || _player == null) {
      return;
    }
    _rateBeforeLongPress = widget.options.rate;
    _longPressSpeeding = true;
    _changeRate(_longPressRate);
  }

  void _stopLongPressSpeed() {
    if (!_longPressSpeeding) return;
    _longPressSpeeding = false;
    _changeRate(_rateBeforeLongPress);
  }

  Future<void> _episodes({bool showDetails = false}) async {
    final detail = _detail;
    if (detail == null) return;
    final drama = widget.drama.merge(detail.drama);
    setState(() => _sheetOpen = true);
    _syncPlay();
    final selected = await _showShortSheet<int>(
      context,
      (_) => _ShortDramaSheet(
        drama: drama,
        episodes: detail.episodes,
        current: _episodeIndex,
        showDetails: showDetails,
        repo: widget.repo,
        related: widget.related,
        onTag: (tag) => openSearch(
          context,
          widget.store,
          SourceSite.byId('hongguo'),
          query: tag,
        ),
        onDrama: (item) => openPage<void>(
          context,
          (_) => DetailPage(store: widget.store, drama: item),
        ),
      ),
    );
    if (!mounted) return;
    setState(() => _sheetOpen = false);
    _syncPlay();
    if (selected != null && selected != _episodeIndex && !_loading) {
      _userPaused = false;
      await _prepare(episode: selected);
    }
  }

  String _qualityLabel(int quality) => quality >= 1080
      ? 'FHD'
      : quality >= 720
      ? 'HD'
      : 'SD';

  Future<void> _switchQuality(int quality) async {
    final old = _player;
    final oldPlan = _plan;
    final detail = _detail;
    if (old == null ||
        oldPlan == null ||
        detail == null ||
        _loading ||
        _switchingQuality ||
        _ended) {
      return;
    }
    setState(() {
      _qualityMenu = false;
      _switchingQuality = quality != oldPlan.quality;
    });
    if (!_switchingQuality) return;
    final generation = _generation;
    bool switchingCurrent() =>
        _current(generation) &&
        widget.active &&
        _appActive &&
        !_ended &&
        identical(_player, old);
    PlaybackPlan? pendingPlan;
    Player? pendingPlayer;
    StreamSubscription<String>? errors;
    var adopted = false;
    try {
      final plan = pendingPlan = await widget.repo.resolve(
        widget.drama,
        detail.episodes[_episodeIndex],
        quality: quality,
      );
      if (!switchingCurrent()) return;
      if (plan.url.isEmpty || plan.quality != quality) {
        throw StateError('quality unavailable');
      }
      final player = pendingPlayer = Player(
        configuration: const PlayerConfiguration(bufferSize: 96 * 1024 * 1024),
      );
      final controller = VideoController(player);
      final failed = Completer<bool>();
      errors = player.stream.error.listen((_) {
        if (!failed.isCompleted) failed.complete(false);
      });
      setState(() => _qualityPreview = controller);
      await _configurePlayer(player, plan);
      await player.setVolume(0);
      await player.setRate(widget.options.rate);
      if (!switchingCurrent()) return;
      await player.open(
        Media(plan.url, httpHeaders: plan.headers, start: old.state.position),
        play: true,
      );
      final ready = await Future.any([
        controller.waitUntilFirstFrameRendered.then((_) => true),
        failed.future,
      ]).timeout(const Duration(seconds: 10), onTimeout: () => false);
      if (!switchingCurrent()) return;
      if (!ready || failed.isCompleted) throw StateError('quality not ready');
      final target = old.state.position;
      if ((target - player.state.position).abs() >
          const Duration(milliseconds: 450)) {
        final aligned = player.stream.position
            .firstWhere(
              (position) =>
                  (target - position).abs() < const Duration(milliseconds: 600),
            )
            .then((_) => true);
        final readyAtTarget = Future.any([
          aligned,
          failed.future,
        ]).timeout(const Duration(seconds: 4), onTimeout: () => false);
        await player.seek(target);
        if (!await readyAtTarget) throw StateError('quality seek not ready');
      }
      await player.setRate(widget.options.rate);
      if (!switchingCurrent()) return;
      if (failed.isCompleted) throw StateError('quality failed');
      final subscriptions = _subscriptions.toList();
      _subscriptions.clear();
      final newGeneration = ++_generation;
      _playClock.stop();
      _playClock.reset();
      _ratedMillis = 0;
      adopted = true;
      setState(() {
        _player = player;
        _controller = controller;
        _qualityPreview = null;
        _plan = plan;
        _quality = quality;
        _position = _seekAnchor = target;
        _duration = player.state.duration > Duration.zero
            ? player.state.duration
            : _duration;
        _hasFrame = true;
        _buffering = player.state.buffering;
        _playing = player.state.playing;
        _error = null;
      });
      if (_playing && !_buffering) _playClock.start();
      _danmaku.setPlan(plan);
      _bind(player, newGeneration);
      _syncDanmaku();
      _syncPlay();
      await old.pause().catchError((Object _) {});
      if (_current(newGeneration)) {
        await player.setVolume(_muted ? 0 : 100).catchError((Object _) {});
      }
      await Future.wait(subscriptions.map((sub) => sub.cancel()));
      await old.dispose().catchError((Object _) {});
      await _release(oldPlan);
    } catch (_) {
      if (mounted && switchingCurrent()) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(tr('清晰度切换失败，继续播放原清晰度'))));
      }
    } finally {
      if (mounted) {
        setState(() {
          _qualityPreview = null;
          _switchingQuality = false;
        });
      }
      await errors?.cancel();
      if (!adopted) {
        await pendingPlayer?.dispose().catchError((Object _) {});
        await _release(pendingPlan);
      }
    }
  }

  Future<void> _more() async {
    setState(() => _sheetOpen = true);
    _syncPlay();
    await _showShortSheet<void>(
      context,
      (_) => _ShortSettings(
        options: widget.options,
        onRate: _changeRate,
        onFit: (fill) => setState(() => widget.options.fill = fill),
        onPreferHd: (value) => setState(() {
          widget.options.preferHd = value;
          _quality = 0;
        }),
      ),
    );
    if (mounted) {
      setState(() => _sheetOpen = false);
      _syncPlay();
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
        for (final controller in [?_qualityPreview, ?_controller])
          Video(
            key: ObjectKey(controller),
            controller: controller,
            controls: NoVideoControls,
            fill: Colors.black,
            fit: widget.options.fill ? BoxFit.cover : BoxFit.contain,
            pauseUponEnteringBackgroundMode: false,
          ),
        // 首帧渲染前用清晰封面盖住视频纹理，避免切回界面时出现几秒马赛克/旧帧。
        AnimatedOpacity(
          opacity: _hasFrame ? 0 : 1,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          child: IgnorePointer(
            child: CoverBackdrop(
              drama: drama,
              sigma: 36,
              opacity: 1,
              overlay: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x66000000), Color(0x00000000), Color(0x88000000)],
              ),
            ),
          ),
        ),
        if (widget.active && _danmaku.supported)
          Positioned.fill(
            top: MediaQuery.paddingOf(context).top + _headerHeight + 8,
            child: DanmakuOverlay(
              controller: _danmaku,
              video: null,
              style: DanmakuStyle.of(widget.store.playbackPreferences),
              topLimit: 0,
            ),
          ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_qualityMenu) {
                setState(() => _qualityMenu = false);
              } else {
                _togglePlay();
              }
            },
            onLongPressStart: (_) => _startLongPressSpeed(),
            onLongPressEnd: (_) => _stopLongPressSpeed(),
            onLongPressCancel: _stopLongPressSpeed,
            onHorizontalDragStart: widget.expanded && widget.onExpand != null
                ? (_) => _horizontalTravel = 0
                : null,
            onHorizontalDragUpdate: widget.expanded && widget.onExpand != null
                ? (event) => _horizontalTravel += event.primaryDelta ?? 0
                : null,
            onHorizontalDragEnd: widget.expanded && widget.onExpand != null
                ? (_) {
                    if (_horizontalTravel >= 48) widget.onExpand?.call(false);
                  }
                : null,
            onVerticalDragStart: widget.swipeEpisodes
                ? (_) => _verticalTravel = 0
                : null,
            onVerticalDragUpdate: widget.swipeEpisodes
                ? (event) => _verticalTravel += event.primaryDelta ?? 0
                : null,
            onVerticalDragEnd: widget.swipeEpisodes
                ? (_) {
                    if (_verticalTravel.abs() >= 36) {
                      final refresh = widget.onPullRefresh;
                      if (_verticalTravel > 0 &&
                          _episodeIndex == 0 &&
                          refresh != null) {
                        unawaited(refresh());
                      } else {
                        _moveEpisode(_verticalTravel < 0 ? 1 : -1);
                      }
                    }
                  }
                : null,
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
          const Center(child: IgnorePointer(child: _ShortLoading())),
        if (_longPressSpeeding && widget.active)
          const IgnorePointer(
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Color(0xaa000000),
                  borderRadius: BorderRadius.all(Radius.circular(20)),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  child: Text(
                    '1.5x',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (widget.loadingMore && widget.active)
          const Positioned(
            left: 0,
            right: 0,
            bottom: 96,
            child: IgnorePointer(
              child: Center(child: _ShortLoading()),
            ),
          ),
        if (widget.footer.isNotEmpty && widget.active)
          Positioned(
            left: 0,
            right: 0,
            bottom: 72,
            child: IgnorePointer(
              child: Center(
                child: Text(
                  widget.footer,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
                  ),
                ),
              ),
            ),
          ),
        if (!_busy && !_playing && (_hasFrame || _userPaused))
          const Center(
            child: IgnorePointer(
              child: Icon(
                Icons.play_arrow_rounded,
                size: 60,
                color: Colors.white70,
              ),
            ),
          ),
        if (widget.expanded)
          Positioned(
            top: 0,
            left: 6,
            child: SafeArea(
              bottom: false,
              child: BackButton(
                color: Colors.white,
                onPressed: () => widget.onExpand?.call(false),
              ),
            ),
          ),
        Positioned(
          left: 16,
          right: 80,
          bottom: widget.expanded ? 145 : 112,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: () => _episodes(showDetails: true),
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
        if (_qualityMenu && plan != null)
          Positioned(
            right: 74,
            bottom: widget.expanded ? 290 : 257,
            child: Material(
              color: const Color(0xeb242428),
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final quality in plan.qualities.toSet())
                    TextButton(
                      onPressed: () => unawaited(_switchQuality(quality)),
                      child: Text(
                        _qualityLabel(quality),
                        style: TextStyle(
                          color: quality == plan.quality ? _gold : Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        Positioned(
          right: 12,
          bottom: widget.expanded ? 138 : 105,
          child: AnimatedBuilder(
            animation: widget.store,
            builder: (context, _) {
              final favorite = widget.store.isFavorite(widget.drama.id);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (plan != null && plan.quality > 0) ...[
                    _chip(
                      label: _switchingQuality
                          ? tr('切换中')
                          : _qualityLabel(plan.quality),
                      onTap: plan.qualities.length > 1 && !_switchingQuality
                          ? () => setState(() => _qualityMenu = !_qualityMenu)
                          : null,
                    ),
                    const SizedBox(height: 8),
                  ],
                  _action(
                    favorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    favorite ? tr('已追') : tr('追剧'),
                    _favorite,
                    color: favorite ? _gold : Colors.white,
                  ),
                  const SizedBox(height: 8),
                  _action(
                    Icons.subtitles_outlined,
                    tr('弹幕'),
                    _toggleDanmaku,
                    color:
                        (widget.options.danmaku ??
                            widget.store.playbackPreferences.danmaku)
                        ? _gold
                        : Colors.white,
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
          bottom: widget.expanded
              ? MediaQuery.viewPaddingOf(context).bottom + 10
              : 10,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.expanded && _scrub == null)
                Text(
                  '${_time(_position)} / ${_time(_duration)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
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
                      onTap: detail != null ? _episodes : null,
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
                    tooltip: widget.swipeEpisodes
                        ? tr('滑动切集，点击改为切剧')
                        : tr('滑动切剧，点击改为切集'),
                    color: widget.swipeEpisodes ? _gold : Colors.white,
                    onTap: _toggleSwipeMode,
                  ),
                  const SizedBox(width: 8),
                  if (widget.expanded) ...[
                    _chip(label: _rateLabel(widget.options.rate), onTap: _more),
                    const SizedBox(width: 8),
                  ],
                  _chip(
                    icon: widget.expanded
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    tooltip: widget.expanded ? tr('退出放大') : tr('放大'),
                    onTap: widget.onExpand == null
                        ? null
                        : () => widget.onExpand!(!widget.expanded),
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

class _ShortPlaybackOptions {
  bool? danmaku;
  bool preferHd = true;
  bool fill = false;
  double rate = 1;
}

const _sheetText = Color(0xff191919);
const _sheetMuted = Color(0xff64615c);
const _shortRates = [.5, .75, 1.0, 1.25, 1.5, 2.0];

class _ChannelSnapshot {
  _ChannelSnapshot({
    required this.items,
    required this.index,
    required this.nextPage,
    required this.hasMore,
  });
  final List<Drama> items;
  final int index;
  final int nextPage;
  final bool hasMore;
}

String _rateLabel(double rate) =>
    '${rate == rate.roundToDouble() ? rate.toInt() : rate}×';

Future<T?> _showShortSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool keyboardAware = false,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  barrierColor: Colors.black38,
  builder: (context) => Padding(
    padding: EdgeInsets.only(
      bottom: keyboardAware ? MediaQuery.viewInsetsOf(context).bottom : 0,
    ),
    child: SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(8, 8, 8, 12),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(32),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xedebe8e2),
              border: Border.all(color: Colors.white70),
              borderRadius: BorderRadius.circular(32),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 15),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(
                      color: const Color(0xffa2a19c),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  const SizedBox(height: 8),
                  builder(context),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

class _ShortClose extends StatelessWidget {
  const _ShortClose();

  @override
  Widget build(BuildContext context) => IconButton.filled(
    tooltip: tr('关闭'),
    style: IconButton.styleFrom(
      backgroundColor: const Color(0xfff7f5f0),
      foregroundColor: _sheetText,
    ),
    onPressed: () => Navigator.pop(context),
    icon: const Icon(Icons.close_rounded),
  );
}

class _ShortSegments<T> extends StatelessWidget {
  const _ShortSegments({
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: ShapeDecoration(
      color: const Color(0xffe2e0d9),
      shape: const StadiumBorder(side: BorderSide(color: Color(0xffcbc8c1))),
    ),
    child: Row(
      children: [
        for (final value in values)
          Expanded(
            child: Semantics(
              selected: selected == value,
              button: true,
              child: Material(
                color: selected == value ? _sheetText : Colors.transparent,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onChanged(value),
                  child: SizedBox(
                    height: 42,
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label(value),
                          style: TextStyle(
                            color: selected == value
                                ? Colors.white
                                : _sheetMuted,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _ShortSettings extends StatelessWidget {
  const _ShortSettings({
    required this.options,
    required this.onRate,
    required this.onFit,
    required this.onPreferHd,
  });
  final _ShortPlaybackOptions options;
  final ValueChanged<double> onRate;
  final ValueChanged<bool> onFit;
  final ValueChanged<bool> onPreferHd;

  @override
  Widget build(BuildContext context) => StatefulBuilder(
    builder: (context, update) => Flexible(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('播放设置'),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: _sheetText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tr('不影响当前播放进度'),
                        style: const TextStyle(
                          color: _sheetMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const _ShortClose(),
              ],
            ),
            const SizedBox(height: 14),
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xfff5f3ed),
                border: Border.all(color: Colors.white70),
                borderRadius: BorderRadius.circular(26),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    _row(
                      Icons.bolt_rounded,
                      tr('优先高清'),
                      tr('开启后默认高清，关闭后优先标清'),
                      Switch(
                        value: options.preferHd,
                        activeThumbColor: _sheetText,
                        activeTrackColor: Colors.black38,
                        onChanged: (value) {
                          onPreferHd(value);
                          update(() {});
                        },
                        thumbIcon: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.selected)
                              ? const Icon(
                                  Icons.check,
                                  color: Colors.white,
                                  size: 16,
                                )
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _row(
                      Icons.crop_free_rounded,
                      tr('画面尺寸'),
                      tr('竖屏视频的填充方式'),
                      SizedBox(
                        width: 136,
                        child: _ShortSegments<bool>(
                          values: const [false, true],
                          selected: options.fill,
                          label: (value) => tr(value ? '铺满' : '适应'),
                          onChanged: (value) {
                            onFit(value);
                            update(() {});
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _row(Icons.schedule_rounded, tr('倍速'), tr('立即应用到当前视频')),
                    const SizedBox(height: 12),
                    _ShortSegments<double>(
                      values: _shortRates,
                      selected: options.rate,
                      label: _rateLabel,
                      onChanged: (value) {
                        onRate(value);
                        update(() {});
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _row(
    IconData icon,
    String title,
    String subtitle, [
    Widget? trailing,
  ]) => Row(
    children: [
      CircleAvatar(
        radius: 18,
        backgroundColor: const Color(0xfffae0db),
        foregroundColor: const Color(0xff8b4138),
        child: Icon(icon, size: 19),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: _sheetText,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              subtitle,
              style: const TextStyle(color: _sheetMuted, fontSize: 11),
            ),
          ],
        ),
      ),
      if (trailing != null) ...[const SizedBox(width: 4), trailing],
    ],
  );
}

class _ShortDramaSheet extends StatefulWidget {
  const _ShortDramaSheet({
    required this.drama,
    required this.episodes,
    required this.current,
    required this.showDetails,
    required this.repo,
    required this.related,
    required this.onTag,
    required this.onDrama,
  });
  final Drama drama;
  final List<Episode> episodes;
  final int current;
  final bool showDetails;
  final AppRepository repo;
  final List<Drama> related;
  final ValueChanged<String> onTag;
  final ValueChanged<Drama> onDrama;

  @override
  State<_ShortDramaSheet> createState() => _ShortDramaSheetState();
}

class _ShortDramaSheetState extends State<_ShortDramaSheet> {
  late bool _details = widget.showDetails;

  @override
  Widget build(BuildContext context) => Flexible(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .72,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _ShortSegments<bool>(
                  values: const [true, false],
                  selected: _details,
                  label: (value) => tr(value ? '详情' : '选集'),
                  onChanged: (value) => setState(() => _details = value),
                ),
              ),
              const SizedBox(width: 8),
              const _ShortClose(),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(child: _details ? _intro() : _episodes()),
        ],
      ),
    ),
  );

  Widget _cover(Drama drama) => ClipRRect(
    borderRadius: BorderRadius.circular(15),
    child: CoverImage(
      key: ValueKey(drama.id),
      drama: drama,
      repository: widget.repo,
      placeholder: const ColoredBox(color: Color(0xffd4d0c8)),
      retryable: false,
    ),
  );

  Widget _intro() {
    final drama = widget.drama;
    return ListView(
      key: const PageStorageKey('short-intro'),
      padding: EdgeInsets.zero,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 74, height: 100, child: _cover(drama)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    drama.title,
                    style: const TextStyle(
                      color: _sheetText,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 10,
                    children: [
                      if (drama.score.isNotEmpty)
                        Text(
                          tr('{0} 分', [drama.score]),
                          style: const TextStyle(
                            color: Color(0xffaa7029),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      Text(
                        tr('共 {0} 集', [widget.episodes.length]),
                        style: const TextStyle(color: _sheetMuted),
                      ),
                    ],
                  ),
                  if (drama.views.isNotEmpty)
                    Text(
                      tr('播放 {0}', [drama.views]),
                      style: const TextStyle(color: _sheetMuted),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (drama.tags.isNotEmpty) ...[
          const SizedBox(height: 20),
          _section(tr('标签 · 点击查看同类')),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final tag in drama.tags)
                ActionChip(
                  label: Text(
                    '# $tag',
                    style: const TextStyle(color: _sheetText),
                  ),
                  backgroundColor: const Color(0xffe2e0d9),
                  side: const BorderSide(color: Color(0xffcbc8c1)),
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onTag(tag);
                  },
                ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        _section(tr('简介')),
        const SizedBox(height: 8),
        Text(
          drama.description.isEmpty ? tr('暂无简介') : drama.description,
          style: const TextStyle(color: _sheetMuted, height: 1.65),
        ),
        if (widget.related.isNotEmpty) ...[
          const SizedBox(height: 20),
          _section(tr('红果推荐')),
          const SizedBox(height: 8),
          SizedBox(
            height: 154,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: widget.related.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final item = widget.related[index];
                return InkWell(
                  onTap: () {
                    Navigator.pop(this.context);
                    widget.onDrama(item);
                  },
                  child: SizedBox(
                    width: 110,
                    child: Column(
                      children: [
                        Expanded(
                          child: SizedBox(
                            width: double.infinity,
                            child: _cover(item),
                          ),
                        ),
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: _sheetText),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _episodes() => GridView.builder(
    key: const PageStorageKey('short-episodes'),
    itemCount: widget.episodes.length,
    padding: EdgeInsets.zero,
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 72,
      mainAxisExtent: 46,
      crossAxisSpacing: 8,
      mainAxisSpacing: 8,
    ),
    itemBuilder: (context, index) {
      final selected = index == widget.current;
      return Material(
        color: selected ? _sheetText : const Color(0xfff5f3ed),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.pop(context, index),
          child: Center(
            child: Text(
              widget.episodes[index].label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? Colors.white : _sheetText,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _section(String label) => Text(
    label,
    style: const TextStyle(
      color: _sheetText,
      fontSize: 14,
      fontWeight: FontWeight.w800,
    ),
  );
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
