import 'dart:convert';

enum NodeType { group, image, text }

double? _tryReadJsonDouble(dynamic value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    final normalized = value.trim();
    if (normalized.isEmpty) {
      return null;
    }
    return double.tryParse(normalized);
  }
  return null;
}

double _readJsonDouble(dynamic value, {required double fallback}) {
  return _tryReadJsonDouble(value) ?? fallback;
}

double? _readJsonNullableDouble(dynamic value) {
  return _tryReadJsonDouble(value);
}

int? _tryReadJsonInt(dynamic value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    final normalized = value.trim();
    if (normalized.isEmpty) {
      return null;
    }
    final intValue = int.tryParse(normalized);
    if (intValue != null) {
      return intValue;
    }
    final doubleValue = double.tryParse(normalized);
    return doubleValue?.toInt();
  }
  return null;
}

int _readJsonInt(dynamic value, {required int fallback}) {
  return _tryReadJsonInt(value) ?? fallback;
}

int? _readJsonNullableInt(dynamic value) {
  return _tryReadJsonInt(value);
}

class TransformModel {
  final double x;
  final double y;
  final double scale;
  final double rotation;

  const TransformModel({
    required this.x,
    required this.y,
    required this.scale,
    required this.rotation,
  });

  const TransformModel.identity()
      : x = 0,
        y = 0,
        scale = 1,
        rotation = 0;

  factory TransformModel.fromJson(Map<String, dynamic> json) {
    return TransformModel(
      x: _readJsonDouble(json['x'], fallback: 0),
      y: _readJsonDouble(json['y'], fallback: 0),
      scale: _readJsonDouble(json['scale'], fallback: 1),
      rotation: _readJsonDouble(json['rotation'], fallback: 0),
    );
  }

  TransformModel copyWith({
    double? x,
    double? y,
    double? scale,
    double? rotation,
  }) {
    return TransformModel(
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      rotation: rotation ?? this.rotation,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'x': x,
      'y': y,
      'scale': scale,
      'rotation': rotation,
    };
  }
}

class CanvasModel {
  final double width;
  final double height;

  const CanvasModel({
    required this.width,
    required this.height,
  });

  factory CanvasModel.fromJson(Map<String, dynamic> json) {
    return CanvasModel(
      width: _readJsonDouble(json['width'], fallback: 1920),
      height: _readJsonDouble(json['height'], fallback: 1080),
    );
  }
}

class NodeModel {
  final String id;
  final NodeType type;
  final String name;
  final bool visible;
  final bool locked;
  final double opacity;
  final TransformModel transform;
  final List<NodeModel> children;
  final String? asset;
  final String? text;
  final double? fontSize;
  final int? textColorValue;
  final double? width;
  final double? height;

  /// 显式记录"拉伸到输出尺寸"语义：与背景组无关，跨组移动后仍保持铺满
  final bool stretchToFill;

  const NodeModel({
    required this.id,
    required this.type,
    required this.name,
    required this.visible,
    required this.locked,
    required this.opacity,
    required this.transform,
    this.children = const [],
    this.asset,
    this.text,
    this.fontSize,
    this.textColorValue,
    this.width,
    this.height,
    this.stretchToFill = false,
  });

  static String _defaultName(NodeType type) {
    if (type == NodeType.group) {
      return '分组';
    }
    if (type == NodeType.text) {
      return '文字';
    }
    return '图片';
  }

  factory NodeModel.fromJson(Map<String, dynamic> json) {
    final typeString = (json['type'] as String? ?? 'group').toLowerCase();
    final type = typeString == 'image'
        ? NodeType.image
        : (typeString == 'text' ? NodeType.text : NodeType.group);
    final rawChildren = json['children'];
    return NodeModel(
      id: (json['id'] as String?) ?? '',
      type: type,
      name: (json['name'] as String?) ?? _defaultName(type),
      visible: (json['visible'] as bool?) ?? true,
      locked: (json['locked'] as bool?) ?? false,
      opacity: _readJsonDouble(json['opacity'], fallback: 1),
      transform: TransformModel.fromJson(
        (json['transform'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      children: rawChildren is List
          ? rawChildren
              .whereType<Map>()
              .map((e) => NodeModel.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const [],
      asset: json['asset'] as String?,
      text: json['text'] as String?,
      fontSize: _readJsonNullableDouble(json['fontSize']),
      textColorValue: _readJsonNullableInt(json['textColorValue']),
      width: _readJsonNullableDouble(json['width']),
      height: _readJsonNullableDouble(json['height']),
      stretchToFill: (json['stretchToFill'] as bool?) ?? false,
    );
  }

  bool get isGroup => type == NodeType.group;
  bool get isText => type == NodeType.text;

  NodeModel copyWith({
    String? id,
    NodeType? type,
    String? name,
    bool? visible,
    bool? locked,
    double? opacity,
    TransformModel? transform,
    List<NodeModel>? children,
    String? asset,
    String? text,
    double? fontSize,
    int? textColorValue,
    double? width,
    double? height,
    bool? stretchToFill,
  }) {
    return NodeModel(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      visible: visible ?? this.visible,
      locked: locked ?? this.locked,
      opacity: opacity ?? this.opacity,
      transform: transform ?? this.transform,
      children: children ?? this.children,
      asset: asset ?? this.asset,
      text: text ?? this.text,
      fontSize: fontSize ?? this.fontSize,
      textColorValue: textColorValue ?? this.textColorValue,
      width: width ?? this.width,
      height: height ?? this.height,
      stretchToFill: stretchToFill ?? this.stretchToFill,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'type': type.name,
      'name': name,
      'visible': visible,
      'locked': locked,
      'opacity': opacity,
      'transform': transform.toJson(),
      if (isGroup) 'children': children.map((e) => e.toJson()).toList(),
      if (type == NodeType.image) 'asset': asset ?? '',
      if (type == NodeType.text) 'text': text ?? '',
      if (type == NodeType.text && fontSize != null) 'fontSize': fontSize,
      if (type == NodeType.text && textColorValue != null)
        'textColorValue': textColorValue,
      if (!isGroup && width != null) 'width': width,
      if (!isGroup && height != null) 'height': height,
      if (!isGroup && stretchToFill) 'stretchToFill': stretchToFill,
    };
  }
}

/// 兼容旧存档：历史版本的"拉伸到输出尺寸"只写了 width/height，
/// 这里按与画布等尺寸的图片节点反推 stretchToFill，避免旧项目加载后失去铺满。
NodeModel _migrateStretchToFill(NodeModel node, CanvasModel canvas) {
  if (node.isGroup) {
    var changed = false;
    final children = node.children.map((child) {
      final next = _migrateStretchToFill(child, canvas);
      if (!identical(next, child)) {
        changed = true;
      }
      return next;
    }).toList(growable: false);
    return changed ? node.copyWith(children: children) : node;
  }
  if (node.type != NodeType.image ||
      node.stretchToFill ||
      node.width == null ||
      node.height == null) {
    return node;
  }
  final matchesCanvas = (node.width! - canvas.width).abs() < 0.5 &&
      (node.height! - canvas.height).abs() < 0.5;
  return matchesCanvas ? node.copyWith(stretchToFill: true) : node;
}

class AudioTrackModel {
  final String id;
  final String name;
  final String asset;
  final List<String> tags;

  /// 自动分析得到的曲目 BPM，用于计算循环交叉淡化时长。
  /// 旧项目或缺省文件为 null，加载后会按需自动识别。
  final double? bpm;

  /// 自动裁剪首尾静音后的循环区间（毫秒），null 表示尚未分析。
  final int? loopStartMs;
  final int? loopEndMs;

  /// 可听区间平均响度（RMS dBFS），用于单曲响度补偿。
  final double? loudnessDb;

  const AudioTrackModel({
    required this.id,
    required this.name,
    required this.asset,
    this.tags = const [],
    this.bpm,
    this.loopStartMs,
    this.loopEndMs,
    this.loudnessDb,
  });

  static List<String> _normalizeTags(Iterable<String> rawTags) {
    final result = <String>[];
    final seen = <String>{};
    for (final raw in rawTags) {
      final value = raw.trim();
      if (value.isEmpty) {
        continue;
      }
      final key = value.toLowerCase();
      if (seen.add(key)) {
        result.add(value);
      }
    }
    return result;
  }

  factory AudioTrackModel.fromJson(Map<String, dynamic> json) {
    final rawTags = json['tags'];
    return AudioTrackModel(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      asset: (json['asset'] as String?) ?? '',
      tags: rawTags is List
          ? _normalizeTags(rawTags.map((item) => item.toString()))
          : const [],
      bpm: _readJsonNullableDouble(json['bpm']),
      loopStartMs: _readJsonNullableInt(json['loopStartMs']),
      loopEndMs: _readJsonNullableInt(json['loopEndMs']),
      loudnessDb: _readJsonNullableDouble(json['loudnessDb']),
    );
  }

  AudioTrackModel copyWith({
    String? id,
    String? name,
    String? asset,
    List<String>? tags,
    double? bpm,
    int? loopStartMs,
    int? loopEndMs,
    double? loudnessDb,
  }) {
    return AudioTrackModel(
      id: id ?? this.id,
      name: name ?? this.name,
      asset: asset ?? this.asset,
      tags: tags == null ? this.tags : _normalizeTags(tags),
      bpm: bpm ?? this.bpm,
      loopStartMs: loopStartMs ?? this.loopStartMs,
      loopEndMs: loopEndMs ?? this.loopEndMs,
      loudnessDb: loudnessDb ?? this.loudnessDb,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'asset': asset,
      if (tags.isNotEmpty) 'tags': tags,
      if (bpm != null && bpm! > 0) 'bpm': bpm,
      if (loopStartMs != null) 'loopStartMs': loopStartMs,
      if (loopEndMs != null) 'loopEndMs': loopEndMs,
      if (loudnessDb != null) 'loudnessDb': loudnessDb,
    };
  }
}

class AudioStateModel {
  static const Object _unsetTrackId = Object();

  final String? currentTrackId;
  final bool loop;
  final double volume;
  final bool isPlaying;

  /// 是否启用周期性安静间歇（每 45 分钟淡出静默一段时间）。
  final bool restEnabled;

  const AudioStateModel({
    required this.currentTrackId,
    required this.loop,
    required this.volume,
    required this.isPlaying,
    this.restEnabled = true,
  });

  const AudioStateModel.initial()
      : currentTrackId = null,
        loop = true,
        volume = 0.4,
        isPlaying = false,
        restEnabled = true;

  factory AudioStateModel.fromJson(Map<String, dynamic> json) {
    return AudioStateModel(
      currentTrackId: json['currentTrackId'] as String?,
      loop: (json['loop'] as bool?) ?? true,
      volume: _readJsonDouble(json['volume'], fallback: 0.4),
      isPlaying: (json['isPlaying'] as bool?) ?? false,
      restEnabled: (json['restEnabled'] as bool?) ?? true,
    );
  }

  AudioStateModel copyWith({
    Object? currentTrackId = _unsetTrackId,
    bool? loop,
    double? volume,
    bool? isPlaying,
    bool? restEnabled,
  }) {
    return AudioStateModel(
      currentTrackId: identical(currentTrackId, _unsetTrackId)
          ? this.currentTrackId
          : currentTrackId as String?,
      loop: loop ?? this.loop,
      volume: volume ?? this.volume,
      isPlaying: isPlaying ?? this.isPlaying,
      restEnabled: restEnabled ?? this.restEnabled,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'currentTrackId': currentTrackId,
      'loop': loop,
      'volume': volume,
      'isPlaying': isPlaying,
      'restEnabled': restEnabled,
    };
  }
}

class UiStateModel {
  final List<String> collapsedGroupIds;
  final String outputScaleMode;
  final bool layerTreePanelCollapsed;
  final bool notesPanelCollapsed;
  final String notesText;

  const UiStateModel({
    required this.collapsedGroupIds,
    required this.outputScaleMode,
    required this.layerTreePanelCollapsed,
    required this.notesPanelCollapsed,
    required this.notesText,
  });

  const UiStateModel.initial()
      : collapsedGroupIds = const [],
        outputScaleMode = 'stretch',
        layerTreePanelCollapsed = false,
        notesPanelCollapsed = true,
        notesText = '';

  factory UiStateModel.fromJson(Map<String, dynamic> json) {
    final raw = json['collapsedGroupIds'];
    final rawMode = (json['outputScaleMode'] as String?)?.toLowerCase();
    final mode = rawMode == 'contain' ? 'contain' : 'stretch';
    final hasLayerTreePanelCollapsed =
        json.containsKey('layerTreePanelCollapsed');
    final hasNotesPanelCollapsed = json.containsKey('notesPanelCollapsed');
    var layerTreePanelCollapsed = json['layerTreePanelCollapsed'] == true;
    var notesPanelCollapsed =
        hasNotesPanelCollapsed ? json['notesPanelCollapsed'] == true : true;
    final notesText =
        json['notesText'] is String ? json['notesText'] as String : '';
    if (!hasLayerTreePanelCollapsed && !hasNotesPanelCollapsed) {
      layerTreePanelCollapsed = false;
      notesPanelCollapsed = true;
    } else if (!layerTreePanelCollapsed && !notesPanelCollapsed) {
      notesPanelCollapsed = true;
    }
    if (raw is List) {
      return UiStateModel(
        collapsedGroupIds: raw.whereType<String>().toList(),
        outputScaleMode: mode,
        layerTreePanelCollapsed: layerTreePanelCollapsed,
        notesPanelCollapsed: notesPanelCollapsed,
        notesText: notesText,
      );
    }
    return UiStateModel(
      collapsedGroupIds: const [],
      outputScaleMode: mode,
      layerTreePanelCollapsed: layerTreePanelCollapsed,
      notesPanelCollapsed: notesPanelCollapsed,
      notesText: notesText,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'collapsedGroupIds': collapsedGroupIds,
      'outputScaleMode': outputScaleMode,
      'layerTreePanelCollapsed': layerTreePanelCollapsed,
      'notesPanelCollapsed': notesPanelCollapsed,
      'notesText': notesText,
    };
  }
}

class ProjectModel {
  final int version;
  final int formatVersion;
  final String name;
  final CanvasModel canvas;
  final NodeModel root;
  final List<AudioTrackModel> tracks;
  final AudioStateModel audioState;
  final UiStateModel uiState;

  /// 房间白板场景快照（Excalidraw elements / appState / files 元数据），随项目文件一起保存
  final Map<String, dynamic>? whiteboard;

  const ProjectModel({
    required this.version,
    required this.formatVersion,
    required this.name,
    required this.canvas,
    required this.root,
    required this.tracks,
    required this.audioState,
    required this.uiState,
    this.whiteboard,
  });

  factory ProjectModel.initial() {
    return ProjectModel(
      version: 1,
      formatVersion: 1,
      name: '主持中枢项目',
      canvas: const CanvasModel(width: 1920, height: 1080),
      root: NodeModel(
        id: 'root',
        type: NodeType.group,
        name: '根节点',
        visible: true,
        locked: false,
        opacity: 1,
        transform: const TransformModel.identity(),
        children: const [
          NodeModel(
            id: 'group_cg',
            type: NodeType.group,
            name: 'CG',
            visible: true,
            locked: false,
            opacity: 1,
            transform: TransformModel.identity(),
            children: [],
          ),
          NodeModel(
            id: 'group_npc',
            type: NodeType.group,
            name: 'NPC',
            visible: true,
            locked: false,
            opacity: 1,
            transform: TransformModel.identity(),
            children: [],
          ),
          NodeModel(
            id: 'group_player',
            type: NodeType.group,
            name: '玩家',
            visible: true,
            locked: false,
            opacity: 1,
            transform: TransformModel.identity(),
            children: [],
          ),
          NodeModel(
            id: 'group_background',
            type: NodeType.group,
            name: '背景',
            visible: true,
            locked: false,
            opacity: 1,
            transform: TransformModel.identity(),
            children: [],
          ),
        ],
      ),
      tracks: const [],
      audioState: const AudioStateModel.initial(),
      uiState: const UiStateModel.initial(),
    );
  }

  factory ProjectModel.fromJson(Map<String, dynamic> json) {
    final rawAudio =
        (json['audio'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawTracks = rawAudio['tracks'];
    final canvas = CanvasModel.fromJson(
      (json['canvas'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    final root = NodeModel.fromJson(
      (json['root'] as Map?)?.cast<String, dynamic>() ??
          ProjectModel.initial().root.toJson(),
    );
    return ProjectModel(
      version: _readJsonInt(json['version'], fallback: 1),
      formatVersion: _readJsonInt(json['formatVersion'], fallback: 1),
      name: (json['name'] as String?) ?? '主持中枢项目',
      canvas: canvas,
      root: _migrateStretchToFill(root, canvas),
      tracks: rawTracks is List
          ? rawTracks
              .whereType<Map>()
              .map((e) => AudioTrackModel.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const [],
      audioState: AudioStateModel.fromJson(
        (rawAudio['state'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      uiState: UiStateModel.fromJson(
        (json['uiState'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      whiteboard: json['whiteboard'] is Map
          ? Map<String, dynamic>.from(json['whiteboard'] as Map)
          : null,
    );
  }

  ProjectModel copyWith({
    int? version,
    int? formatVersion,
    String? name,
    CanvasModel? canvas,
    NodeModel? root,
    List<AudioTrackModel>? tracks,
    AudioStateModel? audioState,
    UiStateModel? uiState,
    Map<String, dynamic>? whiteboard,
  }) {
    return ProjectModel(
      version: version ?? this.version,
      formatVersion: formatVersion ?? this.formatVersion,
      name: name ?? this.name,
      canvas: canvas ?? this.canvas,
      root: root ?? this.root,
      tracks: tracks ?? this.tracks,
      audioState: audioState ?? this.audioState,
      uiState: uiState ?? this.uiState,
      whiteboard: whiteboard ?? this.whiteboard,
    );
  }

  String toPrettyJson() {
    final jsonObject = {
      'version': version,
      'formatVersion': formatVersion,
      'name': name,
      'canvas': {
        'width': canvas.width,
        'height': canvas.height,
      },
      'root': root.toJson(),
      'audio': {
        'tracks': tracks.map((e) => e.toJson()).toList(),
        'state': audioState.toJson(),
      },
      'uiState': uiState.toJson(),
      if (whiteboard != null) 'whiteboard': whiteboard,
    };
    return const JsonEncoder.withIndent('  ').convert(jsonObject);
  }
}
