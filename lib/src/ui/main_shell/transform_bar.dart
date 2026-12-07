import 'dart:async';

import 'package:flutter/material.dart';

import '../../model/project_model.dart';
import '../facade/project_ui_facade.dart';

class TransformBar extends StatelessWidget {
  const TransformBar({
    super.key,
    required this.facade,
  });

  final StageEditorFacade facade;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        facade.transformListenable,
        facade.selectionListenable,
      ]),
      builder: (context, child) {
        final selectedCount =
            facade.selectedIds.where((id) => id != 'root').length;
        if (selectedCount > 1) {
          return _buildMultiSelectionBar(selectedCount: selectedCount);
        }

        final node = facade.selectedNode;
        if (node == null) {
          return Container(
            height: 34,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFEFF3F6),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text('未选择对象'),
          );
        }
        return _buildSingleSelectionBar(
          context: context,
          node: node,
        );
      },
    );
  }

  Widget _buildMultiSelectionBar({required int selectedCount}) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF3F6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Text('已选：$selectedCount'),
            const SizedBox(width: 8),
            _alignBtn(
              tooltip: '左对齐',
              icon: Icons.format_align_left,
              onPressed: facade.alignLeft,
            ),
            _alignBtn(
              tooltip: '水平居中',
              icon: Icons.format_align_center,
              onPressed: facade.alignHCenter,
            ),
            _alignBtn(
              tooltip: '右对齐',
              icon: Icons.format_align_right,
              onPressed: facade.alignRight,
            ),
            const SizedBox(width: 4),
            _alignBtn(
              tooltip: '顶对齐',
              icon: Icons.vertical_align_top,
              onPressed: facade.alignTop,
            ),
            _alignBtn(
              tooltip: '垂直居中',
              icon: Icons.vertical_align_center,
              onPressed: facade.alignVCenter,
            ),
            _alignBtn(
              tooltip: '底对齐',
              icon: Icons.vertical_align_bottom,
              onPressed: facade.alignBottom,
            ),
            const SizedBox(width: 4),
            _alignBtn(
              tooltip: '横向分布',
              icon: Icons.swap_horiz,
              onPressed: facade.distributeH,
            ),
            _alignBtn(
              tooltip: '纵向分布',
              icon: Icons.swap_vert,
              onPressed: facade.distributeV,
            ),
            const SizedBox(width: 4),
            _alignBtn(
              tooltip: '水平居中到画布',
              icon: Icons.view_week,
              onPressed: facade.centerSelectionHorizontally,
            ),
            _alignBtn(
              tooltip: '垂直居中到画布',
              icon: Icons.view_agenda,
              onPressed: facade.centerSelectionVertically,
            ),
            const SizedBox(width: 4),
            _alignBtn(
              tooltip: '页面顶对齐',
              icon: Icons.vertical_align_top,
              onPressed: facade.alignSelectionToCanvasTop,
            ),
            _alignBtn(
              tooltip: '页面底对齐',
              icon: Icons.vertical_align_bottom,
              onPressed: facade.alignSelectionToCanvasBottom,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSingleSelectionBar({
    required BuildContext context,
    required NodeModel node,
  }) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF3F6),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (node.type == NodeType.text)
                _alignBtn(
                  tooltip: '编辑文字样式',
                  icon: Icons.text_fields,
                  onPressed: () => _showTextEditDialog(context, node),
                ),
              _alignBtn(
                tooltip: '放大',
                icon: Icons.zoom_in,
                onPressed: () => facade.scaleSelection(1.05),
              ),
              _alignBtn(
                tooltip: '缩小',
                icon: Icons.zoom_out,
                onPressed: () => facade.scaleSelection(0.95),
              ),
              _alignBtn(
                tooltip: '逆时针旋转',
                icon: Icons.rotate_left,
                onPressed: () => facade.rotateSelection(-0.08),
              ),
              _alignBtn(
                tooltip: '顺时针旋转',
                icon: Icons.rotate_right,
                onPressed: () => facade.rotateSelection(0.08),
              ),
              _alignBtn(
                tooltip: '重置旋转',
                icon: Icons.sync,
                onPressed: facade.resetSelectionRotation,
              ),
              _alignBtn(
                tooltip: '水平居中到画布',
                icon: Icons.format_align_center,
                onPressed: facade.centerSelectionHorizontally,
              ),
              _alignBtn(
                tooltip: '垂直居中到画布',
                icon: Icons.vertical_align_center,
                onPressed: facade.centerSelectionVertically,
              ),
              _alignBtn(
                tooltip: '页面顶对齐',
                icon: Icons.vertical_align_top,
                onPressed: facade.alignSelectionToCanvasTop,
              ),
              _alignBtn(
                tooltip: '页面底对齐',
                icon: Icons.vertical_align_bottom,
                onPressed: facade.alignSelectionToCanvasBottom,
              ),
              if (node.type == NodeType.image)
                _alignBtn(
                  tooltip: '重置图片到中心',
                  icon: Icons.filter_center_focus,
                  onPressed: facade.resetSelectionImageTransform,
                ),
              _alignBtn(
                tooltip: '拉伸到输出尺寸',
                icon: Icons.fit_screen,
                onPressed: (node.type == NodeType.image || node.isGroup)
                    ? facade.stretchSelectionToOutputSize
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showTextEditDialog(
    BuildContext context,
    NodeModel node,
  ) async {
    // 先收起悬浮提示，避免 Tooltip 的 OverlayPortal 被弹窗 BlockSemantics 遮住
    // 后变成孤儿语义节点，触发 Windows AXTree 报错。
    Tooltip.dismissAllToolTips();
    final textController = TextEditingController(text: node.text ?? node.name);
    var fontSize = (node.fontSize ?? 34).clamp(8.0, 256.0);
    var textColorValue = node.textColorValue ?? 0xFFFFFFFF;
    final presets = <int>[
      0xFFFFFFFF,
      0xFFFFE082,
      0xFFFFCDD2,
      0xFFB3E5FC,
      0xFFB2DFDB,
      0xFFC5CAE9,
      0xFF212121,
    ];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('编辑文字图层'),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: textController,
                      decoration: const InputDecoration(
                        labelText: '文字内容',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text('字号 ${fontSize.toStringAsFixed(0)}'),
                    Slider(
                      min: 8,
                      max: 256,
                      divisions: 248,
                      value: fontSize,
                      onChanged: (value) => setState(() {
                        fontSize = value;
                      }),
                    ),
                    const SizedBox(height: 4),
                    const Text('颜色'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final color in presets)
                          InkWell(
                            onTap: () => setState(() {
                              textColorValue = color;
                            }),
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: Color(color),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: textColorValue == color
                                      ? const Color(0xFF1565C0)
                                      : Colors.black26,
                                  width: textColorValue == color ? 2 : 1,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    Navigator.pop(context, false);
                  },
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    Navigator.pop(context, true);
                  },
                  child: const Text('应用'),
                ),
              ],
            );
          },
        );
      },
    );
    if (confirmed == true) {
      facade.updateSelectedTextLayer(
        text: textController.text,
        fontSize: fontSize,
        textColorValue: textColorValue,
      );
    }
    textController.dispose();
  }

  Widget _alignBtn({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    // 每个带 Tooltip 的按钮独立成语义节点，避免多个 traversalParentIdentifier
    // 合并到同一节点后，Tooltip 的 OverlayPortal 变成孤儿节点。
    return Semantics(
      container: true,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
