import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../controller/project_controller.dart';
import '../../service/qq_group_bridge.dart';
import '../../store/project_store.dart';
import '../facade/project_ui_facade.dart';
import 'dice/dice_preset_button.dart';

class DicePanel extends StatefulWidget {
  final DiceControlFacade facade;
  final EdgeInsetsGeometry margin;
  final int fateDefaultBonus;

  const DicePanel({
    super.key,
    required this.facade,
    this.margin = const EdgeInsets.fromLTRB(12, 12, 0, 12),
    this.fateDefaultBonus = 0,
  });

  @override
  State<DicePanel> createState() => _DicePanelState();
}

class _DicePanelState extends State<DicePanel> {
  final TextEditingController _formulaController = TextEditingController();
  late final TextEditingController _fateBonusController;
  late final TextEditingController _fateDifficultyController;
  late final TextEditingController _d4CountController;
  late final TextEditingController _challengeController;
  late final TextEditingController _qqGroupController;
  final ScrollController _feedScrollController = ScrollController();
  final List<_DiceFeedEntry> _feed = <_DiceFeedEntry>[];
  int _seenQqCount = 0;
  int _seenRoomRollCount = 0;
  Listenable? _roomSessionListenable;
  bool _feedScrollScheduled = false;
  bool _fateDifficultyVisible = false;
  FateDiceModifierMode _fateModifierMode = FateDiceModifierMode.none;

  @override
  void initState() {
    super.initState();
    _fateBonusController = TextEditingController(
      text: widget.fateDefaultBonus.toString(),
    );
    _fateDifficultyController = TextEditingController();
    _d4CountController = TextEditingController(text: '0');
    _challengeController = TextEditingController(
      text: widget.facade.diceChallengeValue.toString(),
    );
    _qqGroupController = TextEditingController(text: widget.facade.qqGroupId);
    if (Get.isRegistered<ProjectController>()) {
      final session = Get.find<ProjectController>().roomSession;
      _roomSessionListenable = session;
      _seenRoomRollCount = session.rolls.length;
      session.addListener(_onRoomSessionChanged);
    }
  }

  @override
  void didUpdateWidget(covariant DicePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fateDefaultBonus != oldWidget.fateDefaultBonus) {
      _fateBonusController.text = widget.fateDefaultBonus.toString();
    }
  }

  @override
  void dispose() {
    _roomSessionListenable?.removeListener(_onRoomSessionChanged);
    _formulaController.dispose();
    _fateBonusController.dispose();
    _fateDifficultyController.dispose();
    _d4CountController.dispose();
    _challengeController.dispose();
    _qqGroupController.dispose();
    _feedScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = widget.facade.dicePanelCollapsed;
    return Container(
      width: collapsed ? 46 : 250,
      margin: widget.margin,
      decoration: BoxDecoration(
        color: const Color(0xFFF5F9FC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFCEDAE3)),
      ),
      child: collapsed ? _collapsedPanel() : _expandedPanel(),
    );
  }

  Widget _collapsedPanel() {
    return Column(
      children: [
        Semantics(
          container: true,
          child: IconButton(
            onPressed: widget.facade.toggleDicePanelCollapsed,
            tooltip: '展开骰子面板',
            icon: const Icon(Icons.chevron_right),
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          '骰\n子\n区',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w700, height: 1.25),
        ),
      ],
    );
  }

  Widget _expandedPanel() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isVeryNarrow = constraints.maxWidth < 140;
        final darkDiceEnabled = widget.facade.darkDiceEnabled;
        _syncQqMessages();
        _syncRoomRolls();
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        isVeryNarrow ? '骰子区' : '骰子区',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: IconButton(
                        onPressed: () =>
                            Get.find<ProjectController>().openDiceWindow(),
                        tooltip: '弹出为独立窗口',
                        icon: const Icon(Icons.open_in_new, size: 18),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: IconButton(
                        onPressed: widget.facade.toggleDicePanelCollapsed,
                        tooltip: '折叠骰子面板',
                        icon: const Icon(Icons.chevron_left),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _buildQqBridgeCard(),
                const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      DicePresetButton(sides: 4, onRoll: _rollPreset),
                      DicePresetButton(sides: 6, onRoll: _rollPreset),
                      DicePresetButton(sides: 8, onRoll: _rollPreset),
                      DicePresetButton(sides: 10, onRoll: _rollPreset),
                      DicePresetButton(sides: 12, onRoll: _rollPreset),
                      DicePresetButton(sides: 20, onRoll: _rollPreset),
                      DicePresetButton(sides: 100, onRoll: _rollPreset),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 58,
                            height: 32,
                            child: OutlinedButton(
                              onPressed: _rollFate,
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                              ),
                              child: const Text('命运'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 24,
                            child: TextField(
                              controller: _fateBonusController,
                              keyboardType: TextInputType.number,
                              textAlign: TextAlign.center,
                              textAlignVertical: const TextAlignVertical(
                                y: -0.5,
                              ),
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                  RegExp(r'[0-9]*'),
                                ),
                              ],
                              decoration: const InputDecoration(
                                isDense: true,
                                border: OutlineInputBorder(),
                                hintText: '0',
                                contentPadding: EdgeInsets.only(
                                  left: 3,
                                  right: 0,
                                  top: 6,
                                  bottom: 6,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                          OutlinedButton(
                            onPressed: () => _adjustFateBonus(1),
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(34, 34),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(5),
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text(
                              '+',
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: () => _adjustFateBonus(-1),
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(34, 34),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(5),
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text(
                              '-',
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                          if (_fateDifficultyVisible) ...[
                            const SizedBox(width: 6),
                            SizedBox(
                              width: 24,
                              child: TextField(
                                controller: _fateDifficultyController,
                                keyboardType: TextInputType.number,
                                textAlign: TextAlign.center,
                                textAlignVertical: const TextAlignVertical(
                                  y: -0.5,
                                ),
                                inputFormatters: [
                                  FilteringTextInputFormatter.allow(
                                    RegExp(r'[0-9]*'),
                                  ),
                                ],
                                decoration: const InputDecoration(
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                  hintText: '难',
                                  contentPadding: EdgeInsets.only(
                                    left: 3,
                                    right: 0,
                                    top: 6,
                                    bottom: 6,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 58,
                        height: 32,
                        child: OutlinedButton(
                          onPressed: _rollCheck,
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: const Text('狩魂'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 26,
                        child: TextField(
                          controller: _d4CountController,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          textAlignVertical: const TextAlignVertical(y: -0.5),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[0-9]*')),
                          ],
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                            hintText: '0',
                            contentPadding: EdgeInsets.only(
                              left: 3,
                              right: 0,
                              top: 6,
                              bottom: 6,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Text('d4', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 6),
                      const Text('挑战', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 2),
                      SizedBox(
                        width: 34,
                        child: TextField(
                          controller: _challengeController,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          textAlignVertical: const TextAlignVertical(y: -0.5),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[0-9]*')),
                          ],
                          onChanged: _onChallengeChanged,
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                            hintText: '10',
                            contentPadding: EdgeInsets.only(
                              left: 3,
                              right: 0,
                              top: 6,
                              bottom: 6,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 0),
                  Wrap(
                    spacing: 4,
                    runSpacing: 0,
                    children: [
                      _buildCompactCheckItem(
                        label: '暗骰',
                        value: darkDiceEnabled,
                        onChanged: (value) {
                          widget.facade.setDarkDiceEnabled(value);
                          setState(() {});
                        },
                      ),
                      _buildCompactCheckItem(
                        label: '优势',
                        value:
                            _fateModifierMode == FateDiceModifierMode.advantage,
                        onChanged: (value) => _setFateModifierMode(
                          FateDiceModifierMode.advantage,
                          value,
                        ),
                      ),
                      _buildCompactCheckItem(
                        label: '劣势',
                        value:
                            _fateModifierMode ==
                            FateDiceModifierMode.disadvantage,
                        onChanged: (value) => _setFateModifierMode(
                          FateDiceModifierMode.disadvantage,
                          value,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _formulaController,
                    builder: (context, value, child) {
                      return TextField(
                        controller: _formulaController,
                        decoration: InputDecoration(
                          isDense: true,
                          border: const OutlineInputBorder(),
                          labelText: '自定义公式',
                          hintText: '例如：2d6+1',
                          suffixIcon: value.text.isEmpty
                              ? null
                              : Semantics(
                                  container: true,
                                  child: IconButton(
                                    tooltip: '清空',
                                    onPressed: () {
                                      _formulaController.clear();
                                      setState(() {});
                                    },
                                    icon: const Icon(Icons.close, size: 18),
                                  ),
                                ),
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 28,
                            minHeight: 28,
                          ),
                        ),
                        onSubmitted: (_) => _rollCustom(),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: _rollCustom,
                          child: const Text('投掷'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: _clearResult,
                        child: const Text('清空'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                Container(
                  height: 170,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEAF2F8),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: _buildFeedView(darkDiceEnabled),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildQqBridgeCard() {
    final groupId = widget.facade.qqGroupId.trim();
    final status = widget.facade.qqBridgeStatus;
    final Color statusColor;
    final String statusLabel;
    if (groupId.isEmpty) {
      // WebSocket 已连通但没有群号时，还不能监听任何群消息
      statusColor = const Color(0xFF9AA7B1);
      statusLabel = '未关联群';
    } else {
      switch (status) {
        case QQGroupBridgeStatus.connected:
          statusColor = const Color(0xFF2E9E5B);
          statusLabel = '已连接';
          break;
        case QQGroupBridgeStatus.connecting:
          statusColor = const Color(0xFFE0A100);
          statusLabel = '连接中';
          break;
        case QQGroupBridgeStatus.disconnected:
          statusColor = const Color(0xFF9AA7B1);
          statusLabel = '未连接';
          break;
      }
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF2F8),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFCEDAE3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'QQ 骰娘',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                statusLabel,
                style: TextStyle(fontSize: 11, color: statusColor),
              ),
            ],
          ),
          const SizedBox(height: 5),
          TextField(
            controller: _qqGroupController,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 12),
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              isDense: true,
              labelText: '群号',
              hintText: '输入监听群号',
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            ),
            onChanged: widget.facade.setQqGroupId,
          ),
          Row(
            children: [
              Transform.scale(
                scale: 0.75,
                child: Switch(
                  value: widget.facade.qqShowEnabled,
                  onChanged: widget.facade.setQqShowEnabled,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              const SizedBox(width: 2),
              const Expanded(
                child: Text(
                  '关联',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                onPressed: () =>
                    Get.find<ProjectController>().openCocPanelWindow(),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  side: const BorderSide(color: Color(0xFFCEDAE3)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                child: const Text('战斗', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFeedView(bool darkDiceEnabled) {
    if (_feed.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Text(
          darkDiceEnabled ? '暗骰已开启，完整结果仅保留在骰子区。' : '投掷结果与骰娘消息会显示在这里。',
          style: const TextStyle(fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      controller: _feedScrollController,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      itemCount: _feed.length,
      itemBuilder: (context, index) {
        final entry = _feed[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            entry.text,
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: entry.fromRoom
                  ? const Color(0xFF1F5F3F)
                  : entry.fromQq
                  ? const Color(0xFF0B5C86)
                  : const Color(0xFF1F2D36),
              fontWeight: entry.fromQq || entry.fromRoom
                  ? FontWeight.w600
                  : FontWeight.w400,
            ),
          ),
        );
      },
    );
  }

  /// 将 Store 中新增的骰娘消息合并进本地消息流。
  void _syncQqMessages() {
    final messages = widget.facade.qqMessages;
    if (messages.length < _seenQqCount) {
      _seenQqCount = messages.length;
      return;
    }
    if (messages.length == _seenQqCount) {
      return;
    }
    for (var i = _seenQqCount; i < messages.length; i += 1) {
      _feed.add(_DiceFeedEntry(text: '骰娘：${messages[i].text}', fromQq: true));
    }
    _seenQqCount = messages.length;
    _trimFeed();
    _scheduleFeedScrollToBottom();
  }

  void _appendLocalResult(String text) {
    setState(() {
      _feed.add(_DiceFeedEntry(text: text, fromQq: false));
      _trimFeed();
    });
    _scheduleFeedScrollToBottom();
  }

  void _onRoomSessionChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      _syncRoomRolls();
    });
  }

  /// 把房间广播的骰点并入同一消息流，让主持人不用额外开网页。
  void _syncRoomRolls() {
    if (!Get.isRegistered<ProjectController>()) {
      return;
    }
    final rolls = Get.find<ProjectController>().roomSession.rolls;
    if (rolls.length < _seenRoomRollCount) {
      _seenRoomRollCount = rolls.length;
      return;
    }
    if (rolls.length == _seenRoomRollCount) {
      return;
    }
    for (var i = _seenRoomRollCount; i < rolls.length; i += 1) {
      final text = _formatRoomRoll(rolls[i]);
      if (text.isNotEmpty) {
        _feed.add(
          _DiceFeedEntry(text: text, fromQq: false, fromRoom: true),
        );
      }
    }
    _seenRoomRollCount = rolls.length;
    _trimFeed();
    _scheduleFeedScrollToBottom();
  }

  String _formatRoomRoll(Map<String, dynamic> roll) {
    final name = roll['name']?.toString() ?? '玩家';
    final detail = roll['detail']?.toString() ?? '';
    if (detail.isNotEmpty) {
      return '$name：$detail';
    }
    final expr = roll['expr']?.toString() ?? '';
    final total = roll['total'];
    if (expr.isEmpty) {
      return '';
    }
    return '$name：$expr = $total';
  }

  void _trimFeed() {
    if (_feed.length > 200) {
      _feed.removeRange(0, _feed.length - 200);
    }
  }

  void _scheduleFeedScrollToBottom() {
    if (_feedScrollScheduled) {
      return;
    }
    _feedScrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _feedScrollScheduled = false;
      if (!mounted || !_feedScrollController.hasClients) {
        return;
      }
      _feedScrollController.jumpTo(
        _feedScrollController.position.maxScrollExtent,
      );
    });
  }

  void _rollCustom() {
    final expr = _formulaController.text.trim();
    if (expr.isEmpty) {
      return;
    }
    _appendLocalResult(widget.facade.rollDice(expr));
  }

  void _clearResult() {
    widget.facade.clearFlowMessages();
    widget.facade.clearQqMessages();
    setState(() {
      _feed.clear();
      _seenQqCount = 0;
      _seenRoomRollCount = Get.isRegistered<ProjectController>()
          ? Get.find<ProjectController>().roomSession.rolls.length
          : 0;
      _fateDifficultyController.clear();
    });
  }

  void _rollPreset(int sides) {
    _appendLocalResult(widget.facade.rollPresetDice(sides));
  }

  void _rollFate() {
    final bonus = int.tryParse(_fateBonusController.text.trim()) ?? 0;
    int? difficulty;
    if (_fateDifficultyVisible) {
      difficulty = int.tryParse(_fateDifficultyController.text.trim());
    } else {
      setState(() => _fateDifficultyVisible = true);
    }
    _appendLocalResult(
      widget.facade.rollFateDice(
        bonus: bonus,
        modifierMode: _fateModifierMode,
        difficulty: difficulty,
      ),
    );
  }

  void _setFateModifierMode(FateDiceModifierMode mode, bool enabled) {
    setState(() {
      _fateModifierMode = enabled ? mode : FateDiceModifierMode.none;
    });
  }

  void _rollCheck() {
    final d4Count = int.tryParse(_d4CountController.text.trim()) ?? 0;
    final challenge =
        int.tryParse(_challengeController.text.trim()) ??
        widget.facade.diceChallengeValue;
    _appendLocalResult(
      widget.facade.rollCheckDice(
        d4Count: d4Count.clamp(0, 99).toInt(),
        challenge: challenge.clamp(1, 99).toInt(),
      ),
    );
  }

  void _onChallengeChanged(String text) {
    final value = int.tryParse(text.trim());
    if (value != null && value > 0) {
      widget.facade.setDiceChallengeValue(value.clamp(1, 99).toInt());
    }
  }

  void _adjustFateBonus(int delta) {
    final current = int.tryParse(_fateBonusController.text.trim()) ?? 0;
    final next = (current + delta).clamp(0, 9999);
    _fateBonusController.value = TextEditingValue(
      text: next.toString(),
      selection: TextSelection.collapsed(offset: next.toString().length),
    );
  }

  Widget _buildCompactCheckItem({
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Checkbox(
            value: value,
            onChanged: (next) => onChanged(next ?? false),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          const SizedBox(width: 1),
          Text(
            label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _DiceFeedEntry {
  final String text;
  final bool fromQq;
  final bool fromRoom;

  const _DiceFeedEntry({
    required this.text,
    required this.fromQq,
    this.fromRoom = false,
  });
}
