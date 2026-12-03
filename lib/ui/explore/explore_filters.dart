import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../widgets/focus_ring.dart';

const yearFilters = <String, String>{
  '': '全部',
  '2026': '2026',
  '2025': '2025',
  '2024': '2024',
  '2023': '2023',
  '2020-2022': '更早',
};

const isendFilters = <String, String>{
  '': '全部',
  '1': '完结',
  '0': '连载',
};

class ExploreFilters extends StatelessWidget {
  const ExploreFilters({
    super.key,
    required this.year,
    required this.isend,
    required this.onChanged,
  });

  final String year;
  final String isend;
  final void Function({required String year, required String isend}) onChanged;

  Widget _chip({
    required String id,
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

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            spacing: 8,
            children: [
              for (final entry in yearFilters.entries)
                _chip(
                  id: entry.key,
                  label: tr(entry.value),
                  selected: year == entry.key,
                  onTap: () => onChanged(year: entry.key, isend: isend),
                ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            spacing: 8,
            children: [
              for (final entry in isendFilters.entries)
                _chip(
                  id: entry.key,
                  label: tr(entry.value),
                  selected: isend == entry.key,
                  onTap: () => onChanged(year: year, isend: entry.key),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
