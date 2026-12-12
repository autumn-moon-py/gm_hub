import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart' show Color;

import '../../controller/project_controller.dart';
import '../../store/project_store.dart';

/// 控制面动作执行结果的错误形态，由 Gateway 转成统一错误码响应。
class GatewayException implements Exception {
  GatewayException(this.code, this.message, [this.status = 400]);

  final String code;
  final String message;
  final int status;
}

/// Gateway 业务动作。
///
/// 只做参数校验与 controller/store 调用，不接触 HTTP。
/// `definitions` 是动作清单的唯一来源：`capabilities` 与 CLI 都从它读，
/// 新增动作时只改这一张表。
class GatewayActions {
  GatewayActions({required this.controller});

  final ProjectController controller;

  /// action -> 说明。路径为 `/v1/` 加上把点换成斜杠后的 action。
  static const Map<String, String> definitions = <String, String>{
    'project.open': '打开或创建指定路径的项目',
    'project.save': '保存到当前路径或指定 path，可自动备份',
    'project.saveAs': '保存到指定 path',
    'project.create': '新建项目',
    'project.clear': '清空当前项目，需 confirm=true',
    'canvas.size': '更新画布尺寸',
    'canvas.scaleMode': '设置输出缩放模式 contain/stretch',
    'dice.roll': '按表达式投骰',
    'dice.preset': '按面数投骰',
    'dice.fate': '命运骰',
    'dice.check': 'CoC 检定骰',
    'dice.clear': '清空骰子消息区',
    'flow.push': '向舞台流程区推送一条消息',
    'audio.track': '切换音轨，空字符串表示停止',
    'audio.transport': '播放/暂停或停止',
    'audio.volume': '设置音量 0-1',
    'audio.loop': '切换循环',
    'audio.rest': '切换安静间歇',
    'room.config': '更新房间配置',
    'room.create': '新建房间',
    'room.connect': '连接房间',
    'room.disconnect': '断开房间',
    'room.publish': '发布当前画面',
    'room.characters': '写入角色卡',
    'room.characters.publish': '发布角色卡',
    'window.open': '打开子窗口 output/dice/music/coc_panel',
    'layer.addGroup': '新建分组，可指定 parentId 与 name',
    'layer.addText': '新建文字图层，可指定 parentId / x / y / fontSize / colorValue',
    'layer.delete': '按 ids 或 id 删除图层',
    'layer.rename': '按 id 重命名',
    'layer.setVisible': '设置可见性',
    'layer.setLocked': '设置锁定',
    'layer.reorder': '移动到指定父节点的指定索引',
    'layer.group': '把多个图层编为一组，需同父',
    'layer.ungroup': '解散分组',
    'layer.setText': '修改文字图层的文本、字号、颜色',
    'transform.set': '直接设置节点变换与透明度',
    'transform.move': '按 dx/dy 平移',
    'transform.scale': '按比例缩放',
    'transform.rotate': '按角度旋转',
    'transform.align': '对齐与分布，至少需要两个图层',
    'transform.alignToCanvas': '单个图层对齐到画布 hCenter/vCenter/top/bottom',
    'transform.stretchToOutput': '拉伸到输出尺寸',
    'history.undo': '撤销上一步图层操作',
  };

  Future<Map<String, Object?>> run(
    String action,
    Map<String, dynamic> body,
  ) async {
    try {
      return await _dispatch(action, body);
    } on ArgumentError catch (error) {
      // store 的 id 校验用 ArgumentError 表达，统一转成参数错误
      throw GatewayException('INVALID_ARG', '${error.message}', 400);
    }
  }

  Future<Map<String, Object?>> _dispatch(
    String action,
    Map<String, dynamic> body,
  ) async {
    switch (action) {
      case 'project.open':
        return _projectOpen(body);
      case 'project.save':
        return _projectSave(body, requirePath: false);
      case 'project.saveAs':
        return _projectSave(body, requirePath: true);
      case 'project.create':
        return _projectCreate(body);
      case 'project.clear':
        return _projectClear(body);
      case 'canvas.size':
        return _canvasSize(body);
      case 'canvas.scaleMode':
        return _canvasScaleMode(body);
      case 'dice.roll':
        return _diceRoll(body);
      case 'dice.preset':
        return _dicePreset(body);
      case 'dice.fate':
        return _diceFate(body);
      case 'dice.check':
        return _diceCheck(body);
      case 'dice.clear':
        return _diceClear();
      case 'flow.push':
        return _flowPush(body);
      case 'audio.track':
        return _audioTrack(body);
      case 'audio.transport':
        return _audioTransport(body);
      case 'audio.volume':
        return _audioVolume(body);
      case 'audio.loop':
        return _audioLoop();
      case 'audio.rest':
        return _audioRest();
      case 'room.config':
        return _roomConfig(body);
      case 'room.create':
        return _roomSimple('create');
      case 'room.connect':
        return _roomSimple('connect');
      case 'room.disconnect':
        return _roomSimple('disconnect');
      case 'room.publish':
        return _roomPublish(body);
      case 'room.characters':
        return _roomCharacters(body);
      case 'room.characters.publish':
        return _roomCharactersPublish();
      case 'window.open':
        return _windowOpen(body);
      case 'layer.addGroup':
        return _layerAddGroup(body);
      case 'layer.addText':
        return _layerAddText(body);
      case 'layer.delete':
        return _layerDelete(body);
      case 'layer.rename':
        return _layerRename(body);
      case 'layer.setVisible':
        return _layerSetVisible(body);
      case 'layer.setLocked':
        return _layerSetLocked(body);
      case 'layer.reorder':
        return _layerReorder(body);
      case 'layer.group':
        return _layerGroup(body);
      case 'layer.ungroup':
        return _layerUngroup(body);
      case 'layer.setText':
        return _layerSetText(body);
      case 'transform.set':
        return _transformSet(body);
      case 'transform.move':
        return _transformMove(body);
      case 'transform.scale':
        return _transformScale(body);
      case 'transform.rotate':
        return _transformRotate(body);
      case 'transform.align':
        return _transformAlign(body);
      case 'transform.alignToCanvas':
        return _transformAlignToCanvas(body);
      case 'transform.stretchToOutput':
        return _transformStretch(body);
      case 'history.undo':
        return _historyUndo();
      default:
        throw GatewayException('UNSUPPORTED', '未知动作: $action', 404);
    }
  }

  /// 房间快照，非法获取 token 的字段（如 playerUrl 中的 token）由上层统一脱敏。
  Map<String, Object?> roomSnapshot() {
    final session = controller.roomSession;
    return {
      'server': session.config.server,
      'webBase': session.config.webBase,
      'roomId': session.config.roomId,
      'status': session.status.name,
      'rev': session.rev,
      'online': session.online,
      'message': session.message,
      'playerUrl': session.playerUrl,
    };
  }

  Map<String, Object?> windowSnapshot() => {
    'main': true,
    'output': controller.outputWindowOpen,
    'dice': controller.diceWindowOpen,
    'music': controller.musicWindowOpen,
    'cocPanel': controller.cocPanelWindowOpen,
  };

  Future<Map<String, Object?>> _projectOpen(Map<String, dynamic> body) async {
    final path = _requireString(body, 'path');
    await controller.store.createOrOpenProjectInDirectory(path);
    return {
      'path': controller.store.projectFilePath,
      'name': controller.store.project.name,
      'childCount': controller.store.project.root.children.length,
    };
  }

  Future<Map<String, Object?>> _projectSave(
    Map<String, dynamic> body, {
    required bool requirePath,
  }) async {
    final explicit = _optionalString(body, 'path');
    final target =
        explicit ?? (requirePath ? null : controller.store.projectFilePath);
    if (target == null || target.isEmpty) {
      throw GatewayException(
        'INVALID_ARG',
        requirePath
            ? 'project.saveAs 需要 path'
            : '当前项目没有保存路径，请先用 project.saveAs 指定 path',
      );
    }

    String? backupPath;
    if (_flag(body, 'backup')) {
      backupPath = _backupBeforeWrite(target);
    }
    await controller.store.saveToPath(target);

    final file = File(target);
    return {
      'path': target,
      'bytes': file.existsSync() ? file.lengthSync() : 0,
      'backup': ?backupPath,
    };
  }

  String? _backupBeforeWrite(String path) {
    final file = File(path);
    if (!file.existsSync()) {
      return null;
    }
    final stamp = DateTime.now().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    final backup = '$path.bak-$stamp';
    file.copySync(backup);
    return backup;
  }

  Future<Map<String, Object?>> _projectCreate(Map<String, dynamic> body) async {
    final name = _optionalString(body, 'name') ?? '主持中枢项目';
    await controller.store.createNewProject(
      name: name,
      filePath: _optionalString(body, 'path'),
    );
    return {
      'name': controller.store.project.name,
      'path': controller.store.projectFilePath,
    };
  }

  Future<Map<String, Object?>> _projectClear(Map<String, dynamic> body) async {
    if (!_flag(body, 'confirm')) {
      throw GatewayException('CONFIRM_REQUIRED', '清空项目需要 confirm=true');
    }
    await controller.store.clearProject();
    return {
      'name': controller.store.project.name,
      'path': controller.store.projectFilePath,
    };
  }

  Future<Map<String, Object?>> _canvasSize(Map<String, dynamic> body) async {
    final width = _requireDouble(body, 'width');
    final height = _requireDouble(body, 'height');
    if (width <= 0 || height <= 0) {
      throw GatewayException('INVALID_ARG', 'width 与 height 必须为正数');
    }
    final changed = controller.store.updateCanvasSize(
      width: width,
      height: height,
    );
    final canvas = controller.store.project.canvas;
    return {'changed': changed, 'width': canvas.width, 'height': canvas.height};
  }

  Future<Map<String, Object?>> _canvasScaleMode(
    Map<String, dynamic> body,
  ) async {
    final mode = _requireString(body, 'mode').toLowerCase();
    if (mode != 'contain' && mode != 'stretch') {
      throw GatewayException('INVALID_ARG', 'mode 只能是 contain 或 stretch');
    }
    controller.store.setOutputScaleMode(mode);
    return {'mode': controller.store.outputScaleMode};
  }

  Future<Map<String, Object?>> _diceRoll(Map<String, dynamic> body) async {
    final expression = _requireString(body, 'expression');
    return {'text': controller.store.rollDice(expression)};
  }

  Future<Map<String, Object?>> _dicePreset(Map<String, dynamic> body) async {
    final sides = _requireInt(body, 'sides');
    if (sides <= 0) {
      throw GatewayException('INVALID_ARG', 'sides 必须为正整数');
    }
    return {'text': controller.store.rollPresetDice(sides)};
  }

  Future<Map<String, Object?>> _diceFate(Map<String, dynamic> body) async {
    final count = _optionalInt(body, 'count') ?? 4;
    final bonus = _optionalInt(body, 'bonus') ?? 0;
    final modeRaw = _optionalString(body, 'modifierMode');
    final modifierMode = modeRaw == null
        ? FateDiceModifierMode.none
        : _enumByName(FateDiceModifierMode.values, modeRaw);
    final difficulty = _optionalInt(body, 'difficulty');
    return {
      'text': controller.store.rollFateDice(
        count: count,
        bonus: bonus,
        modifierMode: modifierMode,
        difficulty: difficulty,
      ),
    };
  }

  Future<Map<String, Object?>> _diceCheck(Map<String, dynamic> body) async {
    final d4Count = _optionalInt(body, 'd4Count') ?? 0;
    final challenge = _optionalInt(body, 'challenge');
    return {
      'text': controller.store.rollCheckDice(
        d4Count: d4Count,
        challenge: challenge,
      ),
    };
  }

  Future<Map<String, Object?>> _diceClear() async {
    controller.store.clearFlowMessages();
    return {'cleared': true};
  }

  Future<Map<String, Object?>> _flowPush(Map<String, dynamic> body) async {
    final text = _requireString(body, 'text');
    final colorValue = _optionalInt(body, 'colorValue');
    if (colorValue == null) {
      controller.store.pushFlowMessage(text);
    } else {
      controller.store.pushFlowMessage(text, color: Color(colorValue));
    }
    return {'count': controller.store.flowMessages.length};
  }

  Future<Map<String, Object?>> _audioTrack(Map<String, dynamic> body) async {
    final raw = _optionalString(body, 'trackId');
    controller.store.setTrack(raw == null || raw.isEmpty ? null : raw);
    return {'trackId': controller.store.project.audioState.currentTrackId};
  }

  Future<Map<String, Object?>> _audioTransport(
    Map<String, dynamic> body,
  ) async {
    final action = _requireString(body, 'action');
    if (action == 'playPause') {
      controller.store.playPause();
    } else if (action == 'stop') {
      controller.store.stop();
    } else {
      throw GatewayException('INVALID_ARG', 'action 只能是 playPause 或 stop');
    }
    return {'isPlaying': controller.store.project.audioState.isPlaying};
  }

  Future<Map<String, Object?>> _audioVolume(Map<String, dynamic> body) async {
    final value = _requireDouble(body, 'value').clamp(0.0, 1.0).toDouble();
    controller.store.setVolume(value);
    return {'volume': controller.store.project.audioState.volume};
  }

  Future<Map<String, Object?>> _audioLoop() async {
    controller.store.toggleLoop();
    return {'loop': controller.store.project.audioState.loop};
  }

  Future<Map<String, Object?>> _audioRest() async {
    controller.store.toggleRest();
    return {'restEnabled': controller.store.project.audioState.restEnabled};
  }

  Future<Map<String, Object?>> _roomConfig(Map<String, dynamic> body) async {
    final current = controller.roomSession.config;
    await controller.roomSession.updateConfig(
      current.copyWith(
        server: body['server']?.toString(),
        webBase: body['webBase']?.toString(),
        roomId: body['roomId']?.toString(),
        gmToken: body['gmToken']?.toString(),
        playerToken: body['playerToken']?.toString(),
        autoPublish: body['autoPublish'] is bool
            ? body['autoPublish'] as bool
            : null,
      ),
    );
    return roomSnapshot();
  }

  Future<Map<String, Object?>> _roomSimple(String action) async {
    if (action == 'create') {
      await controller.roomSession.createRoom();
    } else if (action == 'connect') {
      await controller.roomSession.connect();
    } else {
      await controller.roomSession.disconnect();
    }
    return roomSnapshot();
  }

  Future<Map<String, Object?>> _roomPublish(Map<String, dynamic> body) async {
    await controller.roomSession.publishCurrentStage(auto: _flag(body, 'auto'));
    return roomSnapshot();
  }

  Future<Map<String, Object?>> _roomCharacters(
    Map<String, dynamic> body,
  ) async {
    final raw = body['characters'];
    if (raw is! List) {
      throw GatewayException('INVALID_ARG', 'characters 必须是数组');
    }
    var characters = raw
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList(growable: false);

    // 配置了 QQ 群号时，只保留该群的卡，避免多群混在一起
    final configuredGroup = controller.store.qqGroupId.trim();
    if (configuredGroup.isNotEmpty) {
      final filtered = characters
          .where((item) {
            final groupId = item['groupId']?.toString() ?? '';
            return groupId.isEmpty || groupId.endsWith(configuredGroup);
          })
          .toList(growable: false);
      if (filtered.isNotEmpty) {
        characters = filtered;
      }
    }

    controller.roomSession.setCharacters(characters);
    return {'count': characters.length};
  }

  Future<Map<String, Object?>> _roomCharactersPublish() async {
    await controller.roomSession.publishCharacters();
    return roomSnapshot();
  }

  Future<Map<String, Object?>> _windowOpen(Map<String, dynamic> body) async {
    final target = _requireString(body, 'target');
    if (target == 'output') {
      await controller.openOutputWindow();
    } else if (target == 'dice') {
      await controller.openDiceWindow();
    } else if (target == 'music') {
      await controller.openMusicWindow();
    } else if (target == 'coc_panel') {
      await controller.openCocPanelWindow();
    } else {
      throw GatewayException(
        'INVALID_ARG',
        'target 只能是 output / dice / music / coc_panel',
      );
    }
    return windowSnapshot();
  }

  Future<Map<String, Object?>> _layerAddGroup(Map<String, dynamic> body) async {
    final id = controller.store.addGroupNode(
      parentId: _optionalString(body, 'parentId'),
      name: _optionalString(body, 'name'),
    );
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerAddText(Map<String, dynamic> body) async {
    final id = controller.store.addTextNode(
      parentId: _optionalString(body, 'parentId'),
      text: _requireString(body, 'text'),
      fontSize: _optionalDouble(body, 'fontSize') ?? 34,
      x: _optionalDouble(body, 'x'),
      y: _optionalDouble(body, 'y'),
      colorValue: _optionalInt(body, 'colorValue'),
    );
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerDelete(Map<String, dynamic> body) async {
    final ids = _requireIds(body);
    final removed = controller.store.deleteNodes(ids);
    if (removed == 0) {
      throw GatewayException('NOT_FOUND_ID', '没有可删除的图层', 404);
    }
    return {'removed': removed, 'ids': ids};
  }

  Future<Map<String, Object?>> _layerRename(Map<String, dynamic> body) async {
    final id = _requireString(body, 'id');
    final name = _requireString(body, 'name');
    if (!controller.store.renameNode(id, name)) {
      throw GatewayException('NOT_FOUND_ID', '图层不存在: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerSetVisible(
    Map<String, dynamic> body,
  ) async {
    final id = _requireString(body, 'id');
    final visible = _requireBool(body, 'visible');
    if (!controller.store.setNodeVisible(id, visible)) {
      throw GatewayException('NOT_FOUND_ID', '图层不存在: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerSetLocked(
    Map<String, dynamic> body,
  ) async {
    final id = _requireString(body, 'id');
    final locked = _requireBool(body, 'locked');
    if (!controller.store.setNodeLocked(id, locked)) {
      throw GatewayException('NOT_FOUND_ID', '图层不存在: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerReorder(Map<String, dynamic> body) async {
    final id = _requireString(body, 'id');
    final index = _requireInt(body, 'index');
    final moved = controller.store.moveNodeToIndex(
      id,
      index,
      parentId: _optionalString(body, 'parentId'),
    );
    if (!moved) {
      throw GatewayException('INVALID_ARG', '无法移动图层 $id 到索引 $index');
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _layerGroup(Map<String, dynamic> body) async {
    final ids = _requireIds(body);
    final groupId = controller.store.groupNodes(ids);
    if (groupId == null) {
      throw GatewayException('INVALID_ARG', '编组失败：至少需要两个同父图层');
    }
    return {'groupId': groupId, 'ids': ids};
  }

  Future<Map<String, Object?>> _layerUngroup(Map<String, dynamic> body) async {
    final id = _requireString(body, 'id');
    if (!controller.store.ungroupNode(id)) {
      throw GatewayException('INVALID_ARG', '解组失败: $id');
    }
    return {'id': id};
  }

  Future<Map<String, Object?>> _layerSetText(Map<String, dynamic> body) async {
    final id = _requireString(body, 'id');
    final changed = controller.store.setNodeText(
      id,
      text: _optionalString(body, 'text'),
      fontSize: _optionalDouble(body, 'fontSize'),
      colorValue: _optionalInt(body, 'colorValue'),
    );
    if (!changed) {
      throw GatewayException('NOT_FOUND_ID', '文字图层不存在: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _transformSet(Map<String, dynamic> body) async {
    final id = _requireString(body, 'id');
    final degrees = _optionalDouble(body, 'rotationDegrees');
    final radians = degrees == null
        ? _optionalDouble(body, 'rotation')
        : degrees * math.pi / 180;
    final changed = controller.store.setNodeTransform(
      id,
      x: _optionalDouble(body, 'x'),
      y: _optionalDouble(body, 'y'),
      scale: _optionalDouble(body, 'scale'),
      rotation: radians,
      opacity: _optionalDouble(body, 'opacity'),
    );
    if (!changed) {
      throw GatewayException('NOT_FOUND_ID', '图层不存在: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _transformMove(Map<String, dynamic> body) async {
    final ids = _requireIds(body);
    final dx = _optionalDouble(body, 'dx') ?? 0;
    final dy = _optionalDouble(body, 'dy') ?? 0;
    if (!controller.store.nudgeNodes(ids, dx, dy)) {
      throw GatewayException('NOT_FOUND_ID', '没有可移动的图层', 404);
    }
    return {'ids': ids, 'dx': dx, 'dy': dy};
  }

  Future<Map<String, Object?>> _transformScale(
    Map<String, dynamic> body,
  ) async {
    final ids = _requireIds(body);
    final factor = _requireDouble(body, 'factor');
    if (!controller.store.scaleNodes(ids, factor)) {
      throw GatewayException('INVALID_ARG', '缩放失败：factor 需为正数且图层存在');
    }
    return {'ids': ids, 'factor': factor};
  }

  Future<Map<String, Object?>> _transformRotate(
    Map<String, dynamic> body,
  ) async {
    final ids = _requireIds(body);
    final degrees = _requireDouble(body, 'degrees');
    if (!controller.store.rotateNodes(ids, degrees * math.pi / 180)) {
      throw GatewayException('NOT_FOUND_ID', '没有可旋转的图层', 404);
    }
    return {'ids': ids, 'degrees': degrees};
  }

  Future<Map<String, Object?>> _transformAlign(
    Map<String, dynamic> body,
  ) async {
    final ids = _requireIds(body);
    final action = _alignAction(_requireString(body, 'mode'));
    if (!controller.store.alignNodes(ids, action)) {
      throw GatewayException(
        'INVALID_ARG',
        '对齐失败：需要至少两个同父图层，单个图层请用 transform.alignToCanvas',
      );
    }
    return {'ids': ids, 'mode': action.name};
  }

  Future<Map<String, Object?>> _transformAlignToCanvas(
    Map<String, dynamic> body,
  ) async {
    final id = _requireString(body, 'id');
    final raw = _requireString(body, 'mode');
    final mode = raw.replaceAll(RegExp(r'[-_\s]'), '').toLowerCase();
    const allowed = <String>['hcenter', 'vcenter', 'top', 'bottom'];
    if (!allowed.contains(mode)) {
      throw GatewayException(
        'INVALID_ARG',
        '未知对齐方式: $raw（可选: hCenter, vCenter, top, bottom）',
      );
    }
    final normalized = mode == 'hcenter'
        ? 'hCenter'
        : mode == 'vcenter'
        ? 'vCenter'
        : mode;
    if (!controller.store.alignNodeToCanvas(id, normalized)) {
      throw GatewayException('NOT_FOUND_ID', '图层不存在或不可对齐: $id', 404);
    }
    return _nodeBrief(id);
  }

  Future<Map<String, Object?>> _transformStretch(
    Map<String, dynamic> body,
  ) async {
    final ids = _requireIds(body);
    if (!controller.store.stretchNodes(ids)) {
      throw GatewayException('INVALID_ARG', '拉伸失败：图层不存在或不可拉伸');
    }
    return {'ids': ids};
  }

  Future<Map<String, Object?>> _historyUndo() async {
    // store 的撤销会触发 store 通知，输出窗口同步由 controller 的监听接管
    return {'undone': controller.store.undoLayerChange()};
  }

  Map<String, Object?> _nodeBrief(String id) {
    final node = controller.store.getNodeById(id);
    if (node == null) {
      return {'id': id, 'found': false};
    }
    return {
      'id': node.id,
      'name': node.name,
      'type': node.isGroup ? 'group' : node.type.name,
      'visible': node.visible,
      'locked': node.locked,
      'opacity': node.opacity,
      'x': node.transform.x,
      'y': node.transform.y,
      'scale': node.transform.scale,
      'rotation': node.transform.rotation,
      'rotationDegrees': node.transform.rotation * 180 / math.pi,
      if (node.text != null) 'text': node.text,
      if (node.fontSize != null) 'fontSize': node.fontSize,
      'children': node.children
          .map((child) => child.id)
          .toList(growable: false),
    };
  }

  AlignAction _alignAction(String raw) {
    final normalized = raw.replaceAll(RegExp(r'[-_\s]'), '').toLowerCase();
    for (final action in AlignAction.values) {
      if (action.name.toLowerCase() == normalized) {
        return action;
      }
    }
    throw GatewayException(
      'INVALID_ARG',
      '未知对齐方式: $raw（可选: '
          '${AlignAction.values.map((item) => item.name).join(', ')}）',
    );
  }

  bool _requireBool(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      final lowered = value.trim().toLowerCase();
      if (lowered == 'true' || lowered == '1') {
        return true;
      }
      if (lowered == 'false' || lowered == '0') {
        return false;
      }
    }
    throw GatewayException('INVALID_ARG', '缺少布尔参数: $key');
  }

  double? _optionalDouble(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value.trim());
    }
    return null;
  }

  List<String> _requireIds(Map<String, dynamic> body) {
    final raw = body['ids'] ?? body['id'];
    if (raw is List) {
      final ids = raw
          .map((item) => '$item'.trim())
          .where((id) => id.isNotEmpty && id != 'root')
          .toList(growable: false);
      if (ids.isNotEmpty) {
        return ids;
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      return [raw.trim()];
    }
    throw GatewayException('INVALID_ARG', '需要 ids 数组或 id 字符串');
  }

  String _requireString(Map<String, dynamic> body, String key) {
    final value = _optionalString(body, key);
    if (value == null || value.isEmpty) {
      throw GatewayException('INVALID_ARG', '缺少参数: $key');
    }
    return value;
  }

  String? _optionalString(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is String) {
      return value.trim();
    }
    if (value == null) {
      return null;
    }
    return '$value'.trim();
  }

  int _requireInt(Map<String, dynamic> body, String key) {
    final value = _optionalInt(body, key);
    if (value == null) {
      throw GatewayException('INVALID_ARG', '缺少参数: $key');
    }
    return value;
  }

  int? _optionalInt(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }

  double _requireDouble(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      if (parsed != null) {
        return parsed;
      }
    }
    throw GatewayException('INVALID_ARG', '缺少参数或类型不是数字: $key');
  }

  bool _flag(Map<String, dynamic> body, String key) {
    final value = body[key];
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      return value == 'true' || value == '1';
    }
    return false;
  }

  T _enumByName<T extends Enum>(List<T> values, String raw) {
    for (final value in values) {
      if (value.name == raw) {
        return value;
      }
    }
    throw GatewayException(
      'INVALID_ARG',
      '未知取值: $raw（可选: ${values.map((item) => item.name).join(', ')}）',
    );
  }
}
