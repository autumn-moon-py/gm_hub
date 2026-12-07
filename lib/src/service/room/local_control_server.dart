import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../controller/project_controller.dart';
import '../../model/project_model.dart';
import '../../store/project_store.dart';

/// 本地控制接口，供外部脚本/代理驱动 gm_hub。
///
/// 只监听回环地址，采用与 45871 桥接一致的 JSON 约定：
///   GET  /state             项目、房间、图层状态
///   POST /room/config       更新服务地址/房间号/凭证
///   POST /room/create       新建房间
///   POST /room/connect      连接
///   POST /room/disconnect   断开
///   POST /room/publish      发布当前画面（等待完成）
///   POST /layer/visibility  切换图层显隐 { id, visible }
class LocalControlServer {
  LocalControlServer({required this.controller});

  static const int port = 45873;

  final ProjectController controller;
  HttpServer? _server;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      _server = server;
      server.listen(_handle, onError: (Object _) {});
    } catch (_) {
      // 端口被占用时保持静默，不影响应用本身
    }
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (request.method == 'GET' && path == '/state') {
        return _respond(request, _state());
      }
      if (request.method != 'POST') {
        return _respond(request, {'ok': false, 'error': '不支持的方法'}, 405);
      }

      switch (path) {
        case '/room/config':
          await _updateConfig(request);
          break;
        case '/room/create':
          await controller.roomSession.createRoom();
          break;
        case '/room/connect':
          await controller.roomSession.connect();
          break;
        case '/room/disconnect':
          await controller.roomSession.disconnect();
          break;
        case '/room/publish':
          await controller.roomSession.publishCurrentStage();
          break;
        case '/characters':
          return _setCharacters(request);
        case '/characters/publish':
          await controller.roomSession.publishCharacters();
          break;
        case '/layer/visibility':
          return _setVisibility(request);
        default:
          return _respond(request, {'ok': false, 'error': '未知路径'}, 404);
      }
      return _respond(request, _roomState());
    } catch (error) {
      return _respond(request, {'ok': false, 'error': '$error'}, 500);
    }
  }

  Future<void> _updateConfig(HttpRequest request) async {
    final body = await _readJson(request);
    final current = controller.roomSession.config;
    await controller.roomSession.updateConfig(
      current.copyWith(
        server: body['server']?.toString(),
        webBase: body['webBase']?.toString(),
        roomId: body['roomId']?.toString(),
        gmToken: body['gmToken']?.toString(),
        playerToken: body['playerToken']?.toString(),
        autoPublish: body['autoPublish'] is bool
            ? body['autoPublish'] as bool
            : null,
      ),
    );
  }

  Future<void> _setCharacters(HttpRequest request) async {
    final body = await _readJson(request);
    final raw = body['characters'];
    if (raw is! List) {
      return _respond(
        request,
        {'ok': false, 'error': 'characters 必须是数组'},
        400,
      );
    }
    var characters = raw
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList(growable: false);

    // 配置了 QQ 群号时，只保留该群的卡，避免多群混在一起
    final configuredGroup = controller.store.qqGroupId.trim();
    if (configuredGroup.isNotEmpty) {
      final filtered = characters
          .where((item) {
            final groupId = item['groupId']?.toString() ?? '';
            return groupId.isEmpty || groupId.endsWith(configuredGroup);
          })
          .toList(growable: false);
      if (filtered.isNotEmpty) {
        characters = filtered;
      }
    }

    controller.roomSession.setCharacters(characters);
    return _respond(request, {'ok': true, 'count': characters.length});
  }

  Future<void> _setVisibility(HttpRequest request) async {
    final body = await _readJson(request);
    final id = body['id']?.toString() ?? '';
    final visible = body['visible'];
    final node = controller.store.getNodeById(id);
    if (node == null) {
      return _respond(request, {'ok': false, 'error': '图层不存在'}, 404);
    }
    if (visible is bool && node.visible != visible) {
      controller.store.toggleNodeVisible(id);
    }
    return _respond(request, {
      'ok': true,
      'id': id,
      'visible': controller.store.getNodeById(id)?.visible,
    });
  }

  Map<String, Object?> _state() => {
    'ok': true,
    'project': {
      'name': controller.store.project.name,
      'file': controller.store.projectFilePath,
    },
    'room': _roomState(),
    'characters': controller.roomSession.characters.length,
    'rolls': controller.roomSession.rolls.length,
    'layers': _layers(),
  };

  Map<String, Object?> _roomState() {
    final session = controller.roomSession;
    return {
      'ok': true,
      'server': session.config.server,
      'webBase': session.config.webBase,
      'roomId': session.config.roomId,
      'status': session.status.name,
      'rev': session.rev,
      'online': session.online,
      'message': session.message,
      'playerUrl': session.playerUrl,
    };
  }

  List<Map<String, Object?>> _layers() {
    final result = <Map<String, Object?>>[];
    void walk(NodeModel node) {
      if (node.id != 'root') {
        result.add({
          'id': node.id,
          'name': node.name,
          'type': node.isGroup ? 'group' : node.type.name,
          'visible': node.visible,
          'locked': node.locked,
        });
      }
      for (final child in node.children) {
        walk(child);
      }
    }

    walk(controller.store.project.root);
    return result;
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final text = await utf8.decoder.bind(request).join();
    if (text.trim().isEmpty) {
      return const {};
    }
    final decoded = jsonDecode(text);
    return decoded is Map ? decoded.cast<String, dynamic>() : const {};
  }

  Future<void> _respond(
    HttpRequest request,
    Map<String, Object?> body, [
    int status = 200,
  ]) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..headers.set('cache-control', 'no-store')
      ..write(jsonEncode(body));
    await request.response.close();
  }
}
