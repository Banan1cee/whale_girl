import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/pages/status_page.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

final Uint8List _fixturePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=',
);

class _ControllableLocalIpcApi extends LauncherApi {
  _ControllableLocalIpcApi({
    Map<String, dynamic> status = const <String, dynamic>{},
    bool ipcActive = true,
    bool resolverMode = false,
  })  : _status = status,
        _ipcActive = ipcActive,
        super(
          client: MockClient((request) async {
            throw StateError('unexpected TCP request: ${request.url}');
          }),
          localIpcResolver: resolverMode ? () async => null : null,
        );

  final Map<String, dynamic> _status;
  final bool _ipcActive;
  final List<({String path, Map<String, String>? query})> imageCalls =
      <({String path, Map<String, String>? query})>[];

  @override
  Future<List<Map<String, dynamic>>> recent({int limit = 10}) async => [];

  @override
  bool get usesDesktopIpc => _ipcActive;

  @override
  bool get endpointVerified => true;

  @override
  Future<LauncherStickerStatus> stickersStatus() async =>
      LauncherStickerStatus(data: _status, online: !isOffline);

  @override
  Future<Uint8List> getBytes(
    String path, {
    Map<String, String>? queryParameters,
    int timeoutSeconds = 10,
  }) async {
    imageCalls.add((
      path: path,
      query: queryParameters == null
          ? null
          : Map<String, String>.from(queryParameters),
    ));
    return _fixturePng;
  }
}

Widget _themed(Widget child) {
  final colors = LauncherColors.dark();
  return LauncherTheme(
    colors: colors,
    config: const LauncherUiConfig(),
    child: MaterialApp(
      theme: buildLauncherTheme(colors),
      home: child,
    ),
  );
}

Map<String, dynamic> _stickerStatus() => <String, dynamic>{
      'ok': true,
      'enabled': false,
      'emotions': <Map<String, dynamic>>[
        <String, dynamic>{
          'key': 'dafeiyu',
          'label': '大肥鱼',
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': '001.png',
              'name': '001.png',
              'hash': 'a' * 64,
              'metadata': <String, dynamic>{
                'enabled': true,
                'source': 'manual',
              },
            },
          ],
        },
      ],
    };

void main() {
  testWidgets('diagnostics and top bar show local connection for desktop IPC',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final directory = Directory.systemTemp.createTempSync('whale-ui-ipc-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final controller = LauncherAppController(
      platform: LauncherPlatform(directory.path),
      api: _ControllableLocalIpcApi(),
    )
      ..page = LauncherPage.diagnostics
      ..snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        kernelPid: 4321,
        port: 8787,
        provider: 'fixture',
        model: 'demo',
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _themed(Scaffold(body: DiagnosticsPage(controller: controller))),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('本地连接 · PID 4321'), findsWidgets);
    expect(find.textContaining('端口 8787'), findsNothing);

    await tester.pumpWidget(_themed(Scaffold(body: StatusPage(controller: controller))));
    await tester.pumpAndSettle();
    expect(find.textContaining('本地连接'), findsWidgets);
    expect(find.textContaining('端口 8787'), findsNothing);
    await tester.pumpWidget(_themed(LauncherShell(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('查看内核、桥接与微信状态'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本地连接'), findsWidgets);
    expect(find.textContaining('端口 8787'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('sticker thumbnails use getBytes for local IPC sessions',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1060);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _ControllableLocalIpcApi(
      status: _stickerStatus(),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    )..snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        kernelPid: 4321,
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _themed(Scaffold(body: StickersPage(controller: controller))),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(api.imageCalls, hasLength(1));
    expect(api.imageCalls.single.path, '/api/stickers/image');
    expect(api.imageCalls.single.query, <String, String>{
      'emotion': 'dafeiyu',
      'name': '001.png',
    });
    final providers = tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image)
        .map(
          (provider) =>
              provider is ResizeImage ? provider.imageProvider : provider,
        )
        .toList(growable: false);
    expect(providers.whereType<MemoryImage>(), isNotEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('sticker thumbnails use getBytes when a resolver is configured',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1060);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _ControllableLocalIpcApi(
      status: _stickerStatus(),
      ipcActive: false,
      resolverMode: true,
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    )..snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true,
        nodeReady: true,
        kernelPid: 4321,
      );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _themed(Scaffold(body: StickersPage(controller: controller))),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(api.imageCalls, hasLength(1));
    expect(api.imageCalls.single.path, '/api/stickers/image');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
