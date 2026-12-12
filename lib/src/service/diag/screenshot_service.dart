import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'event_log.dart';

/// 运行时截图。
///
/// 抓取舞台或主窗口的当前画面并落盘，返回文件路径供外部读取。
/// 只覆盖主窗口内挂载的目标；子窗口是独立引擎，暂不支持。
class ScreenshotService {
  ScreenshotService._();

  static final ScreenshotService instance = ScreenshotService._();

  final GlobalKey stageKey = GlobalKey(debugLabel: 'gmhub.stage');
  final GlobalKey windowKey = GlobalKey(debugLabel: 'gmhub.window');

  static const List<String> targets = <String>['stage', 'window'];

  Future<Map<String, Object?>> capture({
    required String target,
    double pixelRatio = 1,
    String? outputPath,
  }) async {
    final key = _keyFor(target);
    if (key == null) {
      throw ArgumentError.value(
        target,
        'target',
        '可选目标: ${targets.join(', ')}',
      );
    }

    // 等一帧，避免抓到正在重建的半成品画面。
    // 窗口静止时不会有新帧，先显式请求一次，再给等待加超时，防止外部调用被永久挂起。
    final binding = WidgetsBinding.instance;
    binding.ensureVisualUpdate();
    try {
      await binding.endOfFrame.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      // 拿不到新帧时直接用当前画面
    }

    final renderObject = key.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) {
      throw StateError('目标未挂载: $target');
    }

    final image = await renderObject.toImage(
      pixelRatio: pixelRatio > 0 ? pixelRatio : 1,
    );
    final width = image.width;
    final height = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) {
      throw StateError('PNG 编码失败: $target');
    }

    final bytes = data.buffer.asUint8List();
    final file = _resolveFile(target, outputPath);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);

    return <String, Object?>{
      'target': target,
      'path': file.path,
      'width': width,
      'height': height,
      'bytes': bytes.length,
    };
  }

  GlobalKey? _keyFor(String target) => switch (target) {
    'stage' => stageKey,
    'window' => windowKey,
    _ => null,
  };

  File _resolveFile(String target, String? outputPath) {
    final explicit = outputPath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return File(explicit);
    }
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-');
    return File(
      p.join(EventLog.instance.directory.path, 'shots', '$stamp-$target.png'),
    );
  }
}
