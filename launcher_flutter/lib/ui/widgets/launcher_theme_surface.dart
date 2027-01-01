import 'dart:convert';
import 'dart:async';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';
import '../../app/theme/theme_load_deadline.dart';
import '../../app/theme/theme_runtime_subscription.dart';
import '../../data/theme/launcher_executable_theme.dart';
import '../../data/theme/theme_web_document.dart';
import 'theme_web_view.dart';
import 'theme_user_actions.dart';
import 'theme_presentation.dart';
import 'launcher_widgets.dart';

class ThemeHostRequest {
  const ThemeHostRequest({required this.id, required this.payload});

  final String id;
  final Map<String, Object?> payload;
}

ThemeHostRequest? parseThemeHostRequest(Object? value) {
  if (value is! Map ||
      value.length != 3 ||
      value['id'] is! String ||
      !RegExp(r'^[a-zA-Z0-9_-]{1,96}$').hasMatch(value['id'] as String) ||
      value['method'] is! String ||
      value['params'] is! Map) {
    return null;
  }
  return ThemeHostRequest(
    id: value['id'] as String,
    payload: <String, Object?>{
      'method': value['method'],
      'params': value['params'],
    },
  );
}

Map<String, Object?> correlateThemeHostResponse(String id, Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    return <String, Object?>{
      'id': id,
      'ok': false,
      'error': <String, Object?>{'code': 'INVALID_RESPONSE'},
    };
  }
  return <String, Object?>{...Map<String, Object?>.from(value), 'id': id};
}

class LauncherThemeSurfaceHost extends StatelessWidget {
  @visibleForTesting
  static InAppWebViewController? webViewForTesting(BuildContext context) =>
      context.findAncestorStateOfType<_HtmlSurfaceState>()?._controller;

  const LauncherThemeSurfaceHost({
    super.key,
    required this.theme,
    required this.surface,
    required this.page,
    required this.onNavigate,
    this.onThemeRequest,
    this.onThemeAsyncRequest,
    this.startupStep,
    this.onThemeFailure,
    this.onThemeReady,
    this.featureSearch,
    this.stateChanges,
    this.readStorageChange,
    this.readPluginRevision,
  });

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final String page;
  final ValueChanged<String> onNavigate;
  final Map<String, Object?> Function(Object?)? onThemeRequest;
  final FutureOr<Map<String, Object?>> Function(Object?)? onThemeAsyncRequest;
  final int? startupStep;
  final VoidCallback? onThemeFailure;
  final FutureOr<void> Function()? onThemeReady;
  final Listenable? stateChanges;
  final Listenable? featureSearch;
  final Map<String, Object?>? Function()? readStorageChange;
  final int? Function()? readPluginRevision;

  @override
  Widget build(BuildContext context) {
    return switch (surface.engine) {
      LauncherThemeSurfaceEngine.dart => _DartSurface(
          theme: theme,
          surface: surface,
          page: page,
        ),
      LauncherThemeSurfaceEngine.html => _HtmlSurface(
          theme: theme,
          surface: surface,
          onThemeRequest: onThemeRequest,
          onThemeAsyncRequest: onThemeAsyncRequest,
          startupStep: startupStep,
          onThemeFailure: onThemeFailure,
          onThemeReady: onThemeReady,
          page: page,
          featureSearch: featureSearch,
          stateChanges: stateChanges,
          readStorageChange: readStorageChange,
          readPluginRevision: readPluginRevision,
        ),
      LauncherThemeSurfaceEngine.widget => _WidgetSpecSurface(
          theme: theme,
          surface: surface,
          onNavigate: onNavigate,
        ),
    };
  }
}

class _DartSurface extends StatelessWidget {
  const _DartSurface({
    required this.theme,
    required this.surface,
    required this.page,
  });

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final String page;

  @override
  Widget build(BuildContext context) {
    final source = theme.sources[surface.entry];
    if (source == null) return const Small('主题界面无法读取');
    return CompilerWidget(
      key: ValueKey('${surface.entry}:$page'),
      packages: <String, Map<String, String>>{
        'theme': <String, String>{'main.dart': source},
      },
      library: 'package:theme/main.dart',
      function: '${surface.className}.',
      args: <String, Object?>{'page': page},
      onError: (errorContext, error, stackTrace) => LauncherCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const H2('主题界面运行失败'),
            const SizedBox(height: 8),
            SelectableText(
              '$error',
              style: TextStyle(
                color: LauncherTheme.of(errorContext).colors.bad,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HtmlSurface extends StatefulWidget {
  const _HtmlSurface(
      {required this.theme,
      required this.surface,
      this.onThemeRequest,
      this.onThemeAsyncRequest,
      this.startupStep,
      this.onThemeFailure,
      this.onThemeReady,
      this.featureSearch,
      this.stateChanges,
      this.readStorageChange,
      this.readPluginRevision,
      required this.page});

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final Map<String, Object?> Function(Object?)? onThemeRequest;
  final FutureOr<Map<String, Object?>> Function(Object?)? onThemeAsyncRequest;
  final int? startupStep;
  final VoidCallback? onThemeFailure;
  final FutureOr<void> Function()? onThemeReady;

  final String page;

  final Listenable? stateChanges;
  final Listenable? featureSearch;
  final Map<String, Object?>? Function()? readStorageChange;
  final int? Function()? readPluginRevision;

  @override
  State<_HtmlSurface> createState() => _HtmlSurfaceState();
}

class _HtmlSurfaceState extends State<_HtmlSurface>
    with WidgetsBindingObserver {
  InAppWebViewController? _controller;
  final _actions = ThemeUserActions();
  bool _readyAccepted = false;
  Widget? _view;
  bool _visible = true;
  bool _loaded = false;
  bool _paused = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _actions.clear();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_visible == visible) return;
    if (!visible) _actions.clear();
    _visible = visible;
    _syncVisibility();
  }

  // IndexedStack 保留离开的局部页面。等导航和脚本加载完，再暂停后台
  // 文档，避免加载尚未完成就挂起，导致下一次打开时握手超时。
  void _syncVisibility() {
    final controller = _controller;
    if (controller == null || !_loaded || _failureReported) return;
    if (!_visible) _subscription?.stop();
    if (_paused == _visible) {
      _paused = !_visible;
      if (_document.origin.usesWebView2) {
        final request = _paused ? controller.pause() : controller.resume();
        unawaited(request.catchError((Object _) {}));
      } else {
        // WebKit 没有桌面 pause 接口，仅恢复由本次切页暂停的动画。
        final script = _paused
            ? '''(() => {
              const list = (document.getAnimations?.() || []).filter(a => a.playState === 'running');
              list.forEach(a => a.pause());
              window.__whalePaused = list;
            })()'''
            : '''(() => {
              const list = window.__whalePaused || [];
              list.forEach(a => { if (a.playState === 'paused') a.play(); });
              delete window.__whalePaused;
            })()''';
        unawaited(controller
            .evaluateJavascript(source: script)
            .catchError((Object _) => null));
      }
    }
    if (_visible) _subscribe(controller);
  }

  @override
  void didUpdateWidget(covariant _HtmlSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != widget.page || oldWidget.theme != widget.theme) {
      _actions.clear();
    }
    if (oldWidget.startupStep != widget.startupStep) _publishStep();
    if (oldWidget.featureSearch != widget.featureSearch) {
      oldWidget.featureSearch?.removeListener(_openSearch);
      widget.featureSearch?.addListener(_openSearch);
    }
    final controller = _controller;
    // 壳层每次重建都会生成桥接回调，订阅读取最新 widget 即可；重订阅会重复发送初始事件。
    if (controller != null &&
        _loaded &&
        _visible &&
        !_failureReported &&
        (oldWidget.stateChanges != widget.stateChanges ||
            (oldWidget.onThemeRequest == null) !=
                (widget.onThemeRequest == null))) {
      _subscribe(controller);
    }
  }

  void _publishStep() {
    final step = widget.startupStep;
    if (step == null || !_loaded || _controller == null) return;
    unawaited(_controller!
        .evaluateJavascript(
            source:
                "window.whaleStartupStep=$step;window.dispatchEvent(new Event('whale:startup'));")
        .catchError((Object _) => null));
  }

  late final ThemeLoadDeadline _loadDeadline;
  ThemeRuntimeSubscription? _subscription;
  String? _script;
  late final _document = ThemeWebDocument(widget.theme, widget.surface.entry);
  String? _error;
  bool _failureReported = false;

  void _reportFailure() {
    _loadDeadline.cancel();
    if (_failureReported) return;
    _failureReported = true;
    final onThemeFailure = widget.onThemeFailure;
    if (onThemeFailure == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) onThemeFailure();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _actions.clear();
    _loadDeadline.cancel();
    widget.featureSearch?.removeListener(_openSearch);
    _subscription?.stop();
    super.dispose();
  }

  void _openSearch() {
    if (!mounted || !_visible || _failureReported) return;
    _controller
        ?.evaluateJavascript(
            source:
                "window.dispatchEvent(new CustomEvent('whale:features.search'));")
        .catchError((Object _) => null);
  }

  void _subscribe(InAppWebViewController controller) {
    _subscription?.stop();
    final source = widget.stateChanges;
    final request = widget.onThemeRequest;
    if (!mounted || source == null || request == null) return;
    _subscription = ThemeRuntimeSubscription(
      source: source,
      readStatus: () => widget.onThemeRequest!(
          {'method': 'runtime.getStatus', 'params': <String, Object?>{}}),
      readSettings: () => widget.onThemeRequest!(
          {'method': 'settings.get', 'params': <String, Object?>{}}),
      readNavigation: () => widget.onThemeRequest!(
          {'method': 'navigation.getCurrent', 'params': <String, Object?>{}}),
      readStorageChange: () => widget.readStorageChange?.call(),
      readPluginRevision: () => widget.readPluginRevision?.call(),
      emitPluginChange: (revision) {
        if (!mounted || !_visible || _failureReported) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:plugins.changed', {detail: {revision: $revision}}));")
            .catchError((Object _) => null);
      },
      emit: (status) {
        if (!mounted) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:runtime.changed', {detail: ${jsonEncode(status)}}));")
            .catchError((Object _) => null);
      },
      emitSettings: (settings) {
        if (!mounted) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:settings.changed', {detail: ${jsonEncode(settings)}}));")
            .catchError((Object _) => null);
      },
      emitNavigation: (navigation) {
        if (!mounted) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:navigation.changed', {detail: ${jsonEncode(navigation)}}));")
            .catchError((Object _) => null);
      },
      emitStorageChange: (change) {
        if (!mounted) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:storage.changed', {detail: ${jsonEncode(change)}}));")
            .catchError((Object _) => null);
      },
    )..start();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.featureSearch?.addListener(_openSearch);
    _loadDeadline = ThemeLoadDeadline(onTimeout: () {
      if (!mounted || _failureReported) return;
      _subscription?.stop();
      setState(() => _error = '主题加载超时，请检查 WebView、入口及脚本');
      _reportFailure();
    })
      ..start(creatingView: true);
    final source = widget.theme.documents[widget.surface.entry];
    _script = widget.theme.sources[widget.surface.script];
    if (source == null ||
        (widget.surface.script.isNotEmpty && _script == null)) {
      _error = '缺少已校验的主题资源';
      _reportFailure();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      if (widget.page == 'startup') return const SizedBox.shrink();
      return LauncherCard(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SelectableText('主题界面加载失败：$_error'),
          if (widget.onThemeRequest != null)
            TextButton(
                onPressed: () => widget.onThemeRequest!({
                      'method': 'navigation.openNative',
                      'params': {'page': widget.page},
                    }),
                child: const Text('打开原生页面')),
        ],
      ));
    }
    // WebView 的回调通过 State.widget 获取最新桥接。普通通知无需重配原生视图。
    final view = _view ??= buildThemeWebView(
      document: _document,
      transparent: false,
      onLoadFailure: () {
        if (!mounted || _failureReported) return;
        setState(() => _error = '无法打开主题入口');
        _reportFailure();
      },
      onCreated: (controller) {
        if (!mounted || _failureReported) return false;
        _controller = controller;
        _loadDeadline.start();
        if (widget.onThemeRequest != null) {
          controller.addJavaScriptHandler(
              handlerName: 'whaleTheme',
              callback: (List<dynamic> args) async {
                if (!mounted || args.length != 1) {
                  return {
                    'ok': false,
                    'error': {'code': 'INVALID_REQUEST'}
                  };
                }
                final request = parseThemeHostRequest(args.single);
                if (request == null) {
                  return {
                    'ok': false,
                    'error': {'code': 'INVALID_REQUEST'}
                  };
                }
                final id = request.id;
                final payload = request.payload;
                final params = payload['params'] as Map;
                if (payload['method'] == 'theme.presented' &&
                    params.isEmpty &&
                    !_failureReported &&
                    _readyAccepted) {
                  ThemePresentation.signal(widget.theme);
                  return {'id': id, 'ok': true, 'result': null};
                }
                if (payload['method'] == 'theme.ready' &&
                    (params.isEmpty ||
                        (params.length == 1 &&
                            params['deferPresentation'] == true))) {
                  if (_failureReported) {
                    return {
                      'id': id,
                      'ok': false,
                      'error': {'code': 'THEME_INACTIVE'}
                    };
                  }
                  _loadDeadline.cancel();
                  await widget.onThemeReady?.call();
                  _readyAccepted = true;
                  if (params.isEmpty && mounted) {
                    ThemePresentation.signal(widget.theme);
                  }
                  // 激活后的第一批业务请求需要使用更新后的桥接权限。
                  if (mounted &&
                      widget.onThemeReady != null &&
                      widget.stateChanges == null) {
                    await WidgetsBinding.instance.endOfFrame;
                  }
                  return {'id': id, 'ok': true, 'result': null};
                }
                if (!_actions.accept(payload['method'] as String,
                    visible: _visible &&
                        !_failureReported &&
                        ModalRoute.isCurrentOf(context) != false)) {
                  return {
                    'id': id,
                    'ok': false,
                    'error': {'code': 'USER_ACTION_REQUIRED'}
                  };
                }
                final response =
                    await (widget.onThemeAsyncRequest?.call(payload) ??
                        widget.onThemeRequest!(payload));
                if (payload['method'] == 'dialogs.show' &&
                    response['ok'] == true &&
                    (response['result'] == true ||
                        response['result'] is String) &&
                    mounted &&
                    _visible) {
                  _actions.confirmed();
                }
                return correlateThemeHostResponse(id, response);
              });
        }
        return true;
      },
      onLoadStop: (controller, url) async {
        final script = _script;
        if (script != null && script.trim().isNotEmpty) {
          try {
            await controller.evaluateJavascript(source: script);
          } catch (error) {
            if (!mounted) return;
            _subscription?.stop();
            setState(() => _error = '$error');
            _reportFailure();
            return;
          }
        }
        if (!mounted || _failureReported) return;
        if (widget.onThemeReady == null) _loadDeadline.cancel();
        _loaded = true;
        _publishStep();
        if (widget.page == 'startup') {
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          setState(() {});
        }
        _syncVisibility();
      },
      onLoadStart: (controller, url) {
        _actions.clear();
        _loaded = false;
        _subscription?.stop();
        if (!_failureReported) _loadDeadline.start();
      },
      onReceivedError: (controller, request, error) {
        if (mounted && (request.isForMainFrame ?? false)) {
          _subscription?.stop();
          setState(() => _error = '${error.description} (${error.type})');
          _reportFailure();
        }
      },
    );
    if (widget.page == 'startup') {
      return AnimatedOpacity(
          opacity: _loaded ? 1 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          child: view);
    }
    return _actions.listen(view);
  }
}

class _WidgetSpecSurface extends StatelessWidget {
  const _WidgetSpecSurface({
    required this.theme,
    required this.surface,
    required this.onNavigate,
  });

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final ValueChanged<String> onNavigate;

  @override
  Widget build(BuildContext context) {
    final decoded = theme.widgets[surface.entry];
    if (decoded == null) return const Small('主题界面无法读取');
    return _ThemeNode(
      value: decoded,
      theme: theme,
      onNavigate: onNavigate,
    );
  }
}

class _ThemeNode extends StatelessWidget {
  const _ThemeNode({
    required this.value,
    required this.theme,
    required this.onNavigate,
  });

  final Object? value;
  final LauncherExecutableTheme theme;
  final ValueChanged<String> onNavigate;

  @override
  Widget build(BuildContext context) {
    if (value is List) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final child in value as List)
            _ThemeNode(value: child, theme: theme, onNavigate: onNavigate),
        ],
      );
    }
    if (value is! Map<String, dynamic>) {
      return const SizedBox.shrink();
    }
    final data = value as Map<String, dynamic>;
    final children = data['children'] is List
        ? (data['children'] as List)
            .map<Widget>((child) => _ThemeNode(
                  value: child,
                  theme: theme,
                  onNavigate: onNavigate,
                ))
            .toList(growable: false)
        : const <Widget>[];
    final node = switch (data['type']) {
      'column' => Column(
          crossAxisAlignment: _crossAxis(data['crossAxis']),
          mainAxisSize: MainAxisSize.min,
          children: _spaced(children, data['gap']),
        ),
      'row' => Row(
          crossAxisAlignment: _crossAxis(data['crossAxis']),
          mainAxisSize: MainAxisSize.min,
          children: _spaced(children, data['gap']),
        ),
      'stack' => Stack(children: children),
      'center' => Center(child: children.firstOrNull),
      'padding' => Padding(
          padding: _edgeInsets(data['padding']),
          child: children.firstOrNull,
        ),
      'container' => Container(
          width: _number(data['width']),
          height: _number(data['height']),
          padding: _edgeInsets(data['padding']),
          decoration: BoxDecoration(
            color: _color(data['background']),
            borderRadius: BorderRadius.circular(_number(data['radius']) ?? 0),
            border: data['border'] == null
                ? null
                : Border.all(color: _color(data['border'])!),
          ),
          child: children.firstOrNull,
        ),
      'text' => Text(
          '${data['text'] ?? ''}',
          textAlign: _textAlign(data['align']),
          style: TextStyle(
            color: _color(data['color']),
            fontSize: _number(data['size']),
            fontWeight: data['bold'] == true ? FontWeight.w600 : null,
          ),
        ),
      'spacer' => const Spacer(),
      'divider' => const Divider(height: 1),
      'image' when theme.resources.containsKey(data['src']) => Image.memory(
          theme.resources[data['src']]!,
          fit: _fit(data['fit']),
          width: _number(data['width']),
          height: _number(data['height']),
          errorBuilder: (_, __, ___) => const Small('主题图片无法读取'),
        ),
      'image' => const Small('主题图片无法读取'),
      'button' => LauncherButton(
          '${data['text'] ?? '按钮'}',
          onPressed: data['page'] is String
              ? () => onNavigate(data['page'] as String)
              : null,
        ),
      _ => const Small('未知主题节点'),
    };
    final width = _number(data['width']);
    final height = _number(data['height']);
    final margin = _edgeInsets(data['margin']);
    return Padding(
      padding: margin,
      child: SizedBox(width: width, height: height, child: node),
    );
  }

  static List<Widget> _spaced(List<Widget> children, Object? rawGap) {
    final gap = _number(rawGap) ?? 0;
    if (gap <= 0 || children.length < 2) return children;
    return <Widget>[
      for (var i = 0; i < children.length; i++) ...<Widget>[
        if (i > 0) SizedBox(width: gap, height: gap),
        children[i],
      ],
    ];
  }

  static CrossAxisAlignment _crossAxis(Object? value) => switch (value) {
        'start' => CrossAxisAlignment.start,
        'end' => CrossAxisAlignment.end,
        'center' => CrossAxisAlignment.center,
        'stretch' => CrossAxisAlignment.stretch,
        _ => CrossAxisAlignment.start,
      };

  static TextAlign _textAlign(Object? value) => switch (value) {
        'center' => TextAlign.center,
        'end' => TextAlign.end,
        _ => TextAlign.start,
      };

  static BoxFit _fit(Object? value) => switch (value) {
        'contain' => BoxFit.contain,
        'stretch' => BoxFit.fill,
        'none' => BoxFit.none,
        _ => BoxFit.cover,
      };

  static EdgeInsets _edgeInsets(Object? value) {
    if (value is num) return EdgeInsets.all(value.toDouble());
    if (value is! Map) return EdgeInsets.zero;
    return EdgeInsets.fromLTRB(
      _number(value['left']) ?? 0,
      _number(value['top']) ?? 0,
      _number(value['right']) ?? 0,
      _number(value['bottom']) ?? 0,
    );
  }

  static double? _number(Object? value) =>
      value is num && value.isFinite ? value.toDouble() : null;

  static Color? _color(Object? value) {
    if (value is! String ||
        !RegExp(r'^#[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?$').hasMatch(value)) {
      return null;
    }
    final raw = value.substring(1);
    return Color(int.parse(raw.length == 6 ? 'FF$raw' : raw, radix: 16));
  }
}
