import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 会话台连接配置，落在用户目录，不写进项目文件。
class RoomConfig {
  const RoomConfig({
    this.server = defaultServer,
    this.webBase = defaultWebBase,
    this.roomId = '',
    this.gmToken = '',
    this.playerToken = '',
    this.autoPublish = true,
    this.uploadedHashes = const <String>[],
    this.assetHashes = const <String, String>{},
  });

  static const String defaultServer = 'http://127.0.0.1:8788';
  static const String defaultWebBase = 'http://localhost:5173';

  final String server;
  final String webBase;
  final String roomId;
  final String gmToken;
  final String playerToken;
  final bool autoPublish;

  /// 当前房间已上传过的素材 hash，重启后免于重复上传
  final List<String> uploadedHashes;

  /// 素材处理缓存：路径+尺寸 -> hash，重启后免于重新缩放编码
  final Map<String, String> assetHashes;

  bool get ready =>
      server.isNotEmpty && roomId.isNotEmpty && gmToken.isNotEmpty;

  RoomConfig copyWith({
    String? server,
    String? webBase,
    String? roomId,
    String? gmToken,
    String? playerToken,
    bool? autoPublish,
    List<String>? uploadedHashes,
    Map<String, String>? assetHashes,
  }) {
    return RoomConfig(
      server: server ?? this.server,
      webBase: webBase ?? this.webBase,
      roomId: roomId ?? this.roomId,
      gmToken: gmToken ?? this.gmToken,
      playerToken: playerToken ?? this.playerToken,
      autoPublish: autoPublish ?? this.autoPublish,
      uploadedHashes: uploadedHashes ?? this.uploadedHashes,
      assetHashes: assetHashes ?? this.assetHashes,
    );
  }

  Map<String, Object?> toJson() => {
    'server': server,
    'webBase': webBase,
    'roomId': roomId,
    'gmToken': gmToken,
    'playerToken': playerToken,
    'autoPublish': autoPublish,
    'uploadedHashes': uploadedHashes,
    'assetHashes': assetHashes,
  };

  static RoomConfig fromJson(Map<String, dynamic> json) {
    String text(String key, String fallback) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
      return fallback;
    }

    return RoomConfig(
      server: text('server', defaultServer),
      webBase: text('webBase', defaultWebBase),
      roomId: text('roomId', ''),
      gmToken: text('gmToken', ''),
      playerToken: text('playerToken', ''),
      autoPublish: json['autoPublish'] is bool
          ? json['autoPublish'] as bool
          : true,
      uploadedHashes: json['uploadedHashes'] is List
          ? (json['uploadedHashes'] as List)
                .whereType<String>()
                .toList(growable: false)
          : const <String>[],
      assetHashes: json['assetHashes'] is Map
          ? (json['assetHashes'] as Map).entries
                .where((e) => e.value is String)
                .fold<Map<String, String>>(
                  <String, String>{},
                  (map, e) => map..[e.key.toString()] = e.value as String,
                )
          : const <String, String>{},
    );
  }

  static File _configFile() {
    final appData = Platform.environment['APPDATA'];
    final home = Platform.environment['HOME'];
    final base = (appData != null && appData.isNotEmpty)
        ? appData
        : (home != null && home.isNotEmpty ? home : Directory.current.path);
    return File(p.join(base, 'gm_hub', 'room.json'));
  }

  static Future<RoomConfig> load() async {
    try {
      final file = _configFile();
      if (!file.existsSync()) {
        return const RoomConfig();
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return RoomConfig.fromJson(decoded.cast<String, dynamic>());
      }
    } catch (_) {
      // 配置损坏时回退默认值
    }
    return const RoomConfig();
  }

  Future<void> save() async {
    try {
      final file = _configFile();
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(toJson()),
        flush: true,
      );
    } catch (_) {
      // 保存失败不影响开团，下次仍可手动填写
    }
  }
}
