import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../model/render_item.dart';

/// 画布内联文字编辑器：双击文字图层后就地输入，样式与渲染保持一致。
class TextLayerEditor extends StatefulWidget {
  const TextLayerEditor({
    super.key,
    required this.item,
    required this.textScale,
    required this.onCommit,
    required this.onCancel,
  });

  /// 输入框四周的留白：给光标与行高留余量，避免恰好占满宽度时强制换行。
  static const double horizontalSlack = 16;
  static const double verticalSlack = 6;

  final RenderItem item;
  final double textScale;
  final ValueChanged<String> onCommit;
  final VoidCallback onCancel;

  @override
  State<TextLayerEditor> createState() => _TextLayerEditorState();
}

class _TextLayerEditorState extends State<TextLayerEditor> {
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  bool _finished = false;

  double get _scale =>
      widget.textScale.isFinite && widget.textScale > 0 ? widget.textScale : 1;

  @override
  void initState() {
    super.initState();
    final initial = widget.item.text ?? widget.item.name;
    _controller = TextEditingController(text: initial)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: initial.length,
      );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _commit() {
    if (_finished) {
      return;
    }
    _finished = true;
    _focusNode.unfocus();
    widget.onCommit(_controller.text);
  }

  void _cancel() {
    if (_finished) {
      return;
    }
    _finished = true;
    _focusNode.unfocus();
    widget.onCancel();
  }

  int _safeColor(int? value) {
    if (value == null || value < 0 || value > 0xFFFFFFFF) {
      return 0xFFFFFFFF;
    }
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = ((widget.item.textFontSize ?? 34).clamp(8, 256) * _scale)
        .toDouble();
    final color = Color(_safeColor(widget.item.textColorValue));
    final style = TextStyle(
      color: color,
      fontWeight: FontWeight.w700,
      fontSize: fontSize,
      height: 1,
      leadingDistribution: TextLeadingDistribution.even,
    );
    // 盒子左右/上下对称外扩，保证旋转中心与渲染文字一致；内容仍从原文字位置开始。
    return SizedBox(
      width:
          widget.item.baseWidth * _scale + TextLayerEditor.horizontalSlack * 2,
      height:
          widget.item.baseHeight * _scale + TextLayerEditor.verticalSlack * 2,
      child: Padding(
        padding: const EdgeInsets.only(
          left: TextLayerEditor.horizontalSlack,
          top: TextLayerEditor.verticalSlack,
        ),
        child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): _cancel,
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
              ): _commit,
            },
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              cursorColor: Colors.amber,
              cursorWidth: 2,
              style: style,
              textAlignVertical: TextAlignVertical.top,
              onTapOutside: (_) => _commit(),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.fromLTRB(
                  2 * _scale,
                  1 * _scale,
                  2 * _scale,
                  1 * _scale,
                ),
                hintText: '输入文字',
                hintStyle: TextStyle(
                  color: color.withValues(alpha: 0.4),
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
    );
  }
}
