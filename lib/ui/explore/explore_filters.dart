import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../widgets/focus_ring.dart';

// 年份：1997 起逐年列出，1997 之前归入「更早」(1900-1996)
const yearFilters = <String, String>{
  '': '全部',
  '2026': '2026',
  '2025': '2025',
  '2024': '2024',
  '2023': '2023',
  '2022': '2022',
  '2021': '2021',
  '2020': '2020',
  '2019': '2019',
  '2018': '2018',
  '2017': '2017',
  '2016': '2016',
  '2015': '2015',
  '2014': '2014',
  '2013': '2013',
  '2012': '2012',
  '2011': '2011',
  '2010': '2010',
  '1900-1996': '更早',
};

const isendFilters = <String, String>{
  '': '全部',
  '1': '完结',
  '0': '连载',
};

// 地区：value 是传给苹果CMS area 参数的地区名（逗号分隔同义名）
const areaFilters = <String, String>{
  '': '全部',
  '大陆,中国大陆,内地,中国': '内陆',
  '韩国': '韩国',
  '香港,中国香港': '香港',
  '台湾,中国台湾': '台湾',
  '日本': '日本',
  '美国': '美国',
  '英国': '英国',
  '泰国': '泰国',
  '印度': '印度',
  '其它': '其它',
};

class ExploreFilters extends StatefulWidget {
  const ExploreFilters({
    super.key,
    required this.year,
    required this.isend,
    required this.area,
    required this.onChanged,
  });

  final String year;
  final String isend;
  final String area;
  final void Function({
    required String year,
    required String isend,
    required String area,
  }) onChanged;

  @override
  State<ExploreFilters> createState() => _ExploreFiltersState();
}

class _ExploreFiltersState extends State<ExploreFilters> {
  bool _expanded = false;

  bool get _hasFilter =>
      widget.year.isNotEmpty ||
      widget.isend.isNotEmpty ||
      widget.area.isNotEmpty;

  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) =>
      FocusRing(
        radius: 8,
        child: ChoiceChip(
          label: Text(label),
          showCheckmark: false,
          selected: selected,
          onSelected: (_) => onTap(),
        ),
      );

  Widget _row({
    required String title,
    required Map<String, String> filters,
    required String selected,
    required void Function(String value) onPick,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                title,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                  fontSize: 12,
                ),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                spacing: 8,
                children: [
                  for (final entry in filters.entries)
                    _chip(
                      label: tr(entry.value),
                      selected: selected == entry.key,
                      onTap: () => onPick(entry.key),
                    ),
                ],
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (!_expanded) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FocusRing(
            radius: 8,
            child: ActionChip(
              avatar: Icon(
                _hasFilter ? Icons.filter_alt_rounded : Icons.filter_list_rounded,
                size: 18,
              ),
              label: Text(_hasFilter ? '${tr('筛选')} ·' : tr('筛选')),
              onPressed: () => setState(() => _expanded = true),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FocusRing(
                radius: 8,
                child: ActionChip(
                  avatar: Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.filter_list_rounded,
                    size: 18,
                  ),
                  label: Text(tr('筛选')),
                  onPressed: () => setState(() => _expanded = !_expanded),
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 6),
            _row(
              title: tr('地区'),
              filters: areaFilters,
              selected: widget.area,
              onPick: (value) => widget.onChanged(
                year: widget.year,
                isend: widget.isend,
                area: value,
              ),
            ),
            _row(
              title: tr('年份'),
              filters: yearFilters,
              selected: widget.year,
              onPick: (value) => widget.onChanged(
                year: value,
                isend: widget.isend,
                area: widget.area,
              ),
            ),
            _row(
              title: tr('完结'),
              filters: isendFilters,
              selected: widget.isend,
              onPick: (value) => widget.onChanged(
                year: widget.year,
                isend: value,
                area: widget.area,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
