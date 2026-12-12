import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../facade/project_ui_facade.dart';
import 'layer_tree_panel.dart';

class RightSidebarPanel extends StatelessWidget {
  const RightSidebarPanel({super.key, required this.facade});

  final LayerTreeFacade facade;

  static const double _sectionHeaderHeight = 42;
  static const double _sectionBorderWidth = 1;
  static const double _sectionSpacing = 8;

  @override
  Widget build(BuildContext context) {
    // 笔记编辑器(TextField)构建较重,缓存实例避免图层树刷新时连带重建
    final notesSection = _SidebarSection(
      title: '笔记区',
      onToggle: facade.toggleNotesPanelCollapsed,
      child: _NotesEditor(facade: facade),
    );
    return ListenableBuilder(
      listenable: facade.treeListenable,
      child: notesSection,
      builder: (context, child) {
        final notesCollapsed = facade.notesPanelCollapsed;
        final treeCollapsed = facade.layerTreePanelCollapsed;
        return Container(
          color: const Color(0xFFF3F7FA),
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!notesCollapsed)
                Expanded(
                  child: child!,
                ),
              if (notesCollapsed)
                _SidebarCollapsedSection(
                  title: '笔记区',
                  onToggle: facade.toggleNotesPanelCollapsed,
                ),
              const SizedBox(height: _sectionSpacing),
              if (!treeCollapsed)
                Expanded(
                  child: _SidebarSection(
                    title: '图层树',
                    onToggle: facade.toggleLayerTreePanelCollapsed,
                    trailing: LayerTreeSelectionActions(facade: facade),
                    child: LayerTreePanel(facade: facade, showHeader: false),
                  ),
                ),
              if (treeCollapsed)
                _SidebarCollapsedSection(
                  title: '图层树',
                  onToggle: facade.toggleLayerTreePanelCollapsed,
                ),
            ],
          ),
        );
      },
    );
  }

  static const double _collapsedSectionHeight =
      _sectionHeaderHeight + _sectionBorderWidth * 2;
}

class _SidebarSection extends StatelessWidget {
  const _SidebarSection({
    required this.title,
    required this.onToggle,
    required this.child,
    this.trailing,
  });

  final String title;
  final VoidCallback onToggle;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFFF3F7FA),
        border: Border.all(color: const Color(0xFFD7E0E6)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Column(
          children: [
            _SidebarHeader(
              title: title,
              onToggle: onToggle,
              trailing: trailing,
              collapsed: false,
            ),
            const Divider(height: 1, thickness: 1),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class _SidebarCollapsedSection extends StatelessWidget {
  const _SidebarCollapsedSection({required this.title, required this.onToggle});

  final String title;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: RightSidebarPanel._collapsedSectionHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFFF3F7FA),
          border: Border.all(color: const Color(0xFFD7E0E6)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: _SidebarHeader(
            title: title,
            onToggle: onToggle,
            collapsed: true,
          ),
        ),
      ),
    );
  }
}

class _SidebarHeader extends StatelessWidget {
  const _SidebarHeader({
    required this.title,
    required this.onToggle,
    required this.collapsed,
    this.trailing,
  });

  final String title;
  final VoidCallback onToggle;
  final bool collapsed;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFDDE5EA),
      child: InkWell(
        onTap: onToggle,
        child: SizedBox(
          height: RightSidebarPanel._sectionHeaderHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                if (trailing != null) ...[
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: trailing!,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                Icon(
                  collapsed
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_up_rounded,
                  color: const Color(0xFF42515C),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NotesEditor extends StatefulWidget {
  const _NotesEditor({required this.facade, this.showExpandButton = true});

  final LayerTreeFacade facade;
  final bool showExpandButton;

  @override
  State<_NotesEditor> createState() => _NotesEditorState();
}

class _NotesEditorState extends State<_NotesEditor>
    with WidgetsBindingObserver {
  static const double _expandButtonSize = 34;
  static const double _expandButtonRightInset = 10;
  static const double _expandButtonBottomInset = 10;
  static const Duration _notesSyncDebounceDuration = Duration(
    milliseconds: 120,
  );
  static const MethodChannel _imeDiagnosticsChannel = MethodChannel(
    'gm_hub/ime_diagnostics',
  );
  static final RegExp _asciiLetterRunPattern = RegExp(r'[A-Za-z]{2,}');

  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late final ScrollController _scrollController;
  Timer? _notesSyncTimer;
  String _syncedText = '';

  // 输入连接重建期间临时置为只读，保持焦点不离开输入框。
  bool _rebuildingConnection = false;
  // IME 失联观测状态。
  bool _imeFailureReported = false;
  bool _imeCheckInFlight = false;
  String _imeBaselineText = '';
  DateTime? _lastRebuildAt;
  final List<String> _imeEvents = <String>[];

  @override
  void initState() {
    super.initState();
    _syncedText = widget.facade.notesText;
    _imeBaselineText = _syncedText;
    _controller = TextEditingController(text: _syncedText);
    _focusNode = FocusNode(debugLabel: 'notes editor');
    _scrollController = ScrollController(
      initialScrollOffset: widget.facade.notesEditorViewState.scrollOffset,
    );
    _controller.addListener(_handleTextChanged);
    _focusNode.addListener(_saveViewState);
    _scrollController.addListener(_saveViewState);
    widget.facade.notesFontSizeListenable.addListener(_onFontSizeChanged);
    widget.facade.notesListenable.addListener(_onNotesChanged);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusNode.hasFocus) {
        return;
      }
      _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant _NotesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.facade != widget.facade) {
      oldWidget.facade.notesListenable.removeListener(_onNotesChanged);
      widget.facade.notesListenable.addListener(_onNotesChanged);
    }
    _syncFromStore();
  }

  /// 把 store 中的笔记同步到输入框。
  ///
  /// 仅当本地没有未提交输入且不在输入法组字中时才覆盖，避免打断输入；
  /// 不再依赖焦点状态，避免切换项目后旧笔记被写回新项目。
  void _syncFromStore() {
    final nextText = widget.facade.notesText;
    if (nextText == _syncedText || nextText == _controller.text) {
      return;
    }
    if (_notesSyncTimer != null || _controller.value.composing.isValid) {
      return;
    }
    final savedSelection = widget.facade.notesEditorViewState.selection;
    final baseOffset = savedSelection == null
        ? nextText.length
        : savedSelection.baseOffset.clamp(0, nextText.length);
    final extentOffset = savedSelection == null
        ? nextText.length
        : savedSelection.extentOffset.clamp(0, nextText.length);
    _syncedText = nextText;
    _imeBaselineText = nextText;
    _controller.value = TextEditingValue(
      text: nextText,
      selection: savedSelection == null
          ? TextSelection.collapsed(offset: nextText.length)
          : TextSelection(baseOffset: baseOffset, extentOffset: extentOffset),
    );
  }

  void _onNotesChanged() {
    _syncFromStore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      return;
    }
    _recordImeEvent('lifecycle=resumed');
    // Flutter 会先恢复 lifecycle、再恢复输入框焦点，因此延后一帧判断。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focusNode.hasFocus) {
        return;
      }
      if (_controller.value.composing.isValid) {
        return;
      }
      _rebuildInputConnection();
    });
  }

  /// 窗口重新激活后重建输入连接，规避 Windows IME 未重新关联导致的只能输入英文。
  ///
  /// 通过 readOnly 翻转触发 EditableText 关闭并重新打开输入连接，
  /// 焦点始终留在输入框上，避免 unfocus 导致 Windows 把输入法状态重置为英文。
  void _rebuildInputConnection() {
    if (!mounted || _rebuildingConnection) {
      return;
    }
    _recordImeEvent('重建输入连接(readOnly)');
    _lastRebuildAt = DateTime.now();
    setState(() => _rebuildingConnection = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      setState(() => _rebuildingConnection = false);
    });
  }

  void _recordImeEvent(String label) {
    final now = DateTime.now();
    final timestamp = '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
    _imeEvents.add('$timestamp $label');
    if (_imeEvents.length > 8) {
      _imeEvents.removeAt(0);
    }
  }

  @override
  void dispose() {
    _flushPendingNotesSync();
    _controller.removeListener(_handleTextChanged);
    _focusNode.removeListener(_saveViewState);
    _scrollController.removeListener(_saveViewState);
    widget.facade.notesFontSizeListenable.removeListener(_onFontSizeChanged);
    widget.facade.notesListenable.removeListener(_onNotesChanged);
    WidgetsBinding.instance.removeObserver(this);
    _notesSyncTimer?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onFontSizeChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// 观测 IME 失联：输入法处于中文模式，但字符未经组字直接以 ASCII 上屏。
  void _maybeDetectImeFailure() {
    final value = _controller.value;
    final nextText = value.text;
    final previousText = _imeBaselineText;
    _imeBaselineText = nextText;

    if (value.composing.isValid) {
      // 组字流程正常，重置上报标记，等待下一次异常。
      _imeFailureReported = false;
      return;
    }
    if (_imeFailureReported || _imeCheckInFlight || !_focusNode.hasFocus) {
      return;
    }
    final added = nextText.startsWith(previousText)
        ? nextText.substring(previousText.length)
        : nextText;
    // 只关注连续 ASCII 字母直接落盘的情况。
    if (!_asciiLetterRunPattern.hasMatch(added)) {
      return;
    }
    _imeCheckInFlight = true;
    unawaited(_checkNativeImeThenReport(added));
  }

  Future<void> _checkNativeImeThenReport(String added) async {
    Map<Object?, Object?>? status;
    try {
      final dynamic raw =
          await _imeDiagnosticsChannel.invokeMethod<dynamic>('status');
      status = raw is Map ? Map<Object?, Object?>.from(raw) : null;
    } on PlatformException {
      status = null;
    } on MissingPluginException {
      status = null;
    } finally {
      _imeCheckInFlight = false;
    }
    if (!mounted || status == null) {
      return;
    }
    final hasContext = status['hasContext'] == true;
    final nativeMode = status['nativeMode'] == true;
    final lastRebuild = _lastRebuildAt;
    final recentlyRebuilt =
        lastRebuild != null &&
        DateTime.now().difference(lastRebuild) < const Duration(seconds: 60);
    // 中文模式却没有组字，或刚重建过连接且当前只拿到 ASCII，都判定为失联。
    if (!hasContext || !(nativeMode || recentlyRebuilt)) {
      return;
    }
    if (!_focusNode.hasFocus || _controller.value.composing.isValid) {
      return;
    }
    _imeFailureReported = true;
    _recordImeEvent('检测到 IME 失联');
    await _reportImeFailure(added, status);
  }

  Future<void> _reportImeFailure(
    String added,
    Map<Object?, Object?> status,
  ) async {
    final evidence = _buildImeEvidence(added, status);
    try {
      await Clipboard.setData(ClipboardData(text: evidence));
    } on PlatformException {
      // 剪贴板写入失败时不阻断弹窗。
    }
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('检测到中文输入法异常'),
        content: SingleChildScrollView(
          child: Text(
            '输入法处于中文模式，但字符未经组字直接以英文上屏。\n'
            '诊断证据已复制到剪贴板，可直接粘贴反馈。\n\n$evidence',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  String _buildImeEvidence(String added, Map<Object?, Object?> status) {
    final buffer = StringBuffer()
      ..writeln('[GM Hub IME 诊断]')
      ..writeln('时间: ${DateTime.now().toIso8601String()}')
      ..writeln(
        '系统: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      )
      ..writeln('Dart: ${Platform.version}')
      ..writeln('生命周期: ${WidgetsBinding.instance.lifecycleState}')
      ..writeln('备注区焦点: ${_focusNode.hasFocus}')
      ..writeln('composing: ${_controller.value.composing}')
      ..writeln('新增文本: ${added.replaceAll('\n', r'\n')}')
      ..writeln('输入框长度: ${_controller.text.length}')
      ..writeln(
        '原生 IME: hasContext=${status['hasContext']} open=${status['open']} '
        'nativeMode=${status['nativeMode']} hkl=${status['hkl']} '
        'conversion=${status['conversion']} sentence=${status['sentence']}',
      )
      ..writeln('最近事件:');
    for (final event in _imeEvents) {
      buffer.writeln('  - $event');
    }
    return buffer.toString();
  }

  void _handleTextChanged() {
    final nextText = _controller.text;
    if (nextText == _syncedText) {
      return;
    }
    _syncedText = nextText;
    _maybeDetectImeFailure();
    _notesSyncTimer?.cancel();
    _notesSyncTimer = Timer(_notesSyncDebounceDuration, () {
      _notesSyncTimer = null;
      if (!mounted) {
        return;
      }
      widget.facade.updateNotesText(nextText);
      _saveViewState();
    });
  }

  void _flushPendingNotesSync() {
    final timer = _notesSyncTimer;
    if (timer == null) {
      return;
    }
    timer.cancel();
    _notesSyncTimer = null;
    widget.facade.updateNotesText(_syncedText);
  }

  void _saveViewState() {
    widget.facade.updateNotesEditorViewState(
      widget.facade.notesEditorViewState.copyWith(
        selection: _controller.selection,
        scrollOffset: _scrollController.hasClients
            ? _scrollController.offset
            : 0,
      ),
    );
  }

  void _openFullscreenEditor() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _NotesFullscreenPage(facade: widget.facade),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(color: Colors.white),
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(
                right: 0,
                bottom: widget.showExpandButton
                    ? _expandButtonBottomInset + _expandButtonSize + 8
                    : 0,
              ),
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                scrollController: _scrollController,
                readOnly: _rebuildingConnection,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                expands: true,
                maxLines: null,
                minLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(
                  fontSize: widget.facade.notesFontSize,
                  height: 1.45,
                  color: const Color(0xFF22323A),
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.fromLTRB(12, 10, 12, 12),
                  hintText: '在这里记录笔记...',
                ),
              ),
            ),
          ),
          if (widget.showExpandButton)
            Positioned(
              right: _expandButtonRightInset,
              bottom: _expandButtonBottomInset,
              child: Semantics(
                container: true,
                child: Tooltip(
                  message: '全屏编辑',
                child: Material(
                  color: const Color(0xFFF1F4F6),
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _openFullscreenEditor,
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(
                        Icons.open_in_full_rounded,
                        size: 18,
                        color: Color(0xFF42515C),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NotesFullscreenPage extends StatefulWidget {
  const _NotesFullscreenPage({required this.facade});

  final LayerTreeFacade facade;

  @override
  State<_NotesFullscreenPage> createState() => _NotesFullscreenPageState();
}

class _NotesFullscreenPageState extends State<_NotesFullscreenPage> {
  @override
  void initState() {
    super.initState();
    widget.facade.notesFontSizeListenable.addListener(_onFontSizeChanged);
  }

  @override
  void dispose() {
    widget.facade.notesFontSizeListenable.removeListener(_onFontSizeChanged);
    super.dispose();
  }

  void _onFontSizeChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FA),
      appBar: AppBar(
        title: const Text('笔记区'),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(
                '字体 ${widget.facade.notesFontSize.toInt()}px',
                style: const TextStyle(
                  fontSize: 13,
                  color: Color(0xFF607D8B),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Listener(
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            final dy = event.scrollDelta.dy;
            final ctrl = HardwareKeyboard.instance.isControlPressed;
            if (ctrl && dy.abs() > 0.5) {
              widget.facade.adjustNotesFontSize(dy > 0 ? -1 : 1);
            }
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0xFFD7E0E6)),
              borderRadius: BorderRadius.circular(16),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: _NotesEditor(
                facade: widget.facade,
                showExpandButton: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
