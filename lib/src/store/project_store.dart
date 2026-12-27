import 'dart:async';
import 'dart:async' as async_lib;
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:image/image.dart' as img;
import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;

import '../model/project_model.dart';
import '../model/render_item.dart';
import '../service/asset_compression.dart';
import '../service/bridge/excalidraw/excalidraw_output_bridge.dart';
import '../service/bpm_detector.dart';
import '../service/coc/coc_panel_service.dart';
import '../service/diag/event_log.dart';
import '../service/mouse/mouse_panel_service.dart';
import '../service/bridge/mausritter/mausritter_dice_bridge_server.dart';
import '../service/qq_group_bridge.dart';
import 'asset_cache_service.dart';
import 'asset_resolver.dart';
import 'project_archive_service.dart';
import 'project_file_service.dart';
import 'project_migrator.dart';

part 'project_store_project_ops.dart';
part 'project_store_node_ops.dart';
part 'project_store_node_api.dart';
part 'project_store_runtime_ops.dart';
part 'project_store_runtime_delegate.dart';
part 'project_store_tree_ops.dart';
part 'project_store_geometry_ops.dart';

enum DropPlacement { before, after, into }

enum AlignAction {
  left,
  hCenter,
  right,
  top,
  vCenter,
  bottom,
  distributeH,
  distributeV,
}

enum FateDiceModifierMode {
  none,
  advantage,
  disadvantage,
}

class FlowMessageItem {
  final String id;
  final String text;
  final Color color;
  final double x;
  final double y;

  const FlowMessageItem({
    required this.id,
    required this.text,
    required this.color,
    required this.x,
    required this.y,
  });
}

class QQMessageItem {
  final String text;
  final DateTime receivedAt;

  const QQMessageItem({required this.text, required this.receivedAt});
}

class _StoreNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

class ProjectStore extends ChangeNotifier {
  ProjectStore({
    ProjectFileService? fileService,
    String? initialProjectFilePath,
  })  : _fileService = fileService ?? ProjectFileService(),
        _project = ProjectModel.initial() {
    final path = (initialProjectFilePath == null ||
            initialProjectFilePath.trim().isEmpty)
        ? p.join(
            Directory.current.path,
            ProjectFileService.defaultProjectFileName,
          )
        : p.normalize(initialProjectFilePath);
    _setProjectFilePath(path);
    _runtime = _ProjectRuntimeDelegate(this);
    _bindAudioPlayer();
    _bootstrap();
  }

  final ProjectFileService _fileService;
  late final _ProjectRuntimeDelegate _runtime;
  ProjectModel _project;
  String? _selection;
  final Set<String> _selectedIds = <String>{};
  late final Set<String> _selectedIdsView = UnmodifiableSetView(_selectedIds);
  final ChangeNotifier _selectionNotifier = ChangeNotifier();
  final ChangeNotifier _stageNotifier = ChangeNotifier();
  final ChangeNotifier _layerTreeNotifier = ChangeNotifier();
  final _StoreNotifier _notesNotifier = _StoreNotifier();
  final ChangeNotifier _audioNotifier = ChangeNotifier();
  final ChangeNotifier _diceNotifier = ChangeNotifier();
  final ChangeNotifier _transformNotifier = ChangeNotifier();
  final ChangeNotifier _globalLoadingNotifier = ChangeNotifier();
  final Map<String, ChangeNotifier> _nodeSelectionNotifiers =
      <String, ChangeNotifier>{};
  final Map<String, ChangeNotifier> _nodeDataNotifiers =
      <String, ChangeNotifier>{};
  final Set<String> _collapsedGroupIds = <String>{};
  bool _layerTreePanelCollapsed = false;
  bool _notesPanelCollapsed = true;
  String _notesText = '';
  String _latestProjectJson = '';
  bool _latestProjectJsonDirty = true;
  async_lib.Timer? _autoSaveTimer;
  bool _autoSaveRunning = false;
  bool _autoSavePending = false;
  String? _projectFilePath;
  String? _projectDirPath;
  AssetResolver? _assetResolver;
  Map<String, List<int>> _assetBytes = const <String, List<int>>{};
  String? _projectLoadError;
  int _projectLoadErrorSeq = 0;
  bool _projectLoadFailed = false;

  /// 最近一次项目读取失败的详细信息，供 UI 弹窗提示。
  String? get projectLoadError => _projectLoadError;
  int get projectLoadErrorSeq => _projectLoadErrorSeq;

  /// 当前项目文件读取失败且未恢复时阻止自动保存，避免空项目覆盖原文件。
  bool get projectLoadFailed => _projectLoadFailed;

  void _recordProjectLoadError(String message, {required bool blockSave}) {
    _projectLoadError = message;
    _projectLoadErrorSeq += 1;
    if (blockSave) {
      _projectLoadFailed = true;
    }
    debugPrint('项目加载失败: $message');
    EventLog.instance.error(
      message,
      source: 'project_load',
      extra: {'path': _projectFilePath ?? ''},
    );
  }

  void _clearProjectLoadError() {
    _projectLoadError = null;
    _projectLoadFailed = false;
  }

  void _injectResolver(
    AssetResolver? resolver,
    Map<String, List<int>> assetBytes,
  ) {
    _assetResolver = resolver;
    _assetBytes = assetBytes;
  }
  String _outputScaleMode = 'stretch';
  final Map<String, Size> _assetSizeCache = <String, Size>{};
  final Map<String, bool> _assetExistsCache = <String, bool>{};
  // 文字尺寸测量结果缓存:拖拽/缩放时每帧都会重建渲染列表,避免重复排版
  final Map<String, Size> _textSizeCache = <String, Size>{};
  List<RenderItem>? _renderListCache;
  int _globalLoadingCount = 0;
  final List<_LayerHistorySnapshot> _layerUndoStack = <_LayerHistorySnapshot>[];
  bool _dragUndoTransactionActive = false;
  bool _dragUndoSnapshotCaptured = false;
  String? _textEditingNodeId;
  final _StoreNotifier _textEditingNotifier = _StoreNotifier();

  static const double _flowTopPadding = 8;
  static const double _flowLeftPadding = 10;
  static const double _flowRowHeight = 24;
  static const double _flowBottomPadding = 8;
  static const double _flowScrollSpeed = 220;
  static const int _audioFadeSteps = 8;
  static const Duration _audioFadeTotalDuration = Duration(seconds: 3);
  static const int _maxLayerUndoEntries = 100;
  static const Duration _globalLoadingMinVisibleDuration =
      Duration(milliseconds: 180);

  DateTime? _globalLoadingVisibleSince;

  ProjectModel get project => _project;
  String? get projectFilePath => _projectFilePath;
  String? get projectDirPath => _projectDirPath;
  String? get selection => _selection;
  String get latestProjectJson {
    if (_latestProjectJsonDirty) {
      _latestProjectJson = _projectWithRuntimeUiState().toPrettyJson();
      _latestProjectJsonDirty = false;
    }
    return _latestProjectJson;
  }

  String? get audioError => _runtime.audioError;
  Duration get restPlayed => _runtime.restPlayed;
  String get outputScaleMode => _outputScaleMode;
  bool get layerTreePanelCollapsed => _layerTreePanelCollapsed;
  bool get notesPanelCollapsed => _notesPanelCollapsed;
  String get notesText => _notesText;
  bool get dicePanelCollapsed => _runtime.dicePanelCollapsed;
  bool get darkDiceEnabled => _runtime.darkDiceEnabled;
  bool get globalLoading => _globalLoadingCount > 0;
  List<FlowMessageItem> get flowMessages => _runtime.flowMessages;
  Set<String> get selectedIds => _selectedIdsView;
  Listenable get globalLoadingListenable => _globalLoadingNotifier;
  Listenable get selectionListenable => _selectionNotifier;
  Listenable get stageListenable => _stageNotifier;
  Listenable get textEditingListenable => _textEditingNotifier;
  String? get textEditingNodeId => _textEditingNodeId;
  Listenable get layerTreeListenable => _layerTreeNotifier;
  Listenable get notesListenable => _notesNotifier;
  Listenable get audioListenable => _audioNotifier;
  Listenable get diceListenable => _diceNotifier;
  Listenable get transformListenable => _transformNotifier;
  Listenable selectionListenableForNode(String nodeId) {
    return _nodeSelectionNotifiers.putIfAbsent(nodeId, ChangeNotifier.new);
  }

  Listenable nodeDataListenableForNode(String nodeId) {
    return _nodeDataNotifiers.putIfAbsent(nodeId, ChangeNotifier.new);
  }

  NodeModel? getNodeById(String nodeId) => _findNodeById(_project.root, nodeId);

  String? get selectionName {
    final id = _selection;
    if (id == null) {
      return null;
    }
    return _findNodeById(_project.root, id)?.name;
  }

  NodeModel? get selectedNode {
    final id = _selection;
    if (id == null) {
      return null;
    }
    return _findNodeById(_project.root, id);
  }

  ProjectModel _projectWithRuntimeUiState() {
    return _project.copyWith(
      uiState: UiStateModel(
        collapsedGroupIds: _collapsedGroupIds.toList(),
        outputScaleMode: _outputScaleMode,
        layerTreePanelCollapsed: _layerTreePanelCollapsed,
        notesPanelCollapsed: _notesPanelCollapsed,
        notesText: _notesText,
      ),
    );
  }

  void _markLatestProjectJsonDirty() {
    _latestProjectJsonDirty = true;
    _scheduleAutoSave();
  }

  // 项目改动后延迟自动保存；避免关闭 gm_hub 时未按 Ctrl+S 丢失画面与备注
  void _scheduleAutoSave() {
    if (_projectLoadFailed) return;
    final path = _projectFilePath;
    if (path == null || path.isEmpty) return;
    _autoSaveTimer?.cancel();
    _autoSaveTimer = async_lib.Timer(const Duration(seconds: 2), () {
      _autoSaveTimer = null;
      async_lib.unawaited(_runAutoSave());
    });
  }

  void _cancelAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
  }

  async_lib.Future<void> _runAutoSave() async {
    if (_projectLoadFailed) return;
    if (_autoSaveRunning) {
      _autoSavePending = true;
      return;
    }
    final path = _projectFilePath;
    if (path == null || path.isEmpty) return;
    _autoSaveRunning = true;
    try {
      await this._saveNow();
    } catch (e) {
      debugPrint('auto save failed: $e');
    } finally {
      _autoSaveRunning = false;
      if (_autoSavePending) {
        _autoSavePending = false;
        _scheduleAutoSave();
      }
    }
  }

  async_lib.Future<void> flushAutoSave() async {
    _cancelAutoSave();
    final path = _projectFilePath;
    if (path == null || path.isEmpty) return;
    if (_autoSaveRunning) {
      _autoSavePending = true;
      return;
    }
    await _runAutoSave();
  }

  void _pushLayerHistorySnapshot() {
    _layerUndoStack.add(
      _LayerHistorySnapshot(
        root: _project.root.copyWith(),
        selection: _selection,
        selectedIds: Set<String>.from(_selectedIds),
      ),
    );
    if (_layerUndoStack.length > _maxLayerUndoEntries) {
      _layerUndoStack.removeAt(0);
    }
  }

  void _clearLayerHistory() {
    _layerUndoStack.clear();
  }

  bool undoLayerChange() {
    if (_layerUndoStack.isEmpty) {
      return false;
    }
    final previousSelectedIds = Set<String>.from(_selectedIds);
    final previousPrimarySelection = _selection;
    final snapshot = _layerUndoStack.removeLast();
    _project = _project.copyWith(root: snapshot.root);
    _selection = snapshot.selection;
    _selectedIds
      ..clear()
      ..addAll(snapshot.selectedIds);
    _invalidateDerivedCaches(renderList: true, assetExists: true);
    _assetSizeCache.clear();
    _refreshIdSeedFromProject();
    _markLatestProjectJsonDirty();
    _notifySelectionListeners(
      previousSelectedIds: previousSelectedIds,
      previousPrimarySelection: previousPrimarySelection,
    );
    _notifyStoreListeners(
      notifyController: true,
      notifyStage: true,
      notifyLayerTree: true,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: true,
    );
    return true;
  }

  void beginLayerDragUndoTransaction() {
    _dragUndoTransactionActive = true;
    _dragUndoSnapshotCaptured = false;
  }

  void endLayerDragUndoTransaction() {
    _dragUndoTransactionActive = false;
    _dragUndoSnapshotCaptured = false;
  }

  void _notifyStoreListeners({
    bool notifyController = true,
    bool notifyStage = true,
    bool notifyLayerTree = true,
    bool notifyAudio = true,
    bool notifyDice = true,
    bool notifyTransform = true,
  }) {
    if (notifyStage) {
      _stageNotifier.notifyListeners();
    }
    if (notifyLayerTree) {
      _layerTreeNotifier.notifyListeners();
    }
    if (notifyAudio) {
      _audioNotifier.notifyListeners();
    }
    if (notifyDice) {
      _diceNotifier.notifyListeners();
    }
    if (notifyTransform) {
      _transformNotifier.notifyListeners();
    }
    if (notifyController) {
      notifyListeners();
    }
  }

  void _notifySelectionListeners({
    Set<String>? previousSelectedIds,
    String? previousPrimarySelection,
  }) {
    final affectedIds = <String>{};
    if (previousSelectedIds != null) {
      affectedIds.addAll(previousSelectedIds);
    }
    affectedIds.addAll(_selectedIds);
    if (previousPrimarySelection != null &&
        previousPrimarySelection.isNotEmpty) {
      affectedIds.add(previousPrimarySelection);
    }
    final currentSelection = _selection;
    if (currentSelection != null && currentSelection.isNotEmpty) {
      affectedIds.add(currentSelection);
    }
    _selectionNotifier.notifyListeners();
    for (final id in affectedIds) {
      _nodeSelectionNotifiers[id]?.notifyListeners();
    }
  }

  void _notifyNodeDataListeners(Iterable<String> nodeIds) {
    final seen = <String>{};
    for (final id in nodeIds) {
      if (id.isEmpty || !seen.add(id)) {
        continue;
      }
      _nodeDataNotifiers[id]?.notifyListeners();
    }
  }

  /// 仅几何/外观变化:舞台与变换栏需要刷新,图层树、音频、骰子面板与资源裁剪无需处理。
  /// 拖拽、滚轮缩放/旋转时每帧都会调用,避免无关面板跟着重建。
  void _onGeometryChanged() {
    _onProjectChanged(
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: false,
      pruneAssets: false,
    );
  }

  void _invalidateDerivedCaches({
    bool renderList = true,
    bool assetExists = false,
  }) {
    if (renderList) {
      _renderListCache = null;
    }
    if (assetExists) {
      _assetExistsCache.clear();
    }
  }

  void _pruneUnusedAssets() {
    if (_project.formatVersion != 2) {
      return;
    }
    final used = <String>{};
    void visit(NodeModel node) {
      final a = node.asset;
      if (a != null && a.isNotEmpty && !p.isAbsolute(a)) {
        used.add(a);
      }
      for (final c in node.children) {
        visit(c);
      }
    }

    visit(_project.root);
    for (final track in _project.tracks) {
      if (track.asset.isNotEmpty && !p.isAbsolute(track.asset)) {
        used.add(track.asset);
      }
    }
    // 保留 undo 栈可达的资源,防止撤销删除/替换后资源丢失
    for (final snapshot in _layerUndoStack) {
      used.addAll(snapshot.assetRefs);
    }

    final next = <String, List<int>>{};
    for (final key in _assetBytes.keys) {
      if (used.contains(key)) {
        next[key] = _assetBytes[key]!;
      }
    }
    _assetBytes = next;
  }

  void _pushGlobalLoading() {
    _globalLoadingCount += 1;
    if (_globalLoadingCount == 1) {
      _globalLoadingVisibleSince = DateTime.now();
      _globalLoadingNotifier.notifyListeners();
    }
  }

  Future<void> _popGlobalLoading() async {
    if (_globalLoadingCount <= 0) {
      _globalLoadingCount = 0;
      return;
    }
    if (_globalLoadingCount == 1) {
      final visibleSince = _globalLoadingVisibleSince;
      if (visibleSince != null) {
        final elapsed = DateTime.now().difference(visibleSince);
        final remaining = _globalLoadingMinVisibleDuration - elapsed;
        if (remaining > Duration.zero) {
          await Future<void>.delayed(remaining);
        }
      }
      _globalLoadingCount = 0;
      _globalLoadingVisibleSince = null;
      _globalLoadingNotifier.notifyListeners();
      return;
    }
    _globalLoadingCount -= 1;
  }

  Future<T> runWithGlobalLoading<T>(Future<T> Function() action) async {
    _pushGlobalLoading();
    try {
      await SchedulerBinding.instance.endOfFrame;
      return await action();
    } finally {
      await _popGlobalLoading();
    }
  }

  @override
  void dispose() {
    _cancelAutoSave();
    for (final notifier in _nodeSelectionNotifiers.values) {
      notifier.dispose();
    }
    for (final notifier in _nodeDataNotifiers.values) {
      notifier.dispose();
    }
    _selectionNotifier.dispose();
    _stageNotifier.dispose();
    _textEditingNotifier.dispose();
    _layerTreeNotifier.dispose();
    _notesNotifier.dispose();
    _audioNotifier.dispose();
    _diceNotifier.dispose();
    _transformNotifier.dispose();
    _globalLoadingNotifier.dispose();
    _runtime.dispose();
    super.dispose();
  }


  Size _resolveAssetSize(String? assetAbsolutePath) {
    const fallback = Size(220, 140);
    final path = assetAbsolutePath;
    if (path == null || path.isEmpty) {
      return fallback;
    }
    final cached = _assetSizeCache[path];
    if (cached != null) {
      return cached;
    }
    final file = File(path);
    if (!file.existsSync()) {
      _assetSizeCache[path] = fallback;
      return fallback;
    }
    final size = _readImageSize(file) ?? fallback;
    _assetSizeCache[path] = size;
    return size;
  }

  /// 只解析图片头部读取宽高。
  /// 这里只需要尺寸,整图解码一张大图就要数百毫秒,缓存失效后会明显卡顿。
  Size? _readImageSize(File file) {
    try {
      RandomAccessFile? reader;
      Uint8List head;
      try {
        reader = file.openSync();
        head = reader.readSync(math.min(file.lengthSync(), 512 * 1024));
      } finally {
        reader?.closeSync();
      }
      final headInfo = img.findDecoderForData(head)?.startDecode(head);
      if (headInfo != null && headInfo.width > 0 && headInfo.height > 0) {
        return Size(headInfo.width.toDouble(), headInfo.height.toDouble());
      }
      // 头部信息不完整(超长 EXIF 等)时退回整文件解析
      final bytes = file.readAsBytesSync();
      final decoder = img.findDecoderForData(bytes);
      final info = decoder?.startDecode(bytes);
      if (info != null && info.width > 0 && info.height > 0) {
        return Size(info.width.toDouble(), info.height.toDouble());
      }
      final decoded = img.decodeImage(bytes);
      if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
        return null;
      }
      return Size(decoded.width.toDouble(), decoded.height.toDouble());
    } catch (_) {
      return null;
    }
  }

  Future<Size> _resolveAssetSizeAsync(String? assetAbsolutePath) async {
    const fallback = Size(220, 140);
    final path = assetAbsolutePath;
    if (path == null || path.isEmpty) {
      return fallback;
    }
    final cached = _assetSizeCache[path];
    if (cached != null) {
      return cached;
    }
    final file = File(path);
    if (!file.existsSync()) {
      _assetSizeCache[path] = fallback;
      return fallback;
    }
    try {
      final bytes = await file.readAsBytes();
      final dimensions = await compute<Uint8List, List<int>?>(
        _decodeImageDimensions,
        bytes,
      );
      if (dimensions == null || dimensions.length != 2) {
        _assetSizeCache[path] = fallback;
        return fallback;
      }
      final size = Size(dimensions[0].toDouble(), dimensions[1].toDouble());
      _assetSizeCache[path] = size;
      return size;
    } catch (_) {
      _assetSizeCache[path] = fallback;
      return fallback;
    }
  }

  Size _resolveNodeBaseSize(NodeModel node, String? assetAbsolutePath) {
    final width = node.width;
    final height = node.height;
    if (width != null &&
        height != null &&
        width.isFinite &&
        height.isFinite &&
        width > 0 &&
        height > 0) {
      return Size(width, height);
    }
    if (node.type == NodeType.text) {
      return _resolveTextNodeSize(node);
    }
    return _resolveAssetSize(assetAbsolutePath);
  }

  Size _resolveTextNodeSize(NodeModel node) {
    final value = (node.text ?? '').trim().isEmpty ? '文字' : node.text!.trim();
    final fontSize = (node.fontSize ?? 34).clamp(8.0, 256.0);
    final cacheKey = '$fontSize|$value';
    final cached = _textSizeCache[cacheKey];
    if (cached != null) {
      return cached;
    }
    final style = TextStyle(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      height: 1,
      leadingDistribution: TextLeadingDistribution.even,
      color: Color(node.textColorValue ?? 0xFFFFFFFF),
    );
    final painter = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: double.infinity);
    // Padding must match RenderItemContent: EdgeInsets.fromLTRB(2, 1, 2, 1)
    final size = Size(
      (painter.width + 4).clamp(20, 1300),
      (painter.height + 2).clamp(20, 900),
    );
    painter.dispose();
    if (_textSizeCache.length >= 512) {
      _textSizeCache.clear();
    }
    _textSizeCache[cacheKey] = size;
    return size;
  }
}

List<int>? _decodeImageDimensions(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return null;
  }
  return [decoded.width, decoded.height];
}

class _NodeLocation {
  final String parentId;
  final int index;
  final NodeModel node;

  const _NodeLocation({
    required this.parentId,
    required this.index,
    required this.node,
  });
}

class _NodeWorldTransform {
  final Offset position;
  final double scale;
  final double rotation;

  const _NodeWorldTransform({
    required this.position,
    required this.scale,
    required this.rotation,
  });

  const _NodeWorldTransform.identity()
      : position = Offset.zero,
        scale = 1,
        rotation = 0;
}

class _NodeWorldInfo {
  final String id;
  final Rect bounds;
  final double parentWorldScale;
  final double parentWorldRotation;
  final bool lockedByAncestor;
  final bool preserveAspect;
  final double baseHeight;
  final double worldScale;

  const _NodeWorldInfo({
    required this.id,
    required this.bounds,
    required this.parentWorldScale,
    required this.parentWorldRotation,
    required this.lockedByAncestor,
    this.preserveAspect = false,
    this.baseHeight = 0,
    this.worldScale = 1,
  });
}

class _LayerHistorySnapshot {
  final NodeModel root;
  final String? selection;
  final Set<String> selectedIds;
  final Set<String> assetRefs;

  _LayerHistorySnapshot({
    required this.root,
    required this.selection,
    required this.selectedIds,
  }) : assetRefs = _collectAssetRefs(root);

  // 收集快照树中所有相对路径的 asset 引用
  static Set<String> _collectAssetRefs(NodeModel node) {
    final refs = <String>{};
    void visit(NodeModel n) {
      final a = n.asset;
      if (a != null && a.isNotEmpty && !p.isAbsolute(a)) {
        refs.add(a);
      }
      for (final c in n.children) {
        visit(c);
      }
    }

    visit(node);
    return refs;
  }
}

class _FlowMessageState {
  final String id;
  final String text;
  final Color color;
  double x;
  double y;

  _FlowMessageState({
    required this.id,
    required this.text,
    required this.color,
    required this.x,
    required this.y,
  });
}

class _DiceRollResult {
  final String normalized;
  final int total;
  final String detail;

  /// 与辅助表骰面卡一致的紧凑展示，例如 `2d6=3+4=7`。
  final String compact;

  const _DiceRollResult({
    required this.normalized,
    required this.total,
    required this.detail,
    required this.compact,
  });
}
