import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Uses the launcher's UI thread for power requests, matching WPF HostPower.
class HostControl {
  HostControl(this.rootDirectory);
  final String rootDirectory;
  static const channel = MethodChannel('whale/host');
  Map<String, dynamic> config = {
    'keepAwake': 'off',
    'remoteProcessLaunch': false,
    'autoStart': false,
    'displayControl': false
  };
  Future<void> _tail = Future<void>.value();
  bool get supported => Platform.isWindows;
  String get path => p.join(rootDirectory, 'data', 'host-remote.json');

  Future<Map<String, dynamic>> load() async {
    if (await File(path).exists()) {
      final raw = jsonDecode(await File(path).readAsString());
      if (raw is Map<String, dynamic>) config.addAll(raw);
    }
    // Privilege is a native process property, never a saved preference.
    config.remove('standardUser');
    if (!supported) return {...config, 'unavailable': '当前平台尚未实现主机电源和远程控制适配'};
    final native =
        await channel.invokeMapMethod<String, dynamic>('state') ?? {};
    config['autoStart'] = native['autoStart'] == true;
    return {...config, ...native};
  }

  Future<void> restore() async {
    await load();
    if (supported) {
      await channel
          .invokeMethod<void>('keepAwake', {'mode': config['keepAwake']});
    }
  }

  Future<Map<String, dynamic>> update(String key, dynamic value) {
    final operation = _tail.then((_) async {
      if (!supported) throw UnsupportedError('当前平台不支持此主机操作');
      if (key == 'keepAwake') {
        await channel.invokeMethod<void>('keepAwake', {'mode': value});
      }
      if (key == 'autoStart') {
        await channel.invokeMethod<void>('autoStart', {'enabled': value});
      }
      final next = {...config, key: value};
      final file = File(path);
      await file.parent.create(recursive: true);
      final temp = File('$path.tmp');
      await temp.writeAsString(jsonEncode(next), flush: true);
      // File.rename uses replacement semantics on Windows as well.
      await temp.rename(path);
      config = next;
      return load();
    });
    _tail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> wakeDisplay() async {
    if (!supported) throw UnsupportedError('当前平台不支持屏幕控制');
    await channel.invokeMethod<void>(
        'wakeDisplay', {'allowed': config['displayControl'] == true});
  }

  Future<void> displayOff() async {
    if (!supported) throw UnsupportedError('当前平台不支持屏幕控制');
    await channel.invokeMethod<void>('displayOff', {
      'allowed': config['displayControl'] == true,
      'keepAwake': config['keepAwake']
    });
  }
}
