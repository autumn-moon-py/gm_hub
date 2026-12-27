import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../controller/project_controller.dart';
import '../service/diag/screenshot_service.dart';
import '../store/project_store.dart';
import 'facade/project_ui_facade.dart';
import 'main_shell/stage_content.dart';
import 'widgets/bgm_panel.dart';
import 'widgets/dice_panel.dart';
import 'widgets/file_drop_wrapper.dart';
import 'widgets/right_sidebar_panel.dart';

class MainShell extends GetView<ProjectController> {
  const MainShell({super.key});

  @override
  Widget build(BuildContext context) {
    final store = controller.store;
    final ui = MainShellUiFacade(store);
    return RepaintBoundary(
      key: ScreenshotService.instance.windowKey,
      child: FileDropWrapper(
        facade: ui.layerTree,
        child: _GlobalKeyboardHandler(
          onUndo: () {
            controller.undoLayerChange();
          },
          onDelete: () {
            controller.deleteSelected();
          },
          child: _ProjectLoadErrorWatcher(
            store: store,
            child: MainShellBody(ui: ui),
          ),
        ),
      ),
    );
  }
}

/// 监听项目加载失败并弹出明确提示，避免用户只看到空白舞台却不知道原因。
class _ProjectLoadErrorWatcher extends StatefulWidget {
  const _ProjectLoadErrorWatcher({
    required this.store,
    required this.child,
  });

  final ProjectStore store;
  final Widget child;

  @override
  State<_ProjectLoadErrorWatcher> createState() =>
      _ProjectLoadErrorWatcherState();
}

class _ProjectLoadErrorWatcherState extends State<_ProjectLoadErrorWatcher> {
  int _lastShownSeq = 0;
  bool _dialogShowing = false;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowError());
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowError());
  }

  void _maybeShowError() {
    if (!mounted || _dialogShowing) {
      return;
    }
    final store = widget.store;
    final message = store.projectLoadError;
    if (message == null || store.projectLoadErrorSeq <= _lastShownSeq) {
      return;
    }
    _lastShownSeq = store.projectLoadErrorSeq;
    _dialogShowing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _dialogShowing = false;
        return;
      }
      try {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('项目打开失败'),
            content: SizedBox(
              width: 460,
              child: SelectableText(message),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      } finally {
        _dialogShowing = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}

class _GlobalKeyboardHandler extends StatefulWidget {
  const _GlobalKeyboardHandler({
    required this.onUndo,
    required this.onDelete,
    required this.child,
  });

  final VoidCallback onUndo;
  final VoidCallback onDelete;
  final Widget child;

  @override
  State<_GlobalKeyboardHandler> createState() => _GlobalKeyboardHandlerState();
}

class _GlobalKeyboardHandlerState extends State<_GlobalKeyboardHandler> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) {
      return false;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.delete) {
      if (!_isEditableTextFocused()) {
        widget.onDelete();
        return true;
      }
      return false;
    }
    if (key == LogicalKeyboardKey.keyZ) {
      final isControl = HardwareKeyboard.instance.isControlPressed;
      if (isControl && !_isEditableTextFocused()) {
        widget.onUndo();
        return true;
      }
    }
    return false;
  }

  bool _isEditableTextFocused() {
    final focusedChild = WidgetsBinding.instance.focusManager.primaryFocus;
    if (focusedChild == null) {
      return false;
    }
    final context = focusedChild.context;
    if (context == null) {
      return false;
    }
    return context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}

class MainShellBody extends StatelessWidget {
  const MainShellBody({super.key, required this.ui});

  final MainShellUiFacade ui;
  static const double _rightSidebarWidth = 340;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        ListenableBuilder(
                          listenable: ui.dice.diceListenable,
                          builder: (context, child) {
                            return DicePanel(facade: ui.dice);
                          },
                        ),
                        Expanded(child: StageContent(ui: ui)),
                      ],
                    ),
                  ),
                  ListenableBuilder(
                    listenable: ui.audio.audioListenable,
                    builder: (context, child) {
                      return BgmPanel(facade: ui.audio);
                    },
                  ),
                ],
              ),
            ),
            SizedBox(
              width: _rightSidebarWidth,
              child: RightSidebarPanel(facade: ui.layerTree),
            ),
          ],
        ),
        ListenableBuilder(
          listenable: ui.layerTree.globalLoadingListenable,
          builder: (context, child) {
            final loading = ui.layerTree.globalLoading;
            if (!loading) {
              return const SizedBox.shrink();
            }
            return Positioned.fill(
              child: ColoredBox(
                color: const Color(0x55000000),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 18),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('资源处理中...'),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}
