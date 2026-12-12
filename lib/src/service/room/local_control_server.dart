import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;

import '../../app_info.dart';
import '../../controller/project_controller.dart';
import '../../model/project_model.dart';
import '../../model/render_item.dart';
import '../../store/project_store.dart';
import '../diag/event_log.dart';
import '../diag/screenshot_service.dart';
import '../diag/secrets_redactor.dart';
import '../gateway/gateway_actions.dart';

/// 本地控制接口，供外部脚本/代理驱动 gm_hub。
///
/// `/v1` 为统一命名空间，响应固定为 `{ok, data}` 或 `{ok, error:{code,message}}`；
/// 历史路由保留原有响应结构，老调用方无需改动。
///
/// 历史路由：
///   GET  /state             项目、房间、图层状态
///   POST /room/config       更新服务地址/房间号/凭证
///   POST /room/create       新建房间
///   POST /room/connect      连接
///   POST /room/disconnect   断开
///   POST /room/publish      发布当前画面（等待完成）
///   POST /characters        写入角色卡
///   POST /characters/publish 发布角色卡
///   POST /layer/visibility  切换图层显隐 { id, visible }
class LocalControlServer {
  LocalControlServer({required this.controller});

  static const int port = kGatewayPort;

  /// 当前实现阶段，随 docs/MCP_CLI_PLAN.md 的里程碑推进。
  static const String apiStage = 'M3';

  /// 只读路由，写在 POST 动作表之外，便于对照。
  static const List<Map<String, Object?>> _getRoutes = <Map<String, Object?>>[
    {'name': 'health', 'method': 'GET', 'path': '/v1/health'},
    {'name': 'capabilities', 'method': 'GET', 'path': '/v1/capabilities'},
    {'name': 'state.get', 'method': 'GET', 'path': '/v1/state'},
    {'name': 'events.tail', 'method': 'GET', 'path': '/v1/events'},
    {'name': 'errors.tail', 'method': 'GET', 'path': '/v1/errors'},
    {'name': 'shot.stage', 'method': 'GET', 'path': '/v1/shot/stage'},
    {'name': 'shot.window', 'method': 'GET', 'path': '/v1/shot/window'},
    {'name': 'room.get', 'method': 'GET', 'path': '/v1/room'},
    {'name': 'window.list', 'method': 'GET', 'path': '/v1/window'},
    {'name': 'audio.tracks', 'method': 'GET', 'path': '/v1/audio/tracks'},
  ];

  /// 路由清单：只读路由 + `GatewayActions.definitions` 推导出的写路由。
  static List<Map<String, Object?>> get v1Routes => <Map<String, Object?>>[
    ..._getRoutes,
    for (final entry in GatewayActions.definitions.entries)
      {
        'name': entry.key,
        'method': 'POST',
        'path': '/v1/${entry.key.replaceAll('.', '/')}',
        'summary': entry.value,
      },
  ];

  static const List<Map<String, Object?>> _legacyRoutes =
      <Map<String, Object?>>[
        {'method': 'GET', 'path': '/state'},
        {'method': 'POST', 'path': '/room/config'},
        {'method': 'POST', 'path': '/room/create'},
        {'method': 'POST', 'path': '/room/connect'},
        {'method': 'POST', 'path': '/room/disconnect'},
        {'method': 'POST', 'path': '/room/publish'},
        {'method': 'POST', 'path': '/characters'},
        {'method': 'POST', 'path': '/characters/publish'},
        {'method': 'POST', 'path': '/layer/visibility'},
      ];

  final ProjectController controller;
  late final GatewayActions _actions = GatewayActions(controller: controller);
  final DateTime _startedAt = DateTime.now();

  HttpServer? _server;
  String? _bindError;

  bool get listening => _server != null;

  /// 绑定失败原因。端口被占用通常意味着已有实例在运行。
  String? get bindError => _bindError;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      _server = server;
      _bindError = null;
      server.listen(_handle, onError: (Object _) {});
      EventLog.instance.event('gateway.up', {
        'port': port,
        'pid': pid,
        'stage': apiStage,
      });
    } catch (error) {
      _bindError = '$error';
      EventLog.instance.error(
        'gateway bind failed: $error',
        source: 'LocalControlServer',
        extra: {'port': port},
      );
    }
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    EventLog.instance.event('gateway.down', {'port': port});
  }

  Future<void> _handle(HttpRequest request) async {
    _applyCommonHeaders(request.response);
    final path = request.uri.path;
    final isV1 = path.startsWith('/v1/');
    try {
      if (request.method == 'OPTIONS') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }

      if (request.method == 'GET') {
        final query = request.uri.queryParameters;
        if (path == '/v1/health') {
          return await _respondV1(request, _health());
        }
        if (path == '/v1/capabilities') {
          return await _respondV1(request, _capabilities());
        }
        if (path == '/v1/state') {
          return await _respondV1(request, _statePayload(query));
        }
        if (path == '/v1/events') {
          return await _respondV1(request, {
            'items': EventLog.instance.readEvents(
              limit: _intParam(query, 'limit', 50, max: 500),
              topic: query['topic'],
              since: _dateParam(query, 'since'),
            ),
          });
        }
        if (path == '/v1/errors') {
          return await _respondV1(request, {
            'items': EventLog.instance.readErrors(
              limit: _intParam(query, 'limit', 50, max: 500),
              since: _dateParam(query, 'since'),
            ),
          });
        }
        if (path.startsWith('/v1/shot/')) {
          return await _captureShot(
            request,
            path.substring('/v1/shot/'.length),
            query,
          );
        }
        if (path == '/v1/room') {
          return await _respondV1(
            request,
            _redactMap(_actions.roomSnapshot(), query),
          );
        }
        if (path == '/v1/window') {
          return await _respondV1(request, _actions.windowSnapshot());
        }
        if (path == '/v1/audio/tracks') {
          return await _respondV1(request, {'items': _trackList()});
        }
        if (path == '/state') {
          return await _respond(request, _redactedState());
        }
      }

      if (isV1 && request.method == 'POST') {
        final query = request.uri.queryParameters;
        final action = path.substring('/v1/'.length).replaceAll('/', '.');
        try {
          final data = await _actions.run(action, await _readJson(request));
          return await _respondV1(request, _redactMap(data, query));
        } on GatewayException catch (error) {
          return await _respondV1Error(
            request,
            error.code,
            error.message,
            error.status,
          );
        }
      }

      if (isV1) {
        return await _respondV1Error(
          request,
          'UNSUPPORTED',
          '未实现的接口: ${request.method} $path',
          HttpStatus.notFound,
        );
      }

      if (request.method != 'POST') {
        return await _respond(request, {'ok': false, 'error': '不支持的方法'}, 405);
      }

      switch (path) {
        case '/room/config':
          return _respond(request, {
            'ok': true,
            ...await _actions.run('room.config', await _readJson(request)),
          });
        case '/room/create':
          return _respond(request, {
            'ok': true,
            ...await _actions.run('room.create', const <String, dynamic>{}),
          });
        case '/room/connect':
          return _respond(request, {
            'ok': true,
            ...await _actions.run('room.connect', const <String, dynamic>{}),
          });
        case '/room/disconnect':
          return _respond(request, {
            'ok': true,
            ...await _actions.run('room.disconnect', const <String, dynamic>{}),
          });
        case '/room/publish':
          return _respond(request, {
            'ok': true,
            ...await _actions.run('room.publish', const <String, dynamic>{}),
          });
        case '/characters':
          return _respond(request, {
            'ok': true,
            ...await _actions.run(
              'room.characters',
              await _readJson(request),
            ),
          });
        case '/characters/publish':
          return _respond(request, {
            'ok': true,
            ...await _actions.run(
              'room.characters.publish',
              const <String, dynamic>{},
            ),
          });
        case '/layer/visibility':
          final body = await _readJson(request);
          final id = body['id']?.toString() ?? '';
          try {
            await _actions.run('layer.setVisible', body);
          } on GatewayException catch (error) {
            return _respond(
              request,
              {'ok': false, 'error': error.message},
              error.status,
            );
          }
          return _respond(request, {
            'ok': true,
            'id': id,
            'visible': controller.store.getNodeById(id)?.visible,
          });
        default:
          return _respond(request, {'ok': false, 'error': '未知路径'}, 404);
      }
    } catch (error) {
      if (isV1) {
        return _respondV1Error(
          request,
          'INTERNAL',
          '$error',
          HttpStatus.internalServerError,
        );
      }
      return _respond(request, {'ok': false, 'error': '$error'}, 500);
    }
  }

  Map<String, Object?> _health() => {
    'app': kAppId,
    'name': kAppName,
    'version': kAppVersion,
    'pid': pid,
    'startedAt': _startedAt.toIso8601String(),
    'uptimeMs': DateTime.now().difference(_startedAt).inMilliseconds,
    'debug': kDebugMode,
    'stage': apiStage,
  };

  Map<String, Object?> _capabilities() => {
    'apiVersion': 1,
    'stage': apiStage,
    'app': {
      'id': kAppId,
      'name': kAppName,
      'version': kAppVersion,
      'debug': kDebugMode,
    },
    'gateway': {
      'port': port,
      'baseUrl': 'http://127.0.0.1:$port',
      'routes': v1Routes,
      'legacyRoutes': _legacyRoutes,
    },
    'limits': {
      'maxBodyBytes': 256 * 1024,
      'screenshotTargets': ScreenshotService.targets,
      'screenshotPixelRatioMax': 4,
    },
    'diagnostics': _diagnostics(),
  };

  Map<String, Object?> _diagnostics() => {
    'stage': apiStage,
    'events': 'events.jsonl',
    'errors': 'errors.jsonl',
    'directory': EventLog.instance.directory.path,
  };

  Map<String, Object?> _statePayload(Map<String, String> query) {
    final payload = query['depth'] == 'full'
        ? _stateFull(includeRender: _isTrue(query['render']))
        : (Map<String, Object?>.from(_state())..remove('ok'));
    return _redactMap(payload, query);
  }

  Map<String, Object?> _redactedState() => _redactMap(_state(), const {});

  /// 默认脱敏；显式 `secrets=true` 才输出原值。
  Map<String, Object?> _redactMap(
    Map<String, Object?> data,
    Map<String, String> query,
  ) {
    if (_isTrue(query['secrets'])) {
      return data;
    }
    return Map<String, Object?>.from(SecretsRedactor.redact(data) as Map);
  }

  Map<String, Object?> _stateFull({required bool includeRender}) {
    final store = controller.store;
    final audioState = store.project.audioState;
    return {
      'project': jsonDecode(store.latestProjectJson),
      'runtime': {
        'selection': store.selection,
        'selectedIds': store.selectedIds.toList(),
        'textEditingNodeId': store.textEditingNodeId,
        'outputScaleMode': store.outputScaleMode,
        'panels': {
          'layerTreeCollapsed': store.layerTreePanelCollapsed,
          'notesCollapsed': store.notesPanelCollapsed,
          'diceCollapsed': store.dicePanelCollapsed,
        },
        'notes': store.notesText,
        'darkDice': store.darkDiceEnabled,
        'loading': store.globalLoading,
        'flowMessages': store.flowMessages
            .map(
              (item) => <String, Object?>{
                'id': item.id,
                'text': item.text,
                'colorValue': item.color.toARGB32(),
              },
            )
            .toList(growable: false),
        'audio': {
          'currentTrackId': audioState.currentTrackId,
          'loop': audioState.loop,
          'volume': audioState.volume,
          'isPlaying': audioState.isPlaying,
          'restEnabled': audioState.restEnabled,
          'error': store.audioError,
        },
      },
      'windows': {
        'output': controller.outputWindowOpen,
        'dice': controller.diceWindowOpen,
        'music': controller.musicWindowOpen,
        'cocPanel': controller.cocPanelWindowOpen,
      },
      'room': _roomState(),
      'render': includeRender ? _renderList() : const <Map<String, Object?>>[],
      'diagnostics': _diagnostics(),
    };
  }

  List<Map<String, Object?>> _renderList() {
    return controller.store
        .buildRenderList()
        .map(
          (item) => <String, Object?>{
            'id': item.id,
            'name': item.name,
            'type': item.type.name,
            'visible': item.visible,
            'x': item.worldPosition.dx,
            'y': item.worldPosition.dy,
            'scale': item.worldScale,
            'rotation': item.worldRotation,
            'opacity': item.opacity,
            'width': item.baseWidth,
            'height': item.baseHeight,
            if (item.text != null) 'text': item.text,
          },
        )
        .toList(growable: false);
  }

  List<Map<String, Object?>> _trackList() {
    final currentTrackId = controller.store.project.audioState.currentTrackId;
    return controller.store.project.tracks
        .map(
          (track) => <String, Object?>{
            'id': track.id,
            'name': track.name,
            'asset': track.asset,
            'tags': track.tags,
            'bpm': track.bpm,
            'loopStartMs': track.loopStartMs,
            'loopEndMs': track.loopEndMs,
            'missing': controller.store.isTrackAssetMissing(track.id),
            'current': track.id == currentTrackId,
          },
        )
        .toList(growable: false);
  }

  Future<void> _captureShot(
    HttpRequest request,
    String target,
    Map<String, String> query,
  ) async {
    final ratio = double.tryParse(query['pixelRatio'] ?? '') ?? 1;
    try {
      final shot = await ScreenshotService.instance.capture(
        target: target,
        pixelRatio: ratio,
        outputPath: query['path'],
      );
      return _respondV1(request, shot);
    } on ArgumentError catch (error) {
      return _respondV1Error(request, 'INVALID_ARG', '${error.message}', 400);
    } on StateError catch (error) {
      return _respondV1Error(request, 'TARGET_UNAVAILABLE', error.message, 409);
    } on FileSystemException catch (error) {
      return _respondV1Error(request, 'IO_ERROR', '$error', 500);
    }
  }

  bool _isTrue(String? value) => value == 'true' || value == '1';

  DateTime? _dateParam(Map<String, String> query, String key) {
    final raw = query[key];
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    return DateTime.tryParse(raw);
  }

  int _intParam(
    Map<String, String> query,
    String key,
    int fallback, {
    int min = 1,
    int max = 200,
  }) {
    final parsed = int.tryParse(query[key] ?? '');
    if (parsed == null) {
      return fallback;
    }
    return parsed.clamp(min, max);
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

  /// 历史路由用的房间快照，保留 `ok` 字段。
  Map<String, Object?> _roomState() => {'ok': true, ..._actions.roomSnapshot()};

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
          'opacity': node.opacity,
          'x': node.transform.x,
          'y': node.transform.y,
          'scale': node.transform.scale,
          'rotation': node.transform.rotation,
          if (node.text != null) 'text': node.text,
          if (node.fontSize != null) 'fontSize': node.fontSize,
          if (node.children.isNotEmpty)
            'childIds': node.children
                .map((child) => child.id)
                .toList(growable: false),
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

  void _applyCommonHeaders(HttpResponse response) {
    response.headers
      ..set('Access-Control-Allow-Origin', '*')
      ..set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
      ..set('Access-Control-Allow-Headers', 'Content-Type')
      ..set('Cache-Control', 'no-store');
  }

  Future<void> _respondV1(
    HttpRequest request,
    Map<String, Object?> data, [
    int status = HttpStatus.ok,
  ]) {
    return _writeJson(request, status, {'ok': true, 'data': data});
  }

  Future<void> _respondV1Error(
    HttpRequest request,
    String code,
    String message, [
    int status = HttpStatus.badRequest,
  ]) {
    return _writeJson(request, status, {
      'ok': false,
      'error': {'code': code, 'message': message},
    });
  }

  Future<void> _respond(
    HttpRequest request,
    Map<String, Object?> body, [
    int status = HttpStatus.ok,
  ]) {
    return _writeJson(request, status, body);
  }

  Future<void> _writeJson(
    HttpRequest request,
    int status,
    Map<String, Object?> body,
  ) async {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await request.response.close();
  }
}
