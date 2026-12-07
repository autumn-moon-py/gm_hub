import 'package:flutter/material.dart';

import '../model/render_item.dart';
import '../render/render_item_content.dart';

class OutputRenderTile extends StatelessWidget {
  const OutputRenderTile({
    super.key,
    required this.item,
    required this.renderedHeight,
    this.textScale = 1,
  });

  final RenderItem item;
  final double? renderedHeight;
  final double textScale;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.transparent),
        RenderItemContent(
          item: item,
          renderedHeight: renderedHeight,
          showImagePlaceholder: false,
          textScale: textScale,
        ),
      ],
    );
  }
}
