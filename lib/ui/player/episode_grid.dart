import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../models.dart';
import '../theme/motion.dart';
import '../widgets/cover_image.dart';

const _cellHeight = 48.0;
const _cellGap = 8.0;
const _rowExtent = _cellHeight + _cellGap;
const _listTop = 14.0;

class EpisodeGrid extends StatefulWidget {
  const EpisodeGrid({
    super.key,
    required this.episodes,
    required this.current,
    required this.selecting,
    required this.selected,
    required this.onSelectionChanged,
    required this.onPick,
    this.touch = false,
    this.header,
    this.downloaded = const {},
    this.downloading = const {},
    this.minCellWidth,
    this.inset = 16,
  });
  final List<Episode> episodes;
  final int current;
  final bool selecting;
  final Set<int> selected;
  final VoidCallback onSelectionChanged;
  final ValueChanged<int> onPick;
  final bool touch;
  final Widget? header;
  final Set<int> downloaded;
  final Set<int> downloading;
  final double? minCellWidth;
  final double inset;

  @override
  State<EpisodeGrid> createState() => _EpisodeGridState();
}

class _EpisodeGridState extends State<EpisodeGrid> {
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  bool? _dragAdds;
  int _dragAnchor = 0;
  Set<int> _dragBase = const {};
  Offset? _dragPoint;
  Timer? _autoScroll;
  double _gridWidth = 0;
  double _gridHeight = 0;
  int _columns = 5;
  int _revealed = -1;

  List<Episode> get _episodes => widget.episodes;
  Set<int> get _selected => widget.selected;

  // 按线路名分组，返回 (线路名, 全局索引列表)；单线路返回空。
  List<MapEntry<String, List<int>>> get _routeGroups {
    final first = _episodes.isEmpty ? '' : _episodes.first.route;
    if (first.isEmpty || _episodes.any((episode) => episode.route != first)) {
      final groups = <String, List<int>>{};
      for (var i = 0; i < _episodes.length; i++) {
        (groups[_episodes[i].route] ??= []).add(i);
      }
      if (groups.length > 1) return groups.entries.toList();
    }
    return const [];
  }
  bool _locked(int index) =>
      widget.downloaded.contains(index) || widget.downloading.contains(index);

  @override
  void didUpdateWidget(EpisodeGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.selecting) _dragEnd();
  }

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  double get _top => _listTop + (_headerKey.currentContext?.size?.height ?? 0);

  double get _cellWidth =>
      (_gridWidth - widget.inset * 2 - _cellGap * (_columns - 1)) / _columns;

  int? _hit(Offset point, {bool exact = false}) {
    if (_episodes.isEmpty || !_scroll.hasClients) return null;
    final pitch = _cellWidth + _cellGap;
    final x = point.dx - widget.inset;
    final y = point.dy + _scroll.offset - _top;
    if (exact &&
        (x < 0 ||
            y < 0 ||
            x >= pitch * _columns ||
            x % pitch > _cellWidth ||
            y % _rowExtent > _cellHeight)) {
      return null;
    }
    final rows = (_episodes.length / _columns).ceil();
    final column = (x / pitch).floor().clamp(0, _columns - 1);
    final row = (y / _rowExtent).floor().clamp(0, rows - 1);
    final index = row * _columns + column;
    if (index < _episodes.length) return index;
    return exact ? null : _episodes.length - 1;
  }

  void _mark(int index) {
    final adds = _dragAdds;
    if (adds == null) return;
    final first = index < _dragAnchor ? index : _dragAnchor;
    final last = index < _dragAnchor ? _dragAnchor : index;
    final range = [
      for (var item = first; item <= last; item++)
        if (!_locked(item)) item,
    ];
    _selected
      ..clear()
      ..addAll(_dragBase);
    adds ? _selected.addAll(range) : _selected.removeAll(range);
    widget.onSelectionChanged();
  }

  void _toggle(int index) {
    if (_locked(index)) return;
    if (!_selected.remove(index)) _selected.add(index);
    widget.onSelectionChanged();
  }

  void _dragStart(Offset point) {
    final index = _hit(point, exact: true);
    if (index == null) return;
    _dragAdds = !_selected.contains(index);
    _dragAnchor = index;
    _dragBase = Set.of(_selected);
    _dragPoint = point;
    _mark(index);
  }

  void _dragMove(Offset point) {
    if (_dragAdds == null) return;
    _dragPoint = point;
    final index = _hit(point);
    if (index != null) _mark(index);
    if (_edgeSpeed(point.dy) != 0) {
      _autoScroll ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _autoScrollTick(),
      );
    }
  }

  void _dragEnd() {
    _dragAdds = null;
    _dragPoint = null;
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  double _edgeSpeed(double y) {
    const zone = 64.0;
    final depth = y < zone
        ? y - zone
        : y > _gridHeight - zone
        ? y - (_gridHeight - zone)
        : 0.0;
    if (depth == 0) return 0;
    final t = (depth.abs() / zone).clamp(0.0, 2.0) / 2;
    return depth.sign * (120 + 1700 * t * t);
  }

  void _autoScrollTick() {
    final point = _dragPoint;
    final speed = point == null ? 0.0 : _edgeSpeed(point.dy);
    if (speed == 0 || !_scroll.hasClients) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    final position = _scroll.position;
    final next = (position.pixels + speed * .016).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _scroll.jumpTo(next);
    final index = _hit(point!);
    if (index != null) _mark(index);
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_scroll.hasClients || widget.current < 0) return;
    final top = _top + widget.current ~/ _columns * _rowExtent;
    final position = _scroll.position;
    final view = position.viewportDimension;
    if (top >= position.pixels && top + _cellHeight <= position.pixels + view) {
      return;
    }
    final target = (top - (view - _cellHeight) / 3).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (animate) {
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _scroll.jumpTo(target);
    }
  }

  Widget _groupedList(BuildContext context, List<MapEntry<String, List<int>>> groups) {
    final theme = Theme.of(context);
    final cells = <Widget>[];
    for (final group in groups) {
      cells.add(
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.inset,
            cells.isEmpty ? _listTop : _listTop + 8,
            widget.inset,
            8,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                group.key.isEmpty ? tr('播放线路') : group.key,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                tr('共 {0} 集', [group.value.length]),
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
      for (var row = 0;
          row < (group.value.length / _columns).ceil();
          row++)
        cells.add(
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              0,
              widget.inset,
              _cellGap,
            ),
            child: SizedBox(
              height: _cellHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _cellGap,
                children: [
                  for (var col = 0; col < _columns; col++)
                    Expanded(
                      child: () {
                        final offset = row * _columns + col;
                        if (offset >= group.value.length) {
                          return const SizedBox.shrink();
                        }
                        final index = group.value[offset];
                        return _EpisodeCell(
                          episode: _episodes[index],
                          named: false,
                          current: index == widget.current,
                          watched: index < widget.current,
                          selected: null,
                          onPressed: () => widget.onPick(index),
                          displayLabel: '${_episodes[index].displayNumber}',
                        );
                      }(),
                    ),
                ],
              ),
            ),
          ),
        );
    }
    return SingleChildScrollView(
      controller: _scroll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: cells,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _gridWidth = constraints.maxWidth;
      _gridHeight = constraints.maxHeight;
      final named = episodesNamed(_episodes);
      final available = _gridWidth - widget.inset * 2;
      _columns = switch (widget.minCellWidth) {
        null when named => 1,
        null => 5,
        final minimum => max(
          1,
          ((available + _cellGap) / ((named ? 280.0 : minimum) + _cellGap))
              .floor(),
        ),
      };
      if (_revealed != widget.current) {
        final animate = _revealed >= 0;
        _revealed = widget.current;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _reveal(animate: animate),
        );
      }
      final selecting = widget.selecting;
      // 多线路且非下载多选时，按线路分组展示；下载多选保留原网格以维持拖拽
      if (!selecting && _routeGroups.isNotEmpty) {
        return _groupedList(context, _routeGroups);
      }
      final rows = SliverFixedExtentList(
        itemExtent: _rowExtent,
        delegate: SliverChildBuilderDelegate(
          childCount: (_episodes.length / _columns).ceil(),
          (context, row) => Padding(
            padding: const EdgeInsets.only(bottom: _cellGap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: _cellGap,
              children: [
                for (
                  var index = row * _columns;
                  index < (row + 1) * _columns;
                  index++
                )
                  Expanded(
                    child: index < _episodes.length
                        ? _EpisodeCell(
                            episode: _episodes[index],
                            named: named,
                            current: index == widget.current,
                            watched: index < widget.current,
                            selected: selecting
                                ? _selected.contains(index)
                                : null,
                            marker: widget.downloaded.contains(index)
                                ? Icons.check_rounded
                                : widget.downloading.contains(index)
                                ? Icons.arrow_downward_rounded
                                : null,
                            onPressed: _locked(index)
                                ? null
                                : !selecting
                                ? () => widget.onPick(index)
                                : widget.touch
                                ? () => _toggle(index)
                                : null,
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        ),
      );
      final list = CustomScrollView(
        controller: _scroll,
        slivers: [
          if (widget.header case final header?)
            SliverToBoxAdapter(
              child: KeyedSubtree(key: _headerKey, child: header),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              widget.inset,
              _listTop,
              widget.inset,
              8,
            ),
            sliver: rows,
          ),
        ],
      );
      if (widget.touch) {
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: selecting
              ? (details) => _dragStart(details.localPosition)
              : null,
          onHorizontalDragUpdate: selecting
              ? (details) => _dragMove(details.localPosition)
              : null,
          onHorizontalDragEnd: selecting ? (_) => _dragEnd() : null,
          onHorizontalDragCancel: selecting ? _dragEnd : null,
          child: list,
        );
      }
      return Listener(
        onPointerDown: selecting
            ? (event) => _dragStart(event.localPosition)
            : null,
        onPointerMove: selecting
            ? (event) => _dragMove(event.localPosition)
            : null,
        onPointerUp: (_) => _dragEnd(),
        onPointerCancel: (_) => _dragEnd(),
        child: list,
      );
    },
  );
}

class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.named,
    required this.current,
    required this.watched,
    required this.selected,
    required this.onPressed,
    this.marker,
    this.displayLabel,
  });
  final Episode episode;
  final bool named;
  final bool current;
  final bool watched;
  final bool? selected;
  final VoidCallback? onPressed;
  final IconData? marker;
  final String? displayLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = current
        ? colors.onPrimaryContainer
        : watched || marker != null
        ? colors.onSurfaceVariant
        : colors.onSurface;
    final radius = BorderRadius.circular(12);
    final style = TextStyle(
      fontSize: 15,
      fontWeight: current ? FontWeight.w700 : FontWeight.w500,
      color: foreground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Semantics(
      button: true,
      selected: selected ?? current,
      label: [
        named ? episode.label : tr('第 {0} 集', [episode.number]),
        if (episode.vip) 'VIP',
        if (marker != null)
          marker == Icons.check_rounded ? tr('已下载') : tr('下载中'),
      ].join(tr('，')),
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: Motion.of(context, Motion.short),
        curve: Motion.standard,
        decoration: ShapeDecoration(
          color: current
              ? colors.primaryContainer
              : marker != null
              ? colors.surfaceContainer
              : theme.brightness == Brightness.dark
              ? colors.surfaceContainerHigh
              : colors.surfaceContainerLowest,
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
        foregroundDecoration: ShapeDecoration(
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: selected == true
                  ? colors.primary
                  : colors.primary.withValues(alpha: 0),
              width: 2,
            ),
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: named
                      ? EdgeInsets.fromLTRB(
                          marker == null ? 14 : 24,
                          0,
                          episode.vip ? 34 : 14,
                          0,
                        )
                      : EdgeInsets.zero,
                  child: Row(
                    mainAxisAlignment: named
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                    spacing: 4,
                    children: [
                      if (current)
                        Icon(
                          Icons.equalizer_rounded,
                          size: 14,
                          color: foreground,
                        ),
                      if (named)
                        Expanded(
                          child: Text(
                            episode.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: style,
                          ),
                        )
                      else
                        Text(displayLabel ?? '${episode.number}', style: style),
                    ],
                  ),
                ),
                if (marker case final marker?)
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Icon(marker, size: 13, color: foreground),
                  ),
                if (episode.vip)
                  const Positioned(
                    right: 0,
                    top: 0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: vipGold,
                        borderRadius: BorderRadius.only(
                          topRight: Radius.circular(12),
                          bottomLeft: Radius.circular(6),
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          'VIP',
                          style: TextStyle(
                            fontSize: 9,
                            height: 12 / 9,
                            fontWeight: FontWeight.w800,
                            color: onVipGold,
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
  }
}
