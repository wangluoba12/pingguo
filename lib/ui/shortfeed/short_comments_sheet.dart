import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app_language.dart';

class ShortCommentsSheet extends StatefulWidget {
  const ShortCommentsSheet({
    super.key,
    required this.dramaId,
    required this.episodeId,
    required this.title,
  });

  final String dramaId;
  final String episodeId;
  final String title;

  @override
  State<ShortCommentsSheet> createState() => _ShortCommentsSheetState();
}

class _ShortCommentsSheetState extends State<ShortCommentsSheet> {
  final _input = TextEditingController();
  final _preferences = SharedPreferencesAsync();
  List<String> _comments = const [];
  bool _loading = true;
  bool _saving = false;
  bool _loadError = false;

  String get _key =>
      'short.comments.v1.${Uri.encodeComponent(widget.dramaId)}.${Uri.encodeComponent(widget.episodeId)}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await _preferences.getStringList(_key) ?? const <String>[];
      if (!mounted) return;
      setState(() {
        _comments = items;
        _loading = false;
        _loadError = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = true;
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (_loading || _loadError || _saving || text.isEmpty) return;
    final items = [text, ..._comments.take(199)];
    setState(() => _saving = true);
    try {
      await _preferences.setStringList(_key, items);
      if (!mounted) return;
      _input.clear();
      setState(() => _comments = items);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(tr('评论保存失败，请重试'))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Flexible(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .56,
      child: Theme(
        data: ThemeData.light(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('{0} · 评论', [widget.title]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: Color(0xff191919),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: tr('关闭'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded, color: Colors.black87),
                ),
              ],
            ),
            Text(tr('仅保存在本机'), style: const TextStyle(color: Colors.black54)),
            const SizedBox(height: 10),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _loadError
                  ? Center(
                      child: TextButton(
                        onPressed: _load,
                        child: Text(tr('重试')),
                      ),
                    )
                  : _comments.isEmpty
                  ? Center(
                      child: Text(
                        tr('暂无本机评论'),
                        style: const TextStyle(color: Colors.black54),
                      ),
                    )
                  : ListView.separated(
                      padding: EdgeInsets.zero,
                      itemCount: _comments.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          _comments[index],
                          style: const TextStyle(color: Colors.black87),
                        ),
                      ),
                    ),
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    enabled: !_loading && !_loadError && !_saving,
                    maxLength: 200,
                    maxLines: 1,
                    textInputAction: TextInputAction.send,
                    decoration: InputDecoration(
                      hintText: tr('写一条评论'),
                      counterText: '',
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading || _loadError || _saving ? null : _send,
                  child: Text(tr('保存')),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
