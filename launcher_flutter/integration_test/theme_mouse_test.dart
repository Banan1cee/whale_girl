import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_startup_guard.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/main.dart' as app;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';

/// 只用网页读取可见控件的位置。按下和抬起都经过 Flutter 命中测试、
/// Windows 纹理视图、WebView2 和正式宿主，不调用网页事件或业务回调。
class _Window {
  _Window(this.tester);
  final WidgetTester tester;
  final web = find.byType(InAppWebView);

  Future<void> wait(String message, Future<bool> Function() ready) async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 18)) {
      await tester.pump(const Duration(milliseconds: 50));
      if (await ready()) return;
    }
    fail(message);
  }

  Future<void> native(Finder button, String name) async {
    final visible = button.hitTestable();
    await wait('无法点击原生控件 $name', () async => visible.evaluate().length == 1);
    debugPrint('原生控件 $name');
    await tester.tap(visible, kind: PointerDeviceKind.mouse);
    await tester.pump();
  }

  Future<String> visibleText(String css) async {
    if (web.evaluate().length != 1) return '';
    final view =
        LauncherThemeSurfaceHost.webViewForTesting(tester.element(web));
    final result = await view?.evaluateJavascript(source: '''
      (() => {
        const el = document.querySelector(${jsonEncode(css)});
        if (!el || el.closest('[inert],[hidden]') ||
            !el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true})) return '';
        const rect = el.getBoundingClientRect();
        if (rect.left >= innerWidth || rect.right <= 0 ||
            rect.top >= innerHeight || rect.bottom <= 0) return '';
        return el.innerText.trim();
      })()
    ''');
    return result is String ? result : '';
  }

  Future<Offset?> point(String css, {String? label}) async {
    if (web.evaluate().length != 1) return null;
    final view =
        LauncherThemeSurfaceHost.webViewForTesting(tester.element(web));
    if (view == null) return null;
    final position = await view.evaluateJavascript(source: '''
      (() => {
        const label = ${jsonEncode(label)};
        const nodes = [...document.querySelectorAll(${jsonEncode(css)})].filter(
          el => label === null || el.textContent.trim() === label);
        const hits = [];
        for (const el of nodes) {
          if (el.matches(':disabled') || el.closest('[inert],[hidden]') ||
              !el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true})) continue;
          // 收起后文字区域被裁掉，用户实际点的是留下的图标。
          if (el.matches('.nav-link[aria-current=page]') &&
              document.getElementById('title')?.textContent.trim() !== el.textContent.trim())
            continue;
          const icon = el.matches('.nav-link, #night') && el.querySelector('.ic');
          const r = (icon || el).getBoundingClientRect();
          const x = r.left + r.width / 2, y = r.top + r.height / 2;
          if (r.width > 0 && r.height > 0 && el.contains(document.elementFromPoint(x, y)))
            hits.push([x / innerWidth, y / innerHeight]);
        }
        return hits.length === 1 ? hits[0] : null;
      })()
    ''');
    if (position is! List || position.length != 2) return null;
    final box = tester.getRect(web);
    final point = box.topLeft +
        Offset(box.width * (position[0] as num),
            box.height * (position[1] as num));
    final hit = tester.hitTestOnBinding(point);
    final texture = find.descendant(of: web, matching: find.byType(Texture));
    if (texture.evaluate().length != 1 ||
        !hit.path.any((e) => e.target == tester.renderObject(texture))) {
      return null;
    }
    return point;
  }

  Future<void> press(String css, {String? label}) async {
    Offset? previous, target;
    await wait('没有可单击的控件 $css ${label ?? ""}', () async {
      target = await point(css, label: label);
      final still = target != null && previous == target;
      previous = target;
      return still;
    });
    // 故意不发送预热 hover，首击也必须由按下位置命中。
    debugPrint('主题控件 $css ${label ?? ""}');
    await tester.tapAt(target!, kind: PointerDeviceKind.mouse);
    await tester.pump();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows 玻璃构成从真实侧栏切页、预览弹窗并恢复原生', (tester) async {
    final root = await Directory.systemTemp.createTemp('whale-theme-click-');
    final platform = LauncherPlatform(root.path, environment: {
      'FLUTTER_TEST': 'true',
      'WHALE_DATA_HOME': '${root.path}/data',
      'WHALE_CONFIG_HOME': '${root.path}/config',
    });
    final guard = ThemeStartupGuard(platform.dataDirectory);
    final store = LauncherThemeStore(platform.dataDirectory);
    final controller = LauncherAppController(
        platform: platform, themeStartupGuard: guard, initialVersion: '4.10.0');
    final window = _Window(tester);
    try {
      await tester.pumpWidget(app.LauncherApp(controller: controller));
      await window.native(find.text('外观与主题'), '外观与主题');
      final glass = find.byKey(const ValueKey('theme:bundled_whalehaus'));
      await window.native(glass, '鲸鲸 · 玻璃构成');
      await window.wait(
          '玻璃构成未完成启用',
          () async =>
              controller.activeTheme?.isBundled == true &&
              await window
                      .point('.nav-link[data-go=status][aria-current=page]') !=
                  null);
      expect(store.loadSelection()?.package.id, 'whalehaus');
      expect(guard.needsRecovery, isFalse);
      expect(await controller.pluginMarket.listInstalled(), isEmpty);

      Future<void> navigate(String name) async {
        final selector = '.nav-link[data-go="$name"]';
        await window.press(selector);
        await window.wait(
            '单击侧栏 $name 后没有进入对应页面',
            () async =>
                controller.page.name == name &&
                await window.point('$selector[aria-current=page]') != null);
        final body = switch (name) {
          'status' => '#home #headline',
          'themes' => '.theme-options',
          _ => '.feature-slot:not([aria-busy=true]) > .sheet-body',
        };
        await window.wait('$name 已高亮，但没有绘制正文',
            () async => (await window.visibleText(body)).isNotEmpty);
        expect(
            await window.visibleText('.work-heading'), isNot(contains('更多')));
      }

      final rendered = <String>{};
      Future<void> visitSections(LauncherPage page) async {
        for (final section
            in ThemeFeature.catalog.where((s) => s.page == page.name)) {
          final tab = '.section-tab[data-feature="${section.id}"]';
          await window.press(tab, label: section.label);
          const body = '.feature-slot:not([aria-busy=true]) > .sheet-body';
          await window.wait(
              '${section.label} 点击后未显示正文',
              () async =>
                  await window.point('$tab[aria-pressed=true]',
                          label: section.label) !=
                      null &&
                  (await window.visibleText(body)).isNotEmpty);
          final heading = await window.visibleText('.work-heading');
          expect(heading, isNot(contains('更多')), reason: section.id);
          if (section.id != 'diagnostics.checks') {
            expect(heading, contains(section.label), reason: section.id);
          }
          rendered.add(section.id);
        }
      }

      await navigate('settings');
      await window.press('.section-tab', label: '看图接口');
      await window.wait(
          '设置分区没有切换',
          () async =>
              await window.point('.section-tab[aria-pressed=true]',
                  label: '看图接口') !=
              null);
      final storage =
          controller.storageForTheme(controller.activeTheme!.storageId);
      for (final dark in [true, false]) {
        await window.press('#night');
        await window.wait(
            '单击深色模式未保存 $dark',
            () async =>
                await window.point('#night[aria-pressed="$dark"]') != null &&
                await storage.get('night') == dark);
      }
      await window.press('#search');
      await window.press('#finder[open] button[data-close]');
      await window.wait(
          '关闭搜索后未恢复侧栏', () async => await window.point('#collapse') != null);
      await window.press('#collapse');
      await window.wait(
          '单击后侧栏未收起',
          () async =>
              await window.point('#collapse[aria-label=展开侧栏]') != null &&
              await storage.get('compact') == true);
      await visitSections(LauncherPage.settings);
      for (final page in LauncherPage.values) {
        if (page != LauncherPage.settings && page != LauncherPage.themes) {
          await navigate(page.name);
          if (page == LauncherPage.status) {
            await window.wait(
                '工作台未提示何时开始统计',
                () async =>
                    (await window.visibleText('#statsMsg')).contains('启动后'));
            expect(await window.visibleText('#counters'), isEmpty);
            await window.press('#statusLink', label: '状态详情');
          }
          if (page == LauncherPage.diagnostics) {
            const title = '.runtime-title';
            expect(await window.visibleText(title), '鲸鲸尚未启动');
            final lines = (await window.visibleText('.sheet-body')).split('\n');
            expect(lines, isNot(contains('否')));
            expect(lines, isNot(contains('-1')));
            expect(lines.where((s) => s == 'UIA 自检'), hasLength(1));
            expect(await window.point('[data-command=uia]'), isNotNull);
            // 空安装目录只触发真实的缺文件错误，绝不尝试连接已有内核或微信。
            expect(platform.kernelAvailable, isFalse);
            expect(controller.snapshot.nodeUp, isFalse);
            await window.press('.runtime-start', label: '启动鲸鲸');
            await window.wait(
                '启动受阻后未说明原因并提供重试',
                () async =>
                    controller.startIssue == LauncherStartIssue.incomplete &&
                    await window.visibleText(title) == '缺少启动文件' &&
                    await window.point('.runtime-start', label: '重试启动') !=
                        null);
            expect(await window.visibleText('.runtime-lead'), contains('安装目录'));
          }
          if (page == LauncherPage.stickers) {
            await window.press('.sheet-ops [data-command=select]',
                label: '批量选择');
            await window.native(find.text('完成选择'), '退出批量选择');
            await window.wait(
                '图库未退出多选',
                () async =>
                    find.text('批量选择').hitTestable().evaluate().length == 1);
            await window.press('dialog[open] button', label: '完成');
          }
          await visitSections(page);
        }
      }
      await window.native(find.byTooltip('设置'), '顶栏设置');
      await window.wait(
          '顶栏设置与侧栏不同步',
          () async =>
              controller.page == LauncherPage.settings &&
              await window.point(
                      '.nav-link[data-go=settings][aria-current=page]') !=
                  null);
      await navigate('themes');
      await window.press('#collapse');
      await window.wait(
          '单击后侧栏未展开',
          () async =>
              await window.point('#collapse[aria-label=收起侧栏]') != null &&
              await storage.get('compact') == false);
      await window.press('.text-btn', label: '预览弹窗');
      await window.native(find.text('取消'), '取消预览');
      await visitSections(LauncherPage.themes);
      expect(rendered, unorderedEquals(ThemeFeature.catalog.map((s) => s.id)));
      debugPrint('已通过真实分区标签打开 ${rendered.length} 个分区');
      await window.press('.section-tab', label: '切换主题');
      await window.press('.package-line button', label: '恢复原生外观');
      await window.wait(
          '从主题内恢复原生外观失败',
          () async =>
              controller.activeExecutableTheme == null &&
              glass.hitTestable().evaluate().length == 1);
      expect(find.text('正在使用'), findsOneWidget);
      expect(store.loadSelection(), isNull);
      expect(controller.activeTheme, isNull);
      // 连续重建 WebView2 后仍然能在两个方向切换，不能掉到救援按钮。
      for (var i = 0; i < 5; i++) {
        await window.native(glass, '再次启用玻璃构成');
        await window.wait(
            '未重新进入玻璃构成',
            () async =>
                controller.activeTheme?.isBundled == true &&
                await window.point(
                        '.nav-link[data-go=status][aria-current=page]') !=
                    null);
        await navigate('themes');
        await window.press('.section-tab', label: '切换主题');
        await window.press('.package-line button', label: '恢复原生外观');
        await window.wait(
            '第 ${i + 2} 次恢复失败',
            () async =>
                controller.activeTheme == null &&
                glass.hitTestable().evaluate().length == 1);
        expect(store.loadSelection(), isNull);
      }
      expect(guard.needsRecovery, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
