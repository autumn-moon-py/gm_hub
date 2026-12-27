import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 按需发现并拉起主持人桌面端（CueboardHost）。
///
/// 仅在会话台新建房间或发布画面后由 `RoomSession.onRoomPublished` 触发，
/// 应用启动时不再自动拉起。本机环回固定端口 8769 提供健康检查，未运行则启动便携 exe，
/// 主持人端启动后会反向读取本应用 Gateway 45873 的房间配置。
class CueboardHostLauncher {
  CueboardHostLauncher._();

  static const int _healthPort = 8769;
  static bool _attempted = false;

  static Future<void> ensureRunning() async {
    if (_attempted) return;
    _attempted = true;
    if (await _isRunning()) return;
    final exe = _resolveExe();
    if (exe == null) {
      debugPrint('[会话台] 未找到 CueboardHost，跳过自动拉起');
      return;
    }
    try {
      await Process.start(exe, const [], mode: ProcessStartMode.detached);
      debugPrint('[会话台] 已拉起 CueboardHost: $exe');
    } catch (error) {
      debugPrint('[会话台] 拉起 CueboardHost 失败: $error');
      _attempted = false;
    }
  }

  static Future<bool> _isRunning() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 500);
    try {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$_healthPort/api/host/health'),
      );
      final response = await request.close().timeout(
        const Duration(milliseconds: 800),
      );
      if (response.statusCode != 200) return false;
      final text = await response.transform(utf8.decoder).join();
      final data = jsonDecode(text);
      return data is Map && data['ok'] == true;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static String? _resolveExe() {
    final env = Platform.environment['CUEBOARD_HOST_EXE'];
    if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
    final root =
        Platform.environment['CUEBOARD_ROOT'] ?? r'D:\project\web\Cueboard';
    final releaseDir = Directory('$root\\desktop\\release');
    if (releaseDir.existsSync()) {
      File? newest;
      DateTime? newestAt;
      for (final entity in releaseDir.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last.toLowerCase();
        if (!name.startsWith('cueboardhost-') || !name.endsWith('.exe')) {
          continue;
        }
        final modified = entity.statSync().modified;
        if (newest == null || modified.isAfter(newestAt!)) {
          newest = entity;
          newestAt = modified;
        }
      }
      if (newest != null) return newest.path;
    }
    final unpacked = File('$root\\desktop\\release\\win-unpacked\\CueboardHost.exe');
    if (unpacked.existsSync()) return unpacked.path;
    return null;
  }
}
