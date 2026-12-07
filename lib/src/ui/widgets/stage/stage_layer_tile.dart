import 'package:flutter/material.dart';

import '../../../model/project_model.dart';
import '../../../model/render_item.dart';
import '../../../render/render_color.dart';
import '../../../render/render_item_content.dart';

class StageLayerTile extends StatelessWidget {
  const StageLayerTile({
    super.key,
    required this.item,
    this.width,
    this.height,
    this.textScale = 1,
  });

  final RenderItem item;
  final double? width;
  final double? height;
  final double textScale;

  @override
  Widget build(BuildContext context) {
    if (!item.visible) {
      return SizedBox(width: width ?? 0, height: height ?? 0);
    }

    // 文字按物理尺寸直接布局，避免 Transform.scale 造成的模糊与位置偏移。
    if (item.type == NodeType.text) {
      return SizedBox(
        width: width ?? item.baseWidth * textScale,
        height: height ?? item.baseHeight * textScale,
        child: RenderItemContent(
          item: item,
          renderedHeight: height,
          showImagePlaceholder: true,
          textScale: textScale,
        ),
      );
    }

    final backgroundColor = item.type == NodeType.image
        ? Colors.transparent
        : colorFromSeed(item.id);

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: backgroundColor),
      child: RenderItemContent(
        item: item,
        renderedHeight: height,
        showImagePlaceholder: true,
      ),
    );
  }
}
