import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 会话台连接配置，落在用户目录，不写进项目文件。
class RoomConfig {
  const RoomConfig({
    this.server = defaultServer,
    this.roomId = '',
    this.gmToken = '',
    this.playerToken = '',
    this.uploadedAssets = const <String, int>{},
    this.assetHashes = const <String, String>{},
  });

  static const String defaultServer = 'http://127.0.0.1:8788';

  /// 服务地址同时用于接口调用、GM 页与玩家页
  final String server;
  final String roomId;
  final String gmToken;
  final String playerToken;

  /// 当前房间已上传素材：hash -> 上传时间戳（毫秒），用于配合 R2 生命周期判断是否过期
  final Map<String, int> uploadedAssets;

  /// 素材处理缓存：路径+尺寸 -> hash，重启后免于重新缩放编码
  final Map<String, String> assetHashes;

  bool get ready =>
      server.isNotEmpty && roomId.isNotEmpty && gmToken.isNotEmpty;

  RoomConfig copyWith({
    String? server,
    String? roomId,
    String? gmToken,
    String? playerToken,
    Map<String, int>? uploadedAssets,
    Map<String, String>? assetHashes,
  }) {
    return RoomConfig(
      server: server ?? this.server,
      roomId: roomId ?? this.roomId,
      gmToken: gmToken ?? this.gmToken,
      playerToken: playerToken ?? this.playerToken,
      uploadedAssets: uploadedAssets ?? this.uploadedAssets,
      assetHashes: assetHashes ?? this.assetHashes,
    );
  }

  Map<String, Object?> toJson() => {
    'server': server,
    'roomId': roomId,
    'gmToken': gmToken,
    'playerToken': playerToken,
    'uploadedAssets': uploadedAssets,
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
      roomId: text('roomId', ''),
      gmToken: text('gmToken', ''),
      playerToken: text('playerToken', ''),
      // 旧版 uploadedHashes 只有 hash 没有上传时间，无法判断是否已过 R2 生命周期，不再信任
      uploadedAssets: json['uploadedAssets'] is Map
          ? (json['uploadedAssets'] as Map).entries
                .where((e) => e.value is num)
                .fold<Map<String, int>>(
                  <String, int>{},
                  (map, e) =>
                      map..[e.key.toString()] = (e.value as num).toInt(),
                )
          : const <String, int>{},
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
