import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

LauncherThemePackage parseDialog(Object? style) =>
    LauncherThemePackage.parse(utf8.encode(jsonEncode(
        {'schema': 1, 'id': 'test-popup', 'name': 'Test', 'dialog': style})));

const customDialog = {
  'surface': '#ffffff',
  'body': {'color': '#172237', 'size': 16, 'letterSpacing': 1},
  'corner': 20,
  'border': '#253b6d',
  'borderWidth': 3,
  'blur': 14,
  'opacity': .94,
  'barrier': '#101922',
  'barrierOpacity': .25,
  'duration': 170,
  'title': {
    'color': '#304ede',
    'size': 23,
    'weight': 800,
    'text': '编辑 · {text}'
  },
  'button': {'corner': 18, 'height': 40},
  'layout': 'row',
  'cancel': {'text': '返回', 'surface': '#e7ebff', 'color': '#19223c'},
  'confirm': {
    'surface': '#194edc',
    'color': '#ffffff',
    'text': '接受',
    'icon': 'check'
  },
  'input': {'corner': 13, 'focus': '#298e87', 'color': '#122445'},
  'variants': {
    'prompt': {
      'confirm': {'text': '保存草稿'},
      'input': {'surface': '#eeeeff'}
    },
    'danger': {
      'danger': {'text': '确认{text}', 'surface': '#a21a30', 'color': '#ffffff'}
    },
  },
  'dark': {
    'surface': '#121926',
    'body': {'color': '#eeeeff'},
    'title': {'color': '#96baed'}
  },
};

void main() {
  test('standalone example from author guide installs as a light theme', () {
    final guide = File('docs/theme-self-draw.md').readAsStringSync();
    final example = guide
        .split('## 全局弹窗')
        .last
        .split('~~~json')
        .elementAt(1)
        .split('~~~')
        .first;
    final pkg = LauncherThemePackage.parse(utf8.encode(example));
    validateThemeAgainstPalette(pkg);
    final style =
        pkg.dialogStyle.resolve('confirm', dark: false, title: '新建工作区');
    expect(style.string('borderStyle'), 'double');
    expect(style.group('confirm').string('text'), '创建');
    expect(style.group('cancel').string('text'), '稍后');
  });

  test(
      'dialog palette validation resolves each mode against its own background',
      () {
    validateThemeAgainstPalette(parseDialog({
      'body': {'color': '#142238'},
      'dark': {
        'body': {'color': '#F4F6FF'}
      }
    }));
    validateThemeAgainstPalette(parseDialog({
      'surface': '#FFFFFF',
      'dark': {'surface': '#121A2B'}
    }));
    expect(
      () => validateThemeAgainstPalette(parseDialog({
        'dark': {
          'body': {'color': '#151A22'}
        }
      })),
      throwsA(isA<LauncherThemeException>()),
    );
  });

  test('per-dialog form controls share native ranges and leave pages untouched',
      () {
    final pkg = parseDialog({
      'variants': {
        'permissions': {
          'controls': {
            'checkbox': {'style': 'switch', 'size': 23},
            'dropdown': {'height': 49},
            'slider': {'trackHeight': 7},
            'chip': {'radius': 11},
            'switch': {'tapTarget': 'shrink'},
            'progress': {'thickness': 9}
          }
        }
      }
    });
    final original = LauncherChromeTokens.fromPackage(pkg);
    final local =
        original.forDialog(pkg.dialogStyle.resolve('permissions', dark: false));
    expect(local.checkboxSize, 23);
    expect(local.checkboxAsSwitch, true);
    expect(local.dropdownHeight, 49);
    expect(local.chipRadius, 11);
    expect(local.sliderTrackHeight, 7);
    expect(local.switchTapTarget, 'shrink');
    expect(local.progressThickness, 9);
    expect(original.forDialog(pkg.dialogStyle.resolve('update', dark: true)),
        same(original));
    expect(original.checkboxAsSwitch, false);
    expect(
        () => parseDialog({
              'controls': {
                'checkbox': {'style': 'round'}
              }
            }),
        throwsA(isA<LauncherThemeException>()));
    expect(
        () => parseDialog({
              'controls': {
                'slider': {'trackHeight': 22}
              }
            }),
        throwsA(isA<LauncherThemeException>()));
  });

  test('new popup properties survive the light theme persistence round trip',
      () {
    final package = parseDialog(customDialog);
    expect(
        LauncherThemePackage.parse(utf8.encode(jsonEncode(package.toJson())))
            .toJson(),
        package.toJson());
    expect(package.toJson()['dialog'], contains('variants'));
    expect(package.visualDigest(),
        isNot(parseDialog({...customDialog, 'gap': 12}).visualDigest()));
    expect(
        parseDialog({
          'confirm': {'text': '保存'}
        }).isEmpty,
        isFalse);
  });
  test(
      'unknown keys, nested overrides and unreadable text fail before applying',
      () {
    for (final value in [
      {'wrong': true},
      {
        'byTitle': {
          'bad': {'byTitle': <String, dynamic>{}}
        }
      },
      {
        'variants': {
          'x': {'byTitle': <String, dynamic>{}}
        }
      },
      {
        'actions': {
          'copy': {'iconPosition': 'bottom'}
        }
      },
      {
        'actions': {
          'x': {'text': ' '}
        }
      },
      {
        'actions': {
          'y': {'surface': '#ffffff', 'color': '#eeeeee'}
        }
      },
      {
        'byTitle': {
          '': {'blur': 3}
        }
      },
      {'blur': 36},
      {'opacity': -1},
      {'duration': true},
      {
        'confirm': {'text': ''}
      },
      {
        'cancel': {'size': 4}
      },
      {
        'body': {'color': '#fff'}
      },
      {
        'title': {'family': 'any file'}
      },
      {
        'variants': {
          'x': {'dark': <String, dynamic>{}}
        }
      },
      {
        'dark': {'dark': <String, dynamic>{}}
      },
      {
        'labels': {'ok': 42}
      },
      {'motion': 'javascript'},
      {
        'surface': '#ffffff',
        'body': {'color': '#ffffff'}
      },
      {
        'dark': {
          'confirm': {'surface': '#111111', 'color': '#111112'}
        }
      },
    ]) {
      expect(() => parseDialog(value), throwsA(isA<LauncherThemeException>()),
          reason: value.toString());
    }
  });

  test('弹窗样式按类型和明暗模式合并，不修改全局默认值', () {
    final style = parseDialog(customDialog).dialogStyle;
    final normal = style.resolve('confirm', dark: false);
    final prompt = style.resolve('prompt', dark: true);
    expect(normal.group('confirm').string('text'), '接受');
    expect(prompt.group('confirm').string('text'), '保存草稿');
    expect(prompt.group('cancel').string('text'), '返回');
    expect(prompt.group('title').string('color'), '#FF96BAED');
    expect(normal.group('title').string('color'), '#FF304EDE');
  });
}
