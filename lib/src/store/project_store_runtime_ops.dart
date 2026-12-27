part of 'project_store.dart';

// 迁移结果分类:UI 层据此提示用户
enum ConvertFormatOutcome {
  converted,
  alreadyNew,
  aborted,
  noFilePath,
  failed,
}

extension ProjectStoreRuntimeOps on ProjectStore {
  bool updateCanvasSize({required double width, required double height}) {
    if (!width.isFinite || !height.isFinite) {
      return false;
    }
    final nextWidth = width.clamp(16.0, 16384.0);
    final nextHeight = height.clamp(16.0, 16384.0);
    final current = _project.canvas;
    if ((current.width - nextWidth).abs() < 0.0001 &&
        (current.height - nextHeight).abs() < 0.0001) {
      return false;
    }
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      canvas: CanvasModel(width: nextWidth, height: nextHeight),
    );
    _onProjectChanged();
    return true;
  }

  void setOutputScaleMode(String mode) {
    final next = mode == 'stretch' ? 'stretch' : 'contain';
    if (_outputScaleMode == next) {
      return;
    }
    _outputScaleMode = next;
    _onProjectChanged();
  }

  void toggleOutputScaleMode() {
    setOutputScaleMode(_outputScaleMode == 'contain' ? 'stretch' : 'contain');
  }

  void setLayerTreePanelCollapsed(bool collapsed) {
    final nextLayerTreeCollapsed = collapsed;
    final nextNotesCollapsed = collapsed ? _notesPanelCollapsed : true;
    if (_layerTreePanelCollapsed == nextLayerTreeCollapsed &&
        _notesPanelCollapsed == nextNotesCollapsed) {
      return;
    }
    _layerTreePanelCollapsed = nextLayerTreeCollapsed;
    _notesPanelCollapsed = nextNotesCollapsed;
    _markLatestProjectJsonDirty();
    _notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: true,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
    );
  }

  void toggleLayerTreePanelCollapsed() {
    setLayerTreePanelCollapsed(!_layerTreePanelCollapsed);
  }

  void setNotesPanelCollapsed(bool collapsed) {
    final nextNotesCollapsed = collapsed;
    final nextLayerTreeCollapsed = collapsed ? _layerTreePanelCollapsed : true;
    if (_notesPanelCollapsed == nextNotesCollapsed &&
        _layerTreePanelCollapsed == nextLayerTreeCollapsed) {
      return;
    }
    _notesPanelCollapsed = nextNotesCollapsed;
    _layerTreePanelCollapsed = nextLayerTreeCollapsed;
    _markLatestProjectJsonDirty();
    _notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: true,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
    );
  }

  void toggleNotesPanelCollapsed() {
    setNotesPanelCollapsed(!_notesPanelCollapsed);
  }

  void updateNotesText(String value) {
    if (_notesText == value) {
      return;
    }
    _notesText = value;
    _markLatestProjectJsonDirty();
    _notesNotifier.emit();
  }

  void setDicePanelCollapsed(bool collapsed) {
    _runtime.setDicePanelCollapsed(collapsed);
  }

  void toggleDicePanelCollapsed() {
    _runtime.toggleDicePanelCollapsed();
  }

  bool get darkDiceEnabled => _runtime.darkDiceEnabled;

  void setDarkDiceEnabled(bool enabled) {
    _runtime.setDarkDiceEnabled(enabled);
  }

  String get qqGroupId => _runtime.qqGroupId;
  CocPanelService get cocPanel => _runtime.cocPanel;
  MousePanelService get mousePanel => _runtime.mousePanel;
  bool get qqShowEnabled => _runtime.qqShowEnabled;
  QQGroupBridgeStatus get qqBridgeStatus => _runtime.qqBridgeStatus;
  List<QQMessageItem> get qqMessages => _runtime.qqMessages;

  void setQqGroupId(String groupId) {
    _runtime.setQqGroupId(groupId);
  }

  void setQqShowEnabled(bool enabled) {
    _runtime.setQqShowEnabled(enabled);
  }

  void clearQqMessages() {
    _runtime.clearQqMessages();
  }

  /// Global flowing-text output interface.
  /// Keep this API stable so future features can push text without coupling to UI.
  void pushFlowMessage(String text, {Color color = Colors.white}) {
    _runtime.pushFlowMessage(text, color: color);
  }

  void clearFlowMessages() {
    _runtime.clearFlowMessages();
  }

  void setFlowViewport({required double width, required double height}) {
    _runtime.setFlowViewport(width: width, height: height);
  }

  String rollDice(String expression) {
    return _runtime.rollDice(expression);
  }

  /// 注册本地骰子结果回调（房间 roll feed 同步）
  void setLocalDiceReporter(void Function(String text)? reporter) {
    _runtime.localDiceReporter = reporter;
  }

  String rollPresetDice(int sides) {
    return _runtime.rollPresetDice(sides);
  }

  String rollFateDice({
    int count = 4,
    int bonus = 0,
    FateDiceModifierMode modifierMode = FateDiceModifierMode.none,
    int? difficulty,
  }) {
    return _runtime.rollFateDice(
      count: count,
      bonus: bonus,
      modifierMode: modifierMode,
      difficulty: difficulty,
    );
  }

  int get diceChallengeValue => _runtime.diceChallengeValue;

  void setDiceChallengeValue(int value) {
    _runtime.setDiceChallengeValue(value);
  }

  String rollCheckDice({int d4Count = 0, int? challenge}) {
    return _runtime.rollCheckDice(d4Count: d4Count, challenge: challenge);
  }

  void setTrack(String? trackId) {
    _runtime.setTrack(trackId);
  }

  bool isNodeAssetMissing(String nodeId) {
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || node.type != NodeType.image) {
      return false;
    }
    return !_assetPathExists(node.asset);
  }

  bool isAssetPathMissing(String? assetPath) {
    if (assetPath == null || assetPath.isEmpty) {
      return false;
    }
    return !_assetPathExists(assetPath);
  }

  String? getNodeAssetPath(String nodeId) {
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || node.type != NodeType.image) {
      return null;
    }
    return _resolveAssetAbsolutePath(node.asset);
  }

  async_lib.Future<bool> relinkNodeAsset(String nodeId) async {
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || node.type != NodeType.image) {
      return false;
    }
    return runWithGlobalLoading(() async {
      final file = await openFile(
        confirmButtonText: '重新选择图片',
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '图片',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
          ),
        ],
      );
      if (file == null) {
        return false;
      }
      final String nextPath;
      if (_project.formatVersion == 2) {
        final original = await File(file.path).readAsBytes();
        final compressed = await compressImageForStorageAsync(
          original,
          p.extension(file.path),
        );
        nextPath = _newAssetKey(
          isAudio: false,
          bytes: compressed.bytes,
          originalExt: compressed.extension,
        );
        _syncAssetBytes(nextPath, compressed.bytes);
      } else {
        nextPath = await _fileService.importImageFile(file.path);
      }
      _pushLayerHistorySnapshot();
      _project = _project.copyWith(
        root: _mutateNode(
          _project.root,
          nodeId,
          (current) => current.copyWith(asset: nextPath),
        ),
      );
      _assetSizeCache.clear();
      _notifyNodeDataListeners([nodeId]);
      _onProjectChanged(
        notifyController: true,
        notifyStage: true,
        notifyLayerTree: false,
        notifyAudio: false,
        notifyDice: false,
        notifyTransform: false,
        invalidateAssetExists: true,
      );
      return true;
    });
  }

  bool isTrackAssetMissing(String trackId) {
    return _runtime.isTrackAssetMissing(trackId);
  }

  String? getTrackAssetPath(String trackId) {
    return _runtime.getTrackAssetPath(trackId);
  }

  async_lib.Future<bool> relinkTrackAsset(String trackId) async {
    return _runtime.relinkTrackAsset(trackId);
  }

  bool moveTrackUp(String trackId) {
    return _runtime.moveTrack(trackId, -1);
  }

  bool moveTrackDown(String trackId) {
    return _runtime.moveTrack(trackId, 1);
  }

  bool reorderTrack(int fromIndex, int toIndex) {
    return _runtime.reorderTrack(fromIndex, toIndex);
  }

  async_lib.Future<bool> deleteTrack(String trackId) async {
    return _runtime.deleteTrack(trackId);
  }

  bool updateTrackTags(String trackId, List<String> tags) {
    return _runtime.updateTrackTags(trackId, tags);
  }

  /// 后台补齐曲目 BPM（旧项目自动转换）。
  void ensureTrackBpms({required Iterable<String> trackIds}) {
    _runtime.ensureTrackBpms(trackIds: trackIds);
  }

  void toggleLoop() {
    _runtime.toggleLoop();
  }

  void toggleRest() {
    _runtime.toggleRest();
  }

  void setVolume(double value) {
    _runtime.setVolume(value);
  }

  Future<Duration> getAudioPosition() => _runtime.audioPosition();

  void playPause() {
    _runtime.playPause();
  }

  void stop() {
    _runtime.stop();
  }

  void _bindAudioPlayer() {
    _runtime.bindAudioPlayer();
  }

  async_lib.Future<void> _applyAudioStateToPlayer() async {
    await _runtime.applyAudioStateToPlayer();
  }

  async_lib.Future<void> _stopAudioSession() async {
    await _runtime.stopAudioSession();
  }

  void _resetRuntimeUiState() {
    _runtime.resetUiState();
  }

  void clearAudioError() {
    _runtime.clearAudioError();
  }

  void _setAudioError(String? value) {
    _runtime.setAudioError(value);
  }

  void _onProjectChanged({
    bool notifyController = true,
    bool notifyStage = true,
    bool notifyLayerTree = true,
    bool notifyAudio = true,
    bool notifyDice = true,
    bool notifyTransform = true,
    bool invalidateRenderList = true,
    bool invalidateAssetExists = false,
    bool pruneAssets = true,
  }) {
    _invalidateDerivedCaches(
      renderList: invalidateRenderList,
      assetExists: invalidateAssetExists,
    );
    _markLatestProjectJsonDirty();
    _notifyStoreListeners(
      notifyController: notifyController,
      notifyStage: notifyStage,
      notifyLayerTree: notifyLayerTree,
      notifyAudio: notifyAudio,
      notifyDice: notifyDice,
      notifyTransform: notifyTransform,
    );
    if (pruneAssets) {
      _pruneUnusedAssets();
    }
  }

  async_lib.Future<void> _saveNow() async {
    _cancelAutoSave();
    final filePath = _projectFilePath;
    if (filePath == null || filePath.isEmpty) {
      return;
    }
    if (_projectLoadFailed) {
      throw StateError('项目加载失败，已阻止覆盖原文件: $filePath');
    }
    final saveSw = Stopwatch()..start();
    final assetTotalBytes =
        _assetBytes.values.fold<int>(0, (sum, bytes) => sum + bytes.length);
    await _fileService.saveProject(
      filePath,
      _projectWithRuntimeUiState(),
      assetBytes: _assetBytes.isEmpty ? null : _assetBytes,
    );
    debugPrint(
      '[保存耗时] _saveNow 总计: ${saveSw.elapsedMilliseconds}ms '
      '(模型序列化快照+文件服务, 资源总大小: ${assetTotalBytes ~/ 1024}KB)',
    );
  }

  async_lib.Future<ConvertFormatOutcome> convertToNewFormat({
    required async_lib.Future<bool> Function(List<String> missing)
        confirmMissing,
  }) async {
    final path = _projectFilePath;
    if (path == null || path.isEmpty) {
      return ConvertFormatOutcome.noFilePath;
    }
    if (_project.formatVersion == 2) {
      return ConvertFormatOutcome.alreadyNew;
    }

    // 迁移全程加全局 loading,避免期间用户操作被迁移快照覆盖
    return runWithGlobalLoading(() async {
      final backupPath = '$path.bak';
      try {
        debugPrint('convertToNewFormat 开始迁移: $path');
        final result = await ProjectMigrator.migrate(
          model: _project,
          projectFilePath: path,
          onMissingChoice: (missing) async {
            final proceed = await confirmMissing(missing);
            return proceed ? MissingAssetChoice.skip : MissingAssetChoice.abort;
          },
        );

        // 备份原文件
        await File(path).copy(backupPath);

        // ZIP 打包与写盘都在 isolate 中完成,避免阻塞 UI 且不产生整包内存副本
        await ProjectArchiveService.writeToFileInIsolate(
          filePath: path,
          model: result.model,
          assetMap: result.assetMap,
        );

        // 重新加载以刷新 store 状态
        final newBytes = result.assetMap;
        final cacheDir = await AssetCacheService.extract(
          projectFilePath: path,
          assetMap: newBytes,
          model: result.model,
        );
        final newResolver = EmbeddedAssetResolver(cacheDir);
        _project = result.model;
        _injectResolver(newResolver, Map<String, List<int>>.from(newBytes));
        _assetSizeCache.clear();
        _markLatestProjectJsonDirty();
        _invalidateDerivedCaches(assetExists: true, renderList: true);
        _notifyStoreListeners();
        debugPrint(
          'convertToNewFormat 完成: 内嵌 ${newBytes.length} 个资源, 备份于 $backupPath',
        );
        return ConvertFormatOutcome.converted;
      } on MigrationAbortedException {
        debugPrint('convertToNewFormat 被用户取消');
        return ConvertFormatOutcome.aborted;
      } catch (e, st) {
        // 转换失败:打印原因,并从备份恢复原文件,避免磁盘/内存脱节
        debugPrint('convertToNewFormat 失败: $e\n$st');
        try {
          if (File(backupPath).existsSync()) {
            await File(backupPath).copy(path);
            debugPrint('convertToNewFormat 已从备份恢复原文件');
          }
        } catch (e2, st2) {
          // 恢复失败则忽略,保留 .bak 供手动恢复
          debugPrint('convertToNewFormat 恢复备份失败: $e2\n$st2');
        }
        return ConvertFormatOutcome.failed;
      }
    });
  }
}
