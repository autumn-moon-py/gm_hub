import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../output/sync_render_payload.dart';
import '../../store/project_store.dart';
import 'room_config.dart';

enum RoomConnectionStatus { disconnected, connecting, connected }

/// 把 gm_hub 的当前画面发布到会话台房间。
///
/// 只做手动发布：上传新增素材 -> 改写 assetUrl -> 发 stage:publish。
class RoomSession extends ChangeNotifier {
  RoomSession({required this.store}) {
    store.addListener(_onStoreChanged);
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

  WebSocket? _socket;
  Timer? _heartbeat;
  Completer<void>? _ready;
  bool _disposed = false;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);
  final Set<String> _uploadedHashes = <String>{};
  final Map<String, String> _hashByPath = <String, String>{};
  Timer? _publishDebounce;
  bool _publishQueued = false;
  String _lastSignature = '';

  static const int _maxFlowMessages = 60;
  static const int _maxFlowTextLength = 500;

  String get _base => _config.server.replaceAll(RegExp(r'/+$'), '');

  String get playerUrl {
    if (_config.roomId.isEmpty || _config.playerToken.isEmpty) {
      return '';
    }
    final webBase = _config.webBase.replaceAll(RegExp(r'/+$'), '');
    final name = Uri.encodeQueryComponent('玩家');
    return '$webBase/r/${_config.roomId}?token=${_config.playerToken}&name=$name';
  }

  Future<void> loadConfig() async {
    _config = await RoomConfig.load();
    _uploadedHashes
      ..clear()
      ..addAll(_config.uploadedHashes);
    _hashByPath
      ..clear()
      ..addAll(_config.assetHashes);
    _notify();
  }

  Future<void> updateConfig(RoomConfig config) async {
    if (config.roomId != _config.roomId) {
      _uploadedHashes.clear();
      _hashByPath.clear();
      _lastSignature = '';
    }
    _config = config.copyWith(
      uploadedHashes: _uploadedHashes.toList(),
      assetHashes: Map<String, String>.of(_hashByPath),
    );
    await _config.save();
    _notify();
  }

  Future<void> createRoom() async {
    if (_busy) return;
    _busy = true;
    _message = '建房中';
    _notify();
    try {
      final request = await _http.postUrl(Uri.parse('$_base/api/rooms'));
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      final data = jsonDecode(text) as Map<String, dynamic>;
      if (data['ok'] != true) {
        throw HttpException(data['error']?.toString() ?? '建房失败');
      }
      _uploadedHashes.clear();
      _hashByPath.clear();
      _lastSignature = '';
      _config = _config.copyWith(
        roomId: data['roomId'] as String,
        gmToken: data['gmToken'] as String,
        playerToken: data['playerToken'] as String,
        uploadedHashes: const <String>[],
        assetHashes: const <String, String>{},
      );
      await _config.save();
      _message = '已建房 ${_config.roomId}';
    } catch (e) {
      _message = '建房失败：$e';
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> connect() async {
    await disconnect();
    if (!_config.ready) {
      _message = '请先填写服务地址、房间号与 GM 凭证';
      _notify();
      return;
    }

    _status = RoomConnectionStatus.connecting;
    _message = '连接中';
    _notify();

    try {
      final wsBase = _base.replaceFirst(RegExp('^http'), 'ws');
      final uri = Uri.parse('$wsBase/ws').replace(
        queryParameters: {'room': _config.roomId},
      );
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
        jsonEncode({'t': 'hello', 'token': _config.gmToken, 'name': 'GM'}),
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
    } catch (e) {
      _message = '连接失败：$e';
      _status = RoomConnectionStatus.disconnected;
      await disconnect();
    }
  }

  Future<void> disconnect() async {
    _heartbeat?.cancel();
    _heartbeat = null;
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
    if (_config.autoPublish && _status == RoomConnectionStatus.connected) {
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
    socket.add(
      jsonEncode({'t': 'characters', 'characters': _characters}),
    );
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
      var uploadIndex = 0;

      for (final raw in render) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final absolutePath = item.remove('assetAbsolutePath') as String?;
        item.remove('assetPath');

        if (item['type'] == 'image' && absolutePath != null) {
          final prepared = await _prepareImage(item, absolutePath);
          if (prepared == null) {
            item['assetUrl'] = null;
          } else {
            if (!_uploadedHashes.contains(prepared.hash)) {
              uploadIndex += 1;
              _message = '上传素材 $uploadIndex';
              _notify();
              await _uploadPrepared(prepared);
              _uploadedHashes.add(prepared.hash);
            }
            item['assetUrl'] = _assetUrlFor(prepared.hash);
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
      };
      final signature = jsonEncode(stage);
      if (signature == _lastSignature) {
        _message = '画面无变化';
        return;
      }

      socket.add(jsonEncode({'t': 'stage:publish', 'stage': stage}));
      _lastSignature = signature;
      _message = '已发布 ${items.length} 项';
      debugPrint('[会话台] 已发送 stage: ${items.length} 项');

      _config = _config.copyWith(
        uploadedHashes: _uploadedHashes.toList(),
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
    if (cachedHash != null && _uploadedHashes.contains(cachedHash)) {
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
      () => _scaleImageBytes(original, targetWidth, targetHeight, isPng),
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
    final request = await _http.putUrl(
      Uri.parse('$_base/asset/${_config.roomId}/${asset.hash}'),
    );
    request.headers.set('x-gm-token', _config.gmToken);
    request.headers.contentType = asset.contentType;
    request.add(asset.bytes!);
    final response = await request.close();
    await response.drain<void>();
    debugPrint(
      '[会话台] 素材 ${asset.hash} ${asset.bytes!.length ~/ 1024}KB -> ${response.statusCode}',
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
    if (!_config.autoPublish) return;
    if (_status != RoomConnectionStatus.connected) return;
    _publishDebounce?.cancel();
    _publishDebounce = Timer(const Duration(milliseconds: 250), () {
      _publishDebounce = null;
      unawaited(publishCurrentStage(auto: true));
    });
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
              rolls
                  .whereType<Map>()
                  .map((item) => item.cast<String, dynamic>()),
            );
        }
        final you = message['you'];
        if (you is Map) {
          _pid = you['id']?.toString();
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
        _notify();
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
    _publishDebounce?.cancel();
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

class _ScaledBytes {
  const _ScaledBytes(this.bytes, this.contentType);

  final Uint8List bytes;
  final String contentType;
}

/// 在 isolate 中按目标尺寸缩放并重新编码；不放大，编码后更大时保留原图。
/// 不透明图片统一转 JPEG，照片类背景体积通常只有原 PNG 的十分之一。
_ScaledBytes _scaleImageBytes(
  Uint8List original,
  int targetWidth,
  int targetHeight,
  bool isPng,
) {
  final decoded = img.decodeImage(original);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return _ScaledBytes(original, isPng ? 'image/png' : 'image/jpeg');
  }
  final ratio = math.min(
    targetWidth / decoded.width,
    targetHeight / decoded.height,
  );
  // 尺寸已经合适时不缩放，但仍尝试重编码：不透明大 PNG 转 JPEG 通常小一个数量级
  final resized = (!ratio.isFinite || ratio >= 0.95)
      ? decoded
      : img.copyResize(
          decoded,
          width: math.max(1, (decoded.width * ratio).round()),
          height: math.max(1, (decoded.height * ratio).round()),
          interpolation: img.Interpolation.linear,
        );
  final keepAlpha = _hasAlpha(resized);
  // WebP 对照片与带透明贴图都明显更小，作为首选；再与 PNG/JPEG 取更小者
  final webp = img.encodeWebP(resized, lossless: false, quality: 82);
  var best = Uint8List.fromList(webp);
  var contentType = 'image/webp';
  final fallback = keepAlpha
      ? img.encodePng(resized, level: 6)
      : img.encodeJpg(resized, quality: 90);
  if (fallback.length < best.length) {
    best = Uint8List.fromList(fallback);
    contentType = keepAlpha ? 'image/png' : 'image/jpeg';
  }
  if (best.length >= original.length) {
    return _ScaledBytes(original, isPng ? 'image/png' : 'image/jpeg');
  }
  return _ScaledBytes(best, contentType);
}

// 隔行采样即可判断是否含透明通道，避免全量遍历
bool _hasAlpha(img.Image image) {
  if (image.numChannels < 4) {
    return false;
  }
  for (var y = 0; y < image.height; y += 2) {
    for (var x = 0; x < image.width; x += 2) {
      if (image.getPixel(x, y).a < 255) {
        return true;
      }
    }
  }
  return false;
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
