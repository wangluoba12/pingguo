import 'package:package_info_plus/package_info_plus.dart';

class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.url,
    this.force = false,
    this.note = '',
  });

  factory AppUpdate.fromJson(Map<String, Object?> json) => AppUpdate(
    version: json['version'] as String? ?? '',
    url: json['url'] as String? ?? '',
    force: json['force'] == true,
    note: json['note'] as String? ?? '',
  );

  final String version;
  final String url;
  final bool force;
  final String note;
}

int baseBuildNumber(String buildNumber) =>
    (int.tryParse(buildNumber) ?? 0) % 1000;

Future<String> currentAppVersion() async {
  final info = await PackageInfo.fromPlatform();
  return '${info.version}+${baseBuildNumber(info.buildNumber)}';
}
