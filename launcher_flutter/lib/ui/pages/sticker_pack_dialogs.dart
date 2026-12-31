part of 'stickers_page.dart';

const _packIdPattern = r'^[a-z][a-z0-9-]{0,47}$';
const _packVersionPattern =
    r'^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$';
const _packZipMaxBytes = 16 * 1024 * 1024;

extension _StickerPackDialogs on _StickersPageState {
  bool get _packCanWrite => _online && _enabled && !_busy;

  Future<void> _reloadPackData() => _refreshInstalledPacks();

  Future<void> _refreshInstalledPacks() async {
    if (!mounted || !_online || !_enabled || _packsLoading) {
      return;
    }
    _packSetState(() {
      _packsLoading = true;
      _packListError = null;
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/list',
        <String, dynamic>{},
        timeoutSeconds: 30,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '读取已安装表情包失败');
      }
      final items = _packMapList(result.data['items']);
      if (!mounted) return;
      _packSetState(() {
        _installedPacks = items;
        _packListError = null;
      });
    } catch (error) {
      if (mounted) {
        _packSetState(() => _packListError = _stickerFriendlyError(error));
      }
    } finally {
      if (mounted) _packSetState(() => _packsLoading = false);
    }
  }

  Future<void> _refreshPackCatalog({bool force = false}) async {
    if (!mounted ||
        !_online ||
        !_enabled ||
        _catalogLoading ||
        (_catalogRequested && !force)) {
      return;
    }
    _packSetState(() {
      _catalogRequested = true;
      _catalogLoading = true;
      _catalogError = null;
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/catalog',
        <String, dynamic>{},
        timeoutSeconds: 60,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '读取表情包市场失败');
      }
      final items = _packMapList(result.data['items']);
      if (!mounted || !_online || !_enabled) return;
      _packSetState(() {
        _packCatalog = items;
        _catalogError = null;
      });
    } catch (error) {
      if (mounted) {
        _packSetState(() => _catalogError = _stickerFriendlyError(error));
      }
    } finally {
      if (mounted) _packSetState(() => _catalogLoading = false);
    }
  }

  void _showPackMarket() {
    if (!_online || !_enabled) return;
    if (!_packMarketVisible) {
      _packSetState(() => _packMarketVisible = true);
    }
    if (!_catalogRequested) {
      unawaited(_refreshPackCatalog(force: true));
    }
  }

  Future<void> _refreshPackStateAfterMutation() async {
    await _refreshInstalledPacks();
    if (!mounted) return;
    await _load(silent: true, refreshPacks: false);
  }

  Future<void> _togglePack(Map<String, dynamic> item) async {
    final id = '${item['id'] ?? ''}'.trim();
    if (!_packCanWrite || id.isEmpty || item['damaged'] == true) return;
    final next = item['enabled'] != true;
    _packSetState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/enable',
        <String, dynamic>{'id': id, 'enabled': next},
        timeoutSeconds: 30,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '切换表情包状态失败');
      }
      await _refreshPackStateAfterMutation();
      if (mounted) {
        final name = '${item['name'] ?? id}';
        _packSetState(() {
          _notice = next ? '已启用「$name」' : '已停用「$name」';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
    } finally {
      if (mounted) _packSetState(() => _busy = false);
    }
  }

  Future<void> _rebuildPack(Map<String, dynamic> item) async {
    final id = '${item['id'] ?? ''}'.trim();
    if (!_packCanWrite || id.isEmpty || item['damaged'] == true) return;
    _packSetState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/rebuild',
        <String, dynamic>{'id': id},
        timeoutSeconds: 90,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '校验并重建表情包失败');
      }
      final manifest = _stickerDialogMap(result.data['manifest']);
      final rebuilt = (result.data['rebuilt'] as num?)?.toInt() ??
          (manifest['imageCount'] as num?)?.toInt() ??
          0;
      await _refreshPackStateAfterMutation();
      if (mounted) {
        final name = '${manifest['name'] ?? item['name'] ?? id}';
        _packSetState(() {
          _notice = '已校验并重建「$name」的 $rebuilt 条语义向量';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
    } finally {
      if (mounted) _packSetState(() => _busy = false);
    }
  }

  Future<void> _uninstallPack(Map<String, dynamic> item) async {
    final id = '${item['id'] ?? ''}'.trim();
    if (!_packCanWrite || id.isEmpty) return;
    final damaged = item['damaged'] == true;
    final name = '${item['name'] ?? id}';
    final accepted = await showAppDialog(
      context,
      title: damaged ? '卸载损坏的表情包？' : '卸载表情包？',
      body: damaged
          ? '「$name」已损坏，只能卸载。'
              '卸载后，这个资源包不再参与选图。个人图库原图和手写标注都会保留。'
          : '卸载后，这个资源包不再参与选图。个人图库原图和手写标注都会保留。',
      danger: true,
      confirm: '确认卸载',
      cancel: '取消',
    );
    if (!accepted || !mounted) return;
    _packSetState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/uninstall',
        <String, dynamic>{'id': id, 'confirm': true},
        timeoutSeconds: 30,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '卸载表情包失败');
      }
      await _refreshPackStateAfterMutation();
      if (mounted) {
        _packSetState(() {
          _notice = '已卸载「$name」';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
    } finally {
      if (mounted) _packSetState(() => _busy = false);
    }
  }

  Future<void> _startPackSharing({
    List<_Entry>? entries,
  }) async {
    if (!_packCanWrite) return;
    final group = _currentGroup;
    final explicitSelection = entries != null;
    final chosen =
        entries ?? (group != null ? _entries(group) : _selectedEntries());
    if (chosen.isEmpty) {
      _packSetState(() => _notice = '先进入一个分类，或批量选择要分享的图片。');
      return;
    }
    if (chosen.length > 200) {
      _packSetState(() => _error = '每个表情包最多包含 200 张图片。');
      return;
    }
    final fromSelection = explicitSelection || group == null;
    final baseLabel = !fromSelection
        ? _label(group)
        : chosen.length == 1
            ? chosen.first.label
            : '我的';
    final safeLabel = baseLabel.trim().isEmpty ? '我的' : baseLabel.trim();
    final category =
        _safePackCategory(safeLabel) ? _packClamp(safeLabel, 20) : '聊天表情';
    final packGroupId = group != null && !fromSelection && _isPackGroup(group)
        ? '${group['packId'] ?? _key(group).substring(5)}'
        : '';
    final suggestedId = packGroupId.isNotEmpty
        ? _packSlug('$packGroupId-share')
        : _packSlug(safeLabel);
    final result = await showLauncherDialog<Map<String, dynamic>>(
      variant: 'packExport',
      title: '制作分享表情包',
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerPackExportDialog(
        api: c.api,
        entries: chosen,
        scopeLabel: fromSelection
            ? '已选 ${chosen.length} 张'
            : '${_label(group)} · ${chosen.length} 张',
        suggestedId: suggestedId,
        suggestedName: _packClamp('$safeLabel表情包', 64),
        suggestedAuthor: '匿名',
        suggestedCategory: category,
      ),
    );
    if (result == null || !mounted) return;
    await _saveExportedPack(result);
  }

  Future<void> _saveExportedPack(Map<String, dynamic> data) async {
    String encoded = '${data['data'] ?? ''}'.trim();
    if (encoded.isEmpty) {
      _packSetState(() => _error = '导出结果缺少 ZIP 数据。');
      return;
    }
    late List<int> bytes;
    try {
      bytes = base64Decode(encoded);
    } catch (_) {
      _packSetState(() => _error = '导出结果的 ZIP 编码无效。');
      return;
    }
    if (bytes.isEmpty || bytes.length > _packZipMaxBytes) {
      _packSetState(() => _error = '导出的表情包大小必须在 16 MiB 以内。');
      return;
    }
    final manifest = _stickerDialogMap(data['manifest']);
    var filename = '${data['filename'] ?? ''}'.trim();
    if (filename.isEmpty || filename.contains(RegExp(r'[\\/]'))) {
      filename = '${manifest['id'] ?? 'sticker-pack'}-'
          '${manifest['version'] ?? '1.0.0'}.zip';
    }
    String? path;
    try {
      if (widget.choosePackSavePath != null) {
        path = await widget.choosePackSavePath!(filename);
      } else {
        final location = await getSaveLocation(
          suggestedName: filename,
          acceptedTypeGroups: const <XTypeGroup>[
            XTypeGroup(label: '表情包 ZIP', extensions: <String>['zip']),
          ],
        );
        path = location?.path;
      }
      if (path == null || path.trim().isEmpty) return;
      await File(path).writeAsBytes(bytes, flush: true);
      if (mounted) {
        _packSetState(() {
          _notice = '表情包已导出到 $path';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
    }
  }

  Future<void> _importLocalPack() async {
    if (!_packCanWrite) return;
    XFile? file;
    try {
      file = widget.pickPackFile != null
          ? await widget.pickPackFile!()
          : await openFile(
              acceptedTypeGroups: const <XTypeGroup>[
                XTypeGroup(label: '表情包 ZIP', extensions: <String>['zip']),
              ],
            );
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
      return;
    }
    if (file == null || !mounted) return;
    try {
      final length = await file.length();
      if (length <= 0 || length > _packZipMaxBytes) {
        throw const LauncherApiException('请选择 16 MiB 以内的表情包 ZIP。');
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > _packZipMaxBytes) {
        throw const LauncherApiException('请选择 16 MiB 以内的表情包 ZIP。');
      }
      if (!_packCanWrite || !mounted) return;
      final data = base64Encode(bytes);
      await _previewAndInstallPack(
        title: '预览本地表情包',
        previewBody: <String, dynamic>{'data': data},
        installBase: <String, dynamic>{'data': data},
      );
    } catch (error) {
      if (mounted) _packSetState(() => _error = _stickerFriendlyError(error));
    }
  }

  Future<void> _previewMarketPack(Map<String, dynamic> item) async {
    if (!_packCanWrite) return;
    final id = '${item['id'] ?? ''}'.trim();
    final version = '${item['version'] ?? ''}'.trim();
    if (id.isEmpty || version.isEmpty) {
      _packSetState(() => _error = '市场目录条目缺少编号或版本。');
      return;
    }
    await _previewAndInstallPack(
      title: '预览市场表情包',
      previewBody: <String, dynamic>{'id': id, 'version': version},
      installBase: <String, dynamic>{'id': id, 'version': version},
    );
  }

  Future<void> _previewAndInstallPack({
    required String title,
    required Map<String, dynamic> previewBody,
    required Map<String, dynamic> installBase,
  }) async {
    if (!_packCanWrite) return;
    Map<String, dynamic> preview;
    _packSetState(() {
      _busy = true;
      _error = null;
      _notice = '正在校验表情包…';
    });
    try {
      final result = await c.api.post(
        '/api/stickers/packs/preview',
        previewBody,
        timeoutSeconds: 90,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '预览表情包失败');
      }
      preview = Map<String, dynamic>.from(result.data);
    } catch (error) {
      if (mounted) {
        _packSetState(() {
          _error = _stickerFriendlyError(error);
          _notice = null;
        });
      }
      return;
    } finally {
      if (mounted) _packSetState(() => _busy = false);
    }
    if (!mounted) return;
    final manifest = _stickerDialogMap(preview['manifest']);
    if (manifest.isEmpty) {
      _packSetState(() => _error = '预览结果缺少表情包清单。');
      return;
    }
    final images = _packMapList(preview['images']);
    final rebuilt = (preview['rebuilt'] as num?)?.toInt() ??
        (manifest['imageCount'] as num?)?.toInt() ??
        images.length;
    final previewSha = '${preview['sha256'] ?? ''}'.trim();
    final accepted = await showLauncherDialog<bool>(
      variant: 'packPreview',
      title: title,
      context: context,
      barrierDismissible: false,
      builder: (_) => _StickerPackPreviewDialog(
        title: title,
        manifest: manifest,
        images: images,
        rebuilt: rebuilt,
        sha256: previewSha,
      ),
    );
    if (accepted != true || !mounted) return;
    _packSetState(() {
      _busy = true;
      _error = null;
      _notice = '正在安装表情包…';
    });
    try {
      final body = <String, dynamic>{
        ...installBase,
        'confirm': true,
        if (previewSha.isNotEmpty) 'sha256': previewSha,
      };
      final result = await c.api.post(
        '/api/stickers/packs/install',
        body,
        timeoutSeconds: 120,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '安装表情包失败');
      }
      final installedManifest = _stickerDialogMap(result.data['manifest']);
      final installedImages =
          (result.data['rebuilt'] as num?)?.toInt() ?? rebuilt;
      await _refreshPackStateAfterMutation();
      if (mounted) {
        final name =
            '${installedManifest['name'] ?? manifest['name'] ?? '表情包'}';
        _packSetState(() {
          _notice = '已安装「$name」，并校验重建 $installedImages 条语义向量';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        _packSetState(() {
          _error = _stickerFriendlyError(error);
          _notice = null;
        });
      }
    } finally {
      if (mounted) _packSetState(() => _busy = false);
    }
  }

  bool _canInstallPack(Map<String, dynamic> item) {
    final installed = _installedPack('${item['id'] ?? ''}'.trim());
    return _packCanWrite &&
        (installed == null ||
            (installed['damaged'] != true &&
                _comparePackVersions('${item['version'] ?? ''}'.trim(),
                        '${installed['version'] ?? ''}') >
                    0));
  }

  Iterable<ThemeActionChoice> _packTargets(String action) sync* {
    for (final item
        in action == 'previewPack' ? _packCatalog : _installedPacks) {
      if (action == 'previewPack' && !_canInstallPack(item)) continue;
      if (action != 'uninstallPack' && item['damaged'] == true) continue;
      final status = item['damaged'] == true
          ? '已损坏'
          : item['enabled'] == false
              ? '已停用'
              : '已启用';
      final name =
          '${item['name'] ?? item['id']} · ${item['id']} · v${item['version']}';
      yield ThemeActionChoice(
          (item['id'], item['version'], status),
          action == 'previewPack' ? name : '$name · $status',
          () => switch (action) {
                'uninstallPack' => _uninstallPack(item),
                'togglePack' => _togglePack(item),
                'rebuildPack' => _rebuildPack(item),
                _ => _previewMarketPack(item),
              });
    }
  }

  Map<String, ThemeFeatureAction> _packCommands() => {
        'importLocal': ThemeFeatureAction(
            '导入本地表情包 ZIP', _packCanWrite ? _importLocalPack : null),
        'market': ThemeFeatureAction(
            '浏览表情包市场', _online && _enabled ? _showPackMarket : null),
        'refreshPacks': ThemeFeatureAction(
            '刷新已安装表情包',
            _enabled && _online && !_packsLoading
                ? _refreshInstalledPacks
                : null),
        'refreshMarket': ThemeFeatureAction(
            '刷新表情包市场',
            _online && _enabled && !_catalogLoading && _packMarketVisible
                ? () => _refreshPackCatalog(force: true)
                : null),
        for (final entry in const {
          'togglePack': '切换表情包启用状态',
          'rebuildPack': '重建表情包向量',
          'uninstallPack': '卸载表情包',
          'previewPack': '预览安装市场表情包'
        }.entries)
          entry.key: ThemeFeatureAction.choose(
              entry.value,
              _packCanWrite &&
                      (entry.key == 'previewPack'
                          ? _packMarketVisible && !_catalogLoading
                          : !_packsLoading)
                  ? () => _packTargets(entry.key)
                  : null),
      };

  Widget _packManagerCard(LauncherColors colors) {
    final group = _currentGroup;
    final scope = group != null ? _entries(group) : _selectedEntries();
    final canShare = _packCanWrite && scope.isNotEmpty;
    return LauncherCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: 14,
            runSpacing: 9,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const ValueText('表情包资源'),
                    const SizedBox(height: 3),
                    Small(
                      '把整个分类或多选图片制作成标准 ZIP，也可以导入本地包、预览并管理已安装资源。',
                      color: colors.text2,
                    ),
                  ],
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  LauncherButton(
                    '制作分享',
                    icon: Icons.inventory_2_outlined,
                    onPressed: canShare ? _startPackSharing : null,
                  ),
                  LauncherButton(
                    '导入本地ZIP',
                    icon: Icons.file_upload_outlined,
                    onPressed: _packCanWrite ? _importLocalPack : null,
                  ),
                  LauncherButton(
                    '浏览市场',
                    icon: Icons.storefront_outlined,
                    onPressed: _online && _enabled ? _showPackMarket : null,
                  ),
                ],
              ),
            ],
          ),
          if (!_enabled) ...<Widget>[
            const SizedBox(height: 10),
            _packHint(
              colors,
              icon: Icons.power_settings_new,
              text: '先在设置中开启表情包，才能制作、导入和管理资源包。',
              color: colors.warn,
            ),
          ] else if (!_online) ...<Widget>[
            const SizedBox(height: 10),
            _packHint(
              colors,
              icon: Icons.cloud_off_outlined,
              text: '内核未启动：资源包管理保持只读，启动内核后才能导入、安装或修改。',
              color: colors.warn,
            ),
          ],
          if (_enabled) ...<Widget>[
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                const Expanded(child: Label('已安装表情包')),
                if (_packsLoading)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                const SizedBox(width: 8),
                LauncherButton(
                  '刷新列表',
                  icon: Icons.refresh,
                  onPressed: _online && !_packsLoading
                      ? () => unawaited(_refreshInstalledPacks())
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_packListError != null)
              _packHint(
                colors,
                icon: Icons.error_outline,
                text: _packListError!,
                color: colors.bad,
              )
            else if (_installedPacks.isEmpty)
              Small(
                _online ? '还没有已安装的表情包。' : '离线状态下没有可显示的已安装表情包。',
                color: colors.dim,
              )
            else
              for (final item in _installedPacks)
                _installedPackRow(item, colors),
          ],
          if (_packMarketVisible) ...<Widget>[
            const SizedBox(height: 12),
            Container(height: 1, color: colors.line),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                const Expanded(child: Label('表情包市场')),
                if (_catalogLoading)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                const SizedBox(width: 8),
                LauncherButton(
                  '刷新市场',
                  icon: Icons.refresh,
                  onPressed: _online && _enabled && !_catalogLoading
                      ? () => unawaited(
                            _refreshPackCatalog(force: true),
                          )
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_catalogError != null)
              _packHint(
                colors,
                icon: Icons.error_outline,
                text: _catalogError!,
                color: colors.bad,
              )
            else if (_catalogLoading && _packCatalog.isEmpty)
              const Small('正在读取市场目录…')
            else if (_packCatalog.isEmpty)
              Small('市场里暂时没有可用的表情包。', color: colors.dim)
            else
              for (final item in _packCatalog) _catalogPackRow(item, colors),
          ],
        ],
      ),
    );
  }

  Widget _packHint(
    LauncherColors colors, {
    required IconData icon,
    required String text,
    required Color color,
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.28)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, size: 17, color: color),
            const SizedBox(width: 8),
            Expanded(child: Small(text, color: color)),
          ],
        ),
      );

  Widget _installedPackRow(
    Map<String, dynamic> item,
    LauncherColors colors,
  ) {
    final id = '${item['id'] ?? ''}'.trim();
    final name = '${item['name'] ?? id}'.trim();
    final version = '${item['version'] ?? ''}'.trim();
    final author = '${item['author'] ?? ''}'.trim();
    final category = '${item['category'] ?? ''}'.trim();
    final description = '${item['description'] ?? ''}'.trim();
    final imageCount = (item['imageCount'] as num?)?.toInt() ?? 0;
    final animatedCount = (item['animatedCount'] as num?)?.toInt() ?? 0;
    final damaged = item['damaged'] == true;
    final enabled = item['enabled'] == true;
    final meta = <String>[
      if (version.isNotEmpty) 'v$version',
      if (author.isNotEmpty) author,
      if (category.isNotEmpty) category,
      if (imageCount > 0) '$imageCount 张',
      if (animatedCount > 0) '$animatedCount 动态',
    ].join(' · ');
    return Container(
      key: ValueKey<String>('installed-pack-$id'),
      padding: const EdgeInsets.only(top: 11, bottom: 11),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: ValueText(name.isEmpty ? id : name)),
              const SizedBox(width: 8),
              _SourceBadge(
                label: damaged
                    ? '已损坏'
                    : enabled
                        ? '已启用'
                        : '已停用',
                color: damaged
                    ? colors.bad
                    : enabled
                        ? colors.ok
                        : colors.dim,
              ),
            ],
          ),
          const SizedBox(height: 3),
          Small(
            <String>[id, meta].where((value) => value.isNotEmpty).join(' · '),
          ),
          if (description.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Small(description, maxLines: 2, color: colors.text2),
          ],
          if (damaged) ...<Widget>[
            const SizedBox(height: 5),
            Small('资源包已损坏，此条目仅允许卸载。', color: colors.bad),
          ],
          const SizedBox(height: 7),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: damaged
                ? <Widget>[
                    LauncherButton(
                      '卸载',
                      icon: Icons.delete_outline,
                      danger: true,
                      onPressed:
                          _packCanWrite ? () => _uninstallPack(item) : null,
                    ),
                  ]
                : <Widget>[
                    LauncherButton(
                      enabled ? '停用' : '启用',
                      icon: enabled
                          ? Icons.pause_circle_outline
                          : Icons.play_circle_outline,
                      onPressed: _packCanWrite ? () => _togglePack(item) : null,
                    ),
                    Tooltip(
                      message: '校验资源包并重建本地语义向量',
                      child: LauncherButton(
                        '重建',
                        icon: Icons.build_circle_outlined,
                        onPressed:
                            _packCanWrite ? () => _rebuildPack(item) : null,
                      ),
                    ),
                    LauncherButton(
                      '卸载',
                      icon: Icons.delete_outline,
                      danger: true,
                      onPressed:
                          _packCanWrite ? () => _uninstallPack(item) : null,
                    ),
                  ],
          ),
        ],
      ),
    );
  }

  Widget _catalogPackRow(
    Map<String, dynamic> item,
    LauncherColors colors,
  ) {
    final id = '${item['id'] ?? ''}'.trim();
    final version = '${item['version'] ?? ''}'.trim();
    final name = '${item['name'] ?? id}'.trim();
    final author = '${item['author'] ?? ''}'.trim();
    final category = '${item['category'] ?? ''}'.trim();
    final description = '${item['description'] ?? ''}'.trim();
    final imageCount = (item['imageCount'] as num?)?.toInt() ?? 0;
    final animatedCount = (item['animatedCount'] as num?)?.toInt() ?? 0;
    final installed = _installedPack(id);
    final damaged = installed?['damaged'] == true;
    final comparison = _comparePackVersions(
      version,
      '${installed?['version'] ?? ''}',
    );
    final sameVersion = installed != null && comparison == 0;
    final older = installed != null && comparison < 0;
    final label = damaged
        ? '先卸载损坏包'
        : sameVersion
            ? '已安装'
            : older
                ? '已有更高版本'
                : installed != null
                    ? '预览升级'
                    : '预览安装';
    final canInstall = _canInstallPack(item);
    final meta = <String>[
      if (version.isNotEmpty) 'v$version',
      if (author.isNotEmpty) author,
      if (category.isNotEmpty) category,
      if (imageCount > 0) '$imageCount 张',
      if (animatedCount > 0) '$animatedCount 动态',
    ].join(' · ');
    return Container(
      key: ValueKey<String>('catalog-pack-$id-$version'),
      padding: const EdgeInsets.only(top: 11, bottom: 11),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _packCatalogPreview(item['preview'], colors),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ValueText(name.isEmpty ? id : name),
                const SizedBox(height: 3),
                Small(
                  <String>[id, meta]
                      .where((value) => value.isNotEmpty)
                      .join(' · '),
                ),
                if (description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Small(description, maxLines: 2, color: colors.text2),
                ],
                if (damaged) ...<Widget>[
                  const SizedBox(height: 4),
                  Small('同名已安装包已损坏，请先在已安装列表中卸载。', color: colors.bad),
                ],
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerLeft,
                  child: LauncherButton(
                    label,
                    icon: Icons.visibility_outlined,
                    onPressed:
                        canInstall ? () => _previewMarketPack(item) : null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Map<String, dynamic>? _installedPack(String id) {
    for (final item in _installedPacks) {
      if ('${item['id'] ?? ''}' == id) return item;
    }
    return null;
  }

  Widget _packCatalogPreview(Object? raw, LauncherColors colors) {
    Widget fallback() => Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            color: colors.chipBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.line),
          ),
          child: Icon(
            Icons.inventory_2_outlined,
            size: 30,
            color: colors.dim,
          ),
        );
    if (raw is! String || !raw.startsWith('data:image/')) return fallback();
    final comma = raw.indexOf(',');
    if (comma < 0) return fallback();
    try {
      final bytes = base64Decode(raw.substring(comma + 1));
      if (bytes.isEmpty || bytes.length > 32 * 1024) return fallback();
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 76,
          height: 76,
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => fallback(),
          ),
        ),
      );
    } catch (_) {
      return fallback();
    }
  }
}

String _packClamp(String value, int maxRunes) {
  final runes = value.runes.toList(growable: false);
  if (runes.length <= maxRunes) return value;
  return String.fromCharCodes(runes.take(maxRunes));
}

bool _safePackCategory(String value) {
  final trimmed = value.trim();
  if (trimmed.runes.isEmpty || trimmed.runes.length > 20) return false;
  return RegExp(
    r'^[\p{L}\p{N}][\p{L}\p{N} _-]*$',
    unicode: true,
  ).hasMatch(trimmed);
}

String _packSlug(String value) {
  var slug = value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.isEmpty) slug = 'local-pack';
  if (!RegExp(r'^[a-z]').hasMatch(slug)) slug = 'pack-$slug';
  slug = _packClamp(slug, 48).replaceAll(RegExp(r'-+$'), '');
  return slug.isEmpty ? 'local-pack' : slug;
}

int _comparePackVersions(String left, String right) {
  if (right.trim().isEmpty) return 1;
  List<int> parse(String value) => value
      .split('.')
      .map((part) => int.tryParse(part) ?? 0)
      .toList(growable: false);
  final a = parse(left);
  final b = parse(right);
  for (var index = 0; index < 3; index++) {
    final av = index < a.length ? a[index] : 0;
    final bv = index < b.length ? b[index] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

List<Map<String, dynamic>> _packMapList(Object? raw) {
  if (raw is! List) return const <Map<String, dynamic>>[];
  return raw
      .whereType<Map<dynamic, dynamic>>()
      .map((item) => item.map((key, value) => MapEntry('$key', value)))
      .toList(growable: false);
}

class _StickerPackExportDialog extends StatefulWidget {
  const _StickerPackExportDialog({
    required this.api,
    required this.entries,
    required this.scopeLabel,
    required this.suggestedId,
    required this.suggestedName,
    required this.suggestedAuthor,
    required this.suggestedCategory,
  });

  final LauncherApi api;
  final List<_Entry> entries;
  final String scopeLabel;
  final String suggestedId;
  final String suggestedName;
  final String suggestedAuthor;
  final String suggestedCategory;

  @override
  State<_StickerPackExportDialog> createState() =>
      _StickerPackExportDialogState();
}

class _StickerPackExportDialogState extends State<_StickerPackExportDialog> {
  late final TextEditingController _id;
  late final TextEditingController _name;
  late final TextEditingController _author;
  late final TextEditingController _version;
  late final TextEditingController _category;
  late final TextEditingController _description;
  late final TextEditingController _license;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _id = TextEditingController(text: widget.suggestedId);
    _name = TextEditingController(text: widget.suggestedName);
    _author = TextEditingController(text: widget.suggestedAuthor);
    _version = TextEditingController(text: '1.0.0');
    _category = TextEditingController(text: widget.suggestedCategory);
    _description = TextEditingController();
    _license = TextEditingController();
  }

  @override
  void dispose() {
    _id.dispose();
    _name.dispose();
    _author.dispose();
    _version.dispose();
    _category.dispose();
    _description.dispose();
    _license.dispose();
    super.dispose();
  }

  late final InputRules _limits = {
    _id: lengthRule('包 ID', 48),
    _name: lengthRule('名称', 64, codePoints: true),
    _author: lengthRule('作者', 64, codePoints: true),
    _category: lengthRule('分类', 20, codePoints: true),
    _license: lengthRule('来源与授权说明', 200, codePoints: true),
    _description: lengthRule('描述', 500, codePoints: true),
  };

  String? _validate() {
    try {
      checkInputs(_limits);
    } on FormatException catch (error) {
      return error.message;
    }
    final id = _id.text.trim();
    final name = _name.text.trim();
    final author = _author.text.trim();
    final version = _version.text.trim();
    final category = _category.text.trim();
    final license = _license.text.trim();
    if (!RegExp(_packIdPattern).hasMatch(id)) {
      return '包 ID 必须以小写字母开头，只含小写字母、数字和短横线，最长 48 个字符。';
    }
    if (name.isEmpty) {
      return '名称必填，最多 64 个字符。';
    }
    if (author.isEmpty) {
      return '作者必填，最多 64 个字符。';
    }
    if (!RegExp(_packVersionPattern).hasMatch(version)) {
      return '版本号必须采用 1.0.0 这样的三段数字格式。';
    }
    if (!_safePackCategory(category)) {
      return '分类以汉字、字母或数字开头，可含空格、短横线和下划线，最多 20 个字符。';
    }
    if (license.isEmpty) {
      return '请填写来源与授权说明，最多 200 个字符。';
    }
    return null;
  }

  Future<void> _export() async {
    final invalid = _validate();
    if (invalid != null) {
      setState(() => _message = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await widget.api.post(
        '/api/stickers/packs/export',
        <String, dynamic>{
          'id': _id.text.trim(),
          'name': _name.text.trim(),
          'version': _version.text.trim(),
          'author': _author.text.trim(),
          'category': _category.text.trim(),
          'description':
              _description.text.trim().replaceAll(RegExp(r'\s+'), ' '),
          'license': _license.text.trim(),
          'items': <Map<String, dynamic>>[
            for (final entry in widget.entries)
              <String, dynamic>{
                'emotion': entry.emotion,
                'id': entry.id,
                'hash': entry.hash,
              },
          ],
        },
        timeoutSeconds: 120,
      );
      if (!result.ok) {
        throw LauncherApiException(result.error ?? '制作表情包失败');
      }
      if (mounted) Navigator.of(context).pop(result.data);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = _stickerFriendlyError(error);
        });
      }
    }
  }

  Widget _field(
    String label,
    TextEditingController controller,
    String hint, {
    int maxLines = 1,
    int minLines = 1,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          LauncherField(
            label: label,
            controller: controller,
            rule: _limits[controller],
            hint: hint,
            maxLines: maxLines,
            minLines: minLines,
          ),
          const SizedBox(height: 10),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return PopScope(
      canPop: !_busy,
      child: LauncherDialog(
        width: 720,
        title: H2('制作分享表情包'),
        scrollable: true,
        actions: <Widget>[
          LauncherButton(
            '取消',
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
          ),
          LauncherButton(
            _busy ? '生成中…' : '导出ZIP',
            icon: Icons.save_alt_outlined,
            kind: LauncherButtonKind.primary,
            onPressed: _busy ? null : _export,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: colors.accentDim,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.accent.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.inventory_2_outlined,
                    size: 18,
                    color: colors.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Small(
                      '${widget.scopeLabel} · ZIP 包含原图、当前标注和向量。仅保存到本地，分享前请检查隐私和授权。',
                      color: colors.text2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _field('包 ID', _id, '例如 happy-pack'),
            const Small(
              '小写字母开头，只使用小写字母、数字和短横线，最长 48 个字符。',
            ),
            const SizedBox(height: 12),
            _field('名称', _name, '表情包显示名称'),
            _field('作者', _author, '作者署名'),
            _field('版本', _version, '1.0.0'),
            _field('分类', _category, '例如 开心、日常'),
            _field('授权说明', _license, '例如：自制，分享注明作者，禁止商用'),
            _field(
              '描述',
              _description,
              '可选，最多 500 个字符',
              maxLines: 3,
              minLines: 2,
            ),
            if (_message != null) Small(_message!, color: colors.bad),
          ],
        ),
      ),
    );
  }
}

class _StickerPackPreviewDialog extends StatelessWidget {
  const _StickerPackPreviewDialog({
    required this.title,
    required this.manifest,
    required this.images,
    required this.rebuilt,
    required this.sha256,
  });

  final String title;
  final Map<String, dynamic> manifest;
  final List<Map<String, dynamic>> images;
  final int rebuilt;
  final String sha256;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final id = '${manifest['id'] ?? ''}';
    final name = '${manifest['name'] ?? id}';
    final version = '${manifest['version'] ?? ''}';
    final author = '${manifest['author'] ?? ''}';
    final category = '${manifest['category'] ?? ''}';
    final description = '${manifest['description'] ?? ''}'.trim();
    final license = '${manifest['license'] ?? ''}';
    final imageCount =
        (manifest['imageCount'] as num?)?.toInt() ?? images.length;
    final animatedCount = (manifest['animatedCount'] as num?)?.toInt() ?? 0;
    return LauncherDialog(
      width: 860,
      title: H2(title, role: 'dialog'),
      scrollable: true,
      actions: <Widget>[
        LauncherButton(
          '取消',
          onPressed: () => Navigator.of(context).pop(false),
        ),
        LauncherButton(
          '确认安装',
          icon: Icons.download_done_outlined,
          kind: LauncherButtonKind.primary,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.chipBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ValueText(name.isEmpty ? id : name),
                const SizedBox(height: 5),
                Small(
                  <String>[
                    id,
                    if (version.isNotEmpty) 'v$version',
                    if (author.isNotEmpty) author,
                    if (category.isNotEmpty) category,
                    '$imageCount 张',
                    if (animatedCount > 0) '$animatedCount 动态',
                  ].where((value) => value.isNotEmpty).join(' · '),
                ),
                if (description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 7),
                  Small(description, color: colors.text2),
                ],
                const SizedBox(height: 7),
                Small('授权说明：$license', color: colors.text2),
              ],
            ),
          ),
          const SizedBox(height: 11),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.verified_outlined, size: 17, color: colors.ok),
              const SizedBox(width: 7),
              Expanded(
                child: Small(
                  '资源包校验通过，安装时将重建 $rebuilt 条本地语义向量。',
                  color: colors.ok,
                ),
              ),
            ],
          ),
          if (sha256.isNotEmpty) ...<Widget>[
            const SizedBox(height: 5),
            SelectableText(
              'SHA-256 $sha256',
              style: TextStyle(
                color: colors.dim,
                fontSize: LauncherTokens.small,
              ),
            ),
          ],
          if (images.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            const Label('图片预览'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: <Widget>[
                for (final image in images)
                  _StickerPackPreviewImage(image: image),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StickerPackPreviewImage extends StatelessWidget {
  const _StickerPackPreviewImage({required this.image});

  final Map<String, dynamic> image;

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    final raw = '${image['data'] ?? ''}';
    Uint8List? bytes;
    if (raw.isNotEmpty) {
      try {
        final decoded = base64Decode(raw);
        if (decoded.isNotEmpty) bytes = decoded;
      } catch (_) {
        bytes = null;
      }
    }
    final summary = '${image['summary'] ?? ''}'.trim();
    final meaning = '${image['meaning'] ?? ''}'.trim();
    return Container(
      width: 232,
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: colors.chipBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 132,
            child: bytes == null
                ? Icon(
                    Icons.broken_image_outlined,
                    size: 32,
                    color: colors.dim,
                  )
                : Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.broken_image_outlined,
                      size: 32,
                      color: colors.dim,
                    ),
                  ),
          ),
          const SizedBox(height: 7),
          Small(
            summary.isEmpty ? '未填写简述' : summary,
            maxLines: 2,
            color: colors.text2,
          ),
          if (meaning.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Small(meaning, maxLines: 3, color: colors.muted),
          ],
        ],
      ),
    );
  }
}
