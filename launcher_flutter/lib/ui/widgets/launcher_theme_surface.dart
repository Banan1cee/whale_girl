import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_theme.dart';
import '../../app/theme/theme_load_deadline.dart';
import '../../app/theme/theme_runtime_subscription.dart';
import '../../data/theme/launcher_executable_theme.dart';
import '../../data/theme/launcher_theme_html.dart';
import '../../data/theme/theme_resource_uri.dart';
import '../../data/theme/theme_sdk.dart';
import 'launcher_widgets.dart';

class LauncherThemeSurfaceHost extends StatelessWidget {
  const LauncherThemeSurfaceHost({
    super.key,
    required this.theme,
    required this.surface,
    required this.page,
    required this.onNavigate,
    this.onThemeRequest,
    this.onThemeFailure,
    this.stateChanges,
  });

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final String page;
  final ValueChanged<String> onNavigate;
  final Map<String, Object?> Function(Object?)? onThemeRequest;
  final VoidCallback? onThemeFailure;
  final Listenable? stateChanges;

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
          onThemeFailure: onThemeFailure,
          page: page,
          stateChanges: stateChanges,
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
    final source = File(theme.absolutePath(surface.entry)).readAsStringSync();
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
      this.onThemeFailure,
      this.stateChanges,
      required this.page});

  final LauncherExecutableTheme theme;
  final LauncherThemeSurface surface;
  final Map<String, Object?> Function(Object?)? onThemeRequest;
  final VoidCallback? onThemeFailure;

  final String page;

  final Listenable? stateChanges;

  @override
  State<_HtmlSurface> createState() => _HtmlSurfaceState();
}

class _HtmlSurfaceState extends State<_HtmlSurface> {
  late final ThemeLoadDeadline _loadDeadline;
  ThemeRuntimeSubscription? _subscription;
  String? _script;
  late final String _html;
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
    _loadDeadline.cancel();
    _subscription?.stop();
    super.dispose();
  }

  void _subscribe(InAppWebViewController controller) {
    _subscription?.stop();
    final source = widget.stateChanges;
    final request = widget.onThemeRequest;
    if (!mounted || source == null || request == null) return;
    _subscription = ThemeRuntimeSubscription(
      source: source,
      readStatus: () => request(
          {'method': 'runtime.getStatus', 'params': <String, Object?>{}}),
      emit: (status) {
        if (!mounted) return;
        controller
            .evaluateJavascript(
                source:
                    "window.dispatchEvent(new CustomEvent('whale:runtime.changed', {detail: ${jsonEncode(status)}}));")
            .catchError((Object _) => null);
      },
    )..start();
  }

  @override
  void initState() {
    super.initState();
    _loadDeadline = ThemeLoadDeadline(onTimeout: () {
      if (!mounted || _failureReported) return;
      _subscription?.stop();
      setState(() => _error = '主题页面加载超过 5 秒，请检查入口及脚本');
      _reportFailure();
    })..start();
    try {
      var source = File(widget.theme.absolutePath(widget.surface.entry))
          .readAsStringSync();
      if (widget.onThemeRequest != null) {
        final head = RegExp(r'<head\b[^>]*>', caseSensitive: false);
        final sdk = '<script>$themeSdkScript</script>';
        source = head.hasMatch(source)
            ? source.replaceFirstMapped(head, (m) => '${m[0]}$sdk')
            : '$sdk$source';
      }
      _html = secureLauncherThemeHtml(source);
    } catch (error) {
      _error = '$error';
      _html = '';
      _reportFailure();
    }
    if (widget.surface.script.isNotEmpty) {
      try {
        _script = File(widget.theme.absolutePath(widget.surface.script))
            .readAsStringSync();
      } catch (error) {
        _error = '$error';
        _reportFailure();
      }
    }
  }

  bool _allowsUri(Uri? uri) {
    if (uri == null || uri.scheme == 'data') return true;
    if (uri.scheme != 'file') return false;
    try {
      final root =
          p.normalize(Directory(widget.theme.installDirectory).absolute.path);
      final candidate = p.normalize(File(uri.toFilePath()).absolute.path);
      final normalizedRoot = Platform.isWindows ? root.toLowerCase() : root;
      final normalizedCandidate =
          Platform.isWindows ? candidate.toLowerCase() : candidate;
      return normalizedCandidate
          .startsWith('$normalizedRoot${Platform.pathSeparator}');
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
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
    return InAppWebView(
      onWebViewCreated: (controller) {
        if (widget.onThemeRequest != null) {
          controller.addJavaScriptHandler(
              handlerName: 'whaleTheme',
              callback: (List<dynamic> args) {
                if (!mounted || args.length != 1) {
                  return {
                    'ok': false,
                    'error': {'code': 'INVALID_REQUEST'}
                  };
                }
                return widget.onThemeRequest!(args.single);
              });
        }
      },
      initialData: InAppWebViewInitialData(
        data: _html,
        baseUrl: WebUri(themeDocumentBaseUri(
          widget.theme.absolutePath(widget.surface.entry),
          windows: Platform.isWindows,
        ).toString()),
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        allowFileAccess: true,
        allowFileAccessFromFileURLs: false,
        allowUniversalAccessFromFileURLs: false,
        cacheEnabled: false,
        incognito: true,
        transparentBackground: false,
        useShouldInterceptRequest: true,
      ),
      shouldInterceptRequest: (controller, request) async {
        if (_allowsUri(request.url)) return null;
        return WebResourceResponse(
          data: Uint8List(0),
          contentType: 'text/plain',
          statusCode: 403,
          reasonPhrase: 'Blocked by launcher',
          headers: const <String, String>{'content-type': 'text/plain'},
        );
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final uri = action.request.url;
        return uri?.scheme == 'file' && _allowsUri(uri)
            ? NavigationActionPolicy.ALLOW
            : NavigationActionPolicy.CANCEL;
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
        _loadDeadline.cancel();
        _subscribe(controller);
      },
      onLoadStart: (controller, url) {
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
    final decoded = jsonDecode(
      File(theme.absolutePath(surface.entry)).readAsStringSync(),
    );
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
      'image' => Image.file(
          File(theme.absolutePath('${data['src'] ?? ''}')),
          fit: _fit(data['fit']),
          width: _number(data['width']),
          height: _number(data['height']),
          errorBuilder: (_, __, ___) => const Small('主题图片无法读取'),
        ),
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
