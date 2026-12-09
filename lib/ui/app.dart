import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../app_build.dart';
import '../account_store.dart';
import '../app_device.dart';
import '../app_language.dart';
import '../background_downloads.dart';
import '../content_translation.dart';
import '../core_bridge.dart';
import '../local_store.dart';
import '../theme_color.dart';
import '../webdav_sync.dart';
import 'app_scope.dart';
import 'cover_blur.dart';
import 'device_registration.dart';
import 'player/player_input.dart';
import 'shell/app_shell.dart';
import 'terms_page.dart';
import 'theme/app_theme.dart';
import 'theme/motion.dart';
import 'theme/system_color.dart';
import 'users/unlock_page.dart';
import 'widgets/focus_ring.dart';

class DuanjuApp extends StatefulWidget {
  const DuanjuApp({
    super.key,
    required this.repository,
    this.store,
    this.account,
    this.bootstrapError,
    this.onRetry,
    this.television = false,
    this.version = '',
  });
  final AppRepository repository;
  final LocalStore? store;
  final AccountStore? account;
  final String? bootstrapError;
  final VoidCallback? onRetry;
  final bool television;
  final String version;

  @override
  State<DuanjuApp> createState() => _DuanjuAppState();
}

class _DuanjuAppState extends State<DuanjuApp> with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  GlobalKey<AppShellState>? _shell;
  int? _shellEpoch;
  Color? _systemColor;
  int? _profileEpoch;
  var _television = false;
  var _phone = false;
  (Color, bool, bool)? _themeKey;
  CoverBlur? _coverBlur;
  late (ThemeData, ThemeData) _themes;
  WebDavSyncController? _webDavSync;
  String? _syncedLanguage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance
      ..addEarlyKeyEventHandler(_blockKeyboardFocus)
      ..addEarlyKeyEventHandler(_leaveTextField)
      ..addEarlyKeyEventHandler(_scrollPage)
      ..addLateKeyEventHandler(_escape);
    if (widget.store case final store?) {
      _webDavSync = WebDavSyncController(store);
    }
    _loadSystemColor();
  }

  @override
  void didUpdateWidget(DuanjuApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _webDavSync?.dispose();
      _webDavSync = widget.store == null
          ? null
          : WebDavSyncController(widget.store!);
    }
  }

  @override
  void dispose() {
    _webDavSync?.dispose();
    FocusManager.instance
      ..removeEarlyKeyEventHandler(_blockKeyboardFocus)
      ..removeEarlyKeyEventHandler(_leaveTextField)
      ..removeEarlyKeyEventHandler(_scrollPage)
      ..removeLateKeyEventHandler(_escape);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadSystemColor();
      _webDavSync?.onResumed();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _webDavSync?.onPaused();
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) => setState(() {});

  void _rebuildAll() {
    void rebuild(Element element) {
      element.markNeedsBuild();
      element.visitChildren(rebuild);
    }

    if (mounted) (context as Element).visitChildren(rebuild);
  }

  Future<void> _loadSystemColor() async {
    final color = await readSystemColor();
    if (mounted && color != _systemColor) {
      setState(() => _systemColor = color);
    }
  }

  static final _focusKeys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  KeyEventResult _blockKeyboardFocus(KeyEvent event) {
    if (PlayerKeyClaim.isClaimed(event)) return KeyEventResult.handled;
    if (_television) return KeyEventResult.ignored;
    final key = event.logicalKey;
    return key == LogicalKeyboardKey.tab ||
            focusedTextField() == null &&
                !keyboardControlsFocused(event) &&
                _focusKeys.contains(key)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  KeyEventResult _leaveTextField(KeyEvent event) {
    if (!_television || event is KeyUpEvent) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null ||
        focusedTextField() == null ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    return direction != null && focus.focusInDirection(direction)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  KeyEventResult _scrollPage(KeyEvent event) {
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (_television ||
        PlayerKeyClaim.isClaimed(event) ||
        event is KeyUpEvent ||
        (key != LogicalKeyboardKey.pageUp &&
            key != LogicalKeyboardKey.pageDown) ||
        keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboardControlsFocused(event) ||
        (focusedTextField()?.widget.maxLines ?? 1) != 1) {
      return KeyEventResult.ignored;
    }
    final position = _centerScrollPosition();
    if (position == null) return KeyEventResult.ignored;
    final forward =
        (key == LogicalKeyboardKey.pageDown) !=
        (position.axisDirection == AxisDirection.up);
    final step = 0.8 * position.viewportDimension * (forward ? 1 : -1);
    position.moveTo(
      (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: Motion.short,
      curve: Motion.standard,
    );
    return KeyEventResult.handled;
  }

  static ScrollPosition? _centerScrollPosition() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return null;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      view.physicalSize.center(Offset.zero) / view.devicePixelRatio,
      view.viewId,
    );
    for (final entry in result.path) {
      if (entry.target
          case RenderViewportBase(offset: final ScrollPosition position)
          when position.axis == Axis.vertical &&
              position.hasContentDimensions &&
              position.maxScrollExtent > position.minScrollExtent) {
        return position;
      }
    }
    return null;
  }

  KeyEventResult _escape(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    return _navigateBack() ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  void _pointerDown(PointerDownEvent event) {
    if (!desktopPlatform ||
        event.buttons != kBackMouseButton ||
        PlayerPointerClaim.isClaimed(event)) {
      return;
    }
    _navigateBack();
  }

  bool _navigateBack() {
    final context =
        focusedTextField()?.context ??
        FocusManager.instance.primaryFocus?.context;
    if (context != null) {
      const intent = DismissIntent();
      final action = Actions.maybeFind<DismissIntent>(context, intent: intent);
      if (action != null &&
          Actions.of(
            context,
          ).invokeActionIfEnabled(action, intent, context).$1) {
        return true;
      }
      final navigator = Navigator.maybeOf(context);
      if (navigator != null && navigator.canPop()) {
        unawaited(navigator.maybePop());
        return true;
      }
    }
    final root = _navigator.currentState;
    if (root != null && root.canPop()) {
      unawaited(root.maybePop());
      return true;
    }
    final shell = _shell?.currentState;
    if (shell != null && shell.canPopCurrentTab) {
      unawaited(shell.popCurrentTab());
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListenableBuilder(
      listenable: Listenable.merge([?store]),
      builder: (_, _) => _application(store),
    );
  }

  GlobalKey<AppShellState> _shellKey(int epoch) {
    if (_shell == null || _shellEpoch != epoch) {
      _shellEpoch = epoch;
      _shell = GlobalKey<AppShellState>();
    }
    return _shell!;
  }

  void _resetRoutes(LocalStore? store) {
    final epoch = store?.profileEpoch;
    if (epoch == _profileEpoch) return;
    final previous = _profileEpoch;
    _profileEpoch = epoch;
    if (previous == null) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _navigator.currentState?.popUntil((route) => route.isFirst),
    );
  }

  Widget _application(LocalStore? store) {
    final language = store?.language ?? 'zh';
    if (applyLanguage(language)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _rebuildAll());
    }
    if (store != null && language != _syncedLanguage) {
      _syncedLanguage = language;
      unawaited(BackgroundDownloads.syncLanguage(language));
    }
    final translating =
        englishActive &&
        ContentTranslation.supported &&
        (store?.translateContent ?? false);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => contentTranslation.sync(
        translating,
        onMissingModel: store == null
            ? null
            : () => unawaited(
                store.setTranslateContent(false).catchError((_) {}),
              ),
      ),
    );
    _resetRoutes(store);
    final formFactor = switch (store?.displayMode) {
      'television' => FormFactor.television,
      'phone' => FormFactor.phone,
      'pad' => FormFactor.pad,
      'window' => desktopPlatform ? FormFactor.window : FormFactor.pad,
      _ => widget.television ? FormFactor.television : null,
    };
    final television = formFactor == FormFactor.television;
    if (television != _television) {
      unawaited(AppDevice.setTelevisionMode(television));
    }
    _television = television;
    if (store != null) {
      _coverBlur ??= store.blurCoversButton
          ? CoverBlur.values.byName(store.blurCoversLaunch)
          : CoverBlur.off;
    }
    final coverBlur = _coverBlur ?? CoverBlur.off;
    final systemColor = (store?.followSystemColor ?? true)
        ? _systemColor
        : null;
    final seed =
        systemColor ?? Color((store?.themeColor ?? ThemeColor.orange).seed);
    final pureBlack = store?.pureBlack ?? false;
    if ((seed, television, pureBlack) != _themeKey) {
      _themeKey = (seed, television, pureBlack);
      _themes = (
        AppTheme.build(seed, Brightness.light, television: television),
        AppTheme.build(
          seed,
          Brightness.dark,
          television: television,
          pureBlack: pureBlack,
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FocusManager.instance.highlightStrategy = television
          ? FocusHighlightStrategy.alwaysTraditional
          : FocusHighlightStrategy.alwaysTouch,
    );
    return MaterialApp(
      navigatorKey: _navigator,
      title: appName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const FocusOutlineScrollBehavior(),
      locale: appLocale,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _themes.$1,
      darkTheme: _themes.$2,
      themeMode: AppTheme.mode(store?.themeMode ?? 'system'),
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: AppTheme.systemBars(Theme.of(context).brightness),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerDown,
          child: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
                  ActivateIntent(),
              SingleActivator(
                LogicalKeyboardKey.gameButtonA,
                includeRepeats: false,
              ): ActivateIntent(),
            },
            child: AppScope(
              repository: widget.repository,
              webDavSync: _webDavSync,
              account: widget.account,
              formFactor: formFactor,
              systemColorAvailable: _systemColor != null,
              version: widget.version,
              child: CoverBlurScope(
                mode: coverBlur,
                enabled: !television && (store?.blurCoversButton ?? false),
                everywhere: store?.blurAllCovers ?? false,
                onToggle: () => setState(
                  () => _coverBlur = coverBlur == CoverBlur.off
                      ? CoverBlur.all
                      : CoverBlur.off,
                ),
                child: Builder(
                  builder: (context) {
                    final phone =
                        AppScope.formFactorOf(context) == FormFactor.phone;
                    if (phone != _phone) {
                      _phone = phone;
                      unawaited(AppDevice.setPhoneMode(phone));
                    }
                    return FocusOutlineMotion(
                      child: FocusOutlineLayer(
                        child: FocusTraversalGroup(
                          policy: ReadingOrderTraversalPolicy(
                            requestFocusCallback: revealFocus,
                          ),
                          child: child!,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
      themeAnimationDuration: Motion.long,
      themeAnimationCurve: Motion.standard,
      home: switch (store) {
        null => _BootScreen(
          error: widget.bootstrapError,
          onRetry: widget.onRetry,
        ),
        LocalStore(acceptedTerms: < termsVersion) => TermsPage(store: store),
        LocalStore(locked: true) => UnlockPage(store: store),
        _ => DeviceRegistrationGate(
          store: store,
          child: AppShell(key: _shellKey(store.profileEpoch), store: store),
        ),
      },
    );
  }
}

class _BootScreen extends StatefulWidget {
  const _BootScreen({this.error, this.onRetry});
  final String? error;
  final VoidCallback? onRetry;

  @override
  State<_BootScreen> createState() => _BootScreenState();
}

/// 启动画面：圆角图标 + 呼吸光晕 + 扩散光环 + 扫光 + 逐字浮现的名称。
class _BootScreenState extends State<_BootScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..forward();
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: Interval(0.25, 0.75, curve: Curves.easeOut),
  );

  static const _size = 104.0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _icon() {
    final t = _controller;
    final pop = Tween<double>(begin: 0.6, end: 1).animate(
      CurvedAnimation(
        parent: t,
        curve: const Interval(0, 0.42, curve: Curves.elasticOut),
      ),
    );
    final glow = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: t, curve: const Interval(0, 0.35)),
    );
    return SizedBox(
      width: 220,
      height: 220,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 扩散光环：两道先后向外淡出的圆环
          for (final delay in [0.18, 0.5])
            AnimatedBuilder(
              animation: t,
              builder: (_, _) {
                final v = Interval(delay, delay + 0.4).transform(t.value);
                if (v <= 0 || v >= 1) return const SizedBox.shrink();
                return Transform.scale(
                  scale: 0.5 + v * 0.95,
                  child: Container(
                    width: 220,
                    height: 220,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.28 * (1 - v)),
                        width: 2,
                      ),
                    ),
                  ),
                );
              },
            ),
          // 呼吸光晕
          AnimatedBuilder(
            animation: t,
            builder: (_, _) {
              final breath = 0.5 + 0.5 * _sin(t.value * math.pi * 6);
              return Container(
                width: _size + 36 + breath * 10,
                height: _size + 36 + breath * 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      Colors.white.withValues(
                        alpha: glow.value * (0.16 + 0.08 * breath),
                      ),
                      Colors.white.withValues(alpha: 0),
                    ],
                  ),
                ),
              );
            },
          ),
          // 圆角图标 + 扫光
          ScaleTransition(
            scale: pop,
            child: Container(
              width: _size,
              height: _size,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(26),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.asset(
                      'assets/brand/launch_logo.png',
                      fit: BoxFit.cover,
                    ),
                    // 扫光：一道斜向高光从左上滑到右下
                    AnimatedBuilder(
                      animation: t,
                      builder: (_, _) {
                        final v = Interval(0.3, 0.75).transform(t.value);
                        return Transform.translate(
                          offset: Offset(-180 + v * 360, -180 + v * 360),
                          child: Container(
                            width: 70,
                            height: 300,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.white.withValues(alpha: 0),
                                  Colors.white.withValues(alpha: 0.38),
                                  Colors.white.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _title() {
    const title = appName;
    return [
      const SizedBox(height: 18),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < title.length; i++)
            AnimatedBuilder(
              animation: _controller,
              builder: (_, _) {
                final v = Interval(
                  0.3 + i * 0.07,
                  0.62 + i * 0.07,
                  curve: Curves.easeOutBack,
                ).transform(_controller.value);
                return Opacity(
                  opacity: v.clamp(0, 1),
                  child: Transform.translate(
                    offset: Offset(0, 16 * (1 - v)),
                    child: Text(
                      title[i],
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 4,
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    ];
  }

  Widget _progress() => widget.error == null
      ? const Padding(
          padding: EdgeInsets.only(top: 44),
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: Colors.white54,
            ),
          ),
        )
      : Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            children: [
              Text(
                widget.error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
              if (widget.onRetry != null) const SizedBox(height: 16),
              if (widget.onRetry != null)
                FilledButton(
                  onPressed: widget.onRetry,
                  child: Text(tr('重新打开')),
                ),
            ],
          ),
        );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xff1a1a1a),
    body: Center(
      child: FadeTransition(
        opacity: _fade,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [..._title(), _icon(), _progress()],
        ),
      ),
    ),
  );
}

double _sin(double x) => math.sin(x);
