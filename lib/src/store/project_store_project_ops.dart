part of 'project_store.dart';

extension ProjectStoreProjectOps on ProjectStore {
  static const List<String> _imageExtensions = [
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.bmp',
  ];
  static const List<String> _audioExtensions = ['.mp3'];

  bool isGroupCollapsed(String nodeId) => _collapsedGroupIds.contains(nodeId);

  bool _isSupportedImageExtension(String ext) {
    return _imageExtensions.contains(ext.toLowerCase());
  }

  bool _isSupportedAudioExtension(String ext) {
    return _audioExtensions.contains(ext.toLowerCase());
  }

  String _newAssetKey({
    required bool isAudio,
    required List<int> bytes,
    required String originalExt,
  }) {
    final prefix = isAudio ? 'audio' : 'img';
    final hash = sha256.convert(bytes).toString().substring(0, 8);
    final ext = originalExt.startsWith('.') ? originalExt : '.$originalExt';
    return 'assets/${prefix}_$hash$ext';
  }

  void _syncAssetBytes(String newKey, List<int> bytes) {
    if (_project.formatVersion != 2) {
      return;
    }
    // 同 key(内容哈希相同)直接覆盖,天然去重
    final next = Map<String, List<int>>.from(_assetBytes);
    next[newKey] = bytes;
    _assetBytes = next;
  }

  Future<List<NodeModel>> _buildImageNodesFromPaths(
    List<String> paths, {
    required _NodeWorldTransform parentWorld,
  }) async {
    final nodes = <NodeModel>[];
    final reservedNumbers = <int>{};
    for (final path in paths) {
      final id = _nextId('img', additionalReserved: reservedNumbers);
      final num = int.tryParse(id.substring(4)) ?? 1;
      reservedNumbers.add(num);

      String relPath;
      Size size;
      if (_project.formatVersion == 2) {
        final original = await File(path).readAsBytes();
        final compressed = await compressImageForStorageAsync(
          original,
          p.extension(path),
        );
        relPath = _newAssetKey(
          isAudio: false,
          bytes: compressed.bytes,
          originalExt: compressed.extension,
        );
        _syncAssetBytes(relPath, compressed.bytes);
        // 新内嵌资源尚未写入缓存目录，直接按压缩后的字节解码尺寸
        final dimensions = await compute<Uint8List, List<int>?>(
          _decodeImageDimensions,
          compressed.bytes,
        );
        size = dimensions != null && dimensions.length == 2
            ? Size(dimensions[0].toDouble(), dimensions[1].toDouble())
            : const Size(220, 140);
      } else {
        relPath = await _fileService.importImageFile(path);
        final absPath = _resolveAssetAbsolutePath(relPath);
        size = await _resolveAssetSizeAsync(absPath);
      }
      final name = p.basenameWithoutExtension(path);
      nodes.add(
        NodeModel(
          id: id,
          type: NodeType.image,
          name: name,
          visible: true,
          locked: false,
          opacity: 1,
          transform: _buildCenteredLocalTransform(
            size: size,
            parentWorld: parentWorld,
            canvas: _project.canvas,
          ),
          asset: relPath,
        ),
      );
    }
    return nodes;
  }

  Future<List<AudioTrackModel>> _buildTracksFromPaths(
      List<String> paths) async {
    final tracks = <AudioTrackModel>[];
    final reservedNumbers = <int>{};
    for (final path in paths) {
      final id = _nextId('track', additionalReserved: reservedNumbers);
      final num = int.tryParse(id.substring(6)) ?? 1;
      reservedNumbers.add(num);

      String relPath;
      if (_project.formatVersion == 2) {
        final original = await File(path).readAsBytes();
        final compressed = await compressAudioFileForStorage(path, original);
        relPath = _newAssetKey(
          isAudio: true,
          bytes: compressed.bytes,
          originalExt: compressed.extension,
        );
        _syncAssetBytes(relPath, compressed.bytes);
      } else {
        relPath = await _fileService.importAudioFile(path);
      }

      tracks.add(
        AudioTrackModel(
          id: id,
          name: p.basenameWithoutExtension(path),
          asset: relPath,
        ),
      );
    }
    return tracks;
  }

  void _appendImageNodes({
    required String parentId,
    required List<NodeModel> nodes,
  }) {
    if (nodes.isEmpty) {
      return;
    }
    _pushLayerHistorySnapshot();
    _assetSizeCache.clear();
    _project = _project.copyWith(
      root: _mutateChildrenOfParent(
        _project.root,
        parentId,
        (children) => [...children, ...nodes],
      ),
    );
    final last = nodes.last;
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    _selection = last.id;
    _selectedIds
      ..clear()
      ..add(last.id);
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
  }

  void _appendAudioTracks(List<AudioTrackModel> tracks) {
    if (tracks.isEmpty) {
      return;
    }
    final currentTrack = tracks.last;
    _project = _project.copyWith(
      tracks: [..._project.tracks, ...tracks],
      audioState: _project.audioState.copyWith(
        currentTrackId: currentTrack.id,
        isPlaying: false,
      ),
    );
    _setAudioError(null);
  }

  void _restoreStoredUiState() {
    final uiState = _project.uiState;
    _collapsedGroupIds
      ..clear()
      ..addAll(uiState.collapsedGroupIds);
    _outputScaleMode =
        uiState.outputScaleMode == 'contain' ? 'contain' : 'stretch';
    _layerTreePanelCollapsed = uiState.layerTreePanelCollapsed;
    _notesPanelCollapsed = uiState.notesPanelCollapsed;
    if (!_layerTreePanelCollapsed && !_notesPanelCollapsed) {
      _notesPanelCollapsed = true;
    }
    _notesText = uiState.notesText;
  }

  void toggleGroupCollapse(String nodeId) {
    if (_collapsedGroupIds.contains(nodeId)) {
      _collapsedGroupIds.remove(nodeId);
    } else {
      _collapsedGroupIds.add(nodeId);
    }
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

  async_lib.Future<void> _bootstrap() async {
    final projectFilePath = _projectFilePath;
    if (projectFilePath == null) {
      return;
    }
    ProjectLoadResult? loaded;
    String? loadError;
    try {
      loaded = await _fileService.loadProject(projectFilePath);
    } on ProjectLoadException catch (e) {
      loadError = e.message;
    } catch (e, st) {
      debugPrint('加载项目失败($projectFilePath): $e\n$st');
      loadError = '$e';
    }
    _clearLayerHistory();
    _resetRuntimeUiState();
    if (loaded != null) {
      _clearProjectLoadError();
      _project = loaded.model;
      _injectResolver(loaded.resolver, loaded.assetMap);
      _invalidateDerivedCaches(assetExists: true);
      _refreshIdSeedFromProject();
      _restoreStoredUiState();
      _markLatestProjectJsonDirty();
      _cancelAutoSave();
      await _applyAudioStateToPlayer();
      _notifyStoreListeners();
      // 打开项目后后台按顺序分析全部尚未分析的曲目，供循环节拍与页面同步使用
      final trackIds = _project.tracks.map((track) => track.id).toList();
      if (trackIds.isNotEmpty) {
        ensureTrackBpms(trackIds: trackIds);
      }
      return;
    }
    // 加载失败时沿用目录 fallback,保证后续导入资源可解析
    _injectResolver(
      LegacyAssetResolver(p.dirname(projectFilePath)),
      const <String, List<int>>{},
    );
    _refreshIdSeedFromProject();
    await _applyAudioStateToPlayer();
    if (loadError != null) {
      // 文件存在但无法读取:不触发自动保存,避免空项目覆盖原文件
      _recordProjectLoadError(
        '项目文件读取失败：$projectFilePath\n$loadError\n\n'
        '已暂停自动保存，原项目文件未被覆盖。请确认文件完整，或使用兼容新旧格式的客户端重新打开。',
        blockSave: true,
      );
      _invalidateDerivedCaches(assetExists: true);
      _notifyStoreListeners();
      return;
    }
    _clearProjectLoadError();
    _onProjectChanged();
  }

  async_lib.Future<void> createOrOpenProjectInDirectory(
    String projectFilePath,
  ) async {
    ProjectLoadResult? loaded;
    String? loadError;
    try {
      loaded = await _fileService.loadProject(projectFilePath);
    } on ProjectLoadException catch (e) {
      loadError = e.message;
    } catch (e, st) {
      debugPrint('打开项目失败($projectFilePath): $e\n$st');
      loadError = '$e';
    }
    if (loadError != null) {
      // 读取失败时保留当前项目与路径，避免把空项目自动保存覆盖到原文件
      _recordProjectLoadError(
        '无法打开项目文件：$projectFilePath\n$loadError\n\n当前项目保持不变。',
        blockSave: false,
      );
      _notifyStoreListeners();
      return;
    }

    await _stopAudioSession();
    _setProjectFilePath(projectFilePath);
    _clearLayerHistory();

    final fallback = ProjectLoadResult(
      model: ProjectModel.initial(),
      resolver: LegacyAssetResolver(p.dirname(projectFilePath)),
      assetMap: const <String, List<int>>{},
    );
    final result = loaded ?? fallback;

    _clearProjectLoadError();
    _injectResolver(result.resolver, result.assetMap);
    _project = result.model;

    _invalidateDerivedCaches(assetExists: true);
    _refreshIdSeedFromProject();
    _assetSizeCache.clear();
    _restoreStoredUiState();
    _selection = null;
    _selectedIds.clear();
    _resetRuntimeUiState();
    _markLatestProjectJsonDirty();
    _cancelAutoSave();
    await _applyAudioStateToPlayer();
    _notifyStoreListeners();
    final trackIds = _project.tracks.map((track) => track.id).toList();
    if (trackIds.isNotEmpty) {
      ensureTrackBpms(trackIds: trackIds);
    }
  }

  async_lib.Future<void> createNewProject({
    required String name,
    String? filePath,
  }) async {
    final targetFile = filePath ??
        _projectFilePath ??
        p.join(
          Directory.current.path,
          ProjectFileService.defaultProjectFileName,
        );
    _setProjectFilePath(targetFile);
    _clearProjectLoadError();
    await _stopAudioSession();
    _clearLayerHistory();

    _project = ProjectModel.initial().copyWith(
      name: name.trim().isEmpty ? '主持中枢项目' : name.trim(),
      uiState: const UiStateModel.initial(),
    );
    _invalidateDerivedCaches(assetExists: true);
    _refreshIdSeedFromProject();
    _selection = null;
    _selectedIds.clear();
    _restoreStoredUiState();
    _resetRuntimeUiState();
    _assetSizeCache.clear();
    _markLatestProjectJsonDirty();
    await _applyAudioStateToPlayer();
    _notifyStoreListeners();
  }

  async_lib.Future<void> chooseDirectoryAndCreateNewProject({
    required String name,
  }) async {
    final location = await getSaveLocation(
      suggestedName: _buildSuggestedProjectFileName(name),
      confirmButtonText: '保存项目',
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '主持中枢项目文件',
          extensions: [ProjectFileService.projectFileExtension],
        ),
      ],
    );
    final path = location?.path;
    if (path == null || path.isEmpty) {
      return;
    }
    await createNewProject(name: name, filePath: path);
  }

  async_lib.Future<void> chooseAndOpenProjectDirectory() async {
    final file = await openFile(
      confirmButtonText: '打开项目',
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '主持中枢项目文件',
          extensions: [ProjectFileService.projectFileExtension, 'json'],
        ),
      ],
    );
    final path = file?.path;
    if (path == null || path.isEmpty) {
      return;
    }
    await createOrOpenProjectInDirectory(path);
  }

  async_lib.Future<bool> saveProject() async {
    try {
      await _saveNow();
      return true;
    } catch (e, st) {
      debugPrint('saveProject failed: $e\n$st');
      return false;
    }
  }

  async_lib.Future<bool> saveProjectAs() async {
    final location = await getSaveLocation(
      suggestedName: _buildSuggestedProjectFileName(_project.name),
      confirmButtonText: '保存项目',
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '主持中枢项目文件',
          extensions: [ProjectFileService.projectFileExtension],
        ),
      ],
    );
    final path = location?.path;
    if (path == null || path.isEmpty) {
      return false;
    }

    final normalized = p.normalize(path);
    final changedPath = _projectFilePath == null ||
        normalized.toLowerCase() != _projectFilePath!.toLowerCase();
    try {
      _setProjectFilePath(normalized);
      if (changedPath) {
        _clearProjectLoadError();
      }
      await _saveNow();
      _notifyStoreListeners();
      return true;
    } catch (e, st) {
      debugPrint('saveProjectAs failed: $e\n$st');
      return false;
    }
  }

  /// 保存到指定路径，不弹文件选择器，供外部控制面使用。
  async_lib.Future<void> saveToPath(String projectFilePath) async {
    final normalized = p.normalize(projectFilePath);
    final changedPath = _projectFilePath == null ||
        normalized.toLowerCase() != _projectFilePath!.toLowerCase();
    _setProjectFilePath(normalized);
    if (changedPath) {
      _clearProjectLoadError();
    }
    await _saveNow();
  }

  async_lib.Future<void> clearProject() async {
    final currentName = _project.name;
    await _stopAudioSession();
    _clearLayerHistory();
    _project = ProjectModel.initial().copyWith(
      name: currentName,
      uiState: const UiStateModel.initial(),
    );
    _invalidateDerivedCaches(assetExists: true);
    _refreshIdSeedFromProject();
    _selection = null;
    _selectedIds.clear();
    _restoreStoredUiState();
    _resetRuntimeUiState();
    _assetSizeCache.clear();
    _clearProjectLoadError();
    _markLatestProjectJsonDirty();
    await _applyAudioStateToPlayer();
    _notifyStoreListeners();
    await _saveNow();
  }

  async_lib.Future<void> importImageAsLayer() async {
    await runWithGlobalLoading(() async {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '图片',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
          ),
        ],
      );
      if (files.isEmpty) {
        return;
      }
      final parentId = _resolveInsertParentId();
      final parentWorld = _resolveWorldTransform(parentId);
      final nodes = await _buildImageNodesFromPaths(
        files.map((file) => file.path).toList(growable: false),
        parentWorld: parentWorld,
      );
      _appendImageNodes(parentId: parentId, nodes: nodes);
      _onProjectChanged();
    });
  }

  async_lib.Future<void> importDroppedImageFiles(List<String> paths) async {
    await runWithGlobalLoading(() async {
      final validPaths = paths.where((path) {
        return _isSupportedImageExtension(p.extension(path));
      }).toList(growable: false);
      if (validPaths.isEmpty) {
        return;
      }
      final parentId = _resolveInsertParentId();
      final parentWorld = _resolveWorldTransform(parentId);
      final nodes = await _buildImageNodesFromPaths(
        validPaths,
        parentWorld: parentWorld,
      );
      _appendImageNodes(parentId: parentId, nodes: nodes);
      _onProjectChanged();
    });
  }

  async_lib.Future<void> importDroppedFiles(List<String> paths) async {
    await runWithGlobalLoading(() async {
      final imagePaths = <String>[];
      final audioPaths = <String>[];
      for (final path in paths) {
        final ext = p.extension(path);
        if (_isSupportedImageExtension(ext)) {
          imagePaths.add(path);
          continue;
        }
        if (_isSupportedAudioExtension(ext)) {
          audioPaths.add(path);
        }
      }
      var changed = false;
      if (imagePaths.isNotEmpty) {
        final parentId = _resolveInsertParentId();
        final parentWorld = _resolveWorldTransform(parentId);
        final nodes = await _buildImageNodesFromPaths(
          imagePaths,
          parentWorld: parentWorld,
        );
        _appendImageNodes(parentId: parentId, nodes: nodes);
        changed = changed || nodes.isNotEmpty;
      }
      if (audioPaths.isNotEmpty) {
        final tracks = await _buildTracksFromPaths(audioPaths);
        _appendAudioTracks(tracks);
        if (tracks.isNotEmpty) {
          ensureTrackBpms(trackIds: tracks.map((track) => track.id));
        }
        changed = changed || tracks.isNotEmpty;
      }
      if (changed) {
        _onProjectChanged();
      }
    });
  }

  async_lib.Future<void> importMp3Track() async {
    await runWithGlobalLoading(() async {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(label: '音频', extensions: ['mp3']),
        ],
      );
      if (files.isEmpty) {
        return;
      }
      final tracks = await _buildTracksFromPaths(
        files.map((file) => file.path).toList(growable: false),
      );
      _appendAudioTracks(tracks);
      ensureTrackBpms(trackIds: tracks.map((track) => track.id));
      _onProjectChanged();
    });
  }

  List<RenderItem> buildRenderList() {
    final cached = _renderListCache;
    if (cached != null) {
      return cached;
    }
    final result = <RenderItem>[];
    _dfsCollect(
      node: _project.root,
      parentVisible: true,
      parentLocked: false,
      parentPreserveAspect: false,
      parentIsBackground: false,
      parentWorldPos: Offset.zero,
      parentWorldScale: 1,
      parentWorldRotation: 0,
      parentOpacity: 1,
      depth: 0,
      output: result,
    );
    final next = List<RenderItem>.unmodifiable(result);
    _renderListCache = next;
    return next;
  }

  List<RenderItem> buildRenderListForNode(String nodeId) {
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || !node.isGroup) {
      return const [];
    }
    final result = <RenderItem>[];
    _dfsCollect(
      node: node,
      parentVisible: true,
      parentLocked: false,
      parentPreserveAspect: false,
      parentIsBackground: nodeId == 'group_background',
      parentWorldPos: Offset.zero,
      parentWorldScale: 1,
      parentWorldRotation: 0,
      parentOpacity: 1,
      depth: 0,
      output: result,
    );
    return List<RenderItem>.unmodifiable(result);
  }

  void selectNode(String id) {
    if (_selection == id &&
        _selectedIds.length == 1 &&
        _selectedIds.contains(id)) {
      clearSelection();
      return;
    }
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    _selection = id;
    _selectedIds
      ..clear()
      ..add(id);
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
  }

  void clearSelection() {
    if (_selection == null && _selectedIds.isEmpty) {
      return;
    }
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    _selection = null;
    _selectedIds.clear();
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
  }

  void selectNodeRange(Iterable<String> ids, {String? primaryId}) {
    final nextSelected = ids
        .where((id) =>
            id.isNotEmpty &&
            id != 'root' &&
            _findNodeById(_project.root, id) != null)
        .toSet();
    if (nextSelected.isEmpty) {
      clearSelection();
      return;
    }
    final nextPrimary = (primaryId != null && nextSelected.contains(primaryId))
        ? primaryId
        : nextSelected.last;
    if (_selection == nextPrimary &&
        _selectedIds.length == nextSelected.length &&
        _selectedIds.containsAll(nextSelected)) {
      return;
    }
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    _selection = nextPrimary;
    _selectedIds
      ..clear()
      ..addAll(nextSelected);
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
  }

  void toggleMultiSelect(String id) {
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    if (_selectedIds.contains(id)) {
      _selectedIds.remove(id);
      if (_selection == id) {
        _selection = _selectedIds.isEmpty ? null : _selectedIds.first;
      }
    } else {
      _selectedIds.add(id);
      _selection = id;
    }
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
  }

  bool _isBackgroundImageNodeId(String id) {
    final backgroundGroup = _findNodeById(_project.root, 'group_background');
    if (backgroundGroup == null || !backgroundGroup.isGroup) {
      return false;
    }
    // 背景组下的子分组内部的图片同样属于背景图层
    final target = _findNodeById(backgroundGroup, id);
    return target != null && target.type == NodeType.image;
  }

  /// 背景图层互斥显示：仅显示 [visibleId]，其余背景图片全部隐藏，
  /// 并确保目标图层所在的分组链可见，避免图片被隐藏的分组遮挡。
  NodeModel _applyBackgroundExclusiveVisibility(
    NodeModel node,
    String visibleId,
    Set<String> notifyIds,
  ) {
    if (!node.isGroup) {
      if (node.type == NodeType.image) {
        final nextVisible = node.id == visibleId;
        if (node.visible != nextVisible) {
          notifyIds.add(node.id);
          return node.copyWith(visible: nextVisible);
        }
      }
      return node;
    }
    var childrenChanged = false;
    final updatedChildren = node.children.map((child) {
      final updated = _applyBackgroundExclusiveVisibility(
        child,
        visibleId,
        notifyIds,
      );
      if (!identical(updated, child)) {
        childrenChanged = true;
      }
      return updated;
    }).toList(growable: false);
    final revealGroup = !node.visible &&
        _findNodeById(node, visibleId) != null;
    if (!childrenChanged && !revealGroup) {
      return node;
    }
    if (revealGroup) {
      notifyIds.add(node.id);
    }
    return node.copyWith(
      children: childrenChanged ? updatedChildren : node.children,
      visible: revealGroup ? true : null,
    );
  }

  void toggleNodeVisible(String id) {
    final target = _findNodeById(_project.root, id);
    if (target == null) {
      return;
    }
    _pushLayerHistorySnapshot();
    final nodeIdsToNotify = <String>{id};
    if (_isBackgroundImageNodeId(id) && !target.visible) {
      _project = _project.copyWith(
        root: _mutateNode(
          _project.root,
          'group_background',
          (node) => _applyBackgroundExclusiveVisibility(
            node,
            id,
            nodeIdsToNotify,
          ),
        ),
      );
    } else {
      _project = _project.copyWith(
        root: _mutateNode(
          _project.root,
          id,
          (node) => node.copyWith(visible: !node.visible),
        ),
      );
    }
    _notifyNodeDataListeners(nodeIdsToNotify);
    _onProjectChanged(
      notifyController: true,
      notifyStage: true,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
      invalidateRenderList: true,
    );
  }

  void toggleNodeLocked(String id) {
    if (_findNodeById(_project.root, id) == null) {
      return;
    }
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateNode(
        _project.root,
        id,
        (node) => node.copyWith(locked: !node.locked),
      ),
    );
    _notifyNodeDataListeners([id]);
    _onProjectChanged(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
      invalidateRenderList: false,
    );
  }

  async_lib.Future<void> addImageLayer() => importImageAsLayer();

  void addGroup() {
    final parentId = _resolveInsertParentId();
    final node = NodeModel(
      id: _nextId('group'),
      type: NodeType.group,
      name: '分组',
      visible: true,
      locked: false,
      opacity: 1,
      transform: const TransformModel.identity(),
      children: const [],
    );
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateChildrenOfParent(
        _project.root,
        parentId,
        (children) => [...children, node],
      ),
    );
    selectNode(node.id);
    _onProjectChanged();
  }

  void addTextLayer() {
    final parentId = _resolveInsertParentId();
    final parentWorld = _resolveWorldTransform(parentId);
    const defaultFontSize = 34.0;
    final node = NodeModel(
      id: _nextId('text'),
      type: NodeType.text,
      name: '文字',
      visible: true,
      locked: false,
      opacity: 1,
      text: '新建文字',
      fontSize: defaultFontSize,
      textColorValue: 0xFFFFFFFF,
      transform: _buildCenteredLocalTransform(
        size: _resolveTextNodeSize(
          const NodeModel(
            id: '',
            type: NodeType.text,
            name: '',
            visible: true,
            locked: false,
            opacity: 1,
            transform: TransformModel.identity(),
            text: '新建文字',
            fontSize: 34,
            textColorValue: 0xFFFFFFFF,
          ),
        ),
        parentWorld: parentWorld,
        canvas: _project.canvas,
      ),
    );
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateChildrenOfParent(
        _project.root,
        parentId,
        (children) => [...children, node],
      ),
    );
    selectNode(node.id);
    _onProjectChanged();
    beginTextEditing(node.id);
  }

  bool updateSelectedTextLayer({
    String? text,
    double? fontSize,
    int? textColorValue,
  }) {
    final selectedId = _selection;
    if (selectedId == null) {
      return false;
    }
    final selected = _findNodeById(_project.root, selectedId);
    if (selected == null || selected.type != NodeType.text) {
      return false;
    }
    final nextText = text?.trim();
    final nextFontSize =
        fontSize == null ? selected.fontSize : fontSize.clamp(8.0, 256.0);
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateNode(
        _project.root,
        selectedId,
        (node) => node.copyWith(
          text: (nextText == null || nextText.isEmpty) ? node.text : nextText,
          fontSize: nextFontSize,
          textColorValue: textColorValue ?? node.textColorValue,
        ),
      ),
    );
    _onProjectChanged();
    return true;
  }

  void beginTextEditing(String nodeId) {
    if (nodeId.isEmpty || nodeId == 'root') {
      return;
    }
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || !node.isText) {
      return;
    }
    if (_selection != nodeId) {
      selectNode(nodeId);
    }
    if (_textEditingNodeId == nodeId) {
      return;
    }
    _textEditingNodeId = nodeId;
    _textEditingNotifier.emit();
  }

  void endTextEditing() {
    if (_textEditingNodeId == null) {
      return;
    }
    _textEditingNodeId = null;
    _textEditingNotifier.emit();
  }

  bool commitTextEditing(String nodeId, String text) {
    final node = _findNodeById(_project.root, nodeId);
    if (node == null || !node.isText) {
      endTextEditing();
      return false;
    }
    final nextText = text.trim();
    var changed = false;
    if (nextText.isNotEmpty && nextText != (node.text ?? '')) {
      _pushLayerHistorySnapshot();
      _project = _project.copyWith(
        root: _mutateNode(
          _project.root,
          nodeId,
          (item) => item.copyWith(text: nextText),
        ),
      );
      _onProjectChanged();
      changed = true;
    }
    endTextEditing();
    return changed;
  }

  void deleteSelected() {
    final targets = _selectedIds.where((id) => id != 'root').toSet();
    if (targets.isEmpty && _selection != null && _selection != 'root') {
      targets.add(_selection!);
    }
    if (targets.isEmpty) {
      return;
    }

    _pushLayerHistorySnapshot();
    _project = _project.copyWith(root: _removeNodes(_project.root, targets));
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    _selectedIds.removeWhere(targets.contains);
    if (_selection != null && targets.contains(_selection)) {
      _selection = _selectedIds.isEmpty ? null : _selectedIds.first;
    }
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
    _onProjectChanged();
  }

  bool renameSelection(String newName) {
    final target = _selection;
    if (target == null || newName.trim().isEmpty) {
      return false;
    }
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateNode(
        _project.root,
        target,
        (node) => node.copyWith(name: newName.trim()),
      ),
    );
    _notifyNodeDataListeners([target]);
    _onProjectChanged(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: true,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
      invalidateRenderList: false,
    );
    return true;
  }

  bool moveSelectionUp() => _moveSelection(-1);
}
