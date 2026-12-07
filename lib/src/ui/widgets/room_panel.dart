import 'package:flutter/material.dart';

import '../../service/room/room_config.dart';
import '../../service/room/room_session.dart';

class RoomPanel extends StatefulWidget {
  const RoomPanel({super.key, required this.session});

  final RoomSession session;

  @override
  State<RoomPanel> createState() => _RoomPanelState();
}

class _RoomPanelState extends State<RoomPanel> {
  late final TextEditingController _server;
  late final TextEditingController _web;
  late final TextEditingController _room;
  late final TextEditingController _gm;
  late final TextEditingController _player;

  @override
  void initState() {
    super.initState();
    final config = widget.session.config;
    _server = TextEditingController(text: config.server);
    _web = TextEditingController(text: config.webBase);
    _room = TextEditingController(text: config.roomId);
    _gm = TextEditingController(text: config.gmToken);
    _player = TextEditingController(text: config.playerToken);
  }

  @override
  void dispose() {
    _server.dispose();
    _web.dispose();
    _room.dispose();
    _gm.dispose();
    _player.dispose();
    super.dispose();
  }

  RoomConfig _collect() {
    String orDefault(String value, String fallback) =>
        value.trim().isEmpty ? fallback : value.trim();

    return RoomConfig(
      server: orDefault(_server.text, RoomConfig.defaultServer),
      webBase: orDefault(_web.text, RoomConfig.defaultWebBase),
      roomId: _room.text.trim(),
      gmToken: _gm.text.trim(),
      playerToken: _player.text.trim(),
      autoPublish: widget.session.config.autoPublish,
    );
  }

  void _syncControllers() {
    final config = widget.session.config;
    _server.text = config.server;
    _web.text = config.webBase;
    _room.text = config.roomId;
    _gm.text = config.gmToken;
    _player.text = config.playerToken;
  }

  Future<void> _run(Future<void> Function() action) async {
    await widget.session.updateConfig(_collect());
    await action();
    _syncControllers();
  }

  String _statusText(RoomConnectionStatus status) {
    switch (status) {
      case RoomConnectionStatus.disconnected:
        return '未连接';
      case RoomConnectionStatus.connecting:
        return '连接中';
      case RoomConnectionStatus.connected:
        return '已连接';
    }
  }

  Widget _field(String label, TextEditingController controller) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('会话台'),
      content: SizedBox(
        width: 520,
        child: ListenableBuilder(
          listenable: widget.session,
          builder: (context, _) {
            final session = widget.session;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _field('服务地址', _server),
                _field('玩家页地址', _web),
                _field('房间号', _room),
                _field('GM 凭证', _gm),
                _field('玩家凭证（生成图片链接用）', _player),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('画面变化自动发布'),
                  value: session.config.autoPublish,
                  onChanged: session.busy
                      ? null
                      : (value) async {
                          await widget.session.updateConfig(
                            _collect().copyWith(autoPublish: value),
                          );
                        },
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: session.busy ? null : () => _run(session.createRoom),
                      child: const Text('新建房间'),
                    ),
                    OutlinedButton(
                      onPressed: session.busy ? null : () => _run(session.connect),
                      child: const Text('连接'),
                    ),
                    OutlinedButton(
                      onPressed: session.busy ? null : session.disconnect,
                      child: const Text('断开'),
                    ),
                    FilledButton(
                      onPressed: session.busy
                          ? null
                          : () => _run(session.publishCurrentStage),
                      child: const Text('发布当前画面'),
                    ),
                    OutlinedButton(
                      onPressed: session.characters.isEmpty
                          ? null
                          : session.publishCharacters,
                      child: Text('同步角色卡（${session.characters.length}）'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '${_statusText(session.status)}    rev ${session.rev}    在线 ${session.online}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (session.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      session.message,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (session.playerUrl.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('玩家入口'),
                  const SizedBox(height: 4),
                  SelectableText(
                    session.playerUrl,
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: 'Consolas',
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
