part of 'project_store.dart';

class _ProjectRuntimeDelegate {
  _ProjectRuntimeDelegate(this._store) : _audioPlayer = AudioPlayer() {
    _activeAudioPlayer = _audioPlayer;
    _qqBridge = QQGroupBridge(
      onDiceMessage: _handleQqDiceMessage,
      onStatusChanged: _handleQqStatusChanged,
    )..updateGroupId(_qqGroupId);
    unawaited(_qqBridge.start());
    unawaited(_mausritterDiceBridge.start());
  }

  final ProjectStore _store;
  final AudioPlayer _audioPlayer;
  final AudioPlayer _standbyAudioPlayer = AudioPlayer();
  final AudioPlayer _diceAudioPlayer = AudioPlayer();

  /// 当前出声的播放器；循环交叉淡化时与 [_standbyAudioPlayer] 轮换。
  late AudioPlayer _activeAudioPlayer;

  async_lib.StreamSubscription<PlayerState>? _playerStateSubscription;
  async_lib.StreamSubscription<PlayerState>? _standbyStateSubscription;
  async_lib.Timer? _loopWatchTimer;
  bool _loopTickRunning = false;
  bool _crossfadeActive = false;
  DateTime? _crossfadeStartedAt;
  double _crossfadeDurationSeconds = 0;
  String? _standbyLoadedTrackId;
  bool _standbyPreparing = false;
  Duration? _knownTrackDuration;
  int _loopStartMs = 0;
  int _loopEndMs = 0;
  bool _activeTrackCompleted = false;
  bool _bpmAnalysisRunning = false;
  final Set<String> _pendingBpmTrackIds = <String>{};

  static const Duration _restCheckInterval = Duration(seconds: 30);
  static const Duration _restInterval = Duration(minutes: 45);
  static const Duration _restFadeOutDuration = Duration(seconds: 8);
  static const Duration _restSilenceDuration = Duration(seconds: 25);
  static const Duration _restFadeInDuration = Duration(seconds: 8);
  static const double _duckTargetGain = 0.5;

  /// 事件压低与安静间歇叠加后的 BGM 增益。
  double _duckGain = 1.0;
  int _duckVersion = 0;
  double _restGain = 1.0;
  int _restVersion = 0;
  async_lib.Timer? _restWatchTimer;
  Duration _playedSinceRest = Duration.zero;

  double get _bgmGain => (_duckGain * _restGain).clamp(0.0, 1.0).toDouble();

  static const double _trackReferenceLoudnessDb = -18.0;

  /// 单曲响度补偿：把不同响度的 BGM 拉到同一参考响度，再叠加主音量与事件增益。
  double _loudnessGainFor(String? trackId) {
    if (trackId == null || trackId.isEmpty) return 1.0;
    AudioTrackModel? track;
    for (final item in _store._project.tracks) {
      if (item.id == trackId) {
        track = item;
        break;
      }
    }
    final loudnessDb = track?.loudnessDb;
    if (loudnessDb == null || !loudnessDb.isFinite || loudnessDb <= -50) {
      return 1.0;
    }
    final gain = math
        .pow(10, (_trackReferenceLoudnessDb - loudnessDb) / 20)
        .toDouble();
    return gain.clamp(0.35, 2.2).toDouble();
  }

  double _effectiveBgmVolume([double? masterVolume]) {
    final master = (masterVolume ?? _store._project.audioState.volume)
        .clamp(0.0, 1.0)
        .toDouble();
    final trackId = _loadedTrackId ?? _store._project.audioState.currentTrackId;
    return (master * _bgmGain * _loudnessGainFor(trackId))
        .clamp(0.0, 1.0)
        .toDouble();
  }

  String? _audioError;
  String? _loadedTrackId;
  int _audioTransitionVersion = 0;
  bool _isSwitchingTrackWithFade = false;

  AudioPlayer get _inactiveAudioPlayer =>
      identical(_activeAudioPlayer, _audioPlayer)
          ? _standbyAudioPlayer
          : _audioPlayer;
  final List<_FlowMessageState> _flowMessages = <_FlowMessageState>[];
  final math.Random _random = math.Random();
  async_lib.Timer? _flowTicker;
  double _flowAreaWidth = 360;
  double _flowAreaHeight = 160;
  double _flowScrollOffset = 0;
  double _flowTargetScrollOffset = 0;
  bool _dicePanelCollapsed = false;
  bool _darkDiceEnabled = false;
  int _diceChallengeValue = 10;
  final List<QQMessageItem> _qqMessages = <QQMessageItem>[];
  late final QQGroupBridge _qqBridge;
  late final CocPanelService _cocPanelService =
      CocPanelService(configuredGroupId: () => _qqGroupId);
  late final MousePanelService _mousePanelService =
      MousePanelService(configuredGroupId: () => _qqGroupId);
  late final MausritterDiceBridgeServer _mausritterDiceBridge =
      MausritterDiceBridgeServer(
        roll: rollDiceForExternal,
        reportDiceResult: (text) =>
            pushFlowMessage(text, color: const Color(0xFFFFF59D)),
        clearDiceResult: clearFlowMessages,
        syncCocPanel: _cocPanelService.handleSync,
        syncMousePanel: _mousePanelService.handleSync,
        mousePanelState: () => _mousePanelService.statePayload,
      );
  String _qqGroupId = '';
  bool _qqShowEnabled = false;
  QQGroupBridgeStatus _qqBridgeStatus = QQGroupBridgeStatus.disconnected;

  /// 本地骰子结果回调，用于同步到房间公开 roll feed
  void Function(String text)? localDiceReporter;

  String? get audioError => _audioError;
  CocPanelService get cocPanel => _cocPanelService;
  MousePanelService get mousePanel => _mousePanelService;
  bool get dicePanelCollapsed => _dicePanelCollapsed;
  bool get darkDiceEnabled => _darkDiceEnabled;
  int get diceChallengeValue => _diceChallengeValue;
  String get qqGroupId => _qqGroupId;
  bool get qqShowEnabled => _qqShowEnabled;
  QQGroupBridgeStatus get qqBridgeStatus => _qqBridgeStatus;
  List<QQMessageItem> get qqMessages =>
      List<QQMessageItem>.unmodifiable(_qqMessages);
  List<FlowMessageItem> get flowMessages => _flowMessages
      .map(
        (e) => FlowMessageItem(
          id: e.id,
          text: e.text,
          color: e.color,
          x: e.x,
          y: e.y,
        ),
      )
      .toList(growable: false);

  /// 安静间歇已累计的播放时长，用于同步给网页端做一致的间歇调度
  Duration get restPlayed => _playedSinceRest;

  Future<Duration> audioPosition() async {
    try {
      return await _activeAudioPlayer.getCurrentPosition() ?? Duration.zero;
    } catch (_) {
      return Duration.zero;
    }
  }

  void bindAudioPlayer() {
    _playerStateSubscription?.cancel();
    _standbyStateSubscription?.cancel();
    _playerStateSubscription = _audioPlayer.onPlayerStateChanged.listen(
      (state) => _handlePlayerStateChange(_audioPlayer, state),
    );
    _standbyStateSubscription = _standbyAudioPlayer.onPlayerStateChanged.listen(
      (state) => _handlePlayerStateChange(_standbyAudioPlayer, state),
    );
  }

  void _handlePlayerStateChange(AudioPlayer player, PlayerState state) {
    // 只响应当前出声的播放器，备用播放器的事件一律忽略。
    if (!identical(player, _activeAudioPlayer)) {
      return;
    }
    if (_isSwitchingTrackWithFade || _crossfadeActive) {
      return;
    }
    if (state == PlayerState.completed && _store._project.audioState.loop) {
      // 交叉淡化没来得及触发时的兜底：从头继续循环。
      unawaited(_restartActivePlayerForLoop());
      return;
    }
    if (state == PlayerState.completed) {
      _activeTrackCompleted = true;
    } else if (state == PlayerState.playing) {
      _activeTrackCompleted = false;
    }
    final playing = state == PlayerState.playing;
    if (_store._project.audioState.isPlaying == playing) {
      return;
    }
    if (!playing) {
      _stopRestWatch();
      _resetBgmGains();
    }
    _store._project = _store._project.copyWith(
      audioState: _store._project.audioState.copyWith(isPlaying: playing),
    );
    _store._notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: true,
      notifyDice: false,
      notifyTransform: false,
    );
  }

  void dispose() {
    _flowTicker?.cancel();
    _stopLoopWatcher();
    _stopRestWatch();
    _resetBgmGains();
    _playerStateSubscription?.cancel();
    _standbyStateSubscription?.cancel();
    _audioPlayer.dispose();
    _standbyAudioPlayer.dispose();
    _diceAudioPlayer.dispose();
    _qqBridge.dispose();
    unawaited(_mausritterDiceBridge.stop());
    _cocPanelService.dispose();
    _mousePanelService.dispose();
    ExcalidrawOutputBridge.instance.dispose();
  }

  void resetUiState() {
    _setAudioError(null, notify: false);
    _clearFlowMessages(notify: false);
    _qqMessages.clear();
    _dicePanelCollapsed = false;
  }

  Future<void> stopAudioSession() async {
    _beginAudioTransition();
    _stopLoopWatcher();
    _stopRestWatch();
    _resetBgmGains();
    _playedSinceRest = Duration.zero;
    _crossfadeActive = false;
    _crossfadeStartedAt = null;
    await _audioPlayer.stop();
    await _standbyAudioPlayer.stop();
    _loadedTrackId = null;
    _standbyLoadedTrackId = null;
    _knownTrackDuration = null;
    _loopStartMs = 0;
    _loopEndMs = 0;
    _isSwitchingTrackWithFade = false;
  }

  void setDicePanelCollapsed(bool collapsed) {
    if (_dicePanelCollapsed == collapsed) {
      return;
    }
    _dicePanelCollapsed = collapsed;
    _store._notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: true,
      notifyTransform: false,
    );
  }

  void toggleDicePanelCollapsed() {
    setDicePanelCollapsed(!_dicePanelCollapsed);
  }

  void setDarkDiceEnabled(bool enabled) {
    if (_darkDiceEnabled == enabled) {
      return;
    }
    _darkDiceEnabled = enabled;
    _store._notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: true,
      notifyTransform: false,
    );
  }

  void setDiceChallengeValue(int value) {
    final next = value.clamp(1, 99).toInt();
    if (_diceChallengeValue == next) {
      return;
    }
    _diceChallengeValue = next;
  }

  void setQqGroupId(String groupId) {
    final next = groupId.trim();
    if (_qqGroupId == next) {
      return;
    }
    _qqGroupId = next;
    _qqBridge.updateGroupId(next);
    _cocPanelService.onConfiguredGroupChanged();
    _mousePanelService.onConfiguredGroupChanged();
    _notifyDiceOnly();
  }

  void setQqShowEnabled(bool enabled) {
    if (_qqShowEnabled == enabled) {
      return;
    }
    _qqShowEnabled = enabled;
    _notifyDiceOnly();
  }

  void clearQqMessages() {
    if (_qqMessages.isEmpty) {
      return;
    }
    _qqMessages.clear();
    _notifyDiceOnly();
  }

  void _handleQqDiceMessage(String text) {
    if (!_qqShowEnabled) {
      return;
    }
    _duckBgm();
    _qqMessages.add(QQMessageItem(text: text, receivedAt: DateTime.now()));
    if (_qqMessages.length > 100) {
      _qqMessages.removeRange(0, _qqMessages.length - 100);
    }
    pushFlowMessage('骰娘：$text', color: const Color(0xFF9BE7FF));
    _notifyDiceOnly();
  }

  void _handleQqStatusChanged(QQGroupBridgeStatus status) {
    _qqBridgeStatus = status;
    _notifyDiceOnly();
  }

  void _notifyDiceOnly() {
    _store._notifyStoreListeners(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: true,
      notifyTransform: false,
    );
  }

  void pushFlowMessage(String text, {Color color = Colors.white}) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final id = _store._nextId('flow');
    _flowMessages.add(
      _FlowMessageState(
        id: id,
        text: trimmed,
        color: color,
        x: ProjectStore._flowLeftPadding,
        y: ProjectStore._flowTopPadding,
      ),
    );
    ExcalidrawOutputBridge.instance.pushMessage(
      id: id,
      text: trimmed,
      colorValue: color.toARGB32(),
    );
    _recomputeFlowLayout();
    _ensureFlowTickerRunning();
    _store._notifyStoreListeners(
      notifyController: true,
      notifyStage: true,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
    );
  }

  void clearFlowMessages() {
    _clearFlowMessages(notify: true);
  }

  void setFlowViewport({required double width, required double height}) {
    final nextWidth = width.clamp(200.0, 1200.0);
    final nextHeight = height.clamp(100.0, 800.0);
    if ((_flowAreaWidth - nextWidth).abs() < 0.5 &&
        (_flowAreaHeight - nextHeight).abs() < 0.5) {
      return;
    }
    _flowAreaWidth = nextWidth;
    _flowAreaHeight = nextHeight;
    _recomputeFlowLayout();
    _ensureFlowTickerRunning();
    _store._notifyStoreListeners(
      notifyController: false,
      notifyStage: true,
      notifyLayerTree: false,
      notifyAudio: false,
      notifyDice: false,
      notifyTransform: false,
    );
  }

  String rollDice(String expression) {
    final result = _rollDiceInternal(expression);
    if (result == null) {
      return '骰子公式无效：$expression';
    }
    final summary = _settleDiceResult(result);
    return '$summary\n详细结果: ${result.detail}';
  }

  /// 外部页面（辅助表等）投递的公式：结算并推送到展示端，
  /// 返回与骰面卡一致的紧凑文本；null 表示公式无效。
  String? rollDiceForExternal(String expression) {
    final result = _rollDiceInternal(expression);
    if (result == null) {
      return null;
    }
    _settleDiceResult(result);
    return result.compact;
  }

  String _settleDiceResult(_DiceRollResult result) {
    final exprForDisplay = _formatDiceExpressionForDisplay(result.normalized);
    final summary = '掷出了 $exprForDisplay=${result.total}';
    _pushDiceResult(
      summary: summary,
      detailed: '$summary\n详细结果: ${result.detail}',
    );
    return summary;
  }

  String rollPresetDice(int sides) {
    return rollDice('1d$sides');
  }

  String rollFateDice({
    int count = 4,
    int bonus = 0,
    FateDiceModifierMode modifierMode = FateDiceModifierMode.none,
    int? difficulty,
  }) {
    final diceCount = count <= 0 ? 4 : count;
    final rolls = List<int>.generate(diceCount, (_) => _random.nextInt(3) - 1);
    final baseTotal = rolls.fold<int>(0, (sum, value) => sum + value);
    int? modifierRoll;
    var modifierDelta = 0;
    switch (modifierMode) {
      case FateDiceModifierMode.none:
        break;
      case FateDiceModifierMode.advantage:
        modifierRoll = _random.nextInt(2) + 1;
        modifierDelta = modifierRoll;
        break;
      case FateDiceModifierMode.disadvantage:
        modifierRoll = _random.nextInt(2) + 1;
        modifierDelta = -modifierRoll;
        break;
    }
    final totalResult = baseTotal + bonus + modifierDelta;

    String valueLabel(int value) {
      if (value > 0) {
        return '+1';
      }
      if (value < 0) {
        return '-1';
      }
      return '0';
    }

    final diceText = rolls.map(valueLabel).join(', ');
    final summary = '掷出了 命运骰=[$diceText]';
    final totalSegments = <String>[baseTotal.toString()];
    if (bonus != 0) {
      totalSegments.add('${bonus >= 0 ? '+' : '-'} ${bonus.abs()}');
    }
    if (modifierRoll != null) {
      final sign = modifierMode == FateDiceModifierMode.advantage ? '+' : '-';
      totalSegments.add('$sign $modifierRoll');
    }
    final totalLine = '总结果: ${totalSegments.join(' ')} = $totalResult';
    final detailedLines = <String>[summary, totalLine];
    if (difficulty != null) {
      final diff = math.max(0, difficulty - totalResult);
      final hp = _hpFromDiff(diff);
      detailedLines.add('伤害档次: $diff');
      if (diff > 0) {
        detailedLines.add('标记血量: $hp');
      }
    }
    final detailed = detailedLines.join('\n');
    _pushDiceResult(summary: summary, detailed: detailed);
    return detailed;
  }

  /// D20 + nD4 行动检定：总值大于挑战值即通过，每超出 5 点追加 1 个成功等级。
  /// d20 掷出 20 且通过时等级 +1，掷出 1 且通过时等级 -1。
  String rollCheckDice({int d4Count = 0, int? challenge}) {
    final d4 = d4Count < 0 ? 0 : d4Count;
    final target = (challenge ?? _diceChallengeValue).clamp(1, 99).toInt();
    _diceChallengeValue = target;

    final d20 = _random.nextInt(20) + 1;
    final rolls = List<int>.generate(d4, (_) => _random.nextInt(4) + 1);
    final d4Total = rolls.fold<int>(0, (sum, value) => sum + value);
    final total = d20 + d4Total;
    final diff = total - target;

    var levels = diff <= 0 ? 0 : 1 + diff ~/ 5;
    if (diff > 0) {
      if (d20 == 20) {
        levels += 1;
      } else if (d20 == 1) {
        levels = math.max(0, levels - 1);
      }
    }

    final expression = d4 > 0 ? 'd20+${d4}d4' : 'd20';
    final d4Part = d4 > 0 ? '+[${rolls.join(',')}]($d4Total)' : '';
    final head = '出值：$expression=[$d20]($d20)$d4Part=$total';
    final challengeLine = '挑战值：$target = $target';
    final verdict = diff > 0 ? '成功等级：$levels' : '失败';
    final detailed = '$head\n$challengeLine\n$verdict';
    _pushDiceResult(summary: '$head，$verdict', detailed: detailed);
    return detailed;
  }

  int _hpFromDiff(int diff) {
    if (diff <= 2) return 1;
    if (diff <= 4) return 2;
    if (diff <= 6) return 3;
    return 4;
  }

  void _pushDiceResult({required String summary, required String detailed}) {
    final flowText = _darkDiceEnabled ? '黑暗的角落里，传来命运转动的声音' : summary;
    _duckBgm();
    async_lib.unawaited(_playDiceSound());
    pushFlowMessage(flowText, color: const Color(0xFFFFF59D));
    // 暗骰不能把结果泄露到公开 feed
    if (!_darkDiceEnabled) {
      localDiceReporter?.call(summary);
    }
  }

  async_lib.Future<void> _playDiceSound() async {
    try {
      await _diceAudioPlayer.stop();
      await _diceAudioPlayer.setReleaseMode(ReleaseMode.stop);
      await _diceAudioPlayer.setVolume(0.35);
      await _diceAudioPlayer.play(
        AssetSource('骰子.mp3'),
        mode: PlayerMode.lowLatency,
      );
    } catch (_) {}
  }

  void setTrack(String? trackId) {
    async_lib.unawaited(_setTrack(trackId));
  }

  bool isTrackAssetMissing(String trackId) {
    final track = _store._findTrackById(trackId);
    if (track == null) {
      return false;
    }
    return !_store._assetPathExists(track.asset);
  }

  String? getTrackAssetPath(String trackId) {
    final track = _store._findTrackById(trackId);
    if (track == null) {
      return null;
    }
    return _store._resolveAssetAbsolutePath(track.asset);
  }

  async_lib.Future<bool> relinkTrackAsset(String trackId) async {
    final track = _store._findTrackById(trackId);
    if (track == null) {
      return false;
    }
    return _store.runWithGlobalLoading(() async {
      final file = await openFile(
        confirmButtonText: '重新选择音频',
        acceptedTypeGroups: const [
          XTypeGroup(label: '音频', extensions: ['mp3']),
        ],
      );
      if (file == null) {
        return false;
      }
      final String nextPath;
      if (_store._project.formatVersion == 2) {
        final original = await File(file.path).readAsBytes();
        final compressed = await compressAudioFileForStorage(
          file.path,
          original,
        );
        nextPath = _store._newAssetKey(
          isAudio: true,
          bytes: compressed.bytes,
          originalExt: compressed.extension,
        );
        _store._assetBytes = {
          ..._store._assetBytes,
          nextPath: compressed.bytes,
        };
      } else {
        nextPath = await _store._fileService.importAudioFile(file.path);
      }
      final nextTracks = _store._project.tracks
          .map(
            (item) => item.id == trackId
                ? AudioTrackModel(
                    id: item.id,
                    name: item.name,
                    asset: nextPath,
                    tags: item.tags,
                  )
                : item,
          )
          .toList();
      _store._project = _store._project.copyWith(tracks: nextTracks);
      _setAudioError(null);

      final currentTrackId = _store._project.audioState.currentTrackId;
      if (currentTrackId == trackId) {
        await stopAudioSession();
        _store._project = _store._project.copyWith(
          audioState: _store._project.audioState.copyWith(isPlaying: false),
        );
      }

      _store._onProjectChanged(invalidateAssetExists: true);
      ensureTrackBpms(trackIds: [trackId]);
      return true;
    });
  }

  bool updateTrackTags(String trackId, List<String> tags) {
    final tracks = _store._project.tracks;
    final trackIndex = tracks.indexWhere((item) => item.id == trackId);
    if (trackIndex < 0) {
      return false;
    }

    final nextTracks = [...tracks];
    nextTracks[trackIndex] = nextTracks[trackIndex].copyWith(tags: tags);
    _store._project = _store._project.copyWith(tracks: nextTracks);
    _store._onProjectChanged();
    return true;
  }

  bool moveTrack(String trackId, int delta) {
    final tracks = _store._project.tracks;
    final fromIndex = tracks.indexWhere((item) => item.id == trackId);
    if (fromIndex < 0) {
      return false;
    }
    final toIndex = fromIndex + delta;
    if (toIndex < 0 || toIndex >= tracks.length) {
      return false;
    }

    final nextTracks = [...tracks];
    final movedTrack = nextTracks.removeAt(fromIndex);
    nextTracks.insert(toIndex, movedTrack);
    _store._project = _store._project.copyWith(tracks: nextTracks);
    _store._onProjectChanged();
    return true;
  }

  bool reorderTrack(int fromIndex, int toIndex) {
    final tracks = _store._project.tracks;
    if (fromIndex < 0 ||
        fromIndex >= tracks.length ||
        toIndex < 0 ||
        toIndex >= tracks.length) {
      return false;
    }
    if (fromIndex == toIndex) {
      return true;
    }

    final nextTracks = [...tracks];
    final movedTrack = nextTracks.removeAt(fromIndex);
    nextTracks.insert(toIndex, movedTrack);
    _store._project = _store._project.copyWith(tracks: nextTracks);
    _store._onProjectChanged();
    return true;
  }

  async_lib.Future<bool> deleteTrack(String trackId) async {
    final tracks = _store._project.tracks;
    final deleteIndex = tracks.indexWhere((item) => item.id == trackId);
    if (deleteIndex < 0) {
      return false;
    }

    final nextTracks = [...tracks]..removeAt(deleteIndex);
    final currentTrackId = _store._project.audioState.currentTrackId;
    final deletedCurrentTrack = currentTrackId == trackId;
    final shouldStopSession = deletedCurrentTrack || _loadedTrackId == trackId;

    String? nextCurrentTrackId = currentTrackId;
    if (deletedCurrentTrack) {
      if (nextTracks.isEmpty) {
        nextCurrentTrackId = null;
      } else {
        final fallbackIndex = math.min(deleteIndex, nextTracks.length - 1);
        nextCurrentTrackId = nextTracks[fallbackIndex].id;
      }
    }

    if (shouldStopSession) {
      await stopAudioSession();
    }

    _store._project = _store._project.copyWith(
      tracks: nextTracks,
      audioState: _store._project.audioState.copyWith(
        currentTrackId: deletedCurrentTrack
            ? nextCurrentTrackId
            : currentTrackId,
        isPlaying: shouldStopSession
            ? false
            : _store._project.audioState.isPlaying,
      ),
    );
    _setAudioError(null);
    _store._onProjectChanged();
    return true;
  }

  void toggleLoop() {
    async_lib.unawaited(_toggleLoop());
  }

  void setVolume(double value) {
    async_lib.unawaited(_setVolume(value));
  }

  void playPause() {
    async_lib.unawaited(_playPause());
  }

  void stop() {
    async_lib.unawaited(_stopPlayback());
  }

  async_lib.Future<void> applyAudioStateToPlayer() async {
    // 循环由双播放器交叉淡化接管，原生层始终不启用 ReleaseMode.loop。
    await _audioPlayer.setReleaseMode(ReleaseMode.stop);
    await _standbyAudioPlayer.setReleaseMode(ReleaseMode.stop);
    final volume = _effectiveBgmVolume();
    await _activeAudioPlayer.setVolume(volume);
  }

  void clearAudioError() {
    _setAudioError(null);
  }

  void setAudioError(String? value) {
    _setAudioError(value);
  }

  void _clearFlowMessages({required bool notify}) {
    if (_flowMessages.isEmpty) {
      if (!notify) {
        _flowTicker?.cancel();
        _flowTicker = null;
        _flowScrollOffset = 0;
        _flowTargetScrollOffset = 0;
      }
      return;
    }
    _flowMessages.clear();
    _flowTicker?.cancel();
    _flowTicker = null;
    _flowScrollOffset = 0;
    _flowTargetScrollOffset = 0;
    if (notify) {
      ExcalidrawOutputBridge.instance.clear();
      _store._notifyStoreListeners(
        notifyController: true,
        notifyStage: true,
        notifyLayerTree: false,
        notifyAudio: false,
        notifyDice: false,
        notifyTransform: false,
      );
    }
  }

  void _ensureFlowTickerRunning() {
    if (_flowMessages.isEmpty) {
      _flowTicker?.cancel();
      _flowTicker = null;
      return;
    }
    if ((_flowTargetScrollOffset - _flowScrollOffset).abs() < 0.5) {
      return;
    }
    if (_flowTicker != null) {
      return;
    }
    _flowTicker = async_lib.Timer.periodic(const Duration(milliseconds: 33), (
      _,
    ) {
      if (_flowMessages.isEmpty) {
        _flowTicker?.cancel();
        _flowTicker = null;
        return;
      }
      final delta = _flowTargetScrollOffset - _flowScrollOffset;
      if (delta.abs() < 0.5) {
        _flowScrollOffset = _flowTargetScrollOffset;
        _recomputeFlowLayout();
        _store._notifyStoreListeners(
          notifyController: false,
          notifyStage: true,
          notifyLayerTree: false,
          notifyAudio: false,
          notifyDice: false,
          notifyTransform: false,
        );
        _flowTicker?.cancel();
        _flowTicker = null;
        return;
      }
      final step = ProjectStore._flowScrollSpeed * 0.033;
      _flowScrollOffset += delta.sign * math.min(delta.abs(), step);
      _recomputeFlowLayout();
      _store._notifyStoreListeners(
        notifyController: false,
        notifyStage: true,
        notifyLayerTree: false,
        notifyAudio: false,
        notifyDice: false,
        notifyTransform: false,
      );
    });
  }

  void _recomputeFlowLayout() {
    final contentHeight =
        ProjectStore._flowTopPadding +
        _flowMessages.length * ProjectStore._flowRowHeight +
        ProjectStore._flowBottomPadding;
    _flowTargetScrollOffset = math.max(0.0, contentHeight - _flowAreaHeight);
    if (_flowScrollOffset > _flowTargetScrollOffset) {
      _flowScrollOffset = _flowTargetScrollOffset;
    }
    for (var i = 0; i < _flowMessages.length; i++) {
      final msg = _flowMessages[i];
      msg.x = ProjectStore._flowLeftPadding;
      msg.y =
          ProjectStore._flowTopPadding +
          i * ProjectStore._flowRowHeight -
          _flowScrollOffset;
    }
  }

  String _formatDiceExpressionForDisplay(String normalized) {
    final tokenPattern = RegExp(r'[+-]?[^+-]+');
    final tokens = tokenPattern
        .allMatches(normalized)
        .map((m) => m.group(0)!)
        .where((e) => e.isNotEmpty)
        .toList();
    final out = <String>[];
    for (final token in tokens) {
      var sign = '';
      var body = token;
      if (body.startsWith('+')) {
        sign = '+';
        body = body.substring(1);
      } else if (body.startsWith('-')) {
        sign = '-';
        body = body.substring(1);
      }
      final m = RegExp(r'^1d(\d+)$').firstMatch(body);
      if (m != null) {
        body = 'd${m.group(1)!}';
      }
      if (out.isEmpty && sign == '+') {
        sign = '';
      }
      out.add('$sign$body');
    }
    return out.join();
  }

  _DiceRollResult? _rollDiceInternal(String expression) {
    final normalized = expression
        .toLowerCase()
        .replaceAll(' ', '')
        .replaceAll('-', '+-');
    if (normalized.isEmpty) {
      return null;
    }
    final tokenPattern = RegExp(r'[+-]?[^+-]+');
    final tokens = tokenPattern
        .allMatches(normalized)
        .map((m) => m.group(0)!)
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty || tokens.join() != normalized) {
      return null;
    }

    var total = 0;
    final details = <String>[];
    final parts = <String>[];
    var diceTokens = 0;
    var needsTotal = false;
    for (final token in tokens) {
      var sign = 1;
      var body = token;
      if (body.startsWith('+')) {
        body = body.substring(1);
      } else if (body.startsWith('-')) {
        sign = -1;
        body = body.substring(1);
      }
      if (body.isEmpty) {
        return null;
      }
      final dIndex = body.indexOf('d');
      if (dIndex >= 0) {
        final countRaw = body.substring(0, dIndex);
        final sidesRaw = body.substring(dIndex + 1);
        final count = countRaw.isEmpty ? 1 : int.tryParse(countRaw);
        final sides = int.tryParse(sidesRaw);
        if (count == null || sides == null) {
          return null;
        }
        if (count <= 0 || count > 100 || sides <= 1 || sides > 1000) {
          return null;
        }
        var part = 0;
        final rolls = <int>[];
        for (var i = 0; i < count; i++) {
          final roll = _random.nextInt(sides) + 1;
          rolls.add(roll);
          part += roll;
        }
        total += part * sign;
        diceTokens += 1;
        if (tokens.length > 1 || count > 1) {
          needsTotal = true;
        }
        final prefix = sign < 0 ? '-' : (details.isEmpty ? '' : '+');
        details.add(
          '$prefix$count'
          'd$sides'
          '[${rolls.join(',')}]',
        );
        parts.add('$prefix${count}d$sides=${rolls.join('+')}');
      } else {
        final value = int.tryParse(body);
        if (value == null) {
          return null;
        }
        total += value * sign;
        final prefix = sign < 0 ? '-' : (details.isEmpty ? '' : '+');
        details.add('$prefix$value');
        parts.add('$prefix$value');
      }
    }
    final compact = diceTokens == 0
        ? '$total'
        : needsTotal
        ? '${parts.join()}=$total'
        : parts.join();
    return _DiceRollResult(
      normalized: normalized,
      total: total,
      detail: details.join(' '),
      compact: compact,
    );
  }

  int _beginAudioTransition() {
    _audioTransitionVersion += 1;
    _isSwitchingTrackWithFade = false;
    return _audioTransitionVersion;
  }

  bool _isAudioTransitionCurrent(int version) {
    return _audioTransitionVersion == version;
  }

  void _startLoopWatcher() {
    _loopWatchTimer?.cancel();
    _loopWatchTimer = null;
    if (!_store._project.audioState.loop ||
        !_store._project.audioState.isPlaying) {
      return;
    }
    _loopWatchTimer = async_lib.Timer.periodic(
      const Duration(milliseconds: 40),
      (_) => async_lib.unawaited(_loopWatchTick()),
    );
  }

  void _stopLoopWatcher() {
    _loopWatchTimer?.cancel();
    _loopWatchTimer = null;
  }

  Future<void> _applyBgmGainNow() async {
    if (!_store._project.audioState.isPlaying) {
      return;
    }
    // 交叉淡化与切歌淡入淡出由各自的曲线接管音量，避免互相覆盖。
    if (_crossfadeActive || _isSwitchingTrackWithFade) {
      return;
    }
    final volume = _effectiveBgmVolume();
    await _activeAudioPlayer.setVolume(volume);
  }

  Future<bool> _rampBgmGain({
    required double from,
    required double to,
    required Duration duration,
    required int stepMilliseconds,
    required int version,
    required int Function() currentVersion,
    required bool Function() isCancelled,
    required void Function(double) setGain,
  }) async {
    final steps = math.max(1, duration.inMilliseconds ~/ stepMilliseconds);
    for (var step = 1; step <= steps; step++) {
      if (version != currentVersion() || isCancelled()) {
        return false;
      }
      setGain(from + (to - from) * step / steps);
      await _applyBgmGainNow();
    }
    return true;
  }

  /// 掷骰或收到消息时短暂压低 BGM，突出桌面语音。
  void _duckBgm() {
    if (!_store._project.audioState.isPlaying) {
      return;
    }
    _duckVersion++;
    unawaited(_runDuck(_duckVersion));
  }

  async_lib.Future<void> _runDuck(int version) async {
    bool cancelled() =>
        version != _duckVersion || !_store._project.audioState.isPlaying;
    final fadedDown = await _rampBgmGain(
      from: _duckGain,
      to: _duckTargetGain,
      duration: const Duration(milliseconds: 150),
      stepMilliseconds: 30,
      version: version,
      currentVersion: () => _duckVersion,
      isCancelled: cancelled,
      setGain: (value) => _duckGain = value,
    );
    if (!fadedDown) {
      return;
    }
    await async_lib.Future<void>.delayed(const Duration(seconds: 2));
    if (cancelled()) {
      return;
    }
    await _rampBgmGain(
      from: _duckGain,
      to: 1.0,
      duration: const Duration(milliseconds: 600),
      stepMilliseconds: 40,
      version: version,
      currentVersion: () => _duckVersion,
      isCancelled: cancelled,
      setGain: (value) => _duckGain = value,
    );
    if (version == _duckVersion) {
      _duckGain = 1.0;
    }
  }

  void _startRestWatch() {
    _restWatchTimer?.cancel();
    _restWatchTimer = async_lib.Timer.periodic(_restCheckInterval, (_) {
      final state = _store._project.audioState;
      if (!state.isPlaying || !state.restEnabled) {
        return;
      }
      _playedSinceRest += _restCheckInterval;
      if (_playedSinceRest >= _restInterval) {
        _playedSinceRest = Duration.zero;
        _beginRest();
      }
    });
  }

  void _stopRestWatch() {
    _restWatchTimer?.cancel();
    _restWatchTimer = null;
  }

  void _beginRest() {
    final state = _store._project.audioState;
    if (!state.isPlaying || !state.restEnabled || _restGain < 0.01) {
      return;
    }
    _restVersion++;
    unawaited(_runRest(_restVersion));
  }

  async_lib.Future<void> _runRest(int version) async {
    bool cancelled() =>
        version != _restVersion || !_store._project.audioState.isPlaying;
    final fadedOut = await _rampBgmGain(
      from: _restGain,
      to: 0.0,
      duration: _restFadeOutDuration,
      stepMilliseconds: 200,
      version: version,
      currentVersion: () => _restVersion,
      isCancelled: cancelled,
      setGain: (value) => _restGain = value,
    );
    if (!fadedOut) {
      return;
    }
    await async_lib.Future<void>.delayed(_restSilenceDuration);
    if (cancelled()) {
      return;
    }
    await _rampBgmGain(
      from: _restGain,
      to: 1.0,
      duration: _restFadeInDuration,
      stepMilliseconds: 200,
      version: version,
      currentVersion: () => _restVersion,
      isCancelled: cancelled,
      setGain: (value) => _restGain = value,
    );
    if (version == _restVersion) {
      _restGain = 1.0;
    }
  }

  void _cancelRest() {
    _restVersion++;
    if ((_restGain - 1.0).abs() < 0.001) {
      return;
    }
    _restGain = 1.0;
    unawaited(_applyBgmGainNow());
  }

  /// 暂停/停止时立即恢复原始增益，避免下次播放从压低音量开始。
  void _resetBgmGains() {
    _duckVersion++;
    _restVersion++;
    _duckGain = 1.0;
    _restGain = 1.0;
  }

  void toggleRest() {
    async_lib.unawaited(_toggleRest());
  }

  async_lib.Future<void> _toggleRest() async {
    final next = !_store._project.audioState.restEnabled;
    _store._project = _store._project.copyWith(
      audioState: _store._project.audioState.copyWith(restEnabled: next),
    );
    if (!next) {
      _cancelRest();
    }
    _store._onProjectChanged();
  }

  async_lib.Future<void> _loopWatchTick() async {
    if (_loopTickRunning) {
      return;
    }
    if (!_store._project.audioState.isPlaying) {
      _stopLoopWatcher();
      return;
    }
    final version = _audioTransitionVersion;
    _loopTickRunning = true;
    try {
      if (_crossfadeActive) {
        await _advanceLoopCrossfade(version);
        return;
      }
      if (!_store._project.audioState.loop) {
        return;
      }

      Duration? position;
      try {
        position = await _activeAudioPlayer.getCurrentPosition();
      } catch (_) {
        return;
      }
      var duration = _knownTrackDuration;
      if (duration == null || duration <= Duration.zero) {
        try {
          duration = await _activeAudioPlayer.getDuration();
        } catch (_) {
          duration = null;
        }
        if (duration != null && duration > Duration.zero) {
          _knownTrackDuration = duration;
        }
      }
      if (!_isAudioTransitionCurrent(version)) {
        return;
      }
      if (position == null || duration == null || duration <= Duration.zero) {
        return;
      }

      final effectiveEndMs = math.min(
        _loopEndMs > 0 ? _loopEndMs : duration.inMilliseconds,
        duration.inMilliseconds,
      );
      // 等待起播/循环起点的 seek 完成，避免在错误位置触发接缝。
      if (position.inMilliseconds < _loopStartMs) {
        return;
      }
      final remainingSeconds =
          (effectiveEndMs - position.inMilliseconds) / 1000.0;
      final loopLengthMs = math.max(1, effectiveEndMs - _loopStartMs);
      final fadeSeconds = _currentLoopFadeSeconds(
        Duration(milliseconds: loopLengthMs),
      );
      if (remainingSeconds > fadeSeconds + 0.1) {
        return;
      }

      final trackId = _loadedTrackId;
      if (trackId == null) {
        return;
      }
      if (_standbyLoadedTrackId != trackId) {
        // 备用播放器尚未就绪时补一次预加载，本轮不淡化，交给完成回调兜底续播。
        final track = _store._findTrackById(trackId);
        final absPath = track == null
            ? null
            : _store._resolveAssetAbsolutePath(track.asset);
        if (absPath != null) {
          unawaited(_prepareStandbyTrack(trackId, absPath));
        }
        return;
      }
      await _beginLoopCrossfade(math.max(0.2, remainingSeconds), version);
    } finally {
      _loopTickRunning = false;
    }
  }

  double _currentLoopFadeSeconds(Duration loopDuration) {
    final trackId = _loadedTrackId ?? _store._project.audioState.currentTrackId;
    final track = trackId == null ? null : _store._findTrackById(trackId);
    final bpm = track?.bpm;
    // 4 拍对应的秒数；识别不到 BPM 时回退到 2.4 秒。
    var fadeSeconds = (bpm != null && bpm > 0) ? 240.0 / bpm : 2.4;
    fadeSeconds = fadeSeconds.clamp(0.8, 6.0).toDouble();
    final maxFadeSeconds = loopDuration.inMilliseconds / 1000.0 * 0.4;
    if (maxFadeSeconds > 0.2 && fadeSeconds > maxFadeSeconds) {
      fadeSeconds = maxFadeSeconds;
    }
    return fadeSeconds;
  }

  async_lib.Future<void> _prepareStandbyTrack(
    String trackId,
    String absPath,
  ) async {
    if (_standbyPreparing || _crossfadeActive) {
      return;
    }
    if (_standbyLoadedTrackId == trackId) {
      return;
    }
    _standbyPreparing = true;
    try {
      final standby = _inactiveAudioPlayer;
      await standby.setReleaseMode(ReleaseMode.stop);
      await standby.setVolume(0);
      await standby.setSource(DeviceFileSource(absPath));
      if (_loadedTrackId == trackId) {
        _standbyLoadedTrackId = trackId;
      }
    } catch (e, st) {
      debugPrint('备用播放器预加载失败: $e\n$st');
      _standbyLoadedTrackId = null;
    } finally {
      _standbyPreparing = false;
    }
  }

  async_lib.Future<void> _beginLoopCrossfade(
    double remainingSeconds,
    int version,
  ) async {
    _crossfadeActive = true;
    _crossfadeStartedAt = null;
    try {
      final standby = _inactiveAudioPlayer;
      await standby.setVolume(0);
      await standby.seek(Duration(milliseconds: _loopStartMs));
      await standby.resume();
    } catch (e, st) {
      debugPrint('循环交叉淡化启动失败: $e\n$st');
      _crossfadeActive = false;
      return;
    }
    if (!_isAudioTransitionCurrent(version) ||
        !_store._project.audioState.isPlaying) {
      _crossfadeActive = false;
      try {
        await _inactiveAudioPlayer.pause();
        await _inactiveAudioPlayer.setVolume(0);
      } catch (_) {}
      return;
    }
    _crossfadeStartedAt = DateTime.now();
    _crossfadeDurationSeconds = remainingSeconds.clamp(0.2, 10.0).toDouble();
  }

  async_lib.Future<void> _advanceLoopCrossfade(int version) async {
    final startedAt = _crossfadeStartedAt;
    if (startedAt == null) {
      return;
    }
    final elapsedSeconds =
        DateTime.now().difference(startedAt).inMilliseconds / 1000.0;
    final totalSeconds =
        _crossfadeDurationSeconds <= 0 ? 1.0 : _crossfadeDurationSeconds;
    final progress = (elapsedSeconds / totalSeconds).clamp(0.0, 1.0);
    final masterVolume = _effectiveBgmVolume();
    // 等功率曲线：两条曲线平方和为 1，接缝处不会出现音量凹陷。
    final fadeOutVolume = masterVolume * math.cos(progress * math.pi / 2);
    final fadeInVolume = masterVolume * math.sin(progress * math.pi / 2);
    try {
      await _activeAudioPlayer.setVolume(fadeOutVolume);
      await _inactiveAudioPlayer.setVolume(fadeInVolume);
    } catch (_) {
      return;
    }
    if (!_isAudioTransitionCurrent(version) || progress < 1.0) {
      if (!_isAudioTransitionCurrent(version)) {
        _crossfadeActive = false;
        _crossfadeStartedAt = null;
      }
      return;
    }

    try {
      await _activeAudioPlayer.stop();
    } catch (_) {}
    if (!_isAudioTransitionCurrent(version)) {
      _crossfadeActive = false;
      _crossfadeStartedAt = null;
      return;
    }
    // 备用播放器已在循环开头播满音量，直接交换主备。
    _activeAudioPlayer = _inactiveAudioPlayer;
    _standbyLoadedTrackId = _loadedTrackId;
    _knownTrackDuration = null;
    _crossfadeActive = false;
    _crossfadeStartedAt = null;
    await _activeAudioPlayer.setVolume(masterVolume);
  }

  async_lib.Future<void> _restartActivePlayerForLoop() async {
    if (!_store._project.audioState.loop) {
      return;
    }
    try {
      await _activeAudioPlayer.seek(Duration(milliseconds: _loopStartMs));
      await _activeAudioPlayer.setVolume(_effectiveBgmVolume());
      await _activeAudioPlayer.resume();
      _activeTrackCompleted = false;
      _startLoopWatcher();
    } catch (e, st) {
      debugPrint('循环续播失败: $e\n$st');
    }
  }

  /// 自动识别 BPM，只处理指定曲目。
  void ensureTrackBpms({required Iterable<String> trackIds}) {
    _pendingBpmTrackIds.addAll(trackIds.where((id) => id.isNotEmpty));
    if (_bpmAnalysisRunning) {
      return;
    }
    unawaited(_runBpmScan());
  }

  async_lib.Future<void> _runBpmScan() async {
    _bpmAnalysisRunning = true;
    try {
      while (_pendingBpmTrackIds.isNotEmpty) {
        final pendingIds = Set<String>.of(_pendingBpmTrackIds);
        _pendingBpmTrackIds.clear();
        final tracks = List<AudioTrackModel>.of(_store._project.tracks);
        for (final track in tracks) {
          if (!pendingIds.contains(track.id)) {
            continue;
          }
          // 旧项目缺少响度时补分析一次；已完整分析的曲目跳过。
          if (track.loopEndMs != null && track.loudnessDb != null) {
            continue;
          }
          final absPath = _store._resolveAssetAbsolutePath(track.asset);
          if (absPath == null ||
              absPath.isEmpty ||
              !File(absPath).existsSync()) {
            EventLog.instance.event('bpm.skip', {
              'trackId': track.id,
              'reason': 'missing_file',
              'asset': track.asset,
            });
            continue;
          }
          try {
            final analysis = await BpmDetector.detectFromFile(absPath);
            if (analysis == null) {
              EventLog.instance.event('bpm.skip', {
                'trackId': track.id,
                'reason': 'no_result',
              });
              continue;
            }
            _applyTrackAnalysis(track.id, analysis);
            EventLog.instance.event('bpm.done', {
              'trackId': track.id,
              'bpm': analysis.bpm,
              'loopStartMs': analysis.loopStartMs,
              'loopEndMs': analysis.loopEndMs,
              'loudnessDb': analysis.loudnessDb,
            });
          } catch (e) {
            EventLog.instance.error(
              'BPM 分析失败: $e',
              source: 'bpm',
              extra: {'trackId': track.id},
            );
          }
        }
      }
    } finally {
      _bpmAnalysisRunning = false;
    }
  }

  void _applyTrackAnalysis(String trackId, TrackAudioAnalysis analysis) {
    final tracks = _store._project.tracks;
    final index = tracks.indexWhere((item) => item.id == trackId);
    if (index < 0) {
      return;
    }
    final current = tracks[index];
    final nextBpm = analysis.bpm > 0 ? analysis.bpm : current.bpm;
    if (current.bpm == nextBpm &&
        current.loopStartMs == analysis.loopStartMs &&
        current.loopEndMs == analysis.loopEndMs &&
        current.loudnessDb == analysis.loudnessDb) {
      return;
    }
    final nextTracks = [...tracks];
    nextTracks[index] = current.copyWith(
      bpm: nextBpm,
      loopStartMs: analysis.loopStartMs,
      loopEndMs: analysis.loopEndMs,
      loudnessDb: analysis.loudnessDb,
    );
    _store._project = _store._project.copyWith(tracks: nextTracks);
    // 正在播放的曲目立即套用新的循环区间与响度补偿。
    if (_loadedTrackId == trackId) {
      _loopStartMs = analysis.loopStartMs;
      _loopEndMs = analysis.loopEndMs;
      unawaited(_applyBgmGainNow());
    }
    _store._onProjectChanged(
      notifyController: false,
      notifyStage: false,
      notifyLayerTree: false,
      notifyAudio: true,
      notifyDice: false,
      notifyTransform: false,
      invalidateRenderList: false,
    );
  }

  async_lib.Future<bool> _fadePlayerVolume({
    required AudioPlayer player,
    required double from,
    required double to,
    required int transitionVersion,
  }) async {
    final start = from.clamp(0.0, 1.0).toDouble();
    final end = to.clamp(0.0, 1.0).toDouble();
    final fadeStepCount = ProjectStore._audioFadeSteps;
    final stepDelayMilliseconds = fadeStepCount <= 1
        ? 0
        : (ProjectStore._audioFadeTotalDuration.inMilliseconds /
                (fadeStepCount - 1))
            .round();
    final stepDelay = stepDelayMilliseconds <= 0
        ? Duration.zero
        : Duration(milliseconds: stepDelayMilliseconds);
    if (!_isAudioTransitionCurrent(transitionVersion)) {
      return false;
    }
    if ((start - end).abs() < 0.0001) {
      await player.setVolume(end);
      return _isAudioTransitionCurrent(transitionVersion);
    }
    for (var step = 1; step <= fadeStepCount; step++) {
      if (!_isAudioTransitionCurrent(transitionVersion)) {
        return false;
      }
      final progress = step / fadeStepCount;
      final volume = start + (end - start) * progress;
      await player.setVolume(volume);
      if (step < fadeStepCount && stepDelay > Duration.zero) {
        await async_lib.Future<void>.delayed(stepDelay);
      }
    }
    return _isAudioTransitionCurrent(transitionVersion);
  }

  async_lib.Future<bool> _startCurrentTrackPlayback({
    double? initialVolume,
    int? transitionVersion,
  }) async {
    var trackId = _store._project.audioState.currentTrackId;
    if (trackId == null && _store._project.tracks.isNotEmpty) {
      trackId = _store._project.tracks.first.id;
      _store._project = _store._project.copyWith(
        audioState: _store._project.audioState.copyWith(
          currentTrackId: trackId,
        ),
      );
    }
    if (trackId == null) {
      _setAudioError('未选择音频曲目。');
      return false;
    }
    final track = _store._findTrackById(trackId);
    final absPath =
        track == null ? null : _store._resolveAssetAbsolutePath(track.asset);
    if (absPath == null || absPath.isEmpty || !File(absPath).existsSync()) {
      _setAudioError(track == null ? '音频路径无效。' : '未找到音频文件：${track.asset}');
      return false;
    }
    if (transitionVersion != null &&
        !_isAudioTransitionCurrent(transitionVersion)) {
      return false;
    }

    // 套用自动裁剪后的循环区间；异常数据回退为整段循环。
    final loopStartMs = track?.loopStartMs ?? 0;
    final loopEndMs = track?.loopEndMs ?? 0;
    _loopStartMs = loopStartMs < 0 ? 0 : loopStartMs;
    _loopEndMs = loopEndMs > _loopStartMs ? loopEndMs : 0;

    final startVolume = _effectiveBgmVolume(
      initialVolume ?? _store._project.audioState.volume,
    );
    await _activeAudioPlayer.setReleaseMode(ReleaseMode.stop);
    await _activeAudioPlayer.setVolume(startVolume);
    if (transitionVersion != null &&
        !_isAudioTransitionCurrent(transitionVersion)) {
      return false;
    }

    final sameTrackLoaded = _loadedTrackId == trackId;
    if (sameTrackLoaded) {
      if (_activeTrackCompleted) {
        await _activeAudioPlayer.seek(Duration(milliseconds: _loopStartMs));
        _activeTrackCompleted = false;
      }
      await _activeAudioPlayer.resume();
    } else {
      await _activeAudioPlayer.play(DeviceFileSource(absPath));
      if (_loopStartMs > 0) {
        await _activeAudioPlayer.seek(Duration(milliseconds: _loopStartMs));
      }
      _loadedTrackId = trackId;
      _knownTrackDuration = null;
      _standbyLoadedTrackId = null;
      _activeTrackCompleted = false;
    }
    await _activeAudioPlayer.setVolume(startVolume);
    if (transitionVersion != null &&
        !_isAudioTransitionCurrent(transitionVersion)) {
      return false;
    }

    // 预加载备用播放器，用于循环接缝的等功率交叉淡化。
    unawaited(_prepareStandbyTrack(trackId, absPath));
    // 尚未分析过的曲目（含旧项目）后台识别 BPM、首尾静音与平均响度。
    if (track != null &&
        (track.loopEndMs == null || track.loudnessDb == null)) {
      ensureTrackBpms(trackIds: [trackId]);
    }

    _setAudioError(null);
    _store._project = _store._project.copyWith(
      audioState: _store._project.audioState.copyWith(isPlaying: true),
    );
    _startLoopWatcher();
    _startRestWatch();
    _store._onProjectChanged();
    return true;
  }

  async_lib.Future<void> _switchTrackWithFade(int transitionVersion) async {
    _isSwitchingTrackWithFade = true;
    _stopLoopWatcher();
    final wasCrossfading = _crossfadeActive;
    _crossfadeActive = false;
    _crossfadeStartedAt = null;
    if (wasCrossfading) {
      // 交叉淡化途中切歌：先停掉正在淡入的播放器，避免双声部重叠。
      await _inactiveAudioPlayer.stop();
      await _inactiveAudioPlayer.setVolume(0);
    }
    try {
      final fadeOutStartVolume = _effectiveBgmVolume();
      final fadedOut = await _fadePlayerVolume(
        player: _activeAudioPlayer,
        from: fadeOutStartVolume,
        to: 0,
        transitionVersion: transitionVersion,
      );
      if (!fadedOut || !_isAudioTransitionCurrent(transitionVersion)) {
        return;
      }

      await _audioPlayer.stop();
      await _standbyAudioPlayer.stop();
      if (!_isAudioTransitionCurrent(transitionVersion)) {
        return;
      }
      _loadedTrackId = null;
      _standbyLoadedTrackId = null;
      _knownTrackDuration = null;

      final started = await _startCurrentTrackPlayback(
        initialVolume: 0,
        transitionVersion: transitionVersion,
      );
      if (!started || !_isAudioTransitionCurrent(transitionVersion)) {
        if (_isAudioTransitionCurrent(transitionVersion)) {
          _store._project = _store._project.copyWith(
            audioState: _store._project.audioState.copyWith(isPlaying: false),
          );
          _store._onProjectChanged();
        }
        return;
      }

      final fadeInTargetVolume = _effectiveBgmVolume();
      final fadedIn = await _fadePlayerVolume(
        player: _activeAudioPlayer,
        from: 0,
        to: fadeInTargetVolume,
        transitionVersion: transitionVersion,
      );
      if (!fadedIn || !_isAudioTransitionCurrent(transitionVersion)) {
        return;
      }
      await _activeAudioPlayer.setVolume(fadeInTargetVolume);
      _store._onProjectChanged();
    } finally {
      if (_isAudioTransitionCurrent(transitionVersion)) {
        _isSwitchingTrackWithFade = false;
      }
    }
  }

  async_lib.Future<void> _setTrack(String? trackId) async {
    final wasPlaying = _store._project.audioState.isPlaying;
    final transitionVersion = _beginAudioTransition();
    try {
      _setAudioError(null);
      _store._project = _store._project.copyWith(
        audioState: _store._project.audioState.copyWith(
          currentTrackId: trackId,
          isPlaying: trackId != null && wasPlaying,
        ),
      );
      _store._onProjectChanged(
        notifyController: false,
        notifyStage: false,
        notifyLayerTree: false,
        notifyAudio: true,
        notifyDice: false,
        notifyTransform: false,
        invalidateRenderList: false,
      );
      if (trackId == null) {
        await stopAudioSession();
        return;
      }
      if (wasPlaying) {
        await _switchTrackWithFade(transitionVersion);
        return;
      }
      if (_loadedTrackId != trackId) {
        await stopAudioSession();
      }
    } catch (e, st) {
      debugPrint('setTrack failed: $e\n$st');
      _setAudioError('音频控制异常: $e');
    }
  }

  async_lib.Future<void> _toggleLoop() async {
    try {
      final next = !_store._project.audioState.loop;
      _store._project = _store._project.copyWith(
        audioState: _store._project.audioState.copyWith(loop: next),
      );
      // 原生层不启用 loop，循环完全由交叉淡化调度实现。
      await _audioPlayer.setReleaseMode(ReleaseMode.stop);
      await _standbyAudioPlayer.setReleaseMode(ReleaseMode.stop);
      if (!next) {
        _stopLoopWatcher();
        if (_crossfadeActive) {
          _crossfadeActive = false;
          _crossfadeStartedAt = null;
          await _inactiveAudioPlayer.stop();
          await _activeAudioPlayer.setVolume(_effectiveBgmVolume());
        }
      } else if (_store._project.audioState.isPlaying) {
        final trackId = _loadedTrackId;
        final track = trackId == null ? null : _store._findTrackById(trackId);
        final absPath = track == null
            ? null
            : _store._resolveAssetAbsolutePath(track.asset);
        if (trackId != null && absPath != null) {
          unawaited(_prepareStandbyTrack(trackId, absPath));
        }
        _startLoopWatcher();
      }
      _store._onProjectChanged();
    } catch (e, st) {
      debugPrint('toggleLoop failed: $e\n$st');
      _setAudioError('音频控制异常: $e');
    }
  }

  async_lib.Future<void> _setVolume(double value) async {
    final nextVolume = value.clamp(0.0, 1.0).toDouble();
    try {
      _store._project = _store._project.copyWith(
        audioState: _store._project.audioState.copyWith(volume: nextVolume),
      );
      // 交叉淡化进行中由调度器按曲线同步两个播放器，这里只记录主音量。
      if (!_crossfadeActive) {
        await _activeAudioPlayer.setVolume(_effectiveBgmVolume(nextVolume));
      }
      _store._onProjectChanged();
    } catch (e, st) {
      debugPrint('setVolume failed: $e\n$st');
      _setAudioError('音频控制异常: $e');
    }
  }

  async_lib.Future<void> _playPause() async {
    final transitionVersion = _beginAudioTransition();
    try {
      if (_store._project.audioState.isPlaying) {
        _stopLoopWatcher();
        _stopRestWatch();
        _resetBgmGains();
        if (_crossfadeActive) {
          _crossfadeActive = false;
          _crossfadeStartedAt = null;
          await _inactiveAudioPlayer.pause();
          await _inactiveAudioPlayer.setVolume(0);
          await _activeAudioPlayer.setVolume(_effectiveBgmVolume());
        }
        await _activeAudioPlayer.pause();
        _store._project = _store._project.copyWith(
          audioState: _store._project.audioState.copyWith(isPlaying: false),
        );
        _store._onProjectChanged();
        return;
      }
      await _startCurrentTrackPlayback(transitionVersion: transitionVersion);
    } catch (e, st) {
      debugPrint('playPause failed: $e\n$st');
      _setAudioError('音频控制异常: $e');
    }
  }

  async_lib.Future<void> _stopPlayback() async {
    _beginAudioTransition();
    _stopLoopWatcher();
    _stopRestWatch();
    _resetBgmGains();
    _playedSinceRest = Duration.zero;
    _crossfadeActive = false;
    _crossfadeStartedAt = null;
    try {
      await _audioPlayer.stop();
      await _standbyAudioPlayer.stop();
      _loadedTrackId = null;
      _standbyLoadedTrackId = null;
      _knownTrackDuration = null;
      _loopStartMs = 0;
      _loopEndMs = 0;
      _store._project = _store._project.copyWith(
        audioState: _store._project.audioState.copyWith(isPlaying: false),
      );
      _store._onProjectChanged();
    } catch (e, st) {
      debugPrint('stopPlayback failed: $e\n$st');
      _setAudioError('音频控制异常: $e');
    }
  }

  void _setAudioError(String? value, {bool notify = true}) {
    if (_audioError == value) {
      return;
    }
    _audioError = value;
    if (notify) {
      _store._notifyStoreListeners(
        notifyController: false,
        notifyStage: false,
        notifyLayerTree: false,
        notifyAudio: true,
        notifyDice: false,
        notifyTransform: false,
      );
    }
  }
}
