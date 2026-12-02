class AppNotice {
  const AppNotice({
    required this.title,
    required this.content,
    this.level = 'info',
    this.popup = false,
  });

  factory AppNotice.fromJson(Map<String, Object?> json) => AppNotice(
    title: json['title'] as String? ?? '',
    content: json['content'] as String? ?? '',
    level: json['level'] as String? ?? 'info',
    popup: json['popup'] == true,
  );

  final String title;
  final String content;
  final String level;
  final bool popup;

  bool get isEmpty => title.isEmpty && content.isEmpty;
}
