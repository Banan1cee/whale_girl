part of 'theme_web_view.dart';

/// Texture-backed WebKitGTK view. All document and SDK requests go through
/// the same Dart resource checks and user-action gate as the plugin backend.
class GtkThemeView extends StatefulWidget {
  const GtkThemeView({
    super.key,
    this.onActivation,
    required this.document,
    required this.transparent,
    required this.onCreated,
    required this.onLoadStart,
    required this.onLoadStop,
    required this.onFailure,
  });

  final ThemeWebDocument document;
  final bool transparent;
  final bool Function(ThemeWebController)? onCreated;
  final void Function(ThemeWebController, Uri?)? onLoadStart;
  final Future<void> Function(ThemeWebController, Uri?)? onLoadStop;
  final VoidCallback onFailure;
  final VoidCallback? onActivation;

  @override
  State<GtkThemeView> createState() => _GtkThemeState();
}

class _GtkThemeState extends State<GtkThemeView> implements ThemeWebController {
  static const _channel = MethodChannel('whale/desktop/web-themes');
  static final _views = <int, _GtkThemeState>{};
  static int _sequence = 0;

  final int _id = ++_sequence;
  final _focus = FocusNode(debugLabel: 'WebKitGTK theme');
  int? _texture;
  Size? _layout;
  bool _started = false, _active = true, _failed = false;
  ThemeScriptHandler? _handler;
  int _button = 1;
  bool _current = true;
  bool _focused = false;

  bool get _canFocus =>
      mounted &&
      !_failed &&
      !widget.transparent &&
      _texture != null &&
      _current &&
      _active &&
      _focus.hasPrimaryFocus;

  void _syncFocus() {
    final next = _canFocus;
    if (_focused == next) return;
    _focused = next;
    unawaited(_call<void>('input', {'action': next ? 'focus' : 'blur'}));
  }

  @override
  void initState() {
    super.initState();
    if (_views.isEmpty) _channel.setMethodCallHandler(_dispatch);
    _views[_id] = this;
  }

  static Future<Object?> _dispatch(MethodCall call) async {
    final args = call.arguments as Map;
    final view = _views[args['id']];
    if (view == null || !view.mounted || view._failed) return null;
    final doc = view.widget.document;
    final value = args['value'];
    switch (call.method) {
      case 'resource':
        final uri = Uri.tryParse(value as String);
        final resource = uri == null ? null : doc.lookupResource(uri);
        if (resource == null) return null;
        final (mime, bytes) = resource;
        return [
          mime.startsWith('text/') ? '$mime; charset=utf-8' : mime,
          bytes
        ];
      case 'start':
        if (value == doc.url.toString()) {
          view.widget.onLoadStart?.call(view, doc.url);
        }
      case 'loaded':
        if (value == doc.url.toString()) {
          await view.widget.onLoadStop?.call(view, doc.url);
        }
      case 'failed':
        view._fail();
      case 'activation':
        // 只有宿主 GTK 通道能交付实体按键，网页消息不能触发这条分支。
        if (view._focused && view._canFocus) view.widget.onActivation?.call();
      case 'message':
        final handler = view._handler;
        if (view.widget.transparent || handler == null || value is! String) {
          return null;
        }
        try {
          final args = jsonDecode(value);
          if (args is! List || args.length != 1) return null;
          return jsonEncode(await handler(args));
        } on FormatException {
          return null;
        }
    }
    return null;
  }

  void _fail() {
    if (_failed || !mounted) return;
    _failed = true;
    _syncFocus();
    widget.onFailure();
  }

  Future<T?> _call<T>(String method, [Map<String, Object> args = const {}]) =>
      _channel.invokeMethod<T>(method, {'id': _id, ...args});

  Future<void> _layoutView(Size size) async {
    if (!mounted || _failed || size != _layout) return;
    final bounds = {'width': size.width.ceil(), 'height': size.height.ceil()};
    try {
      if (_started) {
        await _call<void>('resize', bounds);
        return;
      }
      _started = true;
      if (widget.onCreated?.call(this) == false) return;
      final texture = await _call<int>('create', {
        ...bounds,
        'entry': widget.document.url.toString(),
        'transparent': widget.transparent,
      });
      if (!mounted) return;
      if (texture == null) return _fail();
      setState(() => _texture = texture);
      if (!_active) await pause();
    } catch (_) {
      _fail();
    }
  }

  @override
  void addJavaScriptHandler(
      {required String handlerName, required ThemeScriptHandler callback}) {
    if (handlerName == 'whaleTheme' && !widget.transparent) _handler = callback;
  }

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    if (!mounted || _failed) return null;
    final result = await _call<String>('evaluate', {'source': source});
    return result == null ? null : jsonDecode(result);
  }

  @override
  Future<void> pause() => _call<void>('active', {'value': false});

  @override
  Future<void> resume() => _call<void>('active', {'value': true});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    // 弹窗可能刻意保留底层焦点，单独判断路由，避免按键发给被遮住的页面。
    _current = ModalRoute.isCurrentOf(context) != false;
    final changed = _active != visible;
    _active = visible;
    if (changed && _texture != null && visible) unawaited(resume());
    _syncFocus();
    if (changed && _texture != null && !visible) unawaited(pause());
  }

  @override
  void dispose() {
    _views.remove(_id);
    _handler = null;
    _focus.dispose();
    if (_started) unawaited(_call<void>('dispose'));
    if (_views.isEmpty) _channel.setMethodCallHandler(null);
    super.dispose();
  }

  int get _modifiers {
    final keys = HardwareKeyboard.instance;
    return (keys.isShiftPressed ? 1 : 0) |
        (keys.isControlPressed ? 4 : 0) |
        (keys.isAltPressed ? 8 : 0) |
        (keys.isMetaPressed ? 1 << 26 : 0);
  }

  void _input(String action, [Map<String, Object> fields = const {}]) {
    if (_texture == null || !_current || !_active || _failed || !mounted) {
      return;
    }
    unawaited(_call<void>('input', {
      'action': action,
      'modifiers': _modifiers,
      ...fields,
    }));
  }

  void _pointer(String action, PointerEvent event) {
    if (action == 'down') {
      _focus.requestFocus();
      _button = event.buttons == kSecondaryMouseButton
          ? 3
          : event.buttons == kMiddleMouseButton
              ? 2
              : 1;
    }
    _input(action, {
      'x': event.localPosition.dx,
      'y': event.localPosition.dy,
      'button': _button,
      if (action == 'up' || (action == 'move' && event.down))
        'modifiers': _modifiers | (1 << (7 + _button)),
      if (event is PointerScrollEvent) ...{
        'dx': event.scrollDelta.dx / 40,
        'dy': event.scrollDelta.dy / 40,
      },
    });
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.isFinite && !size.isEmpty && _layout != size) {
          _layout = size;
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _layoutView(size));
        }
        if (_texture == null) return const SizedBox.expand();
        final view = Texture(textureId: _texture!);
        if (widget.transparent) return IgnorePointer(child: view);
        return Focus(
          focusNode: _focus,
          onFocusChange: (_) => _syncFocus(),
          child: MouseRegion(
            onEnter: (event) => _pointer('enter', event),
            onExit: (event) => _pointer('leave', event),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) => _pointer('down', event),
              onPointerMove: (event) => _pointer('move', event),
              onPointerUp: (event) => _pointer('up', event),
              onPointerCancel: (event) => _pointer('up', event),
              onPointerHover: (event) => _pointer('move', event),
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) _pointer('scroll', event);
              },
              child: view,
            ),
          ),
        );
      });
}
