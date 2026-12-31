import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';

void main() {
  test('theme owns sampling and must end at the real controls', () {
    const start = [-.1, .1, .8, 0];
    const end = [0, 0, 1, 1];
    const valid = {
      'ms': 300,
      'frames': [start, end]
    };
    final plan = ThemeFramePlan.parse(valid)!;
    expect(plan.sample(.5, 0), closeTo(-.05, .00001));
    expect(plan.sample(.5, 3), .5);
    for (final bad in [
      {...valid, 'ms': 1501},
      {...valid, 'ms': -1},
      {...valid, 'ms': 1.5},
      {...valid, 'reflow': 1},
      {...valid, 'script': 'foo'},
      {...valid, 'frames': List.filled(33, end)},
      {
        ...valid,
        'frames': [start]
      },
      {
        ...valid,
        'frames': [end, start]
      },
      for (final frame in [
        [double.nan, 0, 1, 1],
        [0, 0, 2, 1],
        [0, 0, 1, -1],
        [1.1, 0, 1, 1],
        [0, 0, 1]
      ])
        {
          ...valid,
          'frames': [frame, end]
        }
    ]) {
      expect(ThemeFramePlan.parse(bad), isNull);
    }
  });
}
