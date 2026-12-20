import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/theme/theme_runtime_subscription.dart';

class _Source extends ChangeNotifier {
  void change() => notifyListeners();
  bool get listening => hasListeners;
}

void main() {
  test(
      'sends initial state, deduplicates unrelated updates and removes listener',
      () {
    final source = _Source();
    var running = false;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
        source: source,
        readStatus: () => {
              'ok': true,
              'result': <String, Object?>{'running': running}
            },
        emit: received.add);
    subscription.start();
    subscription.start();
    source.change();
    expect(received, hasLength(1));
    expect(source.listening, true);
    running = true;
    source.change();
    expect(received.last['running'], true);
    expect(received, hasLength(2));
    subscription.stop();
    subscription.stop();
    expect(source.listening, false);
    source.change();
    expect(received, hasLength(2));
    subscription.start();
    expect(received, hasLength(3));
    subscription.stop();
    source.dispose();
  });
  test(
      'inactive theme stops receiving updates without emitting an error payload',
      () {
    final source = _Source();
    var active = true;
    final received = <Map<String, Object?>>[];
    final subscription = ThemeRuntimeSubscription(
        source: source,
        readStatus: () => active
            ? {
                'ok': true,
                'result': <String, Object?>{'running': true}
              }
            : {
                'ok': false,
                'error': {'code': 'THEME_INACTIVE'}
              },
        emit: received.add);
    subscription.start();
    active = false;
    source.change();
    expect(received, hasLength(1));
    expect(source.listening, false);
    source.dispose();
  });
}
