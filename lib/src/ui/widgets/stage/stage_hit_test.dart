import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../model/project_model.dart';
import '../../../model/render_item.dart';

String? hitTestTopDown({
  required List<RenderItem> renderList,
  required Offset localPosition,
  required double scaleX,
  required double scaleY,
  bool useFullBoundsHit = false,
}) {
  final uniformScale = math.min(scaleX, scaleY);

  for (var i = renderList.length - 1; i >= 0; i--) {
    final item = renderList[i];
    if (!item.visible || item.opacity <= 0) {
      continue;
    }
    // 文字与 preserveAspect 图层一样使用等比缩放，避免窗口尺寸变化时错位。
    final useUniformScale =
        item.type == NodeType.text || item.preserveAspect;
    final rect = Rect.fromLTWH(
      item.worldPosition.dx * scaleX,
      item.worldPosition.dy * scaleY,
      item.baseWidth * item.worldScale * (useUniformScale ? uniformScale : scaleX),
      item.baseHeight * item.worldScale * (useUniformScale ? uniformScale : scaleY),
    );
    final center = rect.center;
    final local = localPosition - center;
    final cosTheta = math.cos(-item.worldRotation);
    final sinTheta = math.sin(-item.worldRotation);
    final rotated = Offset(
      local.dx * cosTheta - local.dy * sinTheta,
      local.dx * sinTheta - local.dy * cosTheta,
    );
    final unrotatedPoint = center + rotated;
    if (!rect.contains(unrotatedPoint)) {
      continue;
    }
    return item.id;
  }
  return null;
}
