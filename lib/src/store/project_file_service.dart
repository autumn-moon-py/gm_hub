import 'dart:async' as async_lib;
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../model/project_model.dart';
import 'asset_cache_service.dart';
import 'asset_resolver.dart';
import 'project_archive_service.dart';

/// 项目文件存在但无法读取或解析时抛出，便于调用方区分"文件不存在"与"读取失败"。
class ProjectLoadException implements Exception {
  const ProjectLoadException(this.message);

  final String message;

  @override
  String toString() => 'ProjectLoadException: $message';
}

class ProjectLoadResult {
  ProjectLoadResult({
    required this.model,
    required this.resolver,
    required this.assetMap,
  });

  final ProjectModel model;
  final AssetResolver resolver;
  final Map<String, List<int>> assetMap;
}

enum _ProjectFormat { zip, legacy, unknown }

_ProjectFormat _detectFormat(List<int> head) {
  if (head.length >= 4 &&
      head[0] == 0x50 &&
      head[1] == 0x4B &&
      head[2] == 0x03 &&
      head[3] == 0x04) {
    return _ProjectFormat.zip;
  }
  if (head.length >= 2 && head[0] == 0x1F && head[1] == 0x8B) {
    return _ProjectFormat.legacy;
  }
  if (head.isNotEmpty && head[0] == 0x7B) {
    return _ProjectFormat.legacy;
  }
  return _ProjectFormat.unknown;
}

class ProjectFileService {
  static const String projectFileExtension = 'gmh';
  static const String projectFileDotExtension = '.gmh';
  static const String defaultProjectFileName =
      'untitled$projectFileDotExtension';
  static const String legacyProjectFileName = 'project.json';

  async_lib.Future<ProjectLoadResult?> loadProject(String projectFilePath) async {
    final file = File(projectFilePath);
    if (!file.existsSync()) {
      return null;
    }

    final raf = file.openSync();
    List<int> head;
    try {
      head = raf.readSync(4);
      raf.closeSync();
    } catch (e) {
      try {
        raf.closeSync();
      } catch (_) {}
      throw ProjectLoadException('读取项目文件头部失败: $e');
    }

    final format = _detectFormat(head);
    switch (format) {
      case _ProjectFormat.zip:
        return _loadFromZip(projectFilePath);
      case _ProjectFormat.legacy:
        return _loadFromLegacy(projectFilePath);
      case _ProjectFormat.unknown:
        throw const ProjectLoadException(
          '无法识别的项目文件格式（既不是新版 ZIP 也不是旧版 gzip/JSON）',
        );
    }
  }

  async_lib.Future<void> saveProject(
    String projectFilePath,
    ProjectModel project, {
    Map<String, List<int>>? assetBytes,
  }) async {
    final saveSw = Stopwatch()..start();
    await _ensureSaveParentExists(projectFilePath);
    if (project.formatVersion == 2) {
      await _writeZip(
        projectFilePath,
        project,
        assetBytes ?? const <String, List<int>>{},
      );
    } else {
      await _writeProjectFile(projectFilePath, project);
    }
    debugPrint(
      '[保存耗时] saveProject 总计: ${saveSw.elapsedMilliseconds}ms '
      '(文件: $projectFilePath, 资源数: ${assetBytes?.length ?? 0})',
    );
  }

  async_lib.Future<void> _writeZip(
    String projectFilePath,
    ProjectModel project,
    Map<String, List<int>> assetBytes,
  ) async {
    final zipSw = Stopwatch()..start();
    await ProjectArchiveService.writeToFileInIsolate(
      filePath: projectFilePath,
      model: project,
      assetMap: assetBytes,
    );
    debugPrint(
      '[保存耗时] ZIP 流式写盘: ${zipSw.elapsedMilliseconds}ms '
      '(资源数: ${assetBytes.length})',
    );
  }

  void saveProjectSync(
    String projectFilePath,
    ProjectModel project,
  ) {
    if (project.formatVersion == 2) {
      // 新格式必须走 ZIP 容器,同步路径仅支持老格式
      throw StateError('新格式(formatVersion=2)项目必须通过 saveProject 走 ZIP 保存');
    }
    _ensureSaveParentExistsSync(projectFilePath);
    _writeProjectFileSync(projectFilePath, project);
  }

  async_lib.Future<ProjectLoadResult?> _loadFromZip(
    String projectFilePath,
  ) async {
    final ArchiveLoadResult result;
    try {
      result = ProjectArchiveService.read(projectFilePath);
    } catch (e, st) {
      // ZIP 解析失败说明文件本身读不出模型,向上抛出让调用方提示且不覆盖原文件
      debugPrint('loadProject ZIP 解析失败($projectFilePath): $e\n$st');
      throw ProjectLoadException('新版格式(ZIP)项目解析失败: $e');
    }
    // 资源解包失败不再让整份项目加载失败:先试默认缓存目录,再退回系统临时目录
    Directory cacheDir;
    try {
      cacheDir = AssetCacheService.tryGetValidCache(projectFilePath) ??
          await AssetCacheService.extract(
            projectFilePath: projectFilePath,
            assetMap: result.assetMap,
            model: result.model,
          );
    } catch (e, st) {
      debugPrint('loadProject 解包到应用缓存失败($projectFilePath): $e\n$st');
      try {
        final fallbackRoot = Directory(
          p.join(Directory.systemTemp.path, 'gm_hub', 'project_cache'),
        );
        cacheDir = await AssetCacheService.extract(
          projectFilePath: projectFilePath,
          assetMap: result.assetMap,
          model: result.model,
          cacheRootOverride: fallbackRoot,
        );
      } catch (e2, st2) {
        debugPrint('loadProject 解包到临时目录失败($projectFilePath): $e2\n$st2');
        cacheDir = Directory(
          p.join(Directory.systemTemp.path, 'gm_hub', 'project_cache_missing'),
        );
      }
    }
    return ProjectLoadResult(
      model: result.model,
      resolver: EmbeddedAssetResolver(cacheDir),
      assetMap: result.assetMap,
    );
  }

  ProjectLoadResult? _loadFromLegacy(String projectFilePath) {
    final List<int> bytes;
    try {
      bytes = File(projectFilePath).readAsBytesSync();
    } catch (e) {
      throw ProjectLoadException('读取旧版项目文件失败: $e');
    }
    final decoded = _decodeProjectJson(bytes);
    if (decoded is! Map) {
      throw const ProjectLoadException('旧版项目文件内容不是有效的 gzip/JSON');
    }
    final ProjectModel model;
    try {
      model = ProjectModel.fromJson(decoded.cast<String, dynamic>());
    } catch (e) {
      throw ProjectLoadException('旧版项目数据解析失败: $e');
    }
    return ProjectLoadResult(
      model: model,
      resolver: LegacyAssetResolver(p.dirname(projectFilePath)),
      assetMap: const <String, List<int>>{},
    );
  }

  async_lib.Future<void> _ensureSaveParentExists(String projectFilePath) async {
    final file = File(projectFilePath);
    final parent = file.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
  }

  void _ensureSaveParentExistsSync(String projectFilePath) {
    final file = File(projectFilePath);
    final parent = file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
  }

  async_lib.Future<void> _writeProjectFile(
    String projectFilePath,
    ProjectModel project,
  ) async {
    final ext = p.extension(projectFilePath).toLowerCase();
    if (ext == '.json') {
      final jsonSw = Stopwatch()..start();
      final jsonText = await Isolate.run(() => project.toPrettyJson());
      debugPrint(
        '[保存耗时] JSON 序列化: ${jsonSw.elapsedMilliseconds}ms '
        '(${jsonText.length ~/ 1024}KB)',
      );
      final writeSw = Stopwatch()..start();
      final file = File(projectFilePath);
      await file.writeAsString(jsonText);
      debugPrint('[保存耗时] 写盘(JSON): ${writeSw.elapsedMilliseconds}ms');
      return;
    }
    final jsonSw = Stopwatch()..start();
    final compressed = await Isolate.run(() {
      final jsonText = project.toPrettyJson();
      return gzip.encode(utf8.encode(jsonText));
    });
    debugPrint(
      '[保存耗时] 序列化+gzip: ${jsonSw.elapsedMilliseconds}ms '
      '(压缩后 ${compressed.length ~/ 1024}KB)',
    );
    final writeSw = Stopwatch()..start();
    final file = File(projectFilePath);
    await file.writeAsBytes(compressed, flush: true);
    debugPrint('[保存耗时] 写盘(gzip): ${writeSw.elapsedMilliseconds}ms');
  }

  void _writeProjectFileSync(
    String projectFilePath,
    ProjectModel project,
  ) {
    final file = File(projectFilePath);
    final jsonText = project.toPrettyJson();
    final ext = p.extension(projectFilePath).toLowerCase();
    if (ext == '.json') {
      file.writeAsStringSync(jsonText, flush: true);
      return;
    }
    final compressed = gzip.encode(utf8.encode(jsonText));
    file.writeAsBytesSync(compressed, flush: true);
  }

  async_lib.Future<String> importImageFile(String sourcePath) async {
    return p.normalize(sourcePath);
  }

  async_lib.Future<String> importAudioFile(String sourcePath) async {
    return p.normalize(sourcePath);
  }

  dynamic _decodeProjectJson(List<int> rawBytes) {
    try {
      final uncompressed = gzip.decode(rawBytes);
      final text = utf8.decode(uncompressed);
      return jsonDecode(text);
    } catch (_) {
      // Ignore and fallback to plain JSON decoding.
    }
    try {
      final text = utf8.decode(rawBytes);
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
}
