import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/platform/host_control.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host remote controls call native channel and persist the same config',
      () async {
    final root = await Directory.systemTemp.createTemp('host-control-');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(HostControl.channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'state' => <String, dynamic>{'autoStart': true},
        _ => null,
      };
    });
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(HostControl.channel, null);
      await root.delete(recursive: true);
    });
    final host = HostControl(root.path);
    final loaded = await host.load();
    expect(loaded['autoStart'], isTrue);
    await host.update('keepAwake', 'display');
    await host.update('remoteProcessLaunch', true);
    await host.update('displayControl', true);
    await host.displayOff();
    await host.wakeDisplay();
    expect(
      calls.map((call) => call.method),
      containsAllInOrder(<String>[
        'state',
        'keepAwake',
        'displayOff',
        'wakeDisplay',
      ]),
    );
    expect(
      calls.firstWhere((call) => call.method == 'keepAwake').arguments,
      <String, dynamic>{'mode': 'display'},
    );
    expect(
      calls.firstWhere((call) => call.method == 'displayOff').arguments,
      <String, dynamic>{'allowed': true, 'keepAwake': 'display'},
    );
    final reopened = HostControl(root.path);
    final persisted = await reopened.load();
    expect(persisted['keepAwake'], 'display');
    expect(persisted['remoteProcessLaunch'], isTrue);
    expect(persisted['displayControl'], isTrue);
  }, skip: !Platform.isWindows);
}
