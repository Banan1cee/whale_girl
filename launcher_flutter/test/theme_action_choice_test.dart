import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/widgets/theme_feature_scope.dart';

void main() {
  test('操作目标必须唯一，选择后版本、名称或公开编号变化都使选择失效', () {
    ThemeActionChoice item(String id, int version, String label) =>
        ThemeActionChoice(('item', version), label, () => fail('只校验身份'),
            publicId: id);
    final selected = item('alpha', 1, '本地包');
    final current = item('alpha', 1, '本地包');
    expect(ThemeActionChoice.byPublicId([current], 'unknown'), isNull);
    expect(ThemeActionChoice.byPublicId([selected, current], 'alpha'), isNull);
    expect(ThemeActionChoice.byPublicId([current], 'alpha'), same(current));
    expect(selected.recheck([current], 'alpha'), same(current));
    expect(selected.recheck([current, selected], null), isNull);
    expect(selected.recheck([item('alpha', 2, '本地包')], null), isNull);
    expect(selected.recheck([item('alpha', 1, '已更新')], null), isNull);
    expect(selected.recheck([item('beta', 1, '本地包')], 'alpha'), isNull);
  });
}
