import 'dart:io';

import 'package:flutter/material.dart';

import '../model/project_model.dart';
import '../model/render_item.dart';

class RenderItemContent extends StatelessWidget {
  const RenderItemContent({
    super.key,
    required this.item,
    required this.renderedHeight,
    required this.showImagePlaceholder,
    this.textScale = 1,
  });

  final RenderItem item;
  final double? renderedHeight;
  final bool showImagePlaceholder;

  /// 文字的物理缩放系数（世界缩放 x 视口缩放），用于直接按真实字号绘制。
  final double textScale;

  @override
  Widget build(BuildContext context) {
    if (item.type == NodeType.text) {
      final scale = textScale.isFinite && textScale > 0 ? textScale : 1.0;
      final fontSize =
          ((item.textFontSize ?? 34).clamp(8, 256) * scale).toDouble();
      return Padding(
        padding: EdgeInsets.fromLTRB(2 * scale, 1 * scale, 2 * scale, 1 * scale),
        child: Text(
          item.text ?? item.name,
          maxLines: null,
          softWrap: false,
          overflow: TextOverflow.visible,
          style: TextStyle(
            color: Color(_safeColor(item.textColorValue)),
            fontWeight: FontWeight.w700,
            fontSize: fontSize,
            // 行框取字号本身，并让行距在上下均分，避免中文回退字体的
            // ascender 留白随字号放大而越来越明显。
            height: 1,
            leadingDistribution: TextLeadingDistribution.even,
          ),
        ),
      );
    }
    final path = item.assetAbsolutePath;
    if (path != null && path.isNotEmpty) {
      return Image.file(
        File(path),
        fit: (item.isBackground || item.stretchToFill)
            ? BoxFit.fill
            : BoxFit.contain,
        errorBuilder: (context, error, stackTrace) {
          return showImagePlaceholder
              ? _imagePlaceholder()
              : const SizedBox.shrink();
        },
      );
    }
    if (!showImagePlaceholder) {
      return const SizedBox.shrink();
    }
    return _imagePlaceholder();
  }

  Widget _imagePlaceholder() {
    return Center(
      child: Icon(
        Icons.image_outlined,
        size: 28,
        color: item.lockedByAncestor ? Colors.black45 : Colors.black87,
      ),
    );
  }

  int _safeColor(int? value) {
    if (value == null) {
      return 0xFFFFFFFF;
    }
    if (value < 0 || value > 0xFFFFFFFF) {
      return 0xFFFFFFFF;
    }
    return value;
  }
}
