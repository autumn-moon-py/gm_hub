// GM Hub MCP server（stdio）。
//
// 用法: fvm dart tool/gmhub_mcp.dart [--base http://127.0.0.1:45873]
// 只做协议转换：把 MCP 的 tools/call 转成对应用内 Gateway 的 HTTP 请求，
// 业务逻辑全部留在应用内，这里不引入任何 Flutter 依赖。
//
// stdout 只输出 JSON-RPC 报文（强制 UTF-8），日志一律走 stderr。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _defaultBase = 'http://127.0.0.1:45873';
const String _protocolVersion = '2024-11-05';

Future<void> main(List<String> args) async {
  var base = Platform.environment['GMHUB_BASE'] ?? _defaultBase;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--base' && i + 1 < args.length) {
      base = args[++i];
    }
  }
  stderr.writeln('[gmhub-mcp] 启动，网关 $base');
  await _McpServer(base: base).run();
}

class _McpServer {
  _McpServer({required this.base});

  final String base;

  Future<void> run() async {
    final lines = stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      Map<String, dynamic> message;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map) {
          throw const FormatException('报文不是对象');
        }
        message = decoded.cast<String, dynamic>();
      } catch (error) {
        _write({
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': '解析失败: $error'},
        });
        continue;
      }
      await _handle(message);
    }
  }

  Future<void> _handle(Map<String, dynamic> message) async {
    final method = message['method']?.toString() ?? '';
    final id = message['id'];
    final rawParams = message['params'];
    final params = rawParams is Map
        ? rawParams.cast<String, dynamic>()
        : <String, dynamic>{};

    // 通知没有 id，不需要响应
    if (method.startsWith('notifications/')) {
      return;
    }

    switch (method) {
      case 'initialize':
        _respond(id, {
          'protocolVersion': _protocolVersion,
          'capabilities': {
            'tools': <String, Object?>{},
          },
          'serverInfo': {'name': 'gm_hub-gateway', 'version': '1.0.0'},
          'instructions':
              'GM Hub 桌面项目的主控通道。使用前需先启动应用（Gateway 监听 $base）；'
              '先调用 gmhub_state 了解项目结构，再按需调用图层与变换工具。',
        });
        return;
      case 'ping':
        _respond(id, <String, Object?>{});
        return;
      case 'tools/list':
        _respond(id, {
          'tools': _tools.map((tool) => tool.toJson()).toList(growable: false),
        });
        return;
      case 'tools/call':
        await _handleToolCall(id, params);
        return;
      default:
        _respondError(id, -32601, '未实现的方法: $method');
    }
  }

  Future<void> _handleToolCall(
    Object? id,
    Map<String, dynamic> params,
  ) async {
    final name = params['name']?.toString() ?? '';
    final tool = _findTool(name);
    if (tool == null) {
      _respondError(id, -32602, '未知工具: $name');
      return;
    }
    final rawArgs = params['arguments'];
    final arguments = rawArgs is Map
        ? rawArgs.cast<String, dynamic>()
        : <String, dynamic>{};

    try {
      final data = await _invoke(tool, arguments);
      _respond(id, {
        'content': [
          {'type': 'text', 'text': jsonEncode(data)},
        ],
        'isError': false,
      });
    } on _ToolError catch (error) {
      _respond(id, {
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({'ok': false, 'error': error.message}),
          },
        ],
        'isError': true,
      });
    }
  }

  _Tool? _findTool(String name) {
    for (final tool in _tools) {
      if (tool.name == name) {
        return tool;
      }
    }
    return null;
  }

  Future<Object?> _invoke(_Tool tool, Map<String, dynamic> arguments) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final baseUri = base.replaceAll(RegExp(r'/+$'), '');
      final uri = tool.method == 'GET'
          ? Uri.parse('$baseUri${tool.path}').replace(
              queryParameters: arguments.isEmpty
                  ? null
                  : arguments.map((key, value) => MapEntry(key, '$value')),
            )
          : Uri.parse('$baseUri${tool.path}');
      final request = tool.method == 'GET'
          ? await client.getUrl(uri)
          : await client.postUrl(uri);
      if (tool.method == 'POST') {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(arguments));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final text = await response.transform(utf8.decoder).join();

      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        throw _ToolError('网关返回非 JSON（HTTP ${response.statusCode}）');
      }
      if (decoded is Map && decoded['ok'] == false) {
        final error = decoded['error'];
        throw _ToolError(
          error is Map ? '${error['code']}: ${error['message']}' : '$error',
        );
      }
      if (decoded is Map && decoded.containsKey('data')) {
        return decoded['data'];
      }
      return decoded;
    } on SocketException catch (error) {
      throw _ToolError(
        '无法连接网关 $base（${error.message}）。请先启动 GM Hub 应用。',
      );
    } on TimeoutException {
      throw _ToolError('请求网关超时: $base');
    } finally {
      client.close(force: true);
    }
  }

  void _respond(Object? id, Object? result) {
    _write({'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  void _respondError(Object? id, int code, String message) {
    _write({
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': message},
    });
  }

  void _write(Map<String, Object?> payload) {
    // Windows 控制台默认编码不是 UTF-8，这里直接写字节保证报文合法
    stdout.add(utf8.encode('${jsonEncode(payload)}\n'));
  }
}

class _ToolError implements Exception {
  _ToolError(this.message);

  final String message;
}

class _Tool {
  const _Tool(
    this.name,
    this.method,
    this.path,
    this.description, {
    this.properties = const <String, Object?>{},
    this.required = const <String>[],
  });

  final String name;
  final String method;
  final String path;
  final String description;
  final Map<String, Object?> properties;
  final List<String> required;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': false,
    },
  };
}

Map<String, Object?> _s(String description) => {
  'type': 'string',
  'description': description,
};

Map<String, Object?> _n(String description) => {
  'type': 'number',
  'description': description,
};

Map<String, Object?> _i(String description) => {
  'type': 'integer',
  'description': description,
};

Map<String, Object?> _b(String description) => {
  'type': 'boolean',
  'description': description,
};

Map<String, Object?> _ids() => {
  'type': 'array',
  'items': {'type': 'string'},
  'description': '图层 id 列表',
};

final List<_Tool> _tools = <_Tool>[
  // 只读
  _Tool('gmhub_health', 'GET', '/v1/health', '网关存活、版本与 pid'),
  _Tool('gmhub_capabilities', 'GET', '/v1/capabilities', '全部路由与能力自描述'),
  _Tool(
    'gmhub_state',
    'GET',
    '/v1/state',
    '读取项目与运行时状态；默认摘要，depth=full 返回项目 JSON、运行时、窗口与诊断信息',
    properties: {
      'depth': _s('summary 或 full，默认 summary'),
      'render': _b('是否附带输出窗口渲染列表'),
      'secrets': _b('是否输出未脱敏凭证，默认 false'),
    },
  ),
  _Tool(
    'gmhub_events',
    'GET',
    '/v1/events',
    '读取结构化事件日志',
    properties: {
      'limit': _i('条数，默认 50，上限 500'),
      'topic': _s('按 topic 过滤'),
      'since': _s('起始时间 ISO8601'),
    },
  ),
  _Tool(
    'gmhub_errors',
    'GET',
    '/v1/errors',
    '读取最近错误',
    properties: {
      'limit': _i('条数，默认 50'),
      'since': _s('起始时间 ISO8601'),
    },
  ),
  _Tool(
    'gmhub_shot_stage',
    'GET',
    '/v1/shot/stage',
    '截取舞台画面并返回 PNG 文件路径',
    properties: {
      'pixelRatio': _n('缩放倍数，默认 1，上限 4'),
      'path': _s('落盘路径，默认写入 .dart_tool/gmhub_diag/shots'),
    },
  ),
  _Tool(
    'gmhub_shot_window',
    'GET',
    '/v1/shot/window',
    '截取主窗口画面并返回 PNG 文件路径',
    properties: {
      'pixelRatio': _n('缩放倍数，默认 1，上限 4'),
      'path': _s('落盘路径'),
    },
  ),
  _Tool('gmhub_room', 'GET', '/v1/room', '房间配置与连接状态（凭证脱敏）'),
  _Tool('gmhub_window', 'GET', '/v1/window', '各子窗口是否打开'),
  _Tool('gmhub_audio_tracks', 'GET', '/v1/audio/tracks', '音轨列表与当前曲目'),

  // 项目与画布
  _Tool(
    'project_open',
    'POST',
    '/v1/project/open',
    '打开或创建指定路径的项目',
    properties: {'path': _s('项目文件绝对路径')},
    required: ['path'],
  ),
  _Tool(
    'project_save',
    'POST',
    '/v1/project/save',
    '保存到当前路径或指定 path，可自动备份',
    properties: {
      'path': _s('目标路径，省略则保存到当前项目路径'),
      'backup': _b('覆盖前是否生成 .bak-<ts> 备份'),
    },
  ),
  _Tool(
    'project_save_as',
    'POST',
    '/v1/project/saveAs',
    '另存到指定路径',
    properties: {'path': _s('目标路径'), 'backup': _b('是否备份已有文件')},
    required: ['path'],
  ),
  _Tool(
    'project_create',
    'POST',
    '/v1/project/create',
    '新建项目',
    properties: {'name': _s('项目名'), 'path': _s('落盘路径，可省略')},
  ),
  _Tool(
    'project_clear',
    'POST',
    '/v1/project/clear',
    '清空当前项目，必须传 confirm=true',
    properties: {'confirm': _b('必须为 true')},
    required: ['confirm'],
  ),
  _Tool(
    'canvas_size',
    'POST',
    '/v1/canvas/size',
    '更新画布尺寸',
    properties: {'width': _n('宽度'), 'height': _n('高度')},
    required: ['width', 'height'],
  ),
  _Tool(
    'canvas_scale_mode',
    'POST',
    '/v1/canvas/scaleMode',
    '设置输出缩放模式',
    properties: {'mode': _s('contain 或 stretch')},
    required: ['mode'],
  ),

  // 骰子与流程消息
  _Tool(
    'dice_roll',
    'POST',
    '/v1/dice/roll',
    '按表达式投骰，例如 2d6+1',
    properties: {'expression': _s('骰子表达式')},
    required: ['expression'],
  ),
  _Tool(
    'dice_preset',
    'POST',
    '/v1/dice/preset',
    '按面数投单颗骰',
    properties: {'sides': _i('面数')},
    required: ['sides'],
  ),
  _Tool(
    'dice_fate',
    'POST',
    '/v1/dice/fate',
    '命运骰',
    properties: {
      'count': _i('骰子数量，默认 4'),
      'bonus': _i('加值，默认 0'),
      'modifierMode': _s('none / advantage / disadvantage'),
      'difficulty': _i('难度值'),
    },
  ),
  _Tool(
    'dice_check',
    'POST',
    '/v1/dice/check',
    'CoC 检定骰',
    properties: {
      'd4Count': _i('奖励骰数量'),
      'challenge': _i('挑战值'),
    },
  ),
  _Tool('dice_clear', 'POST', '/v1/dice/clear', '清空骰子消息区'),
  _Tool(
    'flow_push',
    'POST',
    '/v1/flow/push',
    '向舞台流程区推送一条消息',
    properties: {
      'text': _s('消息文本'),
      'colorValue': _i('ARGB 颜色整数'),
    },
    required: ['text'],
  ),

  // 音频
  _Tool(
    'audio_track',
    'POST',
    '/v1/audio/track',
    '切换音轨，空字符串表示停止',
    properties: {'trackId': _s('音轨 id，空字符串停止')},
  ),
  _Tool(
    'audio_transport',
    'POST',
    '/v1/audio/transport',
    '播放/暂停或停止',
    properties: {'action': _s('playPause 或 stop')},
    required: ['action'],
  ),
  _Tool(
    'audio_volume',
    'POST',
    '/v1/audio/volume',
    '设置音量',
    properties: {'value': _n('0 到 1')},
    required: ['value'],
  ),
  _Tool('audio_loop', 'POST', '/v1/audio/loop', '切换循环播放'),
  _Tool('audio_rest', 'POST', '/v1/audio/rest', '切换安静间歇'),

  // 房间
  _Tool(
    'room_config',
    'POST',
    '/v1/room/config',
    '更新房间配置',
    properties: {
      'server': _s('服务地址'),
      'webBase': _s('网页基地址'),
      'roomId': _s('房间号'),
      'gmToken': _s('主持凭证'),
      'playerToken': _s('玩家凭证'),
      'autoPublish': _b('是否自动发布'),
    },
  ),
  _Tool('room_create', 'POST', '/v1/room/create', '新建房间'),
  _Tool('room_connect', 'POST', '/v1/room/connect', '连接房间'),
  _Tool('room_disconnect', 'POST', '/v1/room/disconnect', '断开房间'),
  _Tool(
    'room_publish',
    'POST',
    '/v1/room/publish',
    '发布当前画面',
    properties: {'auto': _b('是否为自动发布')},
  ),
  _Tool(
    'room_characters',
    'POST',
    '/v1/room/characters',
    '写入角色卡',
    properties: {
      'characters': {
        'type': 'array',
        'items': {'type': 'object'},
        'description': '角色卡数组',
      },
    },
    required: ['characters'],
  ),
  _Tool(
    'room_characters_publish',
    'POST',
    '/v1/room/characters/publish',
    '发布角色卡',
  ),

  // 窗口
  _Tool(
    'window_open',
    'POST',
    '/v1/window/open',
    '打开子窗口',
    properties: {'target': _s('output / dice / music / coc_panel')},
    required: ['target'],
  ),

  // 图层
  _Tool(
    'layer_add_group',
    'POST',
    '/v1/layer/addGroup',
    '新建分组，返回新分组信息',
    properties: {
      'parentId': _s('父分组 id，省略则挂到根节点'),
      'name': _s('分组名'),
    },
  ),
  _Tool(
    'layer_add_text',
    'POST',
    '/v1/layer/addText',
    '新建文字图层，返回新图层信息',
    properties: {
      'parentId': _s('父分组 id'),
      'text': _s('文字内容'),
      'fontSize': _n('字号，默认 34'),
      'x': _n('左上角世界坐标 X，省略则居中'),
      'y': _n('左上角世界坐标 Y'),
      'colorValue': _i('ARGB 颜色整数'),
    },
    required: ['text'],
  ),
  _Tool(
    'layer_delete',
    'POST',
    '/v1/layer/delete',
    '按 id 删除图层',
    properties: {'ids': _ids(), 'id': _s('单个图层 id')},
  ),
  _Tool(
    'layer_rename',
    'POST',
    '/v1/layer/rename',
    '重命名图层',
    properties: {'id': _s('图层 id'), 'name': _s('新名称')},
    required: ['id', 'name'],
  ),
  _Tool(
    'layer_set_visible',
    'POST',
    '/v1/layer/setVisible',
    '设置图层可见性',
    properties: {'id': _s('图层 id'), 'visible': _b('是否可见')},
    required: ['id', 'visible'],
  ),
  _Tool(
    'layer_set_locked',
    'POST',
    '/v1/layer/setLocked',
    '设置图层锁定',
    properties: {'id': _s('图层 id'), 'locked': _b('是否锁定')},
    required: ['id', 'locked'],
  ),
  _Tool(
    'layer_reorder',
    'POST',
    '/v1/layer/reorder',
    '移动到指定父节点的指定索引',
    properties: {
      'id': _s('图层 id'),
      'index': _i('目标索引'),
      'parentId': _s('目标父节点 id，省略则保持原父节点'),
    },
    required: ['id', 'index'],
  ),
  _Tool(
    'layer_group',
    'POST',
    '/v1/layer/group',
    '把多个同父图层编为一组，返回新组 id',
    properties: {'ids': _ids()},
    required: ['ids'],
  ),
  _Tool(
    'layer_ungroup',
    'POST',
    '/v1/layer/ungroup',
    '解散分组',
    properties: {'id': _s('分组 id')},
    required: ['id'],
  ),
  _Tool(
    'layer_set_text',
    'POST',
    '/v1/layer/setText',
    '修改文字图层的文本、字号、颜色',
    properties: {
      'id': _s('文字图层 id'),
      'text': _s('新文本'),
      'fontSize': _n('新字号'),
      'colorValue': _i('ARGB 颜色整数'),
    },
    required: ['id'],
  ),

  // 变换
  _Tool(
    'transform_set',
    'POST',
    '/v1/transform/set',
    '直接设置节点位置、缩放、旋转、透明度',
    properties: {
      'id': _s('图层 id'),
      'x': _n('局部 X'),
      'y': _n('局部 Y'),
      'scale': _n('缩放倍数'),
      'rotationDegrees': _n('旋转角度（度），推荐'),
      'rotation': _n('旋转弧度，与 rotationDegrees 二选一'),
      'opacity': _n('透明度 0 到 1'),
    },
    required: ['id'],
  ),
  _Tool(
    'transform_move',
    'POST',
    '/v1/transform/move',
    '按偏移量平移图层',
    properties: {'ids': _ids(), 'dx': _n('水平偏移'), 'dy': _n('垂直偏移')},
    required: ['ids'],
  ),
  _Tool(
    'transform_scale',
    'POST',
    '/v1/transform/scale',
    '按比例缩放图层',
    properties: {'ids': _ids(), 'factor': _n('缩放系数')},
    required: ['ids', 'factor'],
  ),
  _Tool(
    'transform_rotate',
    'POST',
    '/v1/transform/rotate',
    '按角度旋转图层',
    properties: {'ids': _ids(), 'degrees': _n('旋转角度')},
    required: ['ids', 'degrees'],
  ),
  _Tool(
    'transform_align',
    'POST',
    '/v1/transform/align',
    '多选之间对齐或分布，至少两个同父图层',
    properties: {
      'ids': _ids(),
      'mode': _s('left / hCenter / right / top / vCenter / bottom / distributeH / distributeV'),
    },
    required: ['ids', 'mode'],
  ),
  _Tool(
    'transform_align_to_canvas',
    'POST',
    '/v1/transform/alignToCanvas',
    '单个图层对齐到画布',
    properties: {
      'id': _s('图层 id'),
      'mode': _s('hCenter / vCenter / top / bottom'),
    },
    required: ['id', 'mode'],
  ),
  _Tool(
    'transform_stretch_to_output',
    'POST',
    '/v1/transform/stretchToOutput',
    '拉伸图层到输出尺寸',
    properties: {'ids': _ids()},
    required: ['ids'],
  ),

  // 历史
  _Tool('history_undo', 'POST', '/v1/history/undo', '撤销上一步图层操作'),
];
