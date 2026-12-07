import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 仅 debug 使用的诊断工具：检测“存在但没有任何父节点按遍历顺序列出”的语义节点。
///
/// Flutter Windows 引擎遇到这类节点会整批拒绝 AXTree 更新并打印
/// `Failed to update ui::AXTree`。把节点详情写到 `.dart_tool/semantics_orphans.log`
/// 便于定位是哪个组件产生的孤儿节点。
void startSemanticsOrphanReporter(String windowLabel) {
  if (!kDebugMode) {
    return;
  }
  final logFile = File(
    '${Directory.current.path}/.dart_tool/semantics_orphans.log',
  );
  final reported = <String>{};
  DateTime? lastChecked;

  void appendReport(List<SemanticsNode> orphans) {
    final buffer = StringBuffer();
    for (final node in orphans) {
      final data = node.getSemanticsData();
      final key = '${node.id}|${data.label}|${data.tooltip}';
      if (!reported.add(key)) {
        continue;
      }
      buffer.writeln(
        '[${DateTime.now().toIso8601String()}] [$windowLabel] '
        'id=${node.id} label="${data.label}" tooltip="${data.tooltip}" '
        'rect=${node.rect}',
      );
      buffer.writeln(node.toStringDeep());
    }
    if (buffer.isEmpty) {
      return;
    }
    try {
      logFile.parent.createSync(recursive: true);
      logFile.writeAsStringSync(
        buffer.toString(),
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // 诊断失败不应影响应用。
    }
  }

  // 每帧语义刷新后再检查，避免只在某一帧出现的孤儿节点被漏掉。
  void scheduleCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = DateTime.now();
      final shouldCheck =
          lastChecked == null ||
          now.difference(lastChecked!) >= const Duration(milliseconds: 120);
      if (shouldCheck) {
        lastChecked = now;
        if (SemanticsBinding.instance.semanticsEnabled) {
          final orphans = _collectOrphans();
          if (orphans.isNotEmpty) {
            appendReport(orphans);
          }
        }
      }
      scheduleCheck();
    });
  }

  scheduleCheck();
}

List<SemanticsNode> _collectOrphans() {
  final kept = <SemanticsNode>{};
  final listed = <int>{};

  void keep(SemanticsNode node) {
    kept.add(node);
    node.visitChildren((child) {
      keep(child);
      return true;
    });
  }

  void list(SemanticsNode node) {
    listed.add(node.id);
    for (final child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      list(child);
    }
  }

  void visitOwner(PipelineOwner owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) {
      keep(root);
      list(root);
    }
    owner.visitChildren(visitOwner);
  }

  visitOwner(RendererBinding.instance.rootPipelineOwner);
  return kept.where((node) => !listed.contains(node.id)).toList();
}
