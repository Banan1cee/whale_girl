import '../../data/theme/theme_features.dart';
import '../launcher_settings_service.dart';
import 'theme_settings_fields.dart';
import 'theme_page_fields.dart';
import 'theme_frame_timings.dart';
import 'theme_dialog_request.dart';
import '../../data/theme/theme_persona_presets_service.dart';
import '../../data/theme/theme_bridge_control_service.dart';
import '../../data/theme/theme_voice_service.dart';
import '../../data/theme/theme_moments_service.dart';
import '../../data/theme/theme_persona_editor_service.dart';
import '../../data/theme/theme_reminder_rules_service.dart';
import '../../data/theme/theme_bridge_status_service.dart';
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
      this.presentFeature,
      this.presentDialog,
      this.presentToolbar,
      this.confirmFieldPatch,
      this.onFeatureChanged,
      this.invokeFeature,
      this.featureActions,
      this.describeFeature,
      this.executeFeature,
      this.confirmRuntimeControl,
      this.confirmSettingsUpdate,
      this.windowOperation,
      this.confirmPersonaSelect,
      this.confirmReminderOperation,
      this.confirmStickerRescan,
      this.confirmBusinessUpdate,
      this.runtimeOperation,
      this.initializationPackage,
      this.initializationOnly = false});

  final LauncherAppController controller;
  final bool Function() isActive;
  final void Function(LauncherPage page) openNative;
  final void Function(LauncherPage page)? navigate;
  final ThemeFeaturePresenter? presentFeature;
  final ThemeFeaturePresenter? presentToolbar;
  final Future<Object?> Function(ThemeDialogRequest)? presentDialog;
  final Future<bool> Function(Map<String, String>)? confirmFieldPatch;
  final Future<void> Function(LauncherPage page)? onFeatureChanged;
  final ThemeFeatureInvoker? invokeFeature;
  final Future<String?> Function(
      ThemeFeature, String, bool Function(), String?)? executeFeature;
  final Map<String, Object?>? Function(ThemeFeature, bool)? describeFeature;
  final List<Map<String, Object?>>? Function(ThemeFeature)? featureActions;
  final Future<bool> Function(String method)? confirmRuntimeControl;
  final Future<bool> Function(Map<String, Object?> patch)?
      confirmSettingsUpdate;
  final Future<void> Function(String method)? runtimeOperation;
  final Future<void> Function(String method)? windowOperation;
  final Future<bool> Function(String id)? confirmPersonaSelect;
  final Future<bool> Function(String method, Map<String, Object?> params)?
      confirmReminderOperation;
  final Future<bool> Function()? confirmStickerRescan;
  final Future<bool> Function(String, Map<String, Object?>)?
      confirmBusinessUpdate;
  final LauncherThemePackage? initializationPackage;
  final bool initializationOnly;
  bool _disposed = false;
  bool _previewing = false;
  bool get _isCurrent => !_disposed && isActive();
  LauncherThemePackage? get _package =>
      initializationPackage ?? controller.activeExecutableTheme?.package;
  bool _declared(String permission) =>
      _package?.metadata['permissions'] is List &&
      (_package!.metadata['permissions'] as List).contains(permission);

  int? pluginRevision() =>
      _isCurrent && !initializationOnly && _declared('plugins.read')
          ? controller.pluginMarket.installationRevision
          : null;

  Future<Map<String, Object?>> callAsync(Object? request) async {
    final result = await _dispatch(request);
    if (result['ok'] == true &&
        _isCurrent &&
        request is Map &&
        request['method'] is String &&
        onFeatureChanged != null) {
      final method = request['method'] as String;
      final page = switch (method) {
        'features.update' => LauncherPage.values
            .byName(ThemeFeature.byId[request['params']['id']]!.page),
        'settings.updateFields' => LauncherPage.settings,
        'settings.update' => LauncherPage.themes,
        'voice.update' => LauncherPage.voice,
        'moments.update' => LauncherPage.moments,
        'stickers.rescan' => LauncherPage.stickers,
        'reminders.create' ||
        'reminders.cancel' ||
        'reminders.updateSettings' =>
          LauncherPage.reminders,
        'persona.update' ||
        'persona.select' ||
        'persona.presets.create' ||
        'persona.presets.rename' ||
        'persona.presets.delete' =>
          LauncherPage.persona,
        _ => null,
      };
      if (page != null) {
        // Refresh failures must never make a completed write look retryable.
        try {
          await onFeatureChanged!(page);
        } catch (_) {
          // Editors present their own load error and keep the manual refresh action.
        }
      }
    }
    return result;
  }

  Future<Map<String, Object?>> _dispatch(Object? request) async {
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
    if (method == 'assets.readText') {
      final path = params['path'];
      if (params.length != 1 || path is! String) {
        return failure('INVALID_PARAMS');
      }
      final theme = initializationOnly
          ? controller.pendingTheme
          : controller.activeExecutableTheme;
      if (theme == null || !identical(theme.package, _package)) {
        return failure('THEME_INACTIVE');
      }
      final text = theme.assetText(path);
      if (text == null) return failure('ASSET_NOT_FOUND');
      return {'ok': true, 'result': text};
    }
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
    if (method.startsWith('dialogs.')) {
      final package = _package;
      if (package == null || !identical(package, controller.activeTheme)) {
        return failure('THEME_INACTIVE');
      }
      try {
        if (method == 'dialogs.catalog') {
          if (params.isNotEmpty) return failure('INVALID_PARAMS');
          return {'ok': true, 'result': themeDialogContract};
        }
        if (method == 'dialogs.configure') {
          final prefs = LauncherDialogPreferences.parse(params);
          controller.setThemeDialogPreferences(prefs);
          return {'ok': true, 'result': null};
        }
        if (method == 'dialogs.get') {
          final title = params['title'];
          if (params.length > 2 ||
              params.keys.any((k) => k != 'variant' && k != 'title') ||
              (params.containsKey('title') &&
                  (title is! String ||
                      title.length > 120 ||
                      !params.containsKey('variant'))) ||
              (params.containsKey('variant') &&
                  !LauncherDialogStyle.acceptsVariant(params['variant']))) {
            return failure('INVALID_PARAMS');
          }
          final prefs = controller.themeDialogPreferences;
          final night = prefs.dark ??
              (package.colors['background']?.computeLuminance() ?? 0) < .5;
          final style = package.dialogStyle.merge(prefs.style);
          return {
            'ok': true,
            'result': {
              'dark': night,
              'still': prefs.still,
              'solid': prefs.solid,
              'style': params.isEmpty
                  ? style.values
                  : style
                      .resolve(params['variant'] as String,
                          dark: night, title: title as String?)
                      .values
            }
          };
        }
        if (method != 'dialogs.show' || presentDialog == null) {
          return failure('METHOD_NOT_ALLOWED');
        }
        final request = ThemeDialogRequest.parse(params);
        if (request == null) return failure('INVALID_PARAMS');
        if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
        try {
          final result = await presentDialog!(request);
          if (!_isCurrent) return failure('THEME_INACTIVE');
          return {'ok': true, 'result': result};
        } finally {
          controller.releaseThemeRuntimeOperation();
        }
      } on LauncherThemeException {
        return failure('INVALID_PARAMS');
      } catch (_) {
        return failure('DIALOG_FAILED');
      }
    }
    if (const {
      'settings.fields',
      'settings.readFields',
      'settings.updateFields'
    }.contains(method)) {
      final metadata = method == 'settings.fields';
      final write = method == 'settings.updateFields';
      final permission = metadata
          ? 'features.embed'
          : write
              ? 'settings.fields.write'
              : 'settings.fields.read';
      if (!_declared(permission) || (write && confirmFieldPatch == null)) {
        return failure('PERMISSION_DENIED');
      }
      if (metadata ? params.isNotEmpty : params.length != 1) {
        return failure('INVALID_PARAMS');
      }
      try {
        final fields = await ThemeSettingsFields.load();
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (metadata) return {'ok': true, 'result': fields.describe()};
        if (!write) {
          final keys = params['paths'];
          if (keys is! List ||
              keys.isEmpty ||
              keys.length > 64 ||
              !keys.every(fields.accepts)) {
            return failure('INVALID_PARAMS');
          }
          final paths = List<String>.from(keys);
          final config = await controller.api.config();
          if (!_isCurrent) return failure('THEME_INACTIVE');
          return {'ok': true, 'result': fields.extract(paths, config)};
        }
        final patch = fields.patch(params['patch']);
        if (patch == null) return failure('INVALID_PARAMS');
        if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
        try {
          final consent = await confirmFieldPatch!(fields.describePatch(patch));
          if (!_isCurrent) return failure('THEME_INACTIVE');
          if (!consent) return failure('PERMISSION_DENIED');
          await LauncherSettingsService(controller.api)
              .saveGroup(configPatch: patch);
          if (!_isCurrent) return failure('THEME_INACTIVE');
          return {'ok': true, 'result': null};
        } finally {
          controller.releaseThemeRuntimeOperation();
        }
      } catch (_) {
        return failure('SETTINGS_OPERATION_FAILED');
      }
    }
    if (method.startsWith('features.')) {
      if (!_declared('features.embed')) return failure('PERMISSION_DENIED');
      if (presentFeature == null) return failure('METHOD_NOT_ALLOWED');
      try {
        String? error;
        switch (method) {
          case 'features.profile':
            final window = params['ms'];
            if (params.length != 1 ||
                window is! int ||
                window < 250 ||
                window > 3000) {
              return failure('INVALID_PARAMS');
            }
            final report = await ThemeFrameTimings.sample(window);
            if (!_isCurrent) return failure('THEME_INACTIVE');
            if (report == null) return failure('FEATURE_BUSY');
            return {'ok': true, 'result': report};
          case 'features.list':
            if (params.isNotEmpty) return failure('INVALID_PARAMS');
            return {
              'ok': true,
              'result': [
                for (final entry in ThemeFeature.catalog) entry.describe()
              ]
            };
          case 'features.toolbar':
          case 'features.resetToolbar':
            if (presentToolbar == null) return failure('METHOD_NOT_ALLOWED');
            final toolbar = method == 'features.toolbar';
            final view = toolbar
                ? ThemeFeatureViewport.parse(params, toolbar: true)
                : null;
            if (toolbar ? view == null : params.isNotEmpty) {
              return failure('INVALID_PARAMS');
            }
            error = await presentToolbar!(view, () => _isCurrent);
          case 'features.fields':
          case 'features.update':
            final feature = ThemeFeature.byId[params['id']];
            final linux =
                controller.platform.isLinux && !controller.platform.isWindows;
            final fields = ThemePageField.forHost(params['id'], linux: linux);
            final write = method == 'features.update';
            if (feature == null ||
                fields == null ||
                params.length != (write ? 2 : 1)) {
              return failure('INVALID_PARAMS');
            }
            bool active() => _isCurrent && controller.page.name == feature.page;
            if (!active()) return failure('FEATURE_INACTIVE');
            if (!_declared(feature.readPermission) ||
                !_declared('settings.fields.read')) {
              return failure('PERMISSION_DENIED');
            }
            if (!write) {
              final data = await controller.api.config();
              if (!active()) return failure('FEATURE_INACTIVE');
              final config = data['config'];
              if (config is! Map) return failure('SETTINGS_OPERATION_FAILED');
              return {
                'ok': true,
                'result': [for (final field in fields) field.field(config)]
              };
            }
            if (!_declared('settings.fields.write') ||
                !_declared('features.invoke') ||
                !_declared(ThemePageField.writePermission(feature.id)) ||
                confirmFieldPatch == null) {
              return failure('PERMISSION_DENIED');
            }
            final patch = ThemePageField.validate(feature.id, params['patch'],
                linux: linux);
            if (patch == null) return failure('INVALID_PARAMS');
            if (!controller.acquireThemeRuntimeOperation()) {
              return failure('BUSY');
            }
            try {
              final confirmed = await confirmFieldPatch!({
                for (final f in fields)
                  if (patch.containsKey(f.path))
                    f.path: f.describe(patch[f.path])
              });
              if (!active()) return failure('THEME_INACTIVE');
              if (!confirmed) return failure('USER_CANCELLED');
              await LauncherSettingsService(controller.api)
                  .saveGroup(configPatch: patch);
              if (!_isCurrent) return failure('THEME_INACTIVE');
              return {'ok': true, 'result': null};
            } finally {
              controller.releaseThemeRuntimeOperation();
            }
          case 'features.describe':
          case 'features.execute':
            final execute = method == 'features.execute';
            final feature = ThemeFeature.byId[params['id']];
            final action = params['action'];
            final target = params['target'];
            if (feature == null ||
                params.length != (execute ? (target == null ? 2 : 3) : 1) ||
                (target != null &&
                    (target is! String ||
                        target.isEmpty ||
                        target.length > 512)) ||
                (execute &&
                    (action is! String || !feature.canRequest(action)))) {
              return failure('INVALID_PARAMS');
            }
            bool active() => _isCurrent && controller.page.name == feature.page;
            if (!active()) return failure('FEATURE_INACTIVE');
            if (execute) {
              if (!_declared('features.invoke')) {
                return failure('PERMISSION_DENIED');
              }
              if (executeFeature == null) return failure('METHOD_NOT_ALLOWED');
              if (target != null && !_declared(feature.readPermission)) {
                return failure('PERMISSION_DENIED');
              }
              error = await executeFeature!(
                  feature, action as String, active, target as String?);
            } else {
              if (describeFeature == null) return failure('METHOD_NOT_ALLOWED');
              error = await presentFeature!(
                  ThemeFeatureViewport.forDocument(feature), active);
              if (error != null) return failure(error);
              if (!active()) return failure('FEATURE_INACTIVE');
              final model =
                  describeFeature!(feature, _declared(feature.readPermission));
              if (model == null) return failure('FEATURE_INACTIVE');
              return {'ok': true, 'result': model};
            }
          case 'features.present':
            final view = ThemeFeatureViewport.parse(params);
            if (view == null) return failure('INVALID_PARAMS');
            if (view.headerActions.isNotEmpty &&
                (!_declared('features.invoke') || invokeFeature == null)) {
              return failure('PERMISSION_DENIED');
            }
            if (view.field != null) {
              final fields = await ThemeSettingsFields.load();
              if (!_isCurrent) return failure('THEME_INACTIVE');
              if (fields.targets[view.field] != view.feature.id) {
                return failure('INVALID_PARAMS');
              }
            }
            error = await presentFeature!(view, () => _isCurrent);
          case 'features.dismiss':
            if (params.isNotEmpty) return failure('INVALID_PARAMS');
            error = await presentFeature!(null, () => _isCurrent);
          case 'features.actions':
            if (featureActions == null) return failure('METHOD_NOT_ALLOWED');
            final feature = ThemeFeature.byId[params['id']];
            if (params.length != 1 || feature == null) {
              return failure('INVALID_PARAMS');
            }
            final items = featureActions!(feature);
            if (items == null) return failure('FEATURE_INACTIVE');
            return {'ok': true, 'result': items};
          case 'features.invoke':
            if (!_declared('features.invoke')) {
              return failure('PERMISSION_DENIED');
            }
            if (invokeFeature == null) return failure('METHOD_NOT_ALLOWED');
            final feature = ThemeFeature.byId[params['id']];
            final action = params['action'];
            if (params.length != 2 ||
                feature == null ||
                action is! String ||
                !feature.actions.contains(action)) {
              return failure('INVALID_PARAMS');
            }
            error = await invokeFeature!(feature, action, () => _isCurrent);
          default:
            return failure('METHOD_NOT_ALLOWED');
        }
        if (!_isCurrent) return failure('THEME_INACTIVE');
        return error == null ? {'ok': true, 'result': null} : failure(error);
      } catch (_) {
        return failure('HOST_ERROR');
      }
    }
    if ({'voice.providers', 'voice.models', 'voice.voices', 'moments.list'}
        .contains(method)) {
      try {
        Object result;
        if (method == 'moments.list') {
          if (params.keys.any((key) => key != 'limit') ||
              (params.containsKey('limit') &&
                  (params['limit'] is! num ||
                      !(params['limit'] as num).isFinite ||
                      (params['limit'] as num) % 1 != 0 ||
                      (params['limit'] as num) < 1 ||
                      (params['limit'] as num) > 100))) {
            return failure('INVALID_PARAMS');
          }
          result = await ThemeMomentsService(
                  api: controller.api,
                  hasPermission: _declared,
                  isActive: () => _isCurrent)
              .list(limit: (params['limit'] as num?)?.toInt() ?? 20);
        } else {
          final voice = ThemeVoiceService(
              host: controller.platform.voiceHost,
              hasPermission: _declared,
              isActive: () => _isCurrent);
          final keys = switch (method) {
            'voice.providers' => <String>{},
            'voice.models' => {'provider'},
            _ => {'provider', 'model'}
          };
          if (params.length != keys.length ||
              params.keys.any((key) => !keys.contains(key)) ||
              params.values.any((value) => value is! String)) {
            return failure('INVALID_PARAMS');
          }
          final deadline = DateTime.now().add(const Duration(seconds: 60));
          result = switch (method) {
            'voice.providers' => await voice.providers(),
            'voice.models' => await voice.models(
                provider: params['provider'] as String, deadline: deadline),
            _ => await voice.voices(
                provider: params['provider'] as String,
                model: params['model'] as String,
                deadline: deadline)
          };
        }
        return {'ok': true, 'result': result};
      } on LauncherApiException catch (e) {
        return failure(e.code ?? 'BUSINESS_OPERATION_FAILED');
      } catch (_) {
        return failure('BUSINESS_OPERATION_FAILED');
      }
    }
    if (method.startsWith('persona.presets.') || method == 'bridge.restart') {
      final presets = ThemePersonaPresetsService(
          api: controller.api,
          hasPermission: _declared,
          isActive: () => _isCurrent,
          runWrite: controller.personaOperations.enqueue,
          runSelection: controller.personaOperations.select);
      if (method == 'persona.presets.list') {
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        try {
          return {'ok': true, 'result': await presets.list()};
        } on LauncherApiException catch (e) {
          return failure(e.code ?? 'PERSONA_OPERATION_FAILED');
        } catch (_) {
          return failure('PERSONA_OPERATION_FAILED');
        }
      }
      if (!{
        'persona.presets.create',
        'persona.presets.rename',
        'persona.presets.delete',
        'bridge.restart'
      }.contains(method)) {
        return failure('METHOD_NOT_ALLOWED');
      }
      final permission = method == 'bridge.restart'
          ? 'bridge.control'
          : 'persona.presets.write';
      if (!_declared(permission) || confirmBusinessUpdate == null) {
        return failure('PERMISSION_DENIED');
      }
      final keys = switch (method) {
        'persona.presets.create' => {'name', 'expectedSourcePreset'},
        'persona.presets.rename' => {'id', 'name'},
        'persona.presets.delete' => {'id'},
        _ => <String>{}
      };
      if (params.length != keys.length ||
          params.keys.any((key) => !keys.contains(key)) ||
          (keys.contains('id') &&
              !ThemePersonaPresetsService.validId(params['id'])) ||
          (keys.contains('name') &&
              !ThemePersonaPresetsService.validName(params['name'])) ||
          (keys.contains('expectedSourcePreset') &&
              params['expectedSourcePreset'] is! String)) {
        return failure('INVALID_PARAMS');
      }
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      try {
        if (!await confirmBusinessUpdate!(
            method, Map<String, Object?>.from(params))) {
          return failure('USER_CANCELLED');
        }
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (!DateTime.now().isBefore(deadline)) return failure('THEME_TIMEOUT');
        Object? result;
        switch (method) {
          case 'persona.presets.create':
            result = await presets.create(params['name'] as String,
                expectedSourcePreset: params['expectedSourcePreset'] as String,
                deadline: deadline);
          case 'persona.presets.rename':
            result = await presets.rename(
                params['id'] as String, params['name'] as String,
                deadline: deadline);
          case 'persona.presets.delete':
            await presets.delete(params['id'] as String, deadline: deadline);
          default:
            await ThemeBridgeControlService(
                    hasPermission: _declared,
                    isActive: () => _isCurrent,
                    restartOperation: () =>
                        controller.restartBridge(strict: true))
                .restart(deadline: deadline);
        }
        return {'ok': true, 'result': result};
      } on LauncherApiException catch (e) {
        return failure(e.code ?? 'BUSINESS_OPERATION_FAILED');
      } catch (_) {
        return failure('BUSINESS_OPERATION_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
    }
    const reads = {
      'voice.getStatus',
      'voice.getSettings',
      'moments.getSettings',
      'persona.get',
      'reminders.getSettings',
      'bridge.getStatus'
    };
    const writes = {
      'voice.update',
      'moments.update',
      'persona.update',
      'reminders.updateSettings'
    };
    if (reads.contains(method) || writes.contains(method)) {
      final voice = ThemeVoiceService(
          host: controller.platform.voiceHost,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      final moments = ThemeMomentsService(
          api: controller.api,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      final persona = ThemePersonaEditorService(
          api: controller.api,
          hasPermission: _declared,
          isActive: () => _isCurrent,
          runWrite: controller.personaOperations.enqueue);
      final reminders = ThemeReminderRulesService(
          api: controller.api,
          hasPermission: _declared,
          isActive: () => _isCurrent);
      if (reads.contains(method)) {
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        try {
          final Object result = switch (method) {
            'voice.getStatus' => await voice.getStatus(),
            'voice.getSettings' => await voice.getSettings(),
            'moments.getSettings' => await moments.getSettings(),
            'persona.get' => await persona.get(),
            'reminders.getSettings' => await reminders.get(),
            _ => await ThemeBridgeStatusService(
                readSnapshot: () => controller.snapshot,
                hasPermission: _declared,
                isActive: () => _isCurrent).getStatus(),
          };
          return {'ok': true, 'result': result};
        } on LauncherApiException catch (e) {
          return failure(e.code ?? 'BUSINESS_OPERATION_FAILED');
        } catch (_) {
          return failure('BUSINESS_OPERATION_FAILED');
        }
      }
      final permission = switch (method) {
        'voice.update' => 'voice.write',
        'moments.update' => 'moments.write',
        'persona.update' => 'persona.content.write',
        _ => 'reminders.settings.write',
      };
      if (!_declared(permission) || confirmBusinessUpdate == null) {
        return failure('PERMISSION_DENIED');
      }
      if (params['patch'] is! Map ||
          (params['patch'] as Map).keys.any((key) => key is! String) ||
          params.keys.any((key) =>
              key != 'patch' &&
              !(method == 'persona.update' && key == 'expectedSourcePreset')) ||
          (method == 'persona.update' &&
              params['expectedSourcePreset'] is! String)) {
        return failure('INVALID_PARAMS');
      }
      final patch = Map<String, Object?>.from(params['patch'] as Map);
      try {
        switch (method) {
          case 'voice.update':
            voice.validatePatch(patch);
          case 'moments.update':
            moments.validatePatch(patch);
          case 'persona.update':
            persona.validatePatch(patch);
          default:
            reminders.validatePatch(patch);
        }
      } on LauncherApiException catch (e) {
        return failure(e.code ?? 'INVALID_PARAMS');
      }
      if (!controller.acquireThemeRuntimeOperation()) return failure('BUSY');
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      try {
        if (!await confirmBusinessUpdate!(method, Map.unmodifiable(patch))) {
          return failure('PERMISSION_DENIED');
        }
        if (!_isCurrent) return failure('THEME_INACTIVE');
        if (!DateTime.now().isBefore(deadline)) return failure('THEME_TIMEOUT');
        if (method == 'persona.update') {
          await persona.update(patch,
              expectedSourcePreset: params['expectedSourcePreset'] as String,
              deadline: deadline);
          return {'ok': true, 'result': null};
        }
        Object? result;
        switch (method) {
          case 'voice.update':
            result = await voice.update(patch, deadline: deadline);
          case 'moments.update':
            result = await moments.update(patch, deadline: deadline);
          default:
            await reminders.update(patch, deadline: deadline);
        }
        return {'ok': true, 'result': result};
      } on LauncherApiException catch (e) {
        return failure(e.code ?? 'BUSINESS_OPERATION_FAILED');
      } catch (_) {
        return failure('BUSINESS_OPERATION_FAILED');
      } finally {
        controller.releaseThemeRuntimeOperation();
      }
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
      if (method == 'stickers.thumbnails') {
        if (!_declared('stickers.read') || !_declared('stickers.preview')) {
          return failure('PERMISSION_DENIED');
        }
        final ids = params['ids'];
        if (params.length != 1 ||
            ids is! List ||
            ids.length > 8 ||
            ids.any((e) => e is! String)) {
          return failure('INVALID_PARAMS');
        }
        if (_previewing) return failure('BUSY');
        _previewing = true;
        try {
          final result = await service.thumbnails(ids.cast<String>());
          if (!_isCurrent) return failure('THEME_INACTIVE');
          return {'ok': true, 'result': result};
        } on LauncherApiException catch (error) {
          return failure(error.code ?? 'STICKERS_OPERATION_FAILED');
        } finally {
          _previewing = false;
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
          loadInstalled: controller.pluginMarket.installedSnapshot,
          isCurrentTheme: controller.isCurrentTheme,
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
        if (!approved) return failure('USER_CANCELLED');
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
      final id = _package?.storageId;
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
          'sdkVersion':
              _package?.negotiatedSdk ?? LauncherThemePackage.currentSdk,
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
          'busy': controller.isBusy,
          if (controller.isBusy)
            'operation': controller.shuttingDown ? 'stopping' : 'starting',
          if (controller.startIssue case final issue?)
            'startupIssue': issue.name,
        };
      case 'settings.get':
        if (!_declared('settings.read')) return failure('PERMISSION_DENIED');
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = ThemeAppearanceSettings.read(controller.config);
      case 'capabilities.get':
        if (params.isNotEmpty) return failure('INVALID_PARAMS');
        result = {
          'runtimeRead': true,
          'dialogs': presentDialog != null && !initializationOnly,
          'dialogStyle': !initializationOnly,
          'runtimeEvents': true,
          'nativeNavigation': true,
          'featuresEmbed': _declared('features.embed') &&
              presentFeature != null &&
              !initializationOnly,
          'pageModels': _declared('features.embed') &&
              presentFeature != null &&
              describeFeature != null &&
              !initializationOnly,
          'featuresToolbar': _declared('features.embed') &&
              presentToolbar != null &&
              !initializationOnly,
          'featuresInvoke': _declared('features.embed') &&
              _declared('features.invoke') &&
              presentFeature != null &&
              invokeFeature != null &&
              !initializationOnly,
          'themeNavigation': true,
          'navigationEvents': true,
          'runtimeControl':
              _declared('runtime.control') && confirmRuntimeControl != null,
          'settingsFields': _declared('features.embed') && !initializationOnly,
          'settingsFieldsRead':
              _declared('settings.fields.read') && !initializationOnly,
          'settingsFieldsWrite': _declared('settings.fields.write') &&
              confirmFieldPatch != null &&
              !initializationOnly,
          'settingsRead': _declared('settings.read'),
          'settingsWrite':
              _declared('settings.write') && confirmSettingsUpdate != null,
          'storage': _declared('storage'),
          'window': _declared('window') && windowOperation != null,
          'personaRead': _declared('persona.read'),
          'personaWrite':
              _declared('persona.write') && confirmPersonaSelect != null,
          'voiceRead': _declared('voice.read'),
          'voiceWrite': _declared('voice.write') &&
              confirmBusinessUpdate != null &&
              controller.platform.voiceHost.supported,
          'momentsRead': _declared('moments.read'),
          'momentsWrite':
              _declared('moments.write') && confirmBusinessUpdate != null,
          'personaContentRead': _declared('persona.content.read'),
          'personaContentWrite': _declared('persona.content.write') &&
              confirmBusinessUpdate != null,
          'bridgeRead': _declared('bridge.read'),
          'reminderSettingsRead': _declared('reminders.settings.read'),
          'reminderSettingsWrite': _declared('reminders.settings.write') &&
              confirmBusinessUpdate != null,
          'personaPresetsRead': _declared('persona.presets.read'),
          'personaPresetsWrite': _declared('persona.presets.write') &&
              confirmBusinessUpdate != null,
          'bridgeControl': _declared('bridge.control') &&
              confirmBusinessUpdate != null &&
              controller.platform.bridgeSupported,
          'momentsContentRead': _declared('moments.content.read'),
          'stickersRead': _declared('stickers.read'),
          'stickersPreview': _declared('stickers.preview') &&
              _declared('stickers.read') &&
              !initializationOnly,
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
