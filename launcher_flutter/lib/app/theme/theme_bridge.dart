import '../launcher_controller.dart';
import 'theme_appearance_settings.dart';
import '../../data/theme/launcher_theme_package.dart';
import '../../data/theme/theme_persona_service.dart';
import '../../data/theme/theme_sticker_service.dart';
import '../../data/theme/theme_business_summary_service.dart';
import '../../data/api/launcher_api.dart';

/// Theme requests expose a fixed projection, never the host configuration.
class ThemeBridge {
  ThemeBridge(this.controller,
      {required this.isActive,
      required this.openNative,
      this.navigate,
      this.confirmRuntimeControl,
      this.confirmSettingsUpdate,
      this.windowOperation,
      this.confirmPersonaSelect,
      this.confirmReminderOperation,
      this.confirmStickerRescan,
      this.runtimeOperation,
      this.initializationPackage,
      this.initializationOnly = false});

  final LauncherAppController controller;
  final bool Function() isActive;
  final void Function(LauncherPage page) openNative;
  final void Function(LauncherPage page)? navigate;
  final Future<bool> Function(String method)? confirmRuntimeControl;
  final Future<bool> Function(Map<String, Object?> patch)?
      confirmSettingsUpdate;
  final Future<void> Function(String method)? runtimeOperation;
  final Future<void> Function(String method)? windowOperation;
  final Future<bool> Function(String id)? confirmPersonaSelect;
  final Future<bool> Function(String method, Map<String, Object?> params)?
      confirmReminderOperation;
  final Future<bool> Function()? confirmStickerRescan;
  final LauncherThemePackage? initializationPackage;
  final bool initializationOnly;
  bool _disposed = false;
  bool get _isCurrent => !_disposed && isActive();
  LauncherThemePackage? get _package =>
      initializationPackage ?? controller.activeExecutableTheme?.package;
  bool _declared(String permission) =>
      _package?.metadata['permissions'] is List &&
      (_package!.metadata['permissions'] as List).contains(permission);

  Future<Map<String, Object?>> callAsync(Object? request) async {
    Map<String, Object?> failure(String code) => {
          'ok': false,
          'error': {'code': code}
        };
    if (!_isCurrent) return failure('THEME_INACTIVE');
    if (request is! Map ||
        request.length != 2 ||
        request['method'] is! String ||
        request['params'] is! Map) {
      return failure('INVALID_REQUEST');
    }
    final method = request['method'] as String;
    final params = request['params'] as Map;
    if (initializationOnly &&
        !{
          'persona.list',
          'settings.get',
          'storage.get',
          'app.getInfo',
          'runtime.getStatus',
          'capabilities.get',
          'navigation.getCurrent'
        }.contains(method)) {
      return failure('METHOD_NOT_ALLOWED');
    }
    if (method.startsWith('stickers.')) {
      final service = ThemeStickerService(
          api: controller.api,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      if (method == 'stickers.getStatus' || method == 'stickers.list') {
        if (!_declared('stickers.read')) return failure('PERMISSION_DENIED');
        if (method == 'stickers.getStatus' && params.isNotEmpty) {
          return failure('INVALID_PARAMS');
        }
        if (method == 'stickers.list' &&
            (params.keys.any((key) => !{'limit', 'category'}.contains(key)) ||
                (params.containsKey('category') &&
                    params['category'] is! String) ||
                (params.containsKey('limit') &&
                    (params['limit'] is! num ||
                        !(params['limit'] as num).isFinite ||
                        (params['limit'] as num) % 1 != 0 ||
                        (params['limit'] as num) < 1 ||
                        (params['limit'] as num) > 100)))) {
          return failure('INVALID_PARAMS');
        }
        try {
          return {
            'ok': true,
            'result': method == 'stickers.getStatus'
                ? await service.getStatus()
                : await service.list(
                    limit: (params['limit'] as num?)?.toInt() ?? 100,
                    category: params['category'] as String?)
          };
        } on LauncherApiException catch (error) {
          return failure(error.code ?? 'STICKERS_OPERATION_FAILED');
        } catch (_) {
          return failure('STICKERS_OPERATION_FAILED');
        }
      }
      if (method != 'stickers.rescan') return failure('METHOD_NOT_ALLOWED');
      if (!_declared('stickers.write') || confirmStickerRescan == null) {
        return failure('PERMISSION_DENIED');
      }
      if (params.isNotEmpty) return failure('INVALID_PARAMS');
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final started = DateTime.now();
      try {
        if (!await confirmStickerRescan!()) return failure('PERMISSION_DENIED');
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (DateTime.now().difference(started) >= const Duration(seconds: 60)) {
          return failure('THEME_TIMEOUT');
        }
        await service.rescan();
        return {'ok': true, 'result': null};
      } on LauncherApiException catch (error) {
        return failure(error.code ?? 'STICKERS_OPERATION_FAILED');
      } catch (_) {
        return failure('STICKERS_OPERATION_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
    }
    if (method == 'diagnostics.summary' || method == 'plugins.list') {
      final service = ThemeBusinessSummaryService(
          readSnapshot: () => controller.snapshot,
          loadInstalled: controller.pluginMarket.listInstalled,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      if (method == 'diagnostics.summary' && params.isNotEmpty) {
        return failure('INVALID_PARAMS');
      }
      if (method == 'plugins.list' &&
          (params.keys.any((key) => key != 'limit') ||
              (params.containsKey('limit') &&
                  (params['limit'] is! num ||
                      !(params['limit'] as num).isFinite ||
                      (params['limit'] as num) % 1 != 0 ||
                      (params['limit'] as num) < 1 ||
                      (params['limit'] as num) > 100)))) {
        return failure('INVALID_PARAMS');
      }
      try {
        return {
          'ok': true,
          'result': method == 'diagnostics.summary'
              ? await service.diagnosticsSummary()
              : await service.listPlugins(
                  limit: (params['limit'] as num?)?.toInt() ?? 100)
        };
      } on LauncherApiException catch (error) {
        return failure(error.code ?? 'BUSINESS_READ_FAILED');
      } catch (_) {
        return failure('BUSINESS_READ_FAILED');
      }
    }
    if (method == 'persona.list' || method == 'persona.select') {
      final service = ThemePersonaService(
          api: controller.api,
          runSelection: controller.personaOperations.select,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      if (method == 'persona.list') {
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        try {
          return {'ok': true, 'result': await service.list()};
        } on LauncherApiException catch (error) {
          return failure(error.code ?? 'PERSONA_OPERATION_FAILED');
        } catch (_) {
          return failure('PERSONA_OPERATION_FAILED');
        }
      }
      if (!_declared('persona.write') || confirmPersonaSelect == null) {
        return failure('PERMISSION_DENIED');
      }
      if (params.length != 1 || params['id'] is! String) {
        return failure('INVALID_PARAMS');
      }
      final id = params['id'] as String;
      if (id.isEmpty ||
          id.length > 256 ||
          id.contains(RegExp(r'[\x00-\x1f]'))) {
        return failure('INVALID_PARAMS');
      }
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final started = DateTime.now();
      try {
        if (!await confirmPersonaSelect!(id)) {
          return failure('PERMISSION_DENIED');
        }
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (DateTime.now().difference(started) >= const Duration(seconds: 60)) {
          return failure('THEME_TIMEOUT');
        }
        await service.select(id,
            deadline: started.add(const Duration(seconds: 60)));
        return {'ok': true, 'result': null};
      } on LauncherApiException catch (error) {
        return failure(error.code ?? 'PERSONA_OPERATION_FAILED');
      } catch (_) {
        return failure('PERSONA_OPERATION_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
    }
    if (method.startsWith('reminders.')) {
      if (method == 'reminders.list') {
        if (!_declared('reminders.read')) return failure('PERMISSION_DENIED');
        if (params.keys.any((key) => key != 'limit') ||
            (params.containsKey('limit') &&
                (params['limit'] is! num ||
                    (params['limit'] as num) % 1 != 0 ||
                    (params['limit'] as num) < 1 ||
                    (params['limit'] as num) > 100))) {
          return failure('INVALID_PARAMS');
        }
        try {
          final response = await controller.api.get('/api/reminders');
          if (!response.ok) return failure('REMINDERS_OPERATION_FAILED');
          final raw = response.data['items'] ?? response.data['reminders'];
          if (raw is! List) return failure('REMINDERS_OPERATION_FAILED');
          final limit = (params['limit'] as num?)?.toInt() ?? 100;
          final items = <Map<String, Object?>>[];
          for (final item in raw.take(limit)) {
            if (item is! Map || item['id'] is! String) continue;
            items.add({
              'id': item['id'],
              if (item['wxid'] is String || item['chatId'] is String)
                'chatId':
                    item['chatId'] is String ? item['chatId'] : item['wxid'],
              if (item['text'] is String) 'text': item['text'],
              if (item['dueAt'] is num && (item['dueAt'] as num).isFinite)
                'dueAt': item['dueAt'],
              if (item['status'] is String) 'status': item['status'],
            });
          }
          return _isCurrent
              ? {
                  'ok': true,
                  'result': List<Map<String, Object?>>.unmodifiable(items)
                }
              : failure('THEME_INACTIVE');
        } catch (_) {
          return failure('REMINDERS_OPERATION_FAILED');
        }
      }
      final creating = method == 'reminders.create';
      if (!creating && method != 'reminders.cancel') {
        return failure('METHOD_NOT_ALLOWED');
      }
      if (!_declared('reminders.write') || confirmReminderOperation == null) {
        return failure('PERMISSION_DENIED');
      }
      if (creating) {
        final dueAt = params['dueAt'];
        if (params.keys.any((key) =>
                !{'chatId', 'text', 'dueAt', 'chatType'}.contains(key)) ||
            params['chatId'] is! String ||
            (params['chatId'] as String).trim().isEmpty ||
            (params['chatId'] as String).length > 120 ||
            (params['chatId'] as String).contains(RegExp(r'[\x00-\x1f]')) ||
            params['text'] is! String ||
            (params['text'] as String).trim().isEmpty ||
            (params['text'] as String).length > 200 ||
            dueAt is! num ||
            !dueAt.isFinite ||
            dueAt % 1 != 0 ||
            dueAt > 8640000000000000 ||
            dueAt <= DateTime.now().millisecondsSinceEpoch ||
            (params.containsKey('chatType') &&
                !{'private', 'group'}.contains(params['chatType']))) {
          return failure('INVALID_PARAMS');
        }
      } else if (params.length != 1 ||
          params['id'] is! String ||
          (params['id'] as String).isEmpty ||
          (params['id'] as String).length > 80 ||
          (params['id'] as String).contains(RegExp(r'[\x00-\x1f]'))) {
        return failure('INVALID_PARAMS');
      }
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final started = DateTime.now();
      try {
        final approved = await confirmReminderOperation!(
            method, Map<String, Object?>.from(params));
        if (!approved) return failure('PERMISSION_DENIED');
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (DateTime.now().difference(started) >= const Duration(seconds: 60)) {
          return failure('THEME_TIMEOUT');
        }
        if (creating) {
          final response = await controller.api.post('/api/reminders/create', {
            'chatId': params['chatId'],
            'text': params['text'],
            'at': params['dueAt'],
            'chatType': params['chatType'] ?? 'private',
          });
          if (!response.ok) return failure('REMINDERS_OPERATION_FAILED');
          final item = response.data['item'];
          return _isCurrent &&
                  item is Map &&
                  item['id'] is String &&
                  (item['id'] as String).isNotEmpty &&
                  item['dueAt'] is num &&
                  (item['dueAt'] as num).isFinite &&
                  item['status'] is String
              ? {
                  'ok': true,
                  'result': {
                    'id': item['id'],
                    'dueAt': item['dueAt'],
                    'status': item['status'],
                  }
                }
              : failure(
                  _isCurrent ? 'REMINDERS_OPERATION_FAILED' : 'THEME_INACTIVE');
        }
        final response = await controller.api
            .post('/api/reminders/cancel', {'id': params['id']});
        return !response.ok
            ? failure('REMINDERS_OPERATION_FAILED')
            : _isCurrent
                ? {'ok': true, 'result': null}
                : failure('THEME_INACTIVE');
      } catch (_) {
        return failure('REMINDERS_OPERATION_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
    }
    if (method.startsWith('window.')) {
      if (!{'window.minimize', 'window.maximize', 'window.restore'}
          .contains(method)) {
        return failure('METHOD_NOT_ALLOWED');
      }
      if (!_declared('window') || windowOperation == null) {
        return failure('PERMISSION_DENIED');
      }
      if (params.isNotEmpty) return failure('INVALID_PARAMS');
      try {
        await windowOperation!(method);
        return {'ok': true, 'result': null};
      } catch (_) {
        return failure('WINDOW_OPERATION_FAILED');
      }
    }
    if (method == 'settings.get') {
      return call(request);
    }
    if (method == 'settings.update') {
      if (!_declared('settings.write') || confirmSettingsUpdate == null) {
        return failure('PERMISSION_DENIED');
      }
      if (params.length != 1 || params['patch'] is! Map) {
        return failure('INVALID_PARAMS');
      }
      final patch = params['patch'] as Map;
      try {
        ThemeAppearanceSettings.patch(controller.config, patch);
      } on FormatException {
        return failure('INVALID_PARAMS');
      }
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final started = DateTime.now();
      try {
        if (!await confirmSettingsUpdate!(Map<String, Object?>.from(patch))) {
          return failure('PERMISSION_DENIED');
        }
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (DateTime.now().difference(started) >= const Duration(seconds: 60)) {
          return failure('THEME_TIMEOUT');
        }
        await controller.updateConfig(
            ThemeAppearanceSettings.patch(controller.config, patch));
        return {
          'ok': true,
          'result': ThemeAppearanceSettings.read(controller.config)
        };
      } catch (_) {
        return failure('SETTINGS_UPDATE_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
    }
    if (method.startsWith('storage.')) {
      if (!_declared('storage')) return failure('PERMISSION_DENIED');
      final id = _package?.id;
      if (id == null) return failure('THEME_INACTIVE');
      final store = controller.storageForTheme(id);
      try {
        Object? result;
        switch (method) {
          case 'storage.get':
          case 'storage.remove':
            if (params.length != 1 || params['key'] is! String) {
              return failure('INVALID_PARAMS');
            }
            if (method == 'storage.get') {
              result = await store.get(params['key'] as String);
            } else {
              final key = params['key'] as String;
              if (await store.remove(key)) {
                controller.announceThemeStorageChange(id,
                    operation: 'remove', key: key);
              }
            }
          case 'storage.set':
            if (params.length != 2 ||
                params['key'] is! String ||
                !params.containsKey('value')) {
              return failure('INVALID_PARAMS');
            }
            final key = params['key'] as String;
            if (await store.set(key, params['value'])) {
              controller.announceThemeStorageChange(id,
                  operation: 'set', key: key);
            }
          case 'storage.clear':
            if (params.isNotEmpty) return failure('INVALID_PARAMS');
            if (await store.clear()) {
              controller.announceThemeStorageChange(id, operation: 'clear');
            }
          default:
            return failure('METHOD_NOT_ALLOWED');
        }
        return _isCurrent
            ? {'ok': true, 'result': result}
            : failure('THEME_INACTIVE');
      } on FormatException {
        return failure('INVALID_PARAMS');
      } catch (_) {
        return failure('STORAGE_FAILED');
      }
    }
    if (!{'runtime.start', 'runtime.stop', 'runtime.restart'}
        .contains(method)) {
      return call(request);
    }
    if (params.isNotEmpty) return failure('INVALID_PARAMS');
    if (!_declared('runtime.control') || confirmRuntimeControl == null) {
      return failure('PERMISSION_DENIED');
    }
    if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
    final started = DateTime.now();
    try {
      if (!await confirmRuntimeControl!(method)) {
        return failure('PERMISSION_DENIED');
      }
      if (!_isCurrent) return failure('THEME_INACTIVE');
      if (DateTime.now().difference(started) >= const Duration(seconds: 60)) {
        return failure('THEME_TIMEOUT');
      }
      if (runtimeOperation != null) {
        await runtimeOperation!(method);
      } else {
        switch (method) {
          case 'runtime.start':
            await controller.startAll();
          case 'runtime.stop':
            await controller.stopAll();
          case 'runtime.restart':
            await controller.restartAll();
        }
      }
      return {'ok': true, 'result': null};
    } catch (_) {
      return failure('RUNTIME_OPERATION_FAILED');
    } finally {
      controller.releaseThemeRuntimeOperation();
    }
  }

  void dispose() => _disposed = true;

  Map<String, Object?> call(Object? request) {
    Map<String, Object?> failure(String code) => {
          'ok': false,
          'error': {'code': code},
        };
    if (_disposed || !isActive()) return failure('THEME_INACTIVE');
    if (request is! Map ||
        request.length != 2 ||
        request['method'] is! String ||
        request['params'] is! Map) {
      return failure('INVALID_REQUEST');
    }
    final params = request['params'] as Map;
    final method = request['method'];
    if (initializationOnly &&
        !{
          'app.getInfo',
          'runtime.getStatus',
          'capabilities.get',
          'navigation.getCurrent',
          'settings.get'
        }.contains(method)) {
      return failure('METHOD_NOT_ALLOWED');
    }
    Object? result;
    switch (method) {
      case 'app.getInfo':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {
          'version': controller.version,
          'sdkVersion': '1.0.0',
          'platform': controller.platform.isWindows
              ? 'windows'
              : controller.platform.isMacOS
                  ? 'macos'
                  : 'linux'
        };
      case 'runtime.getStatus':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        final state = controller.snapshot;
        result = {
          'running': state.nodeUp,
          'ready': state.nodeReady,
          'bridgeConnected': state.bridgeOnline,
          'wechatConnected': state.wechatOnline,
          'uptimeSeconds': state.uptimeSeconds,
          'busy': controller.isBusy
        };
      case 'settings.get':
        if (!_declared('settings.read')) return failure('PERMISSION_DENIED');
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = ThemeAppearanceSettings.read(controller.config);
      case 'capabilities.get':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {
          'runtimeRead': true,
          'runtimeEvents': true,
          'nativeNavigation': true,
          'themeNavigation': true,
          'navigationEvents': true,
          'runtimeControl':
              _declared('runtime.control') && confirmRuntimeControl != null,
          'settingsRead': _declared('settings.read'),
          'settingsWrite':
              _declared('settings.write') && confirmSettingsUpdate != null,
          'storage': _declared('storage'),
          'window': _declared('window') && windowOperation != null,
          'personaRead': _declared('persona.read'),
          'personaWrite':
              _declared('persona.write') && confirmPersonaSelect != null,
          'stickersRead': _declared('stickers.read'),
          'stickersWrite':
              _declared('stickers.write') && confirmStickerRescan != null,
          'diagnosticsRead': _declared('diagnostics.read'),
          'pluginsRead': _declared('plugins.read'),
          'remindersRead': _declared('reminders.read'),
          'remindersWrite':
              _declared('reminders.write') && confirmReminderOperation != null,
        };
      case 'navigation.getCurrent':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {'page': controller.page.name};
      case 'navigation.navigate':
      case 'navigation.openNative':
        if (params.length != 1 || params['page'] is! String) {
          return failure('INVALID_PARAMS');
        }
        final matches =
            LauncherPage.values.where((p) => p.name == params['page']);
        if (matches.isEmpty) return failure('INVALID_PARAMS');
        if (method == 'navigation.openNative') {
          openNative(matches.first);
        } else {
          (navigate ?? controller.selectPage)(matches.first);
        }
        result = null;
      default:
        return failure('METHOD_NOT_ALLOWED');
    }
    return {'ok': true, 'result': result};
  }
}
