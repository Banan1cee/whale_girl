import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/ui/widgets/theme_presentation.dart';

void main() {
  testWidgets('第二次切换从当前合成帧接续，不回放第一张截图', (tester) async {
    Widget page(String id) => MaterialApp(
        home: ThemeCurtain(identity: id, target: null, child: Text(id)));

    await tester.pumpWidget(page('A'));
    await tester.pumpWidget(page('B'));
    final first = tester.widget<RawImage>(find.byType(RawImage)).image;
    expect(first, isNotNull);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 95));
    await tester.pumpWidget(page('C'));
    expect(tester.widget<RawImage>(find.byType(RawImage)).image,
        isNot(same(first)));
    await tester.pumpAndSettle();
    expect(find.text('C'), findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
