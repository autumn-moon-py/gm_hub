import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  late final TextEditingController _room;

  @override
  void initState() {
    super.initState();
    final config = widget.session.config;
    _server = TextEditingController(text: config.server);
    _room = TextEditingController(text: config.roomId);
  }

  @override
  void dispose() {
    _server.dispose();
    _room.dispose();
    super.dispose();
  }

  RoomConfig _collect() {
    final server = _server.text.trim();
    return widget.session.config.copyWith(
      server: server.isEmpty ? RoomConfig.defaultServer : server,
      roomId: _room.text.trim(),
    );
  }

  void _syncControllers() {
    final config = widget.session.config;
    _server.text = config.server;
    _room.text = config.roomId;
  }

  Future<void> _run(Future<void> Function() action) async {
    await widget.session.updateConfig(_collect());
    await action();
    _syncControllers();
  }

  Future<void> _createRoom() async {
    final current = widget.session.config;
    final inputRoom = _room.text.trim();
    // 输入框仍是当前已有房间号时，按“新建”语义让服务端重新发号
    final reuseExisting =
        inputRoom.isNotEmpty &&
        inputRoom == current.roomId &&
        current.gmToken.isNotEmpty;
    final server = _server.text.trim();
    await widget.session.updateConfig(
      current.copyWith(
        server: server.isEmpty ? RoomConfig.defaultServer : server,
      ),
    );
    await widget.session.createRoom(
      requestedRoomId: reuseExisting ? '' : inputRoom,
    );
    _syncControllers();
  }

  void _randomizeRoomId() {
    const alphabet = '0123456789abcdef';
    final random = Random.secure();
    _room.text = List.generate(
      20,
      (_) => alphabet[random.nextInt(alphabet.length)],
    ).join();
  }

  void _toast(String text) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openGmPage() async {
    await widget.session.updateConfig(_collect());
    final url = widget.session.gmUrl;
    if (!mounted) return;
    if (url.isEmpty) {
      _toast('请先新建房间');
      return;
    }
    try {
      await Process.start('rundll32', [
        'url.dll,FileProtocolHandler',
        url,
      ], mode: ProcessStartMode.detached);
    } catch (e) {
      if (mounted) {
        _toast('打开 GM 页失败：$e');
      }
    }
    _syncControllers();
  }

  Future<void> _copyPlayerUrl() async {
    await widget.session.updateConfig(_collect());
    final url = widget.session.playerUrl;
    if (!mounted) return;
    if (url.isEmpty) {
      _toast('请先新建房间');
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      _toast('玩家页地址已复制');
    }
    _syncControllers();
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

  Widget _roomField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: _room,
        decoration: InputDecoration(
          labelText: '房间号',
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            tooltip: '随机房间号',
            icon: const Icon(Icons.shuffle),
            onPressed: _randomizeRoomId,
          ),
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
                _roomField(),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: session.busy ? null : _createRoom,
                      child: const Text('新建房间'),
                    ),
                    OutlinedButton(
                      onPressed: session.busy
                          ? null
                          : () => _run(session.connect),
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
                      onPressed: session.busy ? null : _openGmPage,
                      child: const Text('GM 页'),
                    ),
                    OutlinedButton(
                      onPressed: session.busy ? null : _copyPlayerUrl,
                      child: const Text('玩家页'),
                    ),
                  ],
                ),
                if (session.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      session.message,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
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
