import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_language.dart';
import '../app_notice.dart';
import '../app_update.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import 'app_scope.dart';
import 'modules/module_update_prompt.dart';
import 'widgets/focus_ring.dart';

var _backgroundStarted = false;
var _checked = false;
var _noticeChecked = false;
const _manualCooldown = Duration(seconds: 30);
DateTime? _lastManualCheck;
AppUpdate? _lastManualUpdate;

enum _UpdateChoice { mute, skip, dismiss, download }

void startBackgroundStartupTasks(BuildContext context, LocalStore store) {
  if (_backgroundStarted) return;
  _backgroundStarted = true;
  final repository = AppScope.of(context).repository;
  unawaited(repository.updateBundledModules().catchError((_) => false));
  if (store.shareUsage) {
    unawaited(
      currentAppVersion()
          .then((current) => repository.reportUsage(current))
          .catchError((_) {}),
    );
  }
}

Future<void> runStartupChecks(
  BuildContext context,
  LocalStore store, {
  bool checkModules = true,
}) async {
  startBackgroundStartupTasks(context, store);
  // 先拉取服务端配置（播放是否需登录），保证用户操作前已生效。
  await _loadServerConfig(context, store);
  await _checkAppUpdateAtStartup(context, store);
  if (context.mounted) {
    await _checkNoticeAtStartup(context);
  }
  if (checkModules && context.mounted) {
    await checkModuleUpdatesAtStartup(context, store);
  }
}

Future<void> _loadServerConfig(BuildContext context, LocalStore store) async {
  final repository = AppScope.of(context).repository;
  final requireLogin = await repository.checkPlayRequireLogin();
  if (requireLogin != null) {
    await store.setPlayRequireLogin(requireLogin);
  }
}

Future<void> _checkNoticeAtStartup(BuildContext context) async {
  if (_noticeChecked) return;
  _noticeChecked = true;
  final repository = AppScope.of(context).repository;
  final AppNotice? notice;
  try {
    notice = await repository.checkNotice();
  } catch (_) {
    return;
  }
  if (notice == null || !notice.popup || !context.mounted) return;
  await _showNotice(context, notice);
}

Future<void> _showNotice(BuildContext context, AppNotice notice) {
  final Color accent = switch (notice.level) {
    'danger' => const Color(0xFFE5484D),
    'warn' => const Color(0xFFF5A524),
    _ => const Color(0xFF4A7CFF),
  };
  final IconData icon = switch (notice.level) {
    'danger' => Icons.error_outline_rounded,
    'warn' => Icons.warning_amber_rounded,
    _ => Icons.campaign_outlined,
  };
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: Icon(icon, color: accent, size: 32),
      title: Text(notice.title.isEmpty ? tr('公告') : notice.title),
      content: SingleChildScrollView(
        child: Text(notice.content, style: const TextStyle(height: 1.6)),
      ),
      actions: [
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr('我知道了')),
          ),
        ),
      ],
    ),
  );
}

Future<void> _checkAppUpdateAtStartup(
  BuildContext context,
  LocalStore store,
) async {
  if (_checked) return;
  _checked = true;
  final repository = AppScope.of(context).repository;
  final String current;
  final AppUpdate update;
  try {
    current = await currentAppVersion();
    final latest = await repository.checkUpdate(current);
    if (latest == null) return;
    if (!latest.force && !store.checkUpdates) return;
    update = latest;
  } catch (_) {
    return;
  }
  if (!context.mounted) return;
  if (update.force) {
    await _showForcedUpdate(context, current, update);
    return;
  }
  if (update.version == store.ignoredUpdate) return;
  final choice = await _askUpdate(context, current, update, manual: false);
  switch (choice) {
    case _UpdateChoice.mute:
      await store.setCheckUpdates(false);
    case _UpdateChoice.skip:
      await store.setIgnoredUpdate(update.version);
    case _UpdateChoice.download:
      if (context.mounted) await _openRelease(context, update.url);
    case _UpdateChoice.dismiss || null:
      return;
  }
}

Future<void> _showForcedUpdate(
  BuildContext context,
  String current,
  AppUpdate update,
) async {
  var opened = false;
  var dialogOpen = true;
  final observer = _ResumeObserver(() {
    if (!dialogOpen || !opened) return;
    exitApp();
  });
  final binding = WidgetsBinding.instance;
  binding.addObserver(observer);
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final note = update.note.trim();
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) exitApp();
          },
          child: AlertDialog(
            title: Text(tr('发现新版本 {0}', [update.version])),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('当前版本 {0}，本次更新为强制更新，请下载安装后继续使用。', [current])),
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(note),
                ],
              ],
            ),
            actions: [
              FocusRing(
                radius: 20,
                child: FilledButton(
                  autofocus: true,
                  onPressed: () {
                    opened = true;
                    _openRelease(dialogContext, update.url);
                  },
                  child: Text(tr('立即更新')),
                ),
              ),
            ],
          ),
        );
      },
    );
  } finally {
    dialogOpen = false;
    binding.removeObserver(observer);
  }
  if (!opened) exitApp();
}

class _ResumeObserver extends WidgetsBindingObserver {
  _ResumeObserver(this.onResume);
  final VoidCallback onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}

Future<void> exitApp() async {
  await SystemNavigator.pop();
  exit(0);
}

Future<void> checkUpdateManually(BuildContext context) async {
  final repository = AppScope.of(context).repository;
  final messenger = ScaffoldMessenger.of(context);
  final String current;
  final AppUpdate? update;
  try {
    current = await currentAppVersion();
    final last = _lastManualCheck;
    if (last != null && DateTime.now().difference(last) < _manualCooldown) {
      update = _lastManualUpdate;
    } else {
      update = await repository.checkUpdate(current);
      _lastManualCheck = DateTime.now();
      _lastManualUpdate = update;
    }
  } catch (failure) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          failure is AppFailure
              ? tr('检查更新失败：{0}', [failure])
              : tr('检查更新失败，请稍后再试'),
        ),
      ),
    );
    return;
  }
  if (update == null) {
    messenger.showSnackBar(SnackBar(content: Text(tr('已是最新版本'))));
    return;
  }
  if (!context.mounted) return;
  if (update.force) {
    await _showForcedUpdate(context, current, update);
    return;
  }
  final choice = await _askUpdate(context, current, update, manual: true);
  if (choice == _UpdateChoice.download && context.mounted) {
    await _openRelease(context, update.url);
  }
}

Future<_UpdateChoice?> _askUpdate(
  BuildContext context,
  String current,
  AppUpdate update, {
  required bool manual,
}) {
  return showDialog<_UpdateChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(tr('发现新版本 {0}', [update.version])),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            manual
                ? tr('当前版本 {0}。', [current])
                : tr('当前版本 {0}。选「不再提醒」后可在设置 › 关于中重新打开检查更新。', [current]),
          ),
          () {
            final note = update.note.trim();
            if (note.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 12),
                Text(tr('更新内容：')),
                const SizedBox(height: 4),
                Text(note),
              ],
            );
          }(),
        ],
      ),
      actions: [
        for (final (choice, label) in [
          if (!manual) (_UpdateChoice.mute, tr('不再提醒')),
          if (!manual) (_UpdateChoice.skip, tr('忽略此版本')),
          (_UpdateChoice.dismiss, tr('忽略')),
        ])
          FocusRing(
            radius: 20,
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext, choice),
              child: Text(label),
            ),
          ),
        FocusRing(
          radius: 20,
          child: FilledButton(
            autofocus: true,
            onPressed: () =>
                Navigator.pop(dialogContext, _UpdateChoice.download),
            child: Text(tr('更新')),
          ),
        ),
      ],
    ),
  );
}

Future<void> _openRelease(BuildContext context, String url) async {
  final opened = await launchUrl(
    Uri.parse(url),
    mode: LaunchMode.externalApplication,
  ).catchError((_) => false);
  if (opened) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('无法打开浏览器，链接已复制'))));
  }
}
