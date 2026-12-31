import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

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

  testWidgets(
      'nested routes inherit button, type, field and per-dialog overrides',
      (tester) async {
    final pkg = parseDialog(customDialog);
    final tokens = LauncherChromeTokens.fromPackage(pkg);
    final colors = LauncherColors.light();
    var accepted = false;
    String? answer;
    await tester.pumpWidget(MaterialApp(
        home: LauncherTheme(
            tokens: tokens,
            colors: colors,
            config: const LauncherUiConfig(),
            child: Scaffold(
                body: Builder(
                    builder: (context) => Column(children: [
                          TextButton(
                              onPressed: () async {
                                accepted = await showAppDialog(context,
                                    title: '设置', body: '继续吗？');
                              },
                              child: const Text('普通')),
                          TextButton(
                              onPressed: () async {
                                accepted = await showAppDialog(context,
                                    title: '删除预设',
                                    body: '不可撤销',
                                    confirm: '删除',
                                    danger: true);
                              },
                              child: const Text('危险')),
                          TextButton(
                              onPressed: () async {
                                answer = await showAppPrompt(context,
                                    title: '备注', label: '名称');
                              },
                              child: const Text('输入')),
                        ]))))));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('普通');
    expect(find.text('编辑 · 设置'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
    expect(tester.widget<Text>(find.text('编辑 · 设置')).style!.fontSize, 23);
    expect(
        tester
            .widget<SelectableText>(find.byType(SelectableText))
            .style!
            .fontSize,
        16);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(tester.getSize(find.text('接受')).height, greaterThan(0));
    await tap('接受');
    expect(accepted, isTrue);
    await tap('危险');
    expect(find.text('确认删除'), findsOneWidget);
    expect(find.text('不可撤销'), findsOneWidget);
    await tap('返回');
    expect(accepted, isFalse);
    await tap('输入');
    expect(find.text('保存草稿'), findsOneWidget);
    expect(
        Theme.of(tester.element(find.byType(TextField)))
            .inputDecorationTheme
            .fillColor,
        const Color(0xffeeeeff));
    await tester.enterText(find.byType(TextField), '新备注');
    await tap('保存草稿');
    expect(answer, '新备注');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'title rules, individual actions and disabled state preserve identity',
      (tester) async {
    final pkg = parseDialog({
      ...customDialog,
      'byTitle': {
        '整理图库': {
          'title': {'text': '我的收藏'},
          'borderStyle': 'double',
          'borderWidth': 4,
          'layout': 'stack',
          'actions': {
            '导出': {
              'text': '另存为',
              'icon': 'save',
              'iconPosition': 'end',
              'iconColor': '#713618'
            },
            '上传': {'text': '同步', 'disabledColor': '#657281'},
            'close': {'text': '收起', 'icon': 'back'},
          },
        },
      },
      'dark': {
        'byTitle': {
          '整理图库': {
            'title': {'size': 24},
            'actions': {
              '导出': {'borderStyle': 'dotted', 'borderWidth': 2}
            }
          }
        }
      }
    });
    final resolved =
        pkg.dialogStyle.resolve('picker', dark: true, title: '整理图库');
    expect(resolved.group('actions').group('导出').string('text'), '另存为');
    expect(
        resolved.group('actions').group('导出').string('borderStyle'), 'dotted');
    expect(
        pkg.dialogStyle
            .resolve('picker', dark: true, title: '其他')
            .group('actions')
            .isEmpty,
        isTrue);
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
        home: LauncherTheme(
            tokens: LauncherChromeTokens.fromPackage(pkg,
                preferences: const LauncherDialogPreferences(
                    dark: true, still: true, solid: true)),
            colors: LauncherColors.dark(),
            config: const LauncherUiConfig(),
            child: Builder(builder: (context) {
              host = context;
              return const Scaffold();
            }))));
    final result = showLauncherDialog<String>(
        context: host,
        variant: 'picker',
        title: '整理图库',
        builder: (dialog) => LauncherDialog(
            title: const H2('整理图库'),
            onClose: () => Navigator.pop(dialog, 'exit'),
            actions: [
              const LauncherButton('上传'),
              LauncherButton('导出',
                  onPressed: () => Navigator.pop(dialog, 'export')),
            ],
            child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [Label('标签'), Small('说明')])));
    await tester.pumpAndSettle();
    expect(find.text('我的收藏'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
    expect(tester.widget<Text>(find.text('我的收藏')).style!.fontSize, 24);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.widget<Text>(find.text('同步')).style!.color,
        const Color(0xff657281));
    expect(tester.getCenter(find.text('同步')).dy,
        lessThan(tester.getCenter(find.text('另存为')).dy));
    await tester.tap(find.text('同步'));
    await tester.pump();
    expect(find.text('另存为'), findsOneWidget);
    final save = find.byIcon(Icons.save_outlined);
    expect(save, findsOneWidget);
    expect(tester.widget<Icon>(save).color, const Color(0xff713618));
    expect(tester.getCenter(save).dx,
        greaterThan(tester.getCenter(find.text('另存为')).dx));
    await tester.tap(find.text('另存为'));
    await tester.pumpAndSettle();
    expect(await result, 'export');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'compact dialog keeps long headings, body and action list reachable',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 334);
    addTearDown(tester.view.reset);
    final pkg = parseDialog({
      'width': 350,
      'corner': 22,
      'layout': 'row',
      'actionGap': 12,
      'title': {'size': 28, 'lineHeight': 1.55, 'icon': 'info', 'iconSize': 28},
      'header': {'padding': 14},
      'footer': {'padding': 12},
      'dividerWidth': 2,
      'gap': 18,
      'padding': 26,
      'titleGap': 14,
      'button': {'height': 48},
      'motion': 'slideLeft',
      'duration': 180
    });
    late BuildContext host;
    await tester.pumpWidget(MaterialApp(
        home: LauncherTheme(
            tokens: LauncherChromeTokens.fromPackage(pkg),
            colors: LauncherColors.light(),
            config: const LauncherUiConfig(),
            child: Builder(builder: (context) {
              host = context;
              return const Scaffold();
            }))));
    final result = showLauncherDialog<int>(
        context: host,
        variant: 'picker',
        builder: (dialog) => LauncherDialog(
            width: 350,
            title: const H2('给收藏的预设起一个可以使用的名称，确保原文件不会被覆盖'),
            actions: [
              for (var i = 0; i < 8; i++)
                LauncherButton('操作 $i',
                    onPressed: () => Navigator.pop(dialog, i))
            ],
            child: Text('这是一个很长的提示。' * 100)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('操作 7'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('操作 7'));
    await tester.pumpAndSettle();
    expect(await result, 7);
    expect(tester.takeException(), isNull);
  });
}
