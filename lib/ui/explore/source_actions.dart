import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../explore_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../search/search_page.dart';
import '../modules/modules_page.dart';
import '../shell/app_shell.dart';
import '../widgets/choice_panel.dart';

Future<void> pickSource(BuildContext anchor, LocalStore store) async {
  final source = exploreSource(store);
  if (source == null) return;
  await showChoicePanel<String>(
    context: anchor,
    title: tr('全部站源'),
    options: [ChoiceOption(source.id, source.name)],
    selected: source.id,
    grid: ChoiceGrid.sources,
    action: store.profile.admin
        ? (
            label: tr('管理站源'),
            icon: Icons.tune_rounded,
            onPressed: () =>
                openPage<void>(anchor, (_) => ModulesPage(store: store)),
          )
        : null,
  );
}

Future<void> openSearch(
  BuildContext context,
  LocalStore store,
  SourceSite source, {
  String query = '',
}) => openPage<void>(
  context,
  (_) => SearchPage(store: store, source: source, query: query),
);
