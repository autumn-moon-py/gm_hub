import 'dart:async';

import 'package:flutter/material.dart';

import '../../controller/project_controller.dart';
import '../../store/project_store.dart';
import '../widgets/room_panel.dart';

Widget buildMainMenuButton({
  required BuildContext context,
  required ProjectController controller,
}) {
  return Semantics(
    container: true,
    child: PopupMenuButton<String>(
      tooltip: '菜单',
      onSelected: (value) async {
      if (value == 'new_project') {
        _showCreateProjectDialog(context, controller);
        return;
      }
      if (value == 'open_project') {
        await controller.openProjectDir();
        return;
      }
      if (value == 'save_project') {
        await saveProjectWithFeedback(context, controller);
        return;
      }
      if (value == 'save_as_project') {
        await saveProjectAsWithFeedback(context, controller);
        return;
      }
      if (value == 'clear_project') {
        await controller.clearProject();
        if (!context.mounted) {
          return;
        }
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已清空，恢复为初始状态')));
      }
      if (value == 'convert_project') {
        await convertProjectWithFeedback(context, controller);
        return;
      }
    },
    itemBuilder: (context) => const [
      PopupMenuItem(
        value: 'new_project',
        child: Text('新建项目'),
      ),
      PopupMenuItem(
        value: 'open_project',
        child: Text('打开项目'),
      ),
      PopupMenuItem(
        value: 'save_project',
        child: Text('保存'),
      ),
      PopupMenuItem(
        value: 'save_as_project',
        child: Text('另存为项目'),
      ),
      PopupMenuDivider(),
      PopupMenuItem(
        value: 'clear_project',
        child: Text('清空'),
      ),
      PopupMenuItem(
        value: 'convert_project',
        child: Text('转换为新版本格式'),
      ),
    ],
      icon: const Icon(Icons.menu),
    ),
  );
}

List<Widget> buildMainShellActions({
  required BuildContext context,
  required ProjectController controller,
}) {
  return [
    TextButton(
      onPressed: () {
        showDialog<void>(
          context: context,
          builder: (_) => RoomPanel(session: controller.roomSession),
        );
      },
      child: const Text('会话台'),
    ),
    TextButton(
      onPressed: controller.openOutputWindow,
      child: const Text('输出窗口'),
    ),
  ];
}

Future<void> saveProjectWithFeedback(
  BuildContext context,
  ProjectController controller,
) {
  return _runWithSaveFeedback(
    context,
    runningText: '保存中…',
    action: controller.saveProject,
    resultText: (ok) => ok ? '保存成功' : '保存失败',
  );
}

Future<void> saveProjectAsWithFeedback(
  BuildContext context,
  ProjectController controller,
) {
  return _runWithSaveFeedback(
    context,
    runningText: '保存中…',
    action: controller.saveProjectAs,
    resultText: (ok) => ok ? '另存为成功' : '另存为失败或已取消',
  );
}

/// 保存类操作的统一反馈。
///
/// 1. 传入 [runningText] 且操作超过 120ms 仍未完成时，先提示“保存中…”；
/// 2. 结果提示用 floating 且先清空队列，避免连续按 Ctrl+S 时新提示排在上一条 4s 之后。
Future<void> _runWithSaveFeedback<T>(
  BuildContext context, {
  String? runningText,
  required Future<T> Function() action,
  required String Function(T result) resultText,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final runningLabel = runningText;
  var runningShown = false;
  final runningTimer = runningLabel == null
      ? null
      : Timer(const Duration(milliseconds: 120), () {
          runningShown = true;
          messenger
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                content: Text(runningLabel),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(minutes: 1),
              ),
            );
        });
  final T result;
  try {
    result = await action();
  } finally {
    runningTimer?.cancel();
  }
  if (runningShown) {
    messenger.clearSnackBars();
  }
  if (!context.mounted) {
    return;
  }
  messenger.showSnackBar(
    SnackBar(
      content: Text(resultText(result)),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

Future<void> convertProjectWithFeedback(
  BuildContext context,
  ProjectController controller,
) {
  return _runWithSaveFeedback(
    context,
    // 转换过程本身有全局 loading 遮罩，这里不再叠加“转换中…”提示
    action: () => controller.convertToNewFormat(
      confirmMissing: (missing) async {
        if (!context.mounted) return false;
        return await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => AlertDialog(
                title: const Text('以下资源已丢失'),
                content: SizedBox(
                  width: 480,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('迁移将跳过这些资源,继续吗?'),
                      const SizedBox(height: 8),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 280),
                          child: SingleChildScrollView(
                            child: Text(
                              missing.join('\n'),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('跳过并迁移'),
                  ),
                ],
              ),
            ) ??
            false;
      },
    ),
    resultText: (outcome) => switch (outcome) {
      ConvertFormatOutcome.converted => '已转换为新版本,原文件备份为 .gmh.bak',
      ConvertFormatOutcome.alreadyNew => '当前已是新版本格式',
      ConvertFormatOutcome.aborted => '已取消',
      ConvertFormatOutcome.noFilePath => '项目尚未保存到文件',
      ConvertFormatOutcome.failed => '转换失败,已从备份恢复原文件',
    },
  );
}

void _showCreateProjectDialog(
  BuildContext context,
  ProjectController controller,
) {
  final textController = TextEditingController(text: '主持中枢项目');
  showDialog<String>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: const Text('创建项目'),
        content: TextField(
          controller: textController,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => Navigator.pop(context, textController.text),
          decoration: const InputDecoration(hintText: '项目名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, textController.text),
            child: const Text('创建'),
          ),
        ],
      );
    },
  ).then((name) {
    textController.dispose();
    if (name != null) {
      controller.createProject(name);
    }
  });
}
