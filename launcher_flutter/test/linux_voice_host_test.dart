import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:whale_launcher/platform/voice_host.dart';

void main() {
  test('Linux 语音适配器用标准输入传参，离线读写 XDG 配置并支持紧急关闭', () async {
    final home = await Directory.systemTemp.createTemp('whale-voice-');
    addTearDown(() => home.delete(recursive: true));
    final data = p.join(home.path, 'app data');
    final host = VoiceHost(Directory.current.parent.path, environment: {
      'WHALE_DATA_HOME': data,
      'WHALE_CONFIG_HOME': p.join(home.path, 'config'),
      'XDG_RUNTIME_DIR': p.join(home.path, 'run'),
      'PULSE_SERVER': 'unix:unavailable',
    });
    expect(host.supported, isTrue);
    final snapshot = await host.call('load');
    final providers = (snapshot['providers'] as List).map((e) => e['Id']);
    expect(
        providers,
        containsAll([
          'breezeblue',
          'minimax',
          'siliconflow',
          'deepseek',
          'volcengine',
          'local-openai'
        ]));
    expect(snapshot['settings']['Enabled'], false);
    expect(snapshot['deviceError'], isNotEmpty);
    await host.call('save', {
      'settings': {
        'Provider': 'local-openai',
        'Probability': 61,
        'Groups': false
      },
    });
    final next = await host.call('load');
    expect(next['settings']['Probability'], 61);
    expect(next['settings']['Groups'], isFalse);
    final saved = File(p.join(data, 'voice-send.json'));
    expect(jsonDecode(await saved.readAsString())['Provider'], 'local-openai');
    expect((await host.call('disable'))['settings']['Enabled'], isFalse);
    await expectLater(host.call('test'), throwsA(isA<StateError>()));
  }, skip: !Platform.isLinux);
}
