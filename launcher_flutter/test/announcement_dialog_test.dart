
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/announcement_dialog.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

Widget themed(Widget child) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: child)));

void main() {
  testWidgets('untrusted open_url or check_update without handler has no button',
      (tester) async {
    final items = <LauncherAnnouncement>[
      const LauncherAnnouncement(
        id: 'evil',
        title: '坏链接',
        body: '不应出现打开按钮',
        action: 'open_url',
        url: 'https://evil.example/x',
      ),
      const LauncherAnnouncement(
        id: 'update',
        title: '更新',
        body: '没有更新回调时不显示按钮',
        action: 'check_update',
      ),
    ];
    await tester.pumpWidget(themed(Builder(
        builder: (context) => LauncherButton('打开公告',
            onPressed: () =>
                showAnnouncementDialog(context, load: () async => items)))));
    await tester.tap(find.text('打开公告'));
    await tester.pumpAndSettle();
    expect(find.text('坏链接'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('打开链接'), findsNothing);
    expect(find.text('检查更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
