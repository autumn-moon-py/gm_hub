part of 'project_store.dart';

/// 外部控制面使用的 id 化图层 API。
///
/// 现有 NodeOps 全部基于「当前选中项」，这里用临时选中集把它们包成按 id 驱动：
/// 操作前切换选中集，操作后恢复调用前的选中状态，不改动 NodeOps 本身的行为。
extension ProjectStoreNodeApi on ProjectStore {
  /// 在指定选中集下执行操作，结束后恢复原选中集。
  ///
  /// 副作用：图层树会短暂显示这组选中项，操作结束即恢复，频率低可接受。
  T withSelection<T>(Iterable<String> ids, T Function() action) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty) {
      return action();
    }
    final previousSelection = _selection;
    final previousSelectedIds = Set<String>.from(_selectedIds);
    selectNodeRange(targets);
    try {
      return action();
    } finally {
      if (previousSelectedIds.isEmpty) {
        clearSelection();
      } else {
        selectNodeRange(previousSelectedIds, primaryId: previousSelection);
      }
    }
  }

  List<String> _apiTargets(Iterable<String> ids) {
    return ids
        .where((id) => id.isNotEmpty && id != 'root' && getNodeById(id) != null)
        .toList(growable: false);
  }

  /// 新建分组；parentId 为空时挂到根节点。
  String addGroupNode({String? parentId, String? name}) {
    final targetParentId = _resolveApiParentId(parentId);
    final node = NodeModel(
      id: _nextId('group'),
      type: NodeType.group,
      name: (name == null || name.trim().isEmpty) ? '分组' : name.trim(),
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
        targetParentId,
        (children) => [...children, node],
      ),
    );
    selectNode(node.id);
    _onProjectChanged();
    return node.id;
  }

  /// 新建文字图层；不传 x/y 时居中到画布。
  String addTextNode({
    String? parentId,
    required String text,
    double fontSize = 34,
    double? x,
    double? y,
    int? colorValue,
  }) {
    final targetParentId = _resolveApiParentId(parentId);
    final trimmed = text.trim().isEmpty ? '新建文字' : text.trim();
    final base = NodeModel(
      id: _nextId('text'),
      type: NodeType.text,
      name: trimmed.length > 12 ? trimmed.substring(0, 12) : trimmed,
      visible: true,
      locked: false,
      opacity: 1,
      text: trimmed,
      fontSize: fontSize.clamp(8.0, 256.0).toDouble(),
      textColorValue: colorValue ?? 0xFFFFFFFF,
      transform: const TransformModel.identity(),
    );
    final TransformModel transform;
    if (x != null && y != null) {
      transform = TransformModel(x: x, y: y, scale: 1, rotation: 0);
    } else {
      transform = _buildCenteredLocalTransform(
        size: _resolveTextNodeSize(base),
        parentWorld: _resolveWorldTransform(targetParentId),
        canvas: _project.canvas,
      );
    }
    final node = base.copyWith(transform: transform);
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateChildrenOfParent(
        _project.root,
        targetParentId,
        (children) => [...children, node],
      ),
    );
    selectNode(node.id);
    _onProjectChanged();
    return node.id;
  }

  String _resolveApiParentId(String? parentId) {
    if (parentId == null || parentId.isEmpty || parentId == 'root') {
      return 'root';
    }
    final node = getNodeById(parentId);
    if (node == null) {
      throw ArgumentError('父节点不存在: $parentId');
    }
    if (!node.isGroup) {
      throw ArgumentError('父节点必须是分组: $parentId');
    }
    return node.id;
  }

  /// 按 id 删除，返回实际删除的节点数。
  int deleteNodes(Iterable<String> ids) {
    final targets = _apiTargets(ids).toSet();
    if (targets.isEmpty) {
      return 0;
    }
    withSelection(targets, deleteSelected);
    return targets.length;
  }

  bool renameNode(String id, String name) {
    if (name.trim().isEmpty) {
      return false;
    }
    final targets = _apiTargets([id]);
    if (targets.isEmpty) {
      return false;
    }
    return withSelection(targets, () => renameSelection(name));
  }

  bool setNodeText(
    String id, {
    String? text,
    double? fontSize,
    int? colorValue,
  }) {
    final node = getNodeById(id);
    if (node == null || node.type != NodeType.text) {
      return false;
    }
    return withSelection([id], () {
      return updateSelectedTextLayer(
        text: text,
        fontSize: fontSize,
        textColorValue: colorValue,
      );
    });
  }

  bool setNodeVisible(String id, bool visible) {
    final node = getNodeById(id);
    if (node == null || id == 'root') {
      return false;
    }
    if (node.visible != visible) {
      toggleNodeVisible(id);
    }
    return true;
  }

  bool setNodeLocked(String id, bool locked) {
    final node = getNodeById(id);
    if (node == null || id == 'root') {
      return false;
    }
    if (node.locked != locked) {
      toggleNodeLocked(id);
    }
    return true;
  }

  /// 把节点移动到指定父节点的指定位置。
  bool moveNodeToIndex(String id, int index, {String? parentId}) {
    if (id == 'root') {
      return false;
    }
    final location = _findNodeLocation(id);
    if (location == null) {
      return false;
    }
    final targetParentId = (parentId == null || parentId.isEmpty)
        ? location.parentId
        : parentId;
    if (targetParentId == id || _isDescendantOf(targetParentId, id)) {
      return false;
    }
    final parent = getNodeById(targetParentId);
    if (parent == null || !parent.isGroup) {
      return false;
    }

    final node = location.node;
    _pushLayerHistorySnapshot();
    final rootWithoutNode = _removeNodes(_project.root, {id});
    _project = _project.copyWith(
      root: _mutateChildrenOfParent(rootWithoutNode, targetParentId, (
        children,
      ) {
        final list = [...children];
        list.insert(index.clamp(0, list.length), node);
        return list;
      }),
    );
    _onProjectChanged();
    return true;
  }

  bool _isDescendantOf(String candidateId, String ancestorId) {
    final ancestor = getNodeById(ancestorId);
    if (ancestor == null) {
      return false;
    }
    var found = false;
    void walk(NodeModel node) {
      if (found) {
        return;
      }
      for (final child in node.children) {
        if (child.id == candidateId) {
          found = true;
          return;
        }
        walk(child);
      }
    }

    walk(ancestor);
    return found;
  }

  /// 编组，成功后选中新组（与 UI 行为一致），返回新组 id；失败返回 null。
  String? groupNodes(Iterable<String> ids) {
    final targets = _apiTargets(ids);
    if (targets.length < 2) {
      return null;
    }
    final previousSelection = _selection;
    final previousSelectedIds = Set<String>.from(_selectedIds);
    selectNodeRange(targets);
    if (!groupSelected()) {
      if (previousSelectedIds.isEmpty) {
        clearSelection();
      } else {
        selectNodeRange(previousSelectedIds, primaryId: previousSelection);
      }
      return null;
    }
    return _selection;
  }

  bool ungroupNode(String id) {
    final targets = _apiTargets([id]);
    if (targets.isEmpty) {
      return false;
    }
    return withSelection(targets, ungroupSelection);
  }

  /// 直接改写节点变换与透明度，不依赖选中态。
  bool setNodeTransform(
    String id, {
    double? x,
    double? y,
    double? scale,
    double? rotation,
    double? opacity,
  }) {
    final node = getNodeById(id);
    if (node == null || id == 'root') {
      return false;
    }
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(
      root: _mutateNode(_project.root, id, (current) {
        return current.copyWith(
          transform: current.transform.copyWith(
            x: x,
            y: y,
            scale: scale?.clamp(0.01, 100.0).toDouble(),
            rotation: rotation,
          ),
          opacity: opacity?.clamp(0.0, 1.0).toDouble(),
        );
      }),
    );
    _onProjectChanged();
    return true;
  }

  bool nudgeNodes(Iterable<String> ids, double dx, double dy) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty) {
      return false;
    }
    withSelection(targets, () => nudgeSelection(Offset(dx, dy)));
    return true;
  }

  bool scaleNodes(Iterable<String> ids, double factor) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty || factor <= 0) {
      return false;
    }
    withSelection(targets, () => scaleSelection(factor));
    return true;
  }

  bool rotateNodes(Iterable<String> ids, double deltaRadians) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty) {
      return false;
    }
    withSelection(targets, () => rotateSelection(deltaRadians));
    return true;
  }

  bool alignNodes(Iterable<String> ids, AlignAction action) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty) {
      return false;
    }
    return withSelection(targets, () => alignSelected(action));
  }

  /// 单个节点对齐到画布，支持 hCenter / vCenter / top / bottom。
  ///
  /// 与 [alignNodes] 不同：后者是多选之间的相对对齐，至少需要两个图层。
  bool alignNodeToCanvas(String id, String mode) {
    final targets = _apiTargets([id]);
    if (targets.isEmpty) {
      return false;
    }
    return withSelection(targets, () {
      return switch (mode) {
        'hCenter' => centerSelectionHorizontally(),
        'vCenter' => centerSelectionVertically(),
        'top' => alignSelectionToCanvasTop(),
        'bottom' => alignSelectionToCanvasBottom(),
        _ => throw ArgumentError('不支持的对齐到画布方式: $mode'),
      };
    });
  }

  bool stretchNodes(Iterable<String> ids) {
    final targets = _apiTargets(ids);
    if (targets.isEmpty) {
      return false;
    }
    return withSelection(targets, stretchSelectionToOutputSize);
  }

  /// 把网页端发来的剧情图层树写回本地项目并触发自动保存，保证网页改图层与源文件双向同步。
  Future<bool> applyRemoteStageLayers(
    List<dynamic> rawLayers, {
    Future<List<int>?> Function(String hash)? fetchAsset,
  }) async {
    final existingById = <String, NodeModel>{};
    void collect(NodeModel node) {
      existingById[node.id] = node;
      for (final child in node.children) {
        collect(child);
      }
    }

    collect(_project.root);

    Future<String?> saveImage(List<int> bytes, String fileName, String hash) async {
      final rawExt = p.extension(fileName);
      final ext = rawExt.isNotEmpty ? rawExt : '.png';
      final short = sha256.convert(bytes).toString().substring(0, 8);
      if (_project.formatVersion == 2) {
        final key = 'assets/img_$short$ext';
        final next = Map<String, List<int>>.from(_assetBytes);
        next[key] = bytes;
        _assetBytes = next;
        return key;
      }
      final dir = _projectDirPath;
      if (dir == null || dir.isEmpty) {
        return null;
      }
      final name = 'img_wb_$short$ext';
      final file = File(p.join(dir, name));
      if (!file.existsSync()) {
        await file.writeAsBytes(bytes, flush: true);
      }
      return p.normalize(name);
    }

    String? resolveUsableAsset(String? asset) {
      if (asset == null || asset.trim().isEmpty) return null;
      if (_assetBytes.containsKey(asset)) return asset;
      final resolved = _assetResolver?.resolve(asset);
      if (resolved != null && resolved.isNotEmpty && File(resolved).existsSync()) {
        return asset;
      }
      return null;
    }

    Future<NodeModel?> convert(dynamic rawItem) async {
      if (rawItem is! Map) return null;
      final raw = rawItem.cast<String, dynamic>();
      final id = raw['id']?.toString() ?? '';
      if (id.isEmpty) return null;
      final typeRaw = (raw['type']?.toString() ?? 'group').toLowerCase();
      final type = typeRaw == 'image'
          ? NodeType.image
          : (typeRaw == 'text' ? NodeType.text : NodeType.group);
      final existing = existingById[id];
      final nameRaw = raw['name']?.toString().trim() ?? '';
      final existingName = existing?.name.trim() ?? '';
      final genericTextName =
          nameRaw.isEmpty || nameRaw == '文字' || nameRaw == '文本';
      final existingRenamed =
          existingName.isNotEmpty &&
          existingName != '文字' &&
          existingName != '文本';
      // 文字图层在本地已重命名时，不让网页同步的通用默认名覆盖本地图层名
      final name =
          type == NodeType.text && existingRenamed && genericTextName
          ? existingName
          : nameRaw.isNotEmpty
          ? nameRaw
          : existingName.isNotEmpty
          ? existingName
          : (type == NodeType.group
                ? '分组'
                : type == NodeType.text
                ? '文字'
                : '图片');
      final transformRaw = raw['transform'];
      final transform = transformRaw is Map
          ? TransformModel.fromJson(Map<String, dynamic>.from(transformRaw))
          : existing?.transform ?? const TransformModel.identity();
      final opacityRaw = raw['opacity'];
      final opacity = opacityRaw is num
          ? opacityRaw.toDouble().clamp(0.0, 1.0)
          : existing?.opacity ?? 1;
      final visibleRaw = raw['visible'];
      final lockedRaw = raw['locked'];
      final visible = visibleRaw is bool ? visibleRaw : existing?.visible ?? true;
      final locked = lockedRaw is bool ? lockedRaw : existing?.locked ?? false;

      if (type == NodeType.group) {
        final children = <NodeModel>[];
        final rawChildren = raw['children'];
        if (rawChildren is List) {
          for (final item in rawChildren) {
            final child = await convert(item);
            if (child != null) children.add(child);
          }
        }
        return NodeModel(
          id: id,
          type: NodeType.group,
          name: name,
          visible: visible,
          locked: locked,
          opacity: opacity,
          transform: transform,
          children: children,
        );
      }

      if (type == NodeType.text) {
        final fontSizeRaw = raw['fontSize'];
        final colorRaw = raw['textColorValue'];
        return NodeModel(
          id: id,
          type: NodeType.text,
          name: name,
          visible: visible,
          locked: locked,
          opacity: opacity,
          transform: transform,
          text: raw['text']?.toString() ?? existing?.text ?? '',
          fontSize: fontSizeRaw is num
              ? fontSizeRaw.toDouble()
              : existing?.fontSize,
          textColorValue: colorRaw is num
              ? colorRaw.toInt()
              : existing?.textColorValue,
        );
      }

      var asset = resolveUsableAsset(existing?.asset);
      final hash = raw['assetHash']?.toString() ?? '';
      if (asset == null && hash.isNotEmpty && fetchAsset != null) {
        final bytes = await fetchAsset(hash);
        if (bytes != null && bytes.isNotEmpty) {
          asset = await saveImage(
            bytes,
            raw['asset']?.toString() ?? '$hash.png',
            hash,
          );
        }
      }
      final widthRaw = raw['width'];
      final heightRaw = raw['height'];
      final stretchRaw = raw['stretchToFill'];
      return NodeModel(
        id: id,
        type: NodeType.image,
        name: name,
        visible: visible,
        locked: locked,
        opacity: opacity,
        transform: transform,
        asset: asset ?? existing?.asset,
        width: widthRaw is num ? widthRaw.toDouble() : existing?.width,
        height: heightRaw is num ? heightRaw.toDouble() : existing?.height,
        stretchToFill: stretchRaw is bool
            ? stretchRaw
            : existing?.stretchToFill ?? false,
      );
    }

    final nextChildren = <NodeModel>[];
    for (final item in rawLayers) {
      final node = await convert(item);
      if (node != null) nextChildren.add(node);
    }
    final nextRoot = _project.root.copyWith(children: nextChildren);
    if (jsonEncode(nextRoot.toJson()) == jsonEncode(_project.root.toJson())) {
      return false;
    }
    _pushLayerHistorySnapshot();
    _project = _project.copyWith(root: nextRoot);
    _onProjectChanged();
    return true;
  }

  /// 同步房间白板场景到本地项目并交给自动保存写盘。
  bool updateWhiteboard(Map<String, dynamic>? scene) {
    if (scene == null) return false;
    final previous = _project.whiteboard;
    if (previous != null && jsonEncode(previous) == jsonEncode(scene)) {
      return false;
    }
    _project = _project.copyWith(whiteboard: scene);
    _markLatestProjectJsonDirty();
    return true;
  }
}
