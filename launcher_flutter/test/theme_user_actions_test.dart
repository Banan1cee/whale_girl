import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/ui/widgets/theme_user_actions.dart';

void main() {
  testWidgets(
      'one foreground gesture runs one command and never a hidden write',
      (tester) async {
    final gate = ThemeUserActions();
    const write = 'features.execute';
    bool accepts(String action) => gate.accept(action, visible: true);
    await tester.pumpWidget(MaterialApp(
        home: gate.listen(
      const Focus(autofocus: true, child: ColoredBox(color: Colors.blue)),
    )));
    await tester.pumpAndSettle();
    expect(accepts('features.describe'), isTrue);
    expect(accepts(write), isFalse);
    final gesture = await tester.startGesture(const Offset(12, 12));
    expect(accepts(write), isTrue);
    await gesture.up();
    expect(accepts(write), isFalse);
    await tester.tapAt(const Offset(12, 12));
    expect(accepts('settings.get'), isTrue);
    expect(accepts('settings.updateFields'), isTrue);
    expect(accepts('persona.update'), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(accepts('stickers.rescan'), isTrue);
    expect(accepts('runtime.stop'), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(gate.accept('reminders.create', visible: false), isFalse);
    expect(accepts('reminders.create'), isFalse);
    await tester.tapAt(const Offset(12, 12));
    gate.clear();
    expect(accepts('features.invoke'), isFalse);
    expect(accepts('storage.set'), isTrue);
  });

  testWidgets('cancelled and outside taps revoke pending WebView writes',
      (tester) async {
    final gate = ThemeUserActions();
    bool write() => gate.accept('settings.update', visible: true);
    await tester.pumpWidget(MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: gate.listen(const SizedBox(
          width: 96,
          height: 96,
          child: ColoredBox(color: Colors.blue),
        )),
      ),
    ));
    await tester.pumpAndSettle();
    const inside = Offset(20, 20);
    final gesture = await tester.startGesture(inside);
    await gesture.cancel();
    expect(write(), isFalse);
    await tester.tapAt(inside);
    await tester.tapAt(const Offset(140, 140));
    expect(write(), isFalse);
    await tester.tapAt(inside);
    expect(write(), isTrue);
    expect(write(), isFalse);
    gate.confirmed();
    expect(write(), isTrue);
    expect(write(), isFalse);
  });
}
