// GM Hub 本地网关 CLI。
//
// 用法: fvm dart tool/gmhub_cli.dart <command> [options]
// 只使用 dart:io，无第三方依赖，与应用内 Gateway 通过回环 HTTP 通信。
//
// 退出码通过全局 exitCode 返回而非 exit()，让进程自然结束：
// 在 Windows 上立即 exit() 会触发访问冲突，导致脚本误判失败。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _defaultBase = 'http://127.0.0.1:45873';

const Set<String> _flagOptions = <String>{
  'pretty',
  'full',
  'render',
  'secrets',
};

const List<String> _shotTargets = <String>['stage', 'window'];

Future<void> main(List<String> args) async {
  try {
    exitCode = await _run(args);
  } on _CliExit catch (error) {
    exitCode = error.code;
  }
}

Future<int> _run(List<String> args) async {
  if (args.isEmpty || args.contains('--help') || args.contains('-h')) {
    _printUsage();
    return args.isEmpty ? 2 : 0;
  }

  final options = <String, String>{};
  final flags = <String>{};
  final positionals = <String>[];

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (!arg.startsWith('--')) {
      positionals.add(arg);
      continue;
    }
    final name = arg.substring(2);
    if (_flagOptions.contains(name)) {
      flags.add(name);
      continue;
    }
    if (i + 1 >= args.length) {
      _fail('--$name 缺少取值', 2);
    }
    options[name] = args[++i];
  }

  if (positionals.isEmpty) {
    _fail('缺少命令，用 --help 查看用法', 2);
  }

  final command = positionals.first;
  final rest = positionals.skip(1).toList(growable: false);

  if (command == 'mcp-config') {
    stdout.writeln(_mcpConfig());
    return 0;
  }

  final query = <String, String>{};
  final body = <String, Object?>{};
  var method = 'GET';
  String path;

  if (command == 'health') {
    path = '/v1/health';
  } else if (command == 'capabilities') {
    path = '/v1/capabilities';
  } else if (command == 'list') {
    path = '/v1/capabilities';
  } else if (command == 'state') {
    path = '/v1/state';
    query['depth'] = flags.contains('full') ? 'full' : 'summary';
    if (flags.contains('render')) {
      query['render'] = 'true';
    }
    if (flags.contains('secrets')) {
      query['secrets'] = 'true';
    }
  } else if (command == 'events') {
    path = '/v1/events';
    _copyOption(options, query, 'limit');
    _copyOption(options, query, 'topic');
    _copyOption(options, query, 'since');
  } else if (command == 'errors') {
    path = '/v1/errors';
    _copyOption(options, query, 'limit');
    _copyOption(options, query, 'since');
  } else if (command == 'shot') {
    if (rest.isEmpty) {
      _fail('shot 需要目标：${_shotTargets.join(', ')}', 2);
    }
    path = '/v1/shot/${rest.first}';
    _copyOption(options, query, 'pixel-ratio', as: 'pixelRatio');
    _copyOption(options, query, 'out', as: 'path');
  } else if (command == 'call') {
    if (rest.isEmpty) {
      _fail('call 需要 action，例如 call dice.roll --expression 2d6+1', 2);
    }
    method = 'POST';
    path = '/v1/${rest.first.replaceAll('.', '/')}';
    for (final entry in options.entries) {
      if (entry.key == 'base' || entry.key == 'timeout') {
        continue;
      }
      body[entry.key] = _parseValue(entry.value);
    }
    if (flags.contains('secrets')) {
      query['secrets'] = 'true';
    }
  } else if (command == 'raw') {
    if (rest.isEmpty || !rest.first.startsWith('/')) {
      _fail('raw 需要一个以 / 开头的路径，例如 raw /v1/state', 2);
    }
    path = rest.first;
  } else {
    _fail(
      '未知命令: $command（可用: health, capabilities, list, state, events, errors, shot, call, raw）',
      2,
    );
  }

  final base = options['base'] ?? _defaultBase;
  final timeoutMs = int.tryParse(options['timeout'] ?? '') ?? 10000;
  if (timeoutMs <= 0) {
    _fail('--timeout 需要正整数毫秒值', 2);
  }

  final baseUri = base.replaceAll(RegExp(r'/+$'), '');
  final String targetUri;
  if (command == 'raw' || query.isEmpty) {
    // raw 的路径可能自带 query，不再覆盖
    targetUri = '$baseUri$path';
  } else {
    targetUri = Uri.parse('$baseUri$path')
        .replace(queryParameters: query)
        .toString();
  }

  final pretty = flags.contains('pretty');
  final client = HttpClient()
    ..connectionTimeout = Duration(milliseconds: timeoutMs);

  try {
    final request = method == 'POST'
        ? await client.postUrl(Uri.parse(targetUri))
        : await client.getUrl(Uri.parse(targetUri));
    if (method == 'POST') {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(
      Duration(milliseconds: timeoutMs),
    );
    final text = await response.transform(utf8.decoder).join();

    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      decoded = null;
    }

    if (decoded is Map && decoded['ok'] == false) {
      final error = decoded['error'];
      final message = error is Map
          ? '${error['code']}: ${error['message']}'
          : '$error';
      stderr.writeln('请求失败 (HTTP ${response.statusCode}): $message');
      return 1;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      stderr.writeln('HTTP ${response.statusCode}: $text');
      return 1;
    }

    if (command == 'list' && decoded is Map) {
      _printRoutes(decoded);
      return 0;
    }

    if (pretty && decoded != null) {
      stdout.writeln(const JsonEncoder.withIndent('  ').convert(decoded));
    } else {
      stdout.writeln(text);
    }
    return 0;
  } on SocketException catch (error) {
    stderr.writeln('无法连接 $targetUri');
    stderr.writeln('原因: ${error.message}');
    stderr.writeln('排查: 应用是否已启动？若端口被其他实例占用，先确认已有实例。');
    return 3;
  } on TimeoutException {
    stderr.writeln('请求超时 (${timeoutMs}ms): $targetUri');
    return 3;
  } finally {
    client.close(force: true);
  }
}

/// MCP 客户端配置片段：command 用 fvm 绝对路径，cwd 指到项目根。
String _mcpConfig() {
  return const JsonEncoder.withIndent('  ').convert({
    'mcpServers': {
      'gm_hub': {
        'command': _resolveFvm(),
        'args': ['dart', 'tool/gmhub_mcp.dart'],
        'cwd': Directory.current.path,
      },
    },
  });
}

String _resolveFvm() {
  final override = Platform.environment['FVM_EXE'];
  if (override != null && override.trim().isNotEmpty) {
    return override.trim();
  }
  // MCP 客户端启动子进程时 PATH 未必包含 fvm，优先写绝对路径
  final pathVar = Platform.environment['PATH'] ?? '';
  for (final dir in pathVar.split(';')) {
    if (dir.trim().isEmpty) {
      continue;
    }
    for (final name in const ['fvm.exe', 'fvm.bat', 'fvm']) {
      final candidate = File('$dir\\$name');
      if (candidate.existsSync()) {
        return candidate.path;
      }
    }
  }
  return 'fvm';
}

/// `list` 的紧凑输出：每个路由一行，便于人或模型快速扫读。
void _printRoutes(Map<dynamic, dynamic> capabilities) {
  final data = capabilities['data'];
  if (data is! Map) {
    stdout.writeln(jsonEncode(capabilities));
    return;
  }
  final gateway = data['gateway'];
  final routes = gateway is Map ? gateway['routes'] : null;
  if (routes is! List) {
    stdout.writeln(jsonEncode(capabilities));
    return;
  }
  stdout.writeln('stage=${data['stage']}  routes=${routes.length}');
  for (final route in routes) {
    if (route is! Map) {
      continue;
    }
    final summary = route['summary'];
    stdout.writeln(
      '${route['method']} ${route['path']}  ${route['name']}'
      '${summary == null ? '' : '  $summary'}',
    );
  }
}

Object? _parseValue(String raw) {
  if (raw == 'true') {
    return true;
  }
  if (raw == 'false') {
    return false;
  }
  if (raw == 'null') {
    return null;
  }
  final number = num.tryParse(raw);
  if (number != null) {
    return number;
  }
  if (raw.startsWith('{') || raw.startsWith('[')) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      // 解析失败时按字符串处理，交给服务端报参数错误
    }
  }
  return raw;
}

void _copyOption(
  Map<String, String> from,
  Map<String, String> to,
  String name, {
  String? as,
}) {
  final value = from[name];
  if (value != null && value.isNotEmpty) {
    to[as ?? name] = value;
  }
}

Never _fail(String message, int code) {
  stderr.writeln(message);
  throw _CliExit(code);
}

class _CliExit implements Exception {
  const _CliExit(this.code);

  final int code;
}

void _printUsage() {
  stdout.writeln('''
GM Hub 本地网关 CLI

用法:
  fvm dart tool/gmhub_cli.dart <command> [options]

命令:
  health                网关存活、版本与 pid
  capabilities          完整能力自描述
  list                  紧凑列出全部路由
  state                 项目与运行时状态（默认摘要）
  events                最近事件（JSONL）
  errors                最近错误
  shot <stage|window>   截图并返回文件路径
  call <action>         调用写操作，参数以 --key value 传入
  raw <path>            直接请求任意路径，例如 raw /v1/state
  mcp-config            打印 MCP 客户端配置片段（stdio server）

调用示例:
  call dice.roll --expression 2d6+1
  call project.open --path "D:\\trpg\\chapter1.gmh"
  call project.save --backup true
  call window.open --target output
  call room.characters --characters '[{"name":"A"}]'

选项:
  --base <url>          网关地址，默认 $_defaultBase
  --timeout <ms>        请求超时，默认 10000
  --pretty              美化 JSON 输出
  --full                state 返回全量快照（项目 JSON + 运行时 + 窗口）
  --render              state 附带输出窗口实际渲染列表
  --secrets             输出未脱敏凭证（默认脱敏）
  --limit <n>           events / errors 条数，默认 50，上限 500
  --topic <name>        events 按 topic 过滤
  --since <iso>         events / errors 起始时间
  --pixel-ratio <n>     shot 缩放，默认 1，上限 4
  --out <path>          shot 输出路径
  -h, --help            显示帮助

退出码: 0 成功 / 1 服务端返回错误 / 2 用法错误 / 3 无法连接''');
}
