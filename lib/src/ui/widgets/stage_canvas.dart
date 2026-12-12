import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../model/project_model.dart';
import '../../model/render_item.dart';
import '../../service/diag/screenshot_service.dart';
import 'stage/stage_hit_test.dart';
import 'stage/stage_layer_tile.dart';
import 'stage/text_layer_editor.dart';

class StageCanvas extends StatelessWidget {
  final List<RenderItem> renderList;
  final Listenable selectionListenable;
  final ValueGetter<String?> selectedIdResolver;
  final double canvasWidth;
  final double canvasHeight;
  final bool isOutputMode;
  final ValueChanged<String> onItemTap;
  final VoidCallback onBlankTap;
  final VoidCallback onPanStart;
  final VoidCallback onPanEnd;
  final ValueChanged<Offset> onPanDelta;
  final ValueChanged<double> onScaleByWheel;
  final ValueChanged<double> onRotateByWheel;
  final void Function(double scaleX, double scaleY)? onViewportScalesChanged;
  final Listenable textEditingListenable;
  final ValueGetter<String?> textEditingIdResolver;
  final ValueChanged<String> onTextEditRequest;
  final void Function(String id, String text) onTextEditCommit;
  final VoidCallback onTextEditCancel;
  final void Function(String id, double factor) onTextScale;

  const StageCanvas({
    super.key,
    required this.renderList,
    required this.selectionListenable,
    required this.selectedIdResolver,
    required this.canvasWidth,
    required this.canvasHeight,
    this.isOutputMode = false,
    required this.onItemTap,
    required this.onBlankTap,
    required this.onPanStart,
    required this.onPanEnd,
    required this.onPanDelta,
    required this.onScaleByWheel,
    required this.onRotateByWheel,
    this.onViewportScalesChanged,
    required this.textEditingListenable,
    required this.textEditingIdResolver,
    required this.onTextEditRequest,
    required this.onTextEditCommit,
    required this.onTextEditCancel,
    required this.onTextScale,
  });

  bool _shouldKeepSelectionOnTap({
    required Offset localPosition,
    required double scaleX,
    required double scaleY,
  }) {
    final currentSelectedId = selectedIdResolver();
    final selectedItem = _findRenderItemById(currentSelectedId);
    if (selectedItem == null) {
      return false;
    }

    return hitTestTopDown(
          renderList: [selectedItem],
          localPosition: localPosition,
          scaleX: scaleX,
          scaleY: scaleY,
          useFullBoundsHit: true,
        ) ==
        currentSelectedId;
  }

  RenderItem? _findRenderItemById(String? id) {
    if (id == null || id.isEmpty) {
      return null;
    }
    for (final item in renderList) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  bool _usesUniformScale(RenderItem item) {
    return item.type == NodeType.text || item.preserveAspect;
  }

  double _itemWidth(
    RenderItem item, {
    required double scaleX,
    required double uniformScale,
  }) {
    return item.baseWidth *
        item.worldScale *
        (_usesUniformScale(item) ? uniformScale : scaleX);
  }

  double _itemHeight(
    RenderItem item, {
    required double scaleY,
    required double uniformScale,
  }) {
    return item.baseHeight *
        item.worldScale *
        (_usesUniformScale(item) ? uniformScale : scaleY);
  }

  MouseCursor _cornerCursor(double signX, double signY) {
    return signX == signY
        ? SystemMouseCursors.resizeUpLeftDownRight
        : SystemMouseCursors.resizeUpRightDownLeft;
  }

  Widget _buildCornerHandle({
    required String nodeId,
    required double signX,
    required double signY,
    required double itemWidth,
    required double itemHeight,
  }) {
    const hitSize = 24.0;
    return Positioned(
      left: signX < 0 ? 0 : null,
      right: signX > 0 ? 0 : null,
      top: signY < 0 ? 0 : null,
      bottom: signY > 0 ? 0 : null,
      width: hitSize,
      height: hitSize,
      child: MouseRegion(
        cursor: _cornerCursor(signX, signY),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => onPanStart(),
          onPanUpdate: (details) {
            final extent = math.max(itemWidth, itemHeight);
            if (extent <= 0) {
              return;
            }
            final projected =
                details.delta.dx * signX + details.delta.dy * signY;
            final factor = (1 + projected / extent).clamp(0.5, 2.0);
            onTextScale(nodeId, factor);
          },
          onPanEnd: (_) => onPanEnd(),
          onPanCancel: onPanEnd,
          child: Center(
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: Colors.amber,
                border: Border.all(color: Colors.white, width: 1),
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.hardEdge,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scaleX = constraints.maxWidth / canvasWidth;
          final scaleY = constraints.maxHeight / canvasHeight;
          onViewportScalesChanged?.call(scaleX, scaleY);
          final uniformScale = scaleX < scaleY ? scaleX : scaleY;
          final editingId = textEditingIdResolver();
          final stageScene = RepaintBoundary(
            key: ScreenshotService.instance.stageKey,
            child: _StageCanvasScene(
              renderList: renderList,
              editingId: editingId,
              scaleX: scaleX,
              scaleY: scaleY,
              uniformScale: uniformScale,
            ),
          );
          return GestureDetector(
            onDoubleTapDown: isOutputMode
                ? null
                : (details) {
                    final hitId = hitTestTopDown(
                      renderList: renderList,
                      localPosition: details.localPosition,
                      scaleX: scaleX,
                      scaleY: scaleY,
                      useFullBoundsHit: true,
                    );
                    if (hitId == null) {
                      onBlankTap();
                      return;
                    }
                    onItemTap(hitId);
                    final hitItem = _findRenderItemById(hitId);
                    if (hitItem != null && hitItem.type == NodeType.text) {
                      onTextEditRequest(hitId);
                    }
                  },
            onTapDown: isOutputMode
                ? null
                : (details) {
                    final hitId = hitTestTopDown(
                      renderList: renderList,
                      localPosition: details.localPosition,
                      scaleX: scaleX,
                      scaleY: scaleY,
                    );
                    if (hitId != null) {
                      onItemTap(hitId);
                    } else if (_shouldKeepSelectionOnTap(
                      localPosition: details.localPosition,
                      scaleX: scaleX,
                      scaleY: scaleY,
                    )) {
                      return;
                    } else {
                      onBlankTap();
                    }
                  },
            onPanUpdate: isOutputMode ||
                    editingId != null ||
                    scaleX <= 0 ||
                    scaleY <= 0
                ? null
                : (d) => onPanDelta(
                      Offset(d.delta.dx / scaleX, d.delta.dy / scaleY),
                    ),
            onPanStart:
                isOutputMode || editingId != null ? null : (_) => onPanStart(),
            onPanEnd: isOutputMode || editingId != null ? null : (_) => onPanEnd(),
            onPanCancel: isOutputMode || editingId != null ? null : onPanEnd,
            child: Listener(
              onPointerSignal: isOutputMode
                  ? null
                  : (signal) {
                      if (signal is PointerScrollEvent) {
                        final isAltPressed =
                            HardwareKeyboard.instance.isAltPressed;
                        if (isAltPressed) {
                          onRotateByWheel(
                            signal.scrollDelta.dy < 0 ? -0.08 : 0.08,
                          );
                        } else {
                          onScaleByWheel(
                            signal.scrollDelta.dy < 0 ? 1.06 : 0.94,
                          );
                        }
                      }
                    },
              child: Container(
                width: double.infinity,
                height: double.infinity,
                color: const Color(0xFF182028),
                child: Stack(
                  children: [
                    Positioned.fill(child: stageScene),
                    ListenableBuilder(
                      listenable: selectionListenable,
                      builder: (context, child) {
                        final selectedItem = _findRenderItemById(
                          selectedIdResolver(),
                        );
                        if (selectedItem == null ||
                            selectedItem.id == editingId) {
                          return const SizedBox.shrink();
                        }
                        final isText = selectedItem.type == NodeType.text;
                        final itemWidth = _itemWidth(
                          selectedItem,
                          scaleX: scaleX,
                          uniformScale: uniformScale,
                        );
                        final itemHeight = _itemHeight(
                          selectedItem,
                          scaleY: scaleY,
                          uniformScale: uniformScale,
                        );
                        // 外扩一个手柄半径，保证角点手柄判定区完整落在 Stack 内。
                        const handleInset = 12.0;
                        return Positioned(
                          left: selectedItem.worldPosition.dx * scaleX -
                              handleInset,
                          top: selectedItem.worldPosition.dy * scaleY -
                              handleInset,
                          child: Transform.rotate(
                            angle: selectedItem.worldRotation,
                            alignment: Alignment.center,
                            child: SizedBox(
                              width: itemWidth + handleInset * 2,
                              height: itemHeight + handleInset * 2,
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    left: handleInset,
                                    top: handleInset,
                                    width: itemWidth,
                                    height: itemHeight,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          border: Border.all(
                                            color: Colors.amber,
                                            width: 1.5,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (isText && !selectedItem.lockedByAncestor) ...[
                                    _buildCornerHandle(
                                      nodeId: selectedItem.id,
                                      signX: -1,
                                      signY: -1,
                                      itemWidth: itemWidth,
                                      itemHeight: itemHeight,
                                    ),
                                    _buildCornerHandle(
                                      nodeId: selectedItem.id,
                                      signX: 1,
                                      signY: -1,
                                      itemWidth: itemWidth,
                                      itemHeight: itemHeight,
                                    ),
                                    _buildCornerHandle(
                                      nodeId: selectedItem.id,
                                      signX: -1,
                                      signY: 1,
                                      itemWidth: itemWidth,
                                      itemHeight: itemHeight,
                                    ),
                                    _buildCornerHandle(
                                      nodeId: selectedItem.id,
                                      signX: 1,
                                      signY: 1,
                                      itemWidth: itemWidth,
                                      itemHeight: itemHeight,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    ListenableBuilder(
                      listenable: textEditingListenable,
                      builder: (context, child) {
                        final editing = textEditingIdResolver();
                        if (editing == null) {
                          return const SizedBox.shrink();
                        }
                        final item = _findRenderItemById(editing);
                        if (item == null || item.type != NodeType.text) {
                          return const SizedBox.shrink();
                        }
                        return Positioned(
                          left: item.worldPosition.dx * scaleX -
                              TextLayerEditor.horizontalSlack,
                          top: item.worldPosition.dy * scaleY -
                              TextLayerEditor.verticalSlack,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Transform.rotate(
                                angle: item.worldRotation,
                                alignment: Alignment.center,
                                child: TextLayerEditor(
                                  key: ValueKey('text-editor-$editing'),
                                  item: item,
                                  textScale: item.worldScale * uniformScale,
                                  onCommit: (text) =>
                                      onTextEditCommit(editing, text),
                                  onCancel: onTextEditCancel,
                                ),
                              ),
                              // 操作提示固定在文字上方，不随文字旋转。
                              Positioned(
                                left: TextLayerEditor.horizontalSlack,
                                top: -26,
                                child: IgnorePointer(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xCC000000),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text(
                                      'Enter 换行 · Ctrl+Enter 完成 · Esc 取消',
                                      style: TextStyle(
                                        color: Colors.white70,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StageCanvasScene extends StatelessWidget {
  const _StageCanvasScene({
    required this.renderList,
    required this.editingId,
    required this.scaleX,
    required this.scaleY,
    required this.uniformScale,
  });

  final List<RenderItem> renderList;
  final String? editingId;
  final double scaleX;
  final double scaleY;
  final double uniformScale;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        for (final item in renderList)
          // 隐藏图层直接跳过:避免每帧为不可见图层建控件、解码大图
          if (item.id != editingId && item.visible)
            Positioned(
              left: item.worldPosition.dx * scaleX,
              top: item.worldPosition.dy * scaleY,
              child: Opacity(
                opacity: item.opacity,
                child: Transform.rotate(
                  angle: item.worldRotation,
                  alignment: Alignment.center,
                  child: StageLayerTile(
                    item: item,
                    textScale: item.worldScale * uniformScale,
                    width: item.baseWidth *
                        item.worldScale *
                        ((item.type == NodeType.text || item.preserveAspect)
                            ? uniformScale
                            : scaleX),
                    height: item.baseHeight *
                        item.worldScale *
                        ((item.type == NodeType.text || item.preserveAspect)
                            ? uniformScale
                            : scaleY),
                  ),
                ),
              ),
            ),
        if (renderList.isEmpty)
          const Center(
            child: Text(
              '暂无可渲染图层',
              style: TextStyle(color: Colors.white70),
            ),
          ),
      ],
    );
  }
}
