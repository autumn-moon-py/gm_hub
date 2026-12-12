import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../app_info.dart';

/// 结构化诊断日志。
///
/// 以 JSONL 逐行追加，让外部代理直接读取运行时事实，不必解析 stdout。
/// 写入失败一律静默丢弃，诊断能力不允许影响应用主流程。
class EventLog {
  EventLog._();

  static final EventLog instance = EventLog._();

  static const String _eventsFileName = 'events.jsonl';
  static const String _errorsFileName = 'errors.jsonl';

  /// 单文件上限，超过后滚动为 `<name>.1`，只保留一份备份。
  static const int _maxFileBytes = 4 * 1024 * 1024;

  Directory? _directory;

  Directory get directory => _directory ??= _resolveDirectory();

  Directory _resolveDirectory() {
    final candidates = <Directory>[];

    // debug 运行且工作目录是项目根时，日志与源码同处，外部代理可直接读。
    final current = Directory.current;
    if (File(p.join(current.path, 'pubspec.yaml')).existsSync()) {
      candidates.add(
        Directory(p.join(current.path, '.dart_tool', 'gmhub_diag')),
      );
    }

    // 安装版的工作目录通常是 Program Files 下的安装目录，不可写。
    final localAppData = Platform.environment['LOCALAPPDATA'];
    candidates.add(
      Directory(
        p.join(localAppData ?? Directory.systemTemp.path, kAppName, 'logs'),
      ),
    );

    for (final candidate in candidates) {
      try {
        if (!candidate.existsSync()) {
          candidate.createSync(recursive: true);
        }
        return candidate;
      } catch (_) {
        // 落到下一个候选目录
      }
    }
    return Directory.systemTemp;
  }

  void event(String topic, [Map<String, Object?> data = const {}]) {
    _append(_eventsFileName, 'info', topic, data);
  }

  void warn(String topic, [Map<String, Object?> data = const {}]) {
    _append(_eventsFileName, 'warn', topic, data);
  }

  /// 错误同时写 `errors.jsonl` 与 `events.jsonl`，便于按文件快速筛。
  void error(
    String message, {
    String? source,
    String? stack,
    Map<String, Object?> extra = const {},
  }) {
    final data = <String, Object?>{
      'message': message,
      if (source != null) 'source': source,
      if (stack != null) 'stack': stack,
      ...extra,
    };
    _append(_errorsFileName, 'error', 'error', data);
    _append(_eventsFileName, 'error', 'error', data);
  }

  /// 读取最近的事件，按时间正序返回。
  List<Map<String, Object?>> readEvents({
    int limit = 50,
    String? topic,
    DateTime? since,
  }) {
    return _readRecent(_eventsFileName, limit: limit, topic: topic, since: since);
  }

  /// 读取最近的错误，按时间正序返回。
  List<Map<String, Object?>> readErrors({int limit = 50, DateTime? since}) {
    return _readRecent(_errorsFileName, limit: limit, since: since);
  }

  List<Map<String, Object?>> _readRecent(
    String fileName, {
    required int limit,
    String? topic,
    DateTime? since,
  }) {
    try {
      final file = File(p.join(directory.path, fileName));
      if (!file.existsSync()) {
        return const <Map<String, Object?>>[];
      }
      final lines = file.readAsLinesSync();
      final result = <Map<String, Object?>>[];
      for (var i = lines.length - 1; i >= 0 && result.length < limit; i--) {
        final line = lines[i].trim();
        if (line.isEmpty) {
          continue;
        }
        final decoded = jsonDecode(line);
        if (decoded is! Map) {
          continue;
        }
        if (topic != null && '${decoded['topic']}' != topic) {
          continue;
        }
        if (since != null) {
          final stamp = DateTime.tryParse('${decoded['ts']}');
          if (stamp == null || stamp.isBefore(since)) {
            continue;
          }
        }
        result.add(Map<String, Object?>.from(decoded));
      }
      return result.reversed.toList(growable: false);
    } catch (_) {
      return const <Map<String, Object?>>[];
    }
  }

  void _append(
    String fileName,
    String level,
    String topic,
    Map<String, Object?> data,
  ) {
    try {
      final file = File(p.join(directory.path, fileName));
      _rotate(file);
      final record = <String, Object?>{
        'ts': DateTime.now().toIso8601String(),
        'level': level,
        'topic': topic,
        'app': kAppId,
        'data': data,
      };
      file.writeAsStringSync(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // 诊断写入失败不影响业务
    }
  }

  void _rotate(File file) {
    try {
      if (!file.existsSync() || file.lengthSync() < _maxFileBytes) {
        return;
      }
      final backup = File('${file.path}.1');
      if (backup.existsSync()) {
        backup.deleteSync();
      }
      file.renameSync(backup.path);
    } catch (_) {
      // 滚动失败时继续追加
    }
  }
}
