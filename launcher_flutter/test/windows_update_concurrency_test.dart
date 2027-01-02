import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/update_concurrency.dart';

void main() {
  const mib = 1024 * 1024;
  late UpdateConcurrency control;
  late int received;
  late Duration now;
  setUp(() {
    control = UpdateConcurrency();
    received = 0;
    now = Duration.zero;
  });

  int sample(int bytes, {int ms = 1000, int left = 96 * mib, int? active}) {
    received += bytes;
    now += Duration(milliseconds: ms);
    control.record(now, received, left, active: active ?? control.target);
    return control.target;
  }

  test('吞吐持续改善才逐级上探，最高 32 路，连续掉速才降档', () {
    expect(control.target, 4);
    expect(sample(mib), 8);
    expect(sample(2 * mib), 16);
    expect(sample(4 * mib), 32);
    expect(sample(8 * mib), 32);
    expect(sample(16 * mib), 32);
    expect(sample(4 * mib), 32);
    expect(sample(16 * mib), 32);
    expect(sample(4 * mib), 32);
    expect(sample(4 * mib), 16);
  });

  test('带宽封顶时撤销无收益的扩容，冷却期间不会反复加连接', () {
    expect(sample(mib), 8);
    expect(sample(mib * 11 ~/ 10), 4);
    for (var i = 0; i < 4; i++) {
      expect(sample(mib), 4);
    }
    expect(sample(mib), 8);
    expect(sample(2 * mib), 16);
    expect(sample(2 * mib), 8);
    control.backOff(now, received);
    control.backOff(now, received);
    expect(control.target, 4);
  });

  test('不同速率按单位时间判断，短暂突发和剩余量不足不盲目扩容', () {
    expect(sample(mib, ms: 100), 4);
    expect(sample(mib, ms: 100), 8);
    // 相同时间内字节数没有增长，不能因为第二个样本大一倍而继续升档。
    expect(sample(4 * mib, ms: 400), 4);
    expect(sample(mib, ms: 6000, left: 3 * mib), 4);
    expect(sample(mib, left: 1), 4);
  });

  test('网络变慢后即使已降至下限，恢复稳定时仍可重测', () {
    expect(sample(2 * mib), 8);
    expect(sample(2 * mib), 4);
    expect(sample(mib), 4);
    for (var i = 0; i < 3; i++) {
      expect(sample(mib ~/ 4), 4);
    }
    expect(sample(mib ~/ 4), 8);
  });

  test('反复试探没有收益时拉长间隔，有提升后恢复正常采样', () {
    expect(sample(mib), 8);
    expect(sample(mib), 4);
    expect(sample(5 * mib, ms: 5000), 8);
    expect(sample(mib), 4);
    expect(sample(5 * mib, ms: 5000), 4);
    expect(sample(5 * mib, ms: 5000), 8);
    expect(sample(2 * mib), 16);
    expect(sample(2 * mib), 8);
    expect(sample(10 * mib, ms: 5000), 16);
  });

  test('降档时等待多余的连接收尾，不把旧连接的速度算入新档位', () {
    expect(sample(mib), 8);
    expect(sample(2 * mib), 16);
    expect(sample(2 * mib), 8);
    expect(sample(10 * mib, active: 14), 8);
    expect(sample(mib), 8);
    expect(sample(mib), 8);
  });

  test('按空闲数均分小包，在稳定链路上增大每段的请求量', () {
    expect(control.nextLength(7, 4), 1);
    expect(control.nextLength(6, 3), 2);
    expect(control.nextLength(2 * mib, 4), mib ~/ 2);
    expect(sample(mib), 8);
    expect(sample(mib), 4);
    expect(sample(12 * mib), 4);
    expect(control.nextLength(32 * mib, 1), 4 * mib);
    expect(control.nextLength(mib, 4), mib ~/ 4);
  });
}
