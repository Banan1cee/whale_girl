import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/data/theme/theme_web_document.dart';
import 'package:whale_launcher/ui/widgets/theme_web_view.dart';

class _Document extends Fake implements ThemeWebDocument {
  @override
  Uri get url => Uri.parse('whale-theme://test/index.html');
}

void main() {
  const channel = MethodChannel('whale/desktop/web-themes');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final events = <String>[];
  late int id;
  setUp(() {
    events.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      events.add((args['action'] ?? call.method) as String);
      if (call.method == 'create') {
        id = args['id'] as int;
        return 1;
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> activate() async {
    await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('activation', {'id': id})),
        null);
  }

  for (final wallpaper in [false, true]) {
    testWidgets('WebKitGTK 键盘激活只在前台网页独占焦点时有效，壁纸 $wallpaper', (tester) async {
      int accepted = 0;
      final foreground = ValueNotifier(true);
      addTearDown(foreground.dispose);
      final view = GtkThemeView(
        document: _Document(),
        transparent: wallpaper,
        onCreated: null,
        onLoadStart: null,
        onLoadStop: null,
        onActivation: () => accepted++,
        onFailure: () => fail('create'),
      );
      await tester.pumpWidget(MaterialApp(
          home: ValueListenableBuilder<bool>(
        valueListenable: foreground,
        builder: (_, active, child) =>
            TickerMode(enabled: active, child: child!),
        child: view,
      )));
      await tester.pumpAndSettle();
      expect(events, contains('create'));
      await activate();
      expect(accepted, 0);
      await tester.tapAt(const Offset(80, 150));
      await tester.pumpAndSettle();
      await activate();
      if (wallpaper) {
        expect(events, isNot(contains('focus')));
        expect(accepted, 0);
        return;
      }
      expect(accepted, 1);
      expect(events, contains('focus'));
      final context = tester.element(find.byType(GtkThemeView));
      showDialog<void>(
          context: context,
          requestFocus: false,
          builder: (_) => const Dialog(child: Text('确认')));
      await tester.pumpAndSettle();
      expect(events.last, 'blur');
      await activate();
      expect(accepted, 1);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(events.last, 'focus');
      foreground.value = false;
      await tester.pumpAndSettle();
      await activate();
      expect(accepted, 1);
      foreground.value = true;
      await tester.pumpAndSettle();
      expect(events.last, 'focus');
      await activate();
      expect(accepted, 2);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(events.last, 'blur');
      await activate();
      expect(accepted, 2);
      await tester.pumpWidget(const SizedBox());
      await activate();
      expect(events.last, 'dispose');
      expect(accepted, 2);
    });
  }
}
