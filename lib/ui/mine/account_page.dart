import 'package:flutter/material.dart';

import '../../account_service.dart';
import '../../account_store.dart';
import '../../app_language.dart';
import '../widgets/focus_ring.dart';
import '../widgets/page_header.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    required this.account,
    this.onLoggedIn,
  });
  final AccountStore account;
  /// 登录/注册成功后调用，用于登录后续播等场景。
  final VoidCallback? onLoggedIn;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _userName = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _service = AccountService();
  var _mode = 0;
  var _busy = false;
  var _error = '';

  @override
  void dispose() {
    _userName.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _isLogin => _mode == 0;

  Future<void> _submit() async {
    final name = _userName.text.trim();
    final password = _password.text;
    if (name.isEmpty || password.isEmpty) {
      setState(() => _error = tr('请输入用户名和密码'));
      return;
    }
    if (!_isLogin) {
      if (password.length < 6) {
        setState(() => _error = tr('密码需要 6 至 128 个字符'));
        return;
      }
      if (password != _confirm.text) {
        setState(() => _error = tr('两次输入的密码不一致'));
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (_isLogin) {
        final result = await _service.login(name, password);
        await widget.account.saveLogin(result);
      } else {
        await _service.register(name, password);
        final result = await _service.login(name, password);
        await widget.account.saveLogin(result);
      }
      if (!mounted) return;
      widget.onLoggedIn?.call();
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      }
    } on AccountException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = tr('操作失败，请稍后再试'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              PageHeader(
                title: widget.account.loggedIn ? tr('账号') : tr('账号登录'),
                actions: [
                  IconButton(
                    tooltip: tr('返回'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (widget.account.loggedIn)
                _LoggedInView(account: widget.account)
              else ...[
                _ModeSwitcher(mode: _mode, onChanged: (value) {
                  setState(() {
                    _mode = value;
                    _error = '';
                  });
                }),
                TextField(
                  controller: _userName,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: tr('用户名'),
                    hintText: tr('字母或数字'),
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.person_outline),
                  ),
                ),
                TextField(
                  controller: _password,
                  enabled: !_busy,
                  obscureText: true,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: tr('密码'),
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.lock_outline),
                  ),
                ),
                if (!_isLogin)
                  TextField(
                    controller: _confirm,
                    enabled: !_busy,
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: tr('确认密码'),
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.lock_outline),
                    ),
                  ),
                if (_error.isNotEmpty)
                  Text(
                    _error,
                    style: TextStyle(color: colors.error, fontSize: 13),
                  ),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_isLogin ? tr('登录') : tr('注册')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeSwitcher extends StatelessWidget {
  const _ModeSwitcher({required this.mode, required this.onChanged});
  final int mode;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: FocusRing(
            radius: 12,
            child: _tab(context, 0, tr('登录'), colors),
          ),
        ),
        Expanded(
          child: FocusRing(
            radius: 12,
            child: _tab(context, 1, tr('注册'), colors),
          ),
        ),
      ],
    );
  }

  Widget _tab(BuildContext context, int value, String label, ColorScheme colors) {
    final selected = mode == value;
    return Material(
      color: selected ? colors.primary : colors.surfaceContainer,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: () => onChanged(value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: selected ? colors.onPrimary : colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _LoggedInView extends StatelessWidget {
  const _LoggedInView({required this.account});
  final AccountStore account;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final user = account.user!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Material(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              spacing: 8,
              children: [
                CircleAvatar(
                  radius: 32,
                  child: Icon(
                    Icons.person_rounded,
                    size: 32,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                Text(
                  user.displayName,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  user.groupName.isEmpty ? tr('已登录') : user.groupName,
                  style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
                ),
                if (user.points > 0)
                  Text(
                    tr('积分 {0}', [user.points.toString()]),
                    style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ),
        OutlinedButton(
          onPressed: () async {
            await account.logout();
            if (context.mounted) Navigator.of(context).pop();
          },
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          child: Text(tr('退出登录')),
        ),
      ],
    );
  }
}
