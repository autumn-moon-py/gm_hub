import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../model/project_model.dart';
import '../../output/sync_render_payload.dart';
import '../../store/project_store.dart';
import '../asset_compression.dart';
import 'room_config.dart';

enum RoomConnectionStatus { disconnected, connecting, connected }

/// 把 gm_hub 的当前画面发布到会话台房间。
///
/// 画面变化后默认自动发布，也可手动触发：上传新增素材 -> 改写 assetUrl -> 发 stage:publish。
class RoomSession extends ChangeNotifier {
  RoomSession({required this.store}) {
    store.addListener(_onStoreChanged);
    store.audioListenable.addListener(_onAudioChanged);
    store.notesListenable.addListener(_onNotesChanged);
  }

  final ProjectStore store;

  RoomConfig _config = const RoomConfig();
  RoomConfig get config => _config;

  RoomConnectionStatus _status = RoomConnectionStatus.disconnected;
  RoomConnectionStatus get status => _status;

  bool _busy = false;
  bool get busy => _busy;

  String _message = '';
  String get message => _message;

  int _rev = 0;
  int get rev => _rev;

  int _online = 0;
  int get online => _online;

  List<Map<String, dynamic>> _characters = const [];
  List<Map<String, dynamic>> get characters => _characters;

  /// 房间内最近的骰点广播，供主机端骰子区展示
  final List<Map<String, dynamic>> _rolls = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> get rolls => List.unmodifiable(_rolls);

  /// 服务端分配的连接标识，用于过滤自己发布的骰点回显
  String? _pid;

  /// 网页发来的数值调整命令，交给 COC 面板队列下发给骰娘插件
  void Function(Map<String, dynamic> command)? onVarAdjust;

  /// 会话台新建房间或成功发布画面后触发，用于按需拉起主持人桌面端
  void Function()? onRoomPublished;

  WebSocket? _socket;
  Timer? _heartbeat;
  Completer<void>? _ready;
  bool _disposed = false;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);
  final Map<String, int> _uploadedAssets = <String, int>{};
  final Map<String, String> _hashByPath = <String, String>{};
  Timer? _publishDebounce;
  bool _publishQueued = false;
  String _lastSignature = '';
  Timer? _audioDebounce;
  Timer? _audioSyncTimer;
  bool _audioSyncBusy = false;
  bool _audioSyncQueued = false;
  String _lastAudioSignature = '';
  Timer? _notesDebounce;
  String _lastNotesText = '';
  int _notesRev = 0;
  bool _notesSyncReady = false;
  bool _applyingRemoteNotes = false;
  bool _localNotesDirty = false;
  final Map<String, Future<String?>> _audioAssetTasks =
      <String, Future<String?>>{};
  final Map<String, String> _preloadedAudio = <String, String>{};
  Timer? _audioWarmDebounce;
  bool _audioWarmBusy = false;
  bool _audioWarmQueued = false;
  String _lastPublishedLayersSignature = '';
  bool _applyingRemoteStage = false;
  Map<String, dynamic>? _whiteboardScene;
  Timer? _whiteboardSaveDebounce;

  static const int _maxFlowMessages = 60;
  static const int _maxFlowTextLength = 500;

  /// R2 生命周期为 30 天过期，本地上传记录提前 5 天失效，到期后重新上传刷新对象时间
  static const Duration _uploadCacheTtl = Duration(days: 25);

  String get _base => _config.server.replaceAll(RegExp(r'/+$'), '');

  // 玩家端显式带懒加载策略参数，避免后续默认策略变化影响玩家端
  String get playerUrl =>
      _pageUrl(_config.playerToken, '玩家', extra: const {'assetPolicy': 'lazy'});

  String get gmUrl => _pageUrl(_config.gmToken, '主持人');

  String _pageUrl(
    String token,
    String name, {
    Map<String, String> extra = const {},
  }) {
    if (_config.roomId.isEmpty || token.isEmpty) {
      return '';
    }
    final query = <String>[
      'token=${Uri.encodeQueryComponent(token)}',
      'name=${Uri.encodeQueryComponent(name)}',
      for (final entry in extra.entries)
        '${Uri.encodeQueryComponent(entry.key)}=${Uri.encodeQueryComponent(entry.value)}',
    ].join('&');
    return '$_base/r/${_config.roomId}?$query';
  }

  Future<void> loadConfig() async {
    _config = await RoomConfig.load();
    final now = DateTime.now().millisecondsSinceEpoch;
    final fresh = <String, int>{};
    _config.uploadedAssets.forEach((hash, uploadedAt) {
      if (now - uploadedAt <= _uploadCacheTtl.inMilliseconds) {
        fresh[hash] = uploadedAt;
      }
    });
    _uploadedAssets
      ..clear()
      ..addAll(fresh);
    if (fresh.length != _config.uploadedAssets.length) {
      _config = _config.copyWith(
        uploadedAssets: Map<String, int>.of(_uploadedAssets),
      );
      await _config.save();
    }
    _hashByPath
      ..clear()
      ..addAll(_config.assetHashes);
    _notify();
  }

  Future<void> updateConfig(RoomConfig config) async {
    if (config.roomId != _config.roomId) {
      _uploadedAssets.clear();
      _hashByPath.clear();
      _preloadedAudio.clear();
      _audioAssetTasks.clear();
      _lastSignature = '';
      _lastAudioSignature = '';
      _lastPublishedLayersSignature = '';
      _whiteboardScene = null;
    }
    _config = config.copyWith(
      uploadedAssets: Map<String, int>.of(_uploadedAssets),
      assetHashes: Map<String, String>.of(_hashByPath),
    );
    await _config.save();
    _notify();
  }

  /// 新建房间；[requestedRoomId] 非空时请求服务端使用该房间号。
  Future<void> createRoom({String requestedRoomId = ''}) async {
    if (_busy) return;
    _busy = true;
    _message = '建房中';
    _notify();
    try {
      final request = await _http.postUrl(Uri.parse('$_base/api/rooms'));
      final customRoomId = requestedRoomId.trim();
      if (customRoomId.isNotEmpty) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({'roomId': customRoomId}));
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      final data = jsonDecode(text) as Map<String, dynamic>;
      if (data['ok'] != true) {
        throw HttpException(data['error']?.toString() ?? '建房失败');
      }
      _uploadedAssets.clear();
      _hashByPath.clear();
      _lastSignature = '';
      _config = _config.copyWith(
        roomId: data['roomId'] as String,
        gmToken: data['gmToken'] as String,
        playerToken: data['playerToken'] as String,
        uploadedAssets: const <String, int>{},
        assetHashes: const <String, String>{},
      );
      await _config.save();
      _message = '已建房 ${_config.roomId}';
      onRoomPublished?.call();
    } catch (e) {
      _message = '建房失败：$e';
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> connect() async {
    await disconnect();
    _notesSyncReady = false;
    _notesRev = 0;
    if (!_config.ready) {
      _message = '请先新建房间，或确认服务地址与房间号';
      _notify();
      return;
    }

    _status = RoomConnectionStatus.connecting;
    _message = '连接中';
    _notify();

    try {
      final wsBase = _base.replaceFirst(RegExp('^http'), 'ws');
      final uri = Uri.parse(
        '$wsBase/ws',
      ).replace(queryParameters: {'room': _config.roomId});
      final socket = await WebSocket.connect(uri.toString());
      _socket = socket;

      final ready = Completer<void>();
      _ready = ready;

      socket.listen(
        (data) {
          if (data is String) {
            _handleMessage(data, ready);
          }
        },
        onDone: _handleClosed,
        onError: (Object _) => _handleClosed(),
        cancelOnError: true,
      );

      socket.add(
        jsonEncode({'t': 'hello', 'token': _config.gmToken, 'name': '主持人'}),
      );

      _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
        final current = _socket;
        if (current != null && current.readyState == WebSocket.open) {
          current.add('ping');
        }
      });

      await ready.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw TimeoutException('连接超时'),
      );
      debugPrint('[会话台] 已连接 ${_config.roomId}');
      _startAudioSync();
    } catch (e) {
      _message = '连接失败：$e';
      _status = RoomConnectionStatus.disconnected;
      await disconnect();
    }
  }

  Future<void> disconnect() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    _audioDebounce?.cancel();
    _audioDebounce = null;
    _audioWarmDebounce?.cancel();
    _audioWarmDebounce = null;
    _audioSyncTimer?.cancel();
    _audioSyncTimer = null;
    _lastAudioSignature = '';
    _notesDebounce?.cancel();
    _notesDebounce = null;
    _notesSyncReady = false;
    final socket = _socket;
    _socket = null;
    _ready = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {
        // 已断开
      }
    }
    _status = RoomConnectionStatus.disconnected;
    _notify();
  }

  /// 角色卡由外部（海豹插件 / 控制口）推入，GM 可手动同步到房间。
  void setCharacters(List<Map<String, dynamic>> characters) {
    _characters = characters;
    _message = '角色卡 ${characters.length} 人';
    _notify();
    if (_status == RoomConnectionStatus.connected) {
      unawaited(publishCharacters());
    }
  }

  /// 把 gm_hub 本地骰子结果发布到房间公开 feed。
  void publishLocalRoll(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final socket = _socket;
    if (socket == null || _status != RoomConnectionStatus.connected) {
      return;
    }
    socket.add(jsonEncode({'t': 'roll:publish', 'text': trimmed}));
  }

  Future<void> publishCharacters() async {
    if (_status != RoomConnectionStatus.connected) {
      await connect();
    }
    final socket = _socket;
    if (socket == null || _status != RoomConnectionStatus.connected) {
      return;
    }
    socket.add(jsonEncode({'t': 'characters', 'characters': _characters}));
    _message = '已同步角色卡 ${_characters.length} 人';
    _notify();
  }

  /// 发布当前画面。auto 为 true 时由画面变化触发，不主动建连。
  Future<void> publishCurrentStage({bool auto = false}) async {
    if (_busy) {
      _publishQueued = true;
      return;
    }
    _busy = true;
    if (!auto) {
      _notify();
    }

    try {
      if (_status != RoomConnectionStatus.connected) {
        if (auto) return;
        await connect();
      }
      final socket = _socket;
      if (socket == null || _status != RoomConnectionStatus.connected) {
        return;
      }

      final payload = SyncRenderPayload.fromStore(store).toMap();
      final render = payload['render'] as List<dynamic>? ?? const [];
      final items = <Map<String, dynamic>>[];
      final hashById = <String, String>{};
      final itemById = <String, Map<String, dynamic>>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      _uploadedAssets.removeWhere(
        (_, uploadedAt) => now - uploadedAt > _uploadCacheTtl.inMilliseconds,
      );
      var uploadIndex = 0;

      for (final raw in render) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final absolutePath = item.remove('assetAbsolutePath') as String?;
        item.remove('assetPath');
        final itemId = item['id']?.toString() ?? '';
        if (itemId.isNotEmpty) {
          itemById[itemId] = item;
        }

        if (item['type'] == 'image' && absolutePath != null) {
          final prepared = await _prepareImage(item, absolutePath);
          if (prepared == null) {
            item['assetUrl'] = null;
          } else {
            if (!_uploadedAssets.containsKey(prepared.hash)) {
              uploadIndex += 1;
              _message = '上传素材 $uploadIndex';
              _notify();
              await _uploadPrepared(prepared);
              _uploadedAssets[prepared.hash] =
                  DateTime.now().millisecondsSinceEpoch;
            }
            item['assetUrl'] = _assetUrlFor(prepared.hash);
            if (itemId.isNotEmpty) {
              hashById[itemId] = prepared.hash;
            }
          }
        } else {
          item['assetUrl'] = null;
        }
        items.add(item);
      }

      final stage = {
        'canvas': payload['canvas'],
        'outputScaleMode': payload['outputScaleMode'],
        'flowMessages': _flowForPublish(payload['flowMessages']),
        'items': items,
        'name': store.project.name,
        'layers': _layerTreeForPublish(itemById, hashById),
        'collapsedLayerGroups': store.project.uiState.collapsedGroupIds,
        'audio': _audioForPublish(),
      };
      final signature = jsonEncode(stage);
      _lastPublishedLayersSignature = jsonEncode(stage['layers']);
      if (signature == _lastSignature) {
        // 过期素材可能已重新上传，即使画面没变也要落盘上传记录
        if (uploadIndex > 0) {
          _config = _config.copyWith(
            uploadedAssets: Map<String, int>.of(_uploadedAssets),
            assetHashes: Map<String, String>.of(_hashByPath),
          );
          await _config.save();
        }
        _message = '画面无变化';
        if (!auto) {
          onRoomPublished?.call();
        }
        return;
      }

      socket.add(jsonEncode({'t': 'stage:publish', 'stage': stage}));
      _lastSignature = signature;
      _message = '已发布 ${items.length} 项';
      onRoomPublished?.call();
      debugPrint('[会话台] 已发送 stage: ${items.length} 项');

      _config = _config.copyWith(
        uploadedAssets: Map<String, int>.of(_uploadedAssets),
        assetHashes: Map<String, String>.of(_hashByPath),
      );
      await _config.save();
    } catch (e) {
      _message = '发布失败：$e';
      debugPrint('[会话台] 发布失败: $e');
    } finally {
      _busy = false;
      _notify();
      if (_publishQueued) {
        _publishQueued = false;
        unawaited(publishCurrentStage(auto: true));
      }
    }
  }

  /// BGM 曲目清单：同步源文件名与已知 hash，供会话台与网页侧展示和跟随
  Map<String, dynamic> _audioForPublish() {
    final audioState = store.project.audioState;
    final tracks = store.project.tracks
        .map((track) {
          final assetName = track.asset.trim().isEmpty
              ? ''
              : p.basename(track.asset);
          final hash = _cachedAudioHashFor(track.asset);
          return <String, dynamic>{
            'id': track.id,
            'name': track.name,
            if (track.tags.isNotEmpty) 'tags': track.tags,
            if (assetName.isNotEmpty) 'asset': assetName,
            if (hash != null && hash.isNotEmpty) 'assetHash': hash,
            'synced': hash != null && hash.isNotEmpty,
            if (track.bpm != null && track.bpm! > 0) 'bpm': track.bpm,
            if (track.loopStartMs != null) 'loopStartMs': track.loopStartMs,
            if (track.loopEndMs != null) 'loopEndMs': track.loopEndMs,
            if (track.loudnessDb != null) 'loudnessDb': track.loudnessDb,
          };
        })
        .toList(growable: false);
    return {
      'tracks': tracks,
      'currentTrackId': audioState.currentTrackId,
      'loop': audioState.loop,
      'volume': audioState.volume,
      'restEnabled': audioState.restEnabled,
    };
  }

  String? _cachedAudioHashFor(String sourcePath) {
    final path = sourcePath.trim();
    if (path.isEmpty) return null;
    final prefix = '$path|';
    for (final entry in _hashByPath.entries) {
      if (entry.key.startsWith(prefix)) {
        return entry.value;
      }
    }
    return null;
  }

  /// 随剧情快照一起上报图层树，供会话台右侧图层面板直接接管
  List<Map<String, dynamic>> _layerTreeForPublish(
    Map<String, Map<String, dynamic>> itemById,
    Map<String, String> hashById,
  ) {
    final root = store.project.root;
    final nodes = root.isGroup ? root.children : <NodeModel>[root];
    return nodes
        .map((node) => _serializeLayerNode(node, itemById, hashById))
        .toList(growable: false);
  }

  Map<String, dynamic> _serializeLayerNode(
    NodeModel node,
    Map<String, Map<String, dynamic>> itemById,
    Map<String, String> hashById,
  ) {
    final map = <String, dynamic>{
      'id': node.id,
      'type': node.type.name,
      'name': node.name,
      'visible': node.visible,
      'locked': node.locked,
      'opacity': node.opacity,
      'transform': node.transform.toJson(),
    };
    if (node.isGroup) {
      map['children'] = node.children
          .map((child) => _serializeLayerNode(child, itemById, hashById))
          .toList(growable: false);
      return map;
    }
    if (node.type == NodeType.image) {
      final hash = hashById[node.id];
      if (hash != null) {
        map['assetHash'] = hash;
      }
      final item = itemById[node.id];
      final baseWidth = (item?['baseWidth'] as num?)?.toDouble();
      final baseHeight = (item?['baseHeight'] as num?)?.toDouble();
      if (baseWidth != null && baseWidth > 0) {
        map['width'] = baseWidth;
      }
      if (baseHeight != null && baseHeight > 0) {
        map['height'] = baseHeight;
      }
      if (node.stretchToFill) {
        map['stretchToFill'] = true;
      }
      return map;
    }
    map['text'] = node.text ?? '';
    if (node.fontSize != null) {
      map['fontSize'] = node.fontSize;
    }
    if (node.textColorValue != null) {
      map['textColorValue'] = node.textColorValue;
    }
    return map;
  }

  /// 飘字只取最近一段，并截断超长文本，避免整帧快照被聊天记录撑爆。
  List<Map<String, dynamic>> _flowForPublish(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    final recent = raw.length > _maxFlowMessages
        ? raw.sublist(raw.length - _maxFlowMessages)
        : raw;
    final result = <Map<String, dynamic>>[];
    for (final item in recent) {
      if (item is! Map) continue;
      final text = item['text']?.toString() ?? '';
      result.add({
        'id': item['id']?.toString() ?? '',
        'text': text.length > _maxFlowTextLength
            ? text.substring(0, _maxFlowTextLength)
            : text,
        'colorValue': item['colorValue'],
      });
    }
    return result;
  }

  /// 按画面中的实际尺寸缩放后再上传；已上传过的同尺寸结果直接复用。
  Future<_PreparedAsset?> _prepareImage(
    Map<String, dynamic> item,
    String absolutePath,
  ) async {
    final file = File(absolutePath);
    if (!file.existsSync()) {
      return null;
    }
    final stat = file.statSync();
    final baseWidth = (item['baseWidth'] as num?)?.toDouble() ?? 0;
    final baseHeight = (item['baseHeight'] as num?)?.toDouble() ?? 0;
    final scale = (item['scale'] as num?)?.toDouble() ?? 1;

    final factor = (baseWidth > 0 && baseHeight > 0 && scale > 0)
        ? _imageHeadroom
        : 1.0;
    final targetWidth = (baseWidth * scale * factor).round().clamp(64, 3840);
    final targetHeight = (baseHeight * scale * factor).round().clamp(64, 3840);

    final key =
        '$absolutePath|${stat.size}|${stat.modified.millisecondsSinceEpoch}|${targetWidth}x$targetHeight|v2';
    final cachedHash = _hashByPath[key];
    if (cachedHash != null && _uploadedAssets.containsKey(cachedHash)) {
      return _PreparedAsset(
        hash: cachedHash,
        bytes: null,
        contentType: _contentTypeFor(absolutePath),
      );
    }

    final original = await file.readAsBytes();
    final lower = absolutePath.toLowerCase();
    final isPng = lower.endsWith('.png');
    final isJpeg = lower.endsWith('.jpg') || lower.endsWith('.jpeg');
    if (!isPng && !isJpeg) {
      final hash = sha256.convert(original).toString();
      _hashByPath[key] = hash;
      return _PreparedAsset(
        hash: hash,
        bytes: original,
        contentType: _contentTypeFor(absolutePath),
      );
    }

    final scaled = await Isolate.run(
      () => scaleImageBytes(original, targetWidth, targetHeight, isPng),
    );
    final hash = sha256.convert(scaled.bytes).toString();
    _hashByPath[key] = hash;
    return _PreparedAsset(
      hash: hash,
      bytes: scaled.bytes,
      contentType: ContentType.parse(scaled.contentType),
    );
  }

  Future<void> _uploadPrepared(_PreparedAsset asset) async {
    await _uploadAssetBytes(asset.hash, asset.bytes!, asset.contentType);
  }

  Future<void> _uploadAssetBytes(
    String hash,
    Uint8List bytes,
    ContentType contentType,
  ) async {
    final request = await _http.putUrl(
      Uri.parse('$_base/asset/${_config.roomId}/$hash'),
    );
    request.headers.set('x-gm-token', _config.gmToken);
    request.headers.contentType = contentType;
    request.add(bytes);
    final response = await request.close();
    await response.drain<void>();
    debugPrint(
      '[会话台] 素材 $hash ${bytes.length ~/ 1024}KB -> ${response.statusCode}',
    );
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('素材上传失败(${response.statusCode})');
    }
  }

  String _assetUrlFor(String hash) {
    final token = _config.playerToken.isNotEmpty
        ? _config.playerToken
        : _config.gmToken;
    return '$_base/asset/${_config.roomId}/$hash?token=$token';
  }

  void _onStoreChanged() {
    if (_status != RoomConnectionStatus.connected) return;
    if (_applyingRemoteStage) return;
    _publishDebounce?.cancel();
    _publishDebounce = Timer(const Duration(milliseconds: 250), () {
      _publishDebounce = null;
      unawaited(publishCurrentStage(auto: true));
    });
    _scheduleWarmAudioAssets();
  }

  /// 网页端通过 stage:publish 修改图层后，回写到本地项目并自动保存源文件
  Future<void> _maybeApplyRemoteStage(dynamic rawStage) async {
    if (rawStage is! Map) return;
    final stage = rawStage.cast<String, dynamic>();
    final layers = stage['layers'];
    if (layers is! List) return;
    final layersSignature = jsonEncode(layers);
    if (_applyingRemoteStage ||
        layersSignature == _lastPublishedLayersSignature) {
      return;
    }
    _applyingRemoteStage = true;
    try {
      final changed = await store.applyRemoteStageLayers(
        layers,
        fetchAsset: _fetchRoomAsset,
      );
      if (changed) {
        _lastPublishedLayersSignature = layersSignature;
        debugPrint('[会话台] 已把网页图层操作写回本地项目');
      }
    } catch (e) {
      debugPrint('[会话台] 同步网页图层操作失败: $e');
    } finally {
      _applyingRemoteStage = false;
    }
  }

  Future<List<int>?> _fetchRoomAsset(String hash) async {
    final value = hash.trim();
    if (value.isEmpty || _config.roomId.isEmpty) return null;
    final token = _config.playerToken.isNotEmpty
        ? _config.playerToken
        : _config.gmToken;
    try {
      final uri = Uri.parse('$_base/asset/${_config.roomId}/$value').replace(
        queryParameters: {'token': token},
      );
      final request = await _http.getUrl(uri);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return null;
      }
      final chunks = <int>[];
      await for (final chunk in response) {
        chunks.addAll(chunk);
      }
      return chunks.isEmpty ? null : chunks;
    } catch (_) {
      return null;
    }
  }

  void _applyWhiteboardScene(Map<String, dynamic> message) {
    final scene = <String, dynamic>{
      'rev': (message['rev'] as num?)?.toInt() ?? 0,
      'elements': message['elements'] is List ? message['elements'] : const [],
      'appState': message['appState'] is Map
          ? Map<String, dynamic>.from(message['appState'] as Map)
          : <String, dynamic>{},
      'files': message['files'] is List ? message['files'] : const [],
      if (message['updatedAt'] != null) 'updatedAt': message['updatedAt'],
    };
    _whiteboardScene = scene;
    _whiteboardSaveDebounce?.cancel();
    _whiteboardSaveDebounce = null;
    final saved = store.updateWhiteboard(scene);
    if (saved) {
      debugPrint('[会话台] 白板场景已写入本地项目');
    }
  }

  void _mergeWhiteboardUpdate(Map<String, dynamic> message) {
    final current =
        _whiteboardScene ??
        <String, dynamic>{
          'rev': 0,
          'elements': <dynamic>[],
          'appState': <String, dynamic>{},
          'files': <dynamic>[],
        };
    final elementMap = <String, dynamic>{};
    final existingElements = current['elements'];
    if (existingElements is List) {
      for (final item in existingElements) {
        if (item is Map && item['id'] != null) {
          elementMap[item['id'].toString()] = item;
        }
      }
    }
    final incomingElements = message['elements'];
    if (incomingElements is List) {
      for (final item in incomingElements) {
        if (item is Map && item['id'] != null) {
          elementMap[item['id'].toString()] = item;
        }
      }
    }
    var elements = elementMap.values.toList();
    final order = message['order'];
    if (order is List) {
      final used = <String>{};
      final ordered = <dynamic>[];
      for (final rawId in order) {
        final id = rawId.toString();
        final item = elementMap[id];
        if (item != null && used.add(id)) ordered.add(item);
      }
      for (final entry in elementMap.entries) {
        if (!used.contains(entry.key)) ordered.add(entry.value);
      }
      elements = ordered;
    }
    final appState = <String, dynamic>{};
    final existingAppState = current['appState'];
    if (existingAppState is Map) {
      appState.addAll(existingAppState.cast<String, dynamic>());
    }
    final incomingAppState = message['appState'];
    if (incomingAppState is Map) {
      appState.addAll(incomingAppState.cast<String, dynamic>());
    }
    final fileMap = <String, dynamic>{};
    final existingFiles = current['files'];
    if (existingFiles is List) {
      for (final file in existingFiles) {
        if (file is Map && file['id'] != null) {
          fileMap[file['id'].toString()] = file;
        }
      }
    }
    final incomingFiles = message['files'];
    if (incomingFiles is List) {
      for (final file in incomingFiles) {
        if (file is Map && file['id'] != null) {
          fileMap[file['id'].toString()] = file;
        }
      }
    }
    _whiteboardScene = <String, dynamic>{
      'rev':
          (message['rev'] as num?)?.toInt() ??
          ((current['rev'] as num?)?.toInt() ?? 0) + 1,
      'elements': elements,
      'appState': appState,
      'files': fileMap.values.toList(),
    };
    _whiteboardSaveDebounce?.cancel();
    _whiteboardSaveDebounce = Timer(const Duration(milliseconds: 400), () {
      _whiteboardSaveDebounce = null;
      store.updateWhiteboard(_whiteboardScene);
    });
  }

  void _flushWhiteboardSave() {
    _whiteboardSaveDebounce?.cancel();
    _whiteboardSaveDebounce = null;
    if (_whiteboardScene != null) {
      store.updateWhiteboard(_whiteboardScene);
    }
  }

  /// 房间还没有白板但本地项目里有白板时，把本地白板推回房间完成双向同步
  void _maybeRestoreWhiteboard() {
    final local = store.project.whiteboard;
    if (local == null) return;
    final elements = local['elements'];
    if (elements is! List || elements.isEmpty) return;
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    socket.add(
      jsonEncode({
        't': 'whiteboard:publish',
        'elements': elements,
        'appState': local['appState'] is Map
            ? local['appState']
            : <String, dynamic>{},
        'files': local['files'] is List ? local['files'] : <dynamic>[],
      }),
    );
    debugPrint('[会话台] 本地白板已推送到房间');
  }

  /// 备注双向同步：网页端修改写入房间，gm_hub 收到后更新本地备注区；
  /// gm_hub 本地修改也会去抖回传房间，保存到项目文件。
  void _onNotesChanged() {
    if (_applyingRemoteNotes) return;
    final text = store.notesText;
    if (_lastNotesText == text) return;
    _lastNotesText = text;
    _localNotesDirty = true;
    if (!_notesSyncReady) return;
    _notesDebounce?.cancel();
    _notesDebounce = Timer(const Duration(milliseconds: 280), () {
      _notesDebounce = null;
      _sendNotes(_lastNotesText);
    });
  }

  void _handleRemoteNotes(Map<String, dynamic> message) {
    final text =
        message['text']?.toString() ?? message['value']?.toString() ?? '';
    final updatedAt = (message['updatedAt'] as num?)?.toInt() ?? 0;
    _notesRev = (message['rev'] as num?)?.toInt() ?? _notesRev;
    _notesSyncReady = true;
    if (_localNotesDirty && store.notesText != text) {
      // 离线期间在 gm_hub 改过备注时，以本地最新输入为准回传
      _sendNotes(store.notesText);
      _notify();
      return;
    }
    if (text.isEmpty && updatedAt == 0 && store.notesText.trim().isNotEmpty) {
      // 房间还没保存过备注，把项目里已有的备注推到房间
      _sendNotes(store.notesText);
      _notify();
      return;
    }
    if (text != store.notesText) {
      _applyingRemoteNotes = true;
      try {
        store.updateNotesText(text);
      } finally {
        _applyingRemoteNotes = false;
      }
    }
    _lastNotesText = text;
    _localNotesDirty = false;
    _notify();
  }

  void _sendNotes(String text) {
    final socket = _socket;
    if (socket == null ||
        _status != RoomConnectionStatus.connected ||
        socket.readyState != WebSocket.open) {
      return;
    }
    // 双向同步标准：sync:set + baseRev，与网页端共用同一同步槽协议
    socket.add(
      jsonEncode({
        't': 'sync:set',
        'key': 'notes',
        'value': text,
        'baseRev': _notesRev,
      }),
    );
    _localNotesDirty = false;
  }

  double? _currentTrackLoudnessDb() {
    final trackId = store.project.audioState.currentTrackId;
    if (trackId == null) return null;
    for (final track in store.project.tracks) {
      if (track.id == trackId) return track.loudnessDb;
    }
    return null;
  }

  /// 音频状态变化时去抖同步；曲目与播放参数没变的通知直接跳过
  void _onAudioChanged() {
    if (_status != RoomConnectionStatus.connected) return;
    final audio = store.project.audioState;
    final loudness = _currentTrackLoudnessDb();
    final signature =
        '${audio.currentTrackId ?? ''}|${audio.isPlaying}|${audio.loop}|${audio.volume.toStringAsFixed(3)}|${audio.restEnabled}|${loudness?.toStringAsFixed(2) ?? "-"}';
    if (signature == _lastAudioSignature) return;
    _lastAudioSignature = signature;
    _audioDebounce?.cancel();
    _audioDebounce = Timer(const Duration(milliseconds: 150), () {
      _audioDebounce = null;
      unawaited(_pushAudioState());
    });
  }

  void _startAudioSync() {
    _audioSyncTimer?.cancel();
    _audioDebounce?.cancel();
    _audioDebounce = null;
    _lastAudioSignature = '';
    unawaited(_pushAudioState());
    _scheduleWarmAudioAssets();
    _audioSyncTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_status != RoomConnectionStatus.connected) return;
      if (!store.project.audioState.isPlaying) return;
      unawaited(_pushAudioState());
    });
  }

  void _scheduleWarmAudioAssets() {
    if (_status != RoomConnectionStatus.connected) return;
    _audioWarmDebounce?.cancel();
    _audioWarmDebounce = Timer(const Duration(milliseconds: 800), () {
      _audioWarmDebounce = null;
      unawaited(_warmAllAudioAssets());
    });
  }

  /// 后台把所有 BGM 曲目压缩上传到 R2，并刷新剧情快照里的 assetHash，供玩家端按需缓存
  Future<void> _warmAllAudioAssets() async {
    if (_audioWarmBusy) {
      _audioWarmQueued = true;
      return;
    }
    if (_status != RoomConnectionStatus.connected) return;
    _audioWarmBusy = true;
    try {
      final tracks = List<AudioTrackModel>.of(store.project.tracks);
      var uploadedAny = false;
      var done = 0;
      for (final track in tracks) {
        if (_status != RoomConnectionStatus.connected) return;
        final path = track.asset.trim();
        if (path.isEmpty) continue;
        done += 1;
        if (_cachedAudioHashFor(path) != null) continue;
        final hash = await _ensureAudioAsset(path);
        if (hash != null && hash.isNotEmpty) {
          uploadedAny = true;
          _message = '缓存 BGM $done/${tracks.length}';
          _notify();
        }
      }
      if (uploadedAny && _status == RoomConnectionStatus.connected) {
        _message = 'BGM 资源已缓存';
        await publishCurrentStage(auto: true);
        _notify();
      }
    } catch (e) {
      debugPrint('[会话台] 预热 BGM 资源失败: $e');
    } finally {
      _audioWarmBusy = false;
      if (_audioWarmQueued && _status == RoomConnectionStatus.connected) {
        _audioWarmQueued = false;
        _scheduleWarmAudioAssets();
      }
    }
  }

  /// 把当前 BGM 曲目压缩上传到 R2，并把播放状态同步给房间里的玩家端
  Future<void> _pushAudioState() async {
    if (_audioSyncBusy) {
      _audioSyncQueued = true;
      return;
    }
    if (_status != RoomConnectionStatus.connected) return;
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return;
    _audioSyncBusy = true;
    try {
      final audio = store.project.audioState;
      AudioTrackModel? track;
      for (final item in store.project.tracks) {
        if (item.id == audio.currentTrackId) {
          track = item;
          break;
        }
      }
      var assetHash = '';
      if (track != null && track.asset.trim().isNotEmpty) {
        assetHash = await _ensureAudioAsset(track.asset) ?? '';
      }

      // 压缩上传期间可能已经切歌，按最新状态重新对齐资源
      final latestAudio = store.project.audioState;
      AudioTrackModel? latestTrack;
      for (final item in store.project.tracks) {
        if (item.id == latestAudio.currentTrackId) {
          latestTrack = item;
          break;
        }
      }
      if (latestTrack != null && latestTrack.id != track?.id) {
        assetHash = latestTrack.asset.trim().isEmpty
            ? ''
            : (await _ensureAudioAsset(latestTrack.asset) ?? '');
      }
      final position = await store.getAudioPosition();
      final preload = <Map<String, String>>[];
      for (final entry in _preloadedAudio.entries) {
        if (entry.key == assetHash) continue;
        preload.add({'assetHash': entry.key, 'name': entry.value});
        if (preload.length >= 2) break;
      }
      final trackBpm = latestTrack?.bpm;
      final trackLoopStartMs = latestTrack?.loopStartMs;
      final trackLoopEndMs = latestTrack?.loopEndMs;
      final trackLoudnessDb = latestTrack?.loudnessDb;
      final payload = <String, dynamic>{
        't': 'audio:state',
        'trackId': latestTrack?.id ?? latestAudio.currentTrackId ?? '',
        'name': latestTrack?.name ?? '',
        'assetHash': assetHash,
        'playing': latestAudio.isPlaying,
        'positionMs': position.inMilliseconds,
        'loop': latestAudio.loop,
        'volume': latestAudio.volume,
        'restEnabled': latestAudio.restEnabled,
        'restPlayedMs': store.restPlayed.inMilliseconds,
        if (trackBpm != null && trackBpm > 0) 'bpm': trackBpm,
        if (trackLoopStartMs != null) 'loopStartMs': trackLoopStartMs,
        if (trackLoopEndMs != null) 'loopEndMs': trackLoopEndMs,
        if (trackLoudnessDb != null) 'loudnessDb': trackLoudnessDb,
        'preload': preload,
      };
      _lastAudioSignature =
          '${payload['trackId']}|${latestAudio.isPlaying}|${latestAudio.loop}|${latestAudio.volume.toStringAsFixed(3)}|${latestAudio.restEnabled}|${trackLoudnessDb?.toStringAsFixed(2) ?? "-"}';
      final current = _socket;
      if (current == null ||
          current.readyState != WebSocket.open ||
          _status != RoomConnectionStatus.connected) {
        return;
      }
      current.add(jsonEncode(payload));
      debugPrint(
        '[会话台] BGM ${payload['name']} ${latestAudio.isPlaying ? '播放' : '暂停'} '
        '${position.inMilliseconds}ms hash=${assetHash.isEmpty ? '-' : assetHash.substring(0, 8)}',
      );

      // 后台预热下一首，完成后随下一次状态同步带给玩家端静默缓存
      final activeTrack = latestTrack;
      if (activeTrack != null && latestAudio.isPlaying) {
        final tracks = store.project.tracks;
        final index = tracks.indexWhere((item) => item.id == activeTrack.id);
        if (index >= 0 && tracks.length > 1) {
          final next = tracks[(index + 1) % tracks.length];
          if (next.id != activeTrack.id && next.asset.trim().isNotEmpty) {
            unawaited(_preloadTrack(next));
          }
        }
      }
    } catch (e) {
      debugPrint('[会话台] BGM 状态同步失败: $e');
    } finally {
      _audioSyncBusy = false;
      if (_audioSyncQueued) {
        _audioSyncQueued = false;
        unawaited(_pushAudioState());
      }
    }
  }

  Future<void> _preloadTrack(AudioTrackModel track) async {
    try {
      final hash = await _ensureAudioAsset(track.asset);
      if (hash == null || hash.isEmpty) return;
      if (!_preloadedAudio.containsKey(hash)) {
        if (_preloadedAudio.length >= 2) {
          _preloadedAudio.remove(_preloadedAudio.keys.first);
        }
        _preloadedAudio[hash] = track.name;
      }
    } catch (_) {
      // 预热失败不影响当前播放
    }
  }

  Future<String?> _ensureAudioAsset(String sourcePath) async {
    final path = sourcePath.trim();
    if (path.isEmpty) return null;
    final pending = _audioAssetTasks[path];
    if (pending != null) return pending;
    final task = _prepareAndUploadAudio(path);
    _audioAssetTasks[path] = task;
    try {
      return await task;
    } finally {
      _audioAssetTasks.remove(path);
    }
  }

  Future<String?> _prepareAndUploadAudio(String sourcePath) async {
    final file = File(sourcePath);
    if (!file.existsSync()) return null;
    final stat = file.statSync();
    final key =
        '$sourcePath|${stat.size}|${stat.modified.millisecondsSinceEpoch}|audio-mp3-128-v1';
    final cachedHash = _hashByPath[key];
    if (cachedHash != null && _uploadedAssets.containsKey(cachedHash)) {
      return cachedHash;
    }
    final compressed = await compressAudioToMp3(sourcePath);
    final bytes = compressed ?? await file.readAsBytes();
    if (bytes.isEmpty) return null;
    final hash = sha256.convert(bytes).toString();
    final contentType = compressed != null
        ? ContentType('audio', 'mpeg')
        : _audioContentType(sourcePath);
    if (!_uploadedAssets.containsKey(hash)) {
      await _uploadAssetBytes(hash, bytes, contentType);
      _uploadedAssets[hash] = DateTime.now().millisecondsSinceEpoch;
    }
    _hashByPath[key] = hash;
    _config = _config.copyWith(
      uploadedAssets: Map<String, int>.of(_uploadedAssets),
      assetHashes: Map<String, String>.of(_hashByPath),
    );
    await _config.save();
    return hash;
  }

  ContentType _audioContentType(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.wav')) return ContentType('audio', 'wav');
    if (lower.endsWith('.m4a')) return ContentType('audio', 'mp4');
    if (lower.endsWith('.aac')) return ContentType('audio', 'aac');
    if (lower.endsWith('.ogg') || lower.endsWith('.opus')) {
      return ContentType('audio', 'ogg');
    }
    if (lower.endsWith('.flac')) return ContentType('audio', 'flac');
    return ContentType('audio', 'mpeg');
  }

  void _handleMessage(String raw, Completer<void> ready) {
    if (raw == 'pong') return;
    Map<String, dynamic>? message;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        message = decoded.cast<String, dynamic>();
      }
    } catch (_) {
      return;
    }
    if (message == null) return;

    switch (message['t']) {
      case 'welcome':
        _status = RoomConnectionStatus.connected;
        _rev = (message['rev'] as num?)?.toInt() ?? 0;
        final players = message['players'];
        _online = players is List ? players.length : 0;
        final characters = message['characters'];
        // 本地已推入角色卡时不覆盖，避免重连把待同步的数据清空
        if (characters is List && _characters.isEmpty) {
          _characters = characters
              .whereType<Map>()
              .map((item) => item.cast<String, dynamic>())
              .toList(growable: false);
        }
        final rolls = message['rolls'];
        if (rolls is List) {
          _rolls
            ..clear()
            ..addAll(
              rolls.whereType<Map>().map(
                (item) => item.cast<String, dynamic>(),
              ),
            );
        }
        final you = message['you'];
        if (you is Map) {
          _pid = you['id']?.toString();
        }
        final sync = message['sync'];
        if (sync is Map && sync['notes'] is Map) {
          _handleRemoteNotes(
            (sync['notes'] as Map).cast<String, dynamic>(),
          );
        }
        // 服务端没有画面时清掉本地签名，确保下一次能重新发布
        if (message['stage'] == null) {
          _lastSignature = '';
        }
        _message = '已连接';
        _notify();
        if (!ready.isCompleted) {
          ready.complete();
        }
        if (message['hasWhiteboard'] != true) {
          _maybeRestoreWhiteboard();
        }
        break;
      case 'notes':
        _handleRemoteNotes(message);
        break;
      case 'sync':
        if (message['key']?.toString() == 'notes') {
          _handleRemoteNotes(message);
        }
        break;
      case 'presence':
        final players = message['players'];
        if (players is List) {
          _online = players.length;
          _notify();
        }
        break;
      case 'stage':
      case 'snapshot':
        _rev = (message['rev'] as num?)?.toInt() ?? _rev;
        unawaited(_maybeApplyRemoteStage(message['stage']));
        _notify();
        break;
      case 'whiteboard':
        _applyWhiteboardScene(message);
        break;
      case 'whiteboard:update':
        _mergeWhiteboardUpdate(message);
        break;
      case 'characters':
        final characters = message['characters'];
        if (characters is List) {
          _characters = characters
              .whereType<Map>()
              .map((item) => item.cast<String, dynamic>())
              .toList(growable: false);
          _notify();
        }
        break;
      case 'roll':
        final roll = message['roll'];
        if (roll is Map) {
          final playerId = roll['playerId']?.toString();
          // 自己发布到房间的本地骰点已经在本地展示过，避免重复
          if (_pid != null && playerId == _pid) {
            break;
          }
          _rolls.add(roll.cast<String, dynamic>());
          if (_rolls.length > 50) {
            _rolls.removeAt(0);
          }
          _notify();
        }
        break;
      case 'rolls:cleared':
        _rolls.clear();
        _notify();
        break;
      case 'character:adjust':
        onVarAdjust?.call(message);
        break;
      case 'error':
        _message = message['message']?.toString() ?? '服务端错误';
        _notify();
        break;
    }
  }

  void _handleClosed() {
    _socket = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _audioDebounce?.cancel();
    _audioDebounce = null;
    _audioWarmDebounce?.cancel();
    _audioWarmDebounce = null;
    _audioSyncTimer?.cancel();
    _audioSyncTimer = null;
    _lastAudioSignature = '';
    _flushWhiteboardSave();
    if (_status != RoomConnectionStatus.disconnected) {
      _status = RoomConnectionStatus.disconnected;
      _message = '连接已断开';
      _notify();
    }
    final ready = _ready;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(StateError('连接已断开'));
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(_onStoreChanged);
    store.audioListenable.removeListener(_onAudioChanged);
    store.notesListenable.removeListener(_onNotesChanged);
    _publishDebounce?.cancel();
    _audioDebounce?.cancel();
    _audioWarmDebounce?.cancel();
    _audioSyncTimer?.cancel();
    _notesDebounce?.cancel();
    _whiteboardSaveDebounce?.cancel();
    _heartbeat?.cancel();
    _socket?.close();
    _http.close(force: true);
    super.dispose();
  }
}

// 相对画面尺寸的余量：覆盖 1.25x 缩放，避免为 4K 准备冗余像素
const double _imageHeadroom = 1.25;

class _PreparedAsset {
  const _PreparedAsset({
    required this.hash,
    required this.bytes,
    required this.contentType,
  });

  final String hash;
  final Uint8List? bytes;
  final ContentType contentType;
}

ContentType _contentTypeFor(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.png')) return ContentType('image', 'png');
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
    return ContentType('image', 'jpeg');
  }
  if (lower.endsWith('.webp')) return ContentType('image', 'webp');
  if (lower.endsWith('.gif')) return ContentType('image', 'gif');
  return ContentType.binary;
}
