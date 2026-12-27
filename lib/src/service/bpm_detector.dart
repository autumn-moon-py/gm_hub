import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_decoder/audio_decoder.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'diag/event_log.dart';

/// 曲目音频分析结果：BPM 与可听循环区间。
///
/// [loopStartMs]/[loopEndMs] 会裁掉首尾静音，避免循环时出现明显空拍。
class TrackAudioAnalysis {
  final double bpm;
  final int loopStartMs;
  final int loopEndMs;

  /// 可听区间平均响度（RMS dBFS），用于单曲响度补偿。
  final double loudnessDb;

  const TrackAudioAnalysis({
    required this.bpm,
    required this.loopStartMs,
    required this.loopEndMs,
    this.loudnessDb = -60,
  });
}

/// 自动识别 BGM 的 BPM 和可听区间，用于计算循环接缝交叉淡化。
///
/// 解码走 Windows Media Foundation（audio_decoder），分析在独立 isolate 中完成。
/// 分析失败时返回 null，由调用方回退到默认淡化时长与整段循环。
class BpmDetector {
  static const int sampleRate = 22050;

  /// 头部静音阈值：-50 dBFS。
  static const double _leadingSilenceThreshold = 0.00316;

  /// 尾部循环点阈值：-30 dBFS。
  /// 尾部常带长衰减，若等它完全静音再循环，交叉淡化会落在近乎无声的区段，
  /// 听起来就是"先断掉再突然进入"。把循环点锚在最后一段有能量的音乐上，
  /// 才能让淡化真正覆盖可听内容。
  static const double _trailingSilenceThreshold = 0.0316;

  static const double _silencePaddingSeconds = 0.15;
  static const double _minTrimSeconds = 0.3;

  static final Map<String, TrackAudioAnalysis?> _cache =
      <String, TrackAudioAnalysis?>{};

  static Future<TrackAudioAnalysis?> detectFromFile(String absolutePath) async {
    if (_cache.containsKey(absolutePath)) {
      return _cache[absolutePath];
    }
    if (absolutePath.isEmpty || !File(absolutePath).existsSync()) {
      _cache[absolutePath] = null;
      return null;
    }
    try {
      final bytes = await File(absolutePath).readAsBytes();
      final extension = p.extension(absolutePath).replaceFirst('.', '');
      final pcm = await AudioDecoder.convertToWavBytes(
        bytes,
        formatHint: extension.isEmpty ? 'mp3' : extension.toLowerCase(),
        sampleRate: sampleRate,
        channels: 1,
        bitDepth: 16,
        includeHeader: false,
      );
      // 少于 3 秒的素材没有足够拍数，不做识别。
      if (pcm.lengthInBytes < sampleRate * 2 * 3) {
        _cache[absolutePath] = null;
        return null;
      }
      final values = await compute(_analyzeAudioInIsolate, pcm);
      final analysis = TrackAudioAnalysis(
        bpm: values[0],
        loopStartMs: values[1].round(),
        loopEndMs: values[2].round(),
        loudnessDb: values.length > 3 ? values[3] : -60,
      );
      _cache[absolutePath] = analysis;
      return analysis;
    } catch (e, st) {
      debugPrint('音频分析失败: $absolutePath\n$e\n$st');
      EventLog.instance.error(
        '音频解码分析失败: $e',
        source: 'bpm',
        extra: {'path': absolutePath},
      );
      _cache[absolutePath] = null;
      return null;
    }
  }
}

/// 返回 [bpm, loopStartMs, loopEndMs, loudnessDb]。
List<double> _analyzeAudioInIsolate(Uint8List pcmBytes) {
  if (pcmBytes.lengthInBytes < 4) {
    return <double>[0, 0, 0, -60];
  }
  // 部分来源的 Uint8List 视图偏移不是 2 的倍数，asInt16List 会报对齐异常，先复制对齐
  final aligned = pcmBytes.offsetInBytes.isEven
      ? pcmBytes
      : Uint8List.fromList(pcmBytes);
  final samples = aligned.buffer.asInt16List(
    aligned.offsetInBytes,
    aligned.lengthInBytes >> 1,
  );
  final durationMs = samples.length / BpmDetector.sampleRate * 1000.0;
  final bounds = _detectAudibleBounds(samples, durationMs);
  final bpm = _estimateBpm(samples);
  final loudnessDb = _estimateLoudnessDb(samples, bounds[0], bounds[1]);
  return <double>[bpm, bounds[0], bounds[1], loudnessDb];
}

/// 计算可听区间的平均响度（RMS dBFS）。
double _estimateLoudnessDb(Int16List samples, double startMs, double endMs) {
  final sr = BpmDetector.sampleRate;
  var start = (startMs / 1000.0 * sr).floor();
  var end = (endMs / 1000.0 * sr).ceil();
  if (start < 0) start = 0;
  if (end > samples.length) end = samples.length;
  if (end <= start) {
    start = 0;
    end = samples.length;
  }
  if (end <= start) return -60;
  var sum = 0.0;
  for (var i = start; i < end; i++) {
    final value = samples[i] / 32768.0;
    sum += value * value;
  }
  final rms = math.sqrt(sum / (end - start));
  if (rms <= 1e-6) return -60;
  final db = 20 * math.log(rms) / math.ln10;
  return db.clamp(-60.0, 0.0).toDouble();
}

/// 扫描首尾静音，返回可听区间（毫秒）。
List<double> _detectAudibleBounds(Int16List samples, double durationMs) {
  const windowSize = 2048;
  final windowCount = samples.length ~/ windowSize;
  if (windowCount == 0) {
    return <double>[0, durationMs];
  }
  final windowsPerSecond = BpmDetector.sampleRate / windowSize;
  var firstAudible = -1;
  var lastAudible = -1;
  for (var window = 0; window < windowCount; window++) {
    final start = window * windowSize;
    var sum = 0.0;
    for (var i = 0; i < windowSize; i++) {
      final value = samples[start + i] / 32768.0;
      sum += value * value;
    }
    final rms = math.sqrt(sum / windowSize);
    if (rms > BpmDetector._leadingSilenceThreshold && firstAudible < 0) {
      firstAudible = window;
    }
    if (rms > BpmDetector._trailingSilenceThreshold) {
      lastAudible = window;
    }
  }
  if (firstAudible < 0) {
    return <double>[0, durationMs];
  }

  final paddingMs = BpmDetector._silencePaddingSeconds * 1000;
  final minTrimMs = BpmDetector._minTrimSeconds * 1000;
  var startMs = firstAudible / windowsPerSecond * 1000 - paddingMs;
  var endMs = lastAudible >= 0
      ? (lastAudible + 1) / windowsPerSecond * 1000 + paddingMs
      : durationMs;
  if (startMs < minTrimMs) {
    startMs = 0;
  }
  if (endMs <= startMs || durationMs - endMs < minTrimMs) {
    endMs = durationMs;
  }
  startMs = startMs.clamp(0.0, durationMs);
  endMs = endMs.clamp(startMs, durationMs);
  return <double>[startMs, endMs];
}

/// 基于短时能量流 + 自相关估计节拍速度；失败返回 0。
double _estimateBpm(Int16List samples) {
  const frameSize = 1024;
  const hop = 256;
  final frameCount = (samples.length - frameSize) ~/ hop;
  if (frameCount < 160) {
    return 0;
  }
  // 只分析前 90 秒，节拍通常稳定且足够。
  final maxFrames = math.min(
    frameCount,
    (BpmDetector.sampleRate * 90) ~/ hop,
  );

  final energy = Float32List(maxFrames);
  for (var frame = 0; frame < maxFrames; frame++) {
    final start = frame * hop;
    var sum = 0.0;
    for (var i = 0; i < frameSize; i++) {
      final value = samples[start + i] / 32768.0;
      sum += value * value;
    }
    energy[frame] = math.log(1e-10 + sum / frameSize);
  }

  // 正向能量差作为起音强度，抑制延音段。
  final onset = Float32List(maxFrames);
  for (var i = 1; i < maxFrames; i++) {
    final diff = energy[i] - energy[i - 1];
    onset[i] = diff > 0 ? diff : 0;
  }
  _smoothInPlace(onset, 3);

  var sum = 0.0;
  for (final value in onset) {
    sum += value;
  }
  final mean = sum / onset.length;
  if (mean < 1e-4) {
    return 0;
  }
  for (var i = 0; i < onset.length; i++) {
    onset[i] -= mean;
  }

  final framesPerSecond = BpmDetector.sampleRate / hop;
  final minLag = (framesPerSecond * 60 / 200).floor();
  final maxLag = math.min(
    (framesPerSecond * 60 / 50).ceil(),
    onset.length ~/ 2,
  );
  if (maxLag <= minLag) {
    return 0;
  }

  var bestWeighted = 0.0;
  var bestCorrelation = 0.0;
  var bestBpm = 0.0;
  for (var lag = minLag; lag <= maxLag; lag++) {
    final correlation = _normalizedAutocorrelation(onset, lag);
    var reinforced = correlation;
    if (lag * 2 < onset.length ~/ 2) {
      reinforced =
          correlation * 0.75 +
          _normalizedAutocorrelation(onset, lag * 2) * 0.25;
    }
    final bpm = 60 * framesPerSecond / lag;
    // 对数正态先验，偏向常见 BGM 速度区间，抑制倍频/半频误判。
    final prior = math.exp(
      -0.5 * math.pow(math.log(bpm / 120) / 0.55, 2).toDouble(),
    );
    final weighted = reinforced * prior;
    if (weighted > bestWeighted) {
      bestWeighted = weighted;
      bestCorrelation = correlation;
      bestBpm = bpm;
    }
  }

  if (bestBpm <= 0 || bestCorrelation < 0.1) {
    return 0;
  }

  var normalizedBpm = bestBpm;
  while (normalizedBpm < 70) {
    normalizedBpm *= 2;
  }
  while (normalizedBpm > 160) {
    normalizedBpm /= 2;
  }
  return (normalizedBpm * 10).round() / 10;
}

double _normalizedAutocorrelation(Float32List values, int lag) {
  final count = values.length - lag;
  if (count <= 0) {
    return 0;
  }
  var cross = 0.0;
  var energyA = 0.0;
  var energyB = 0.0;
  for (var i = 0; i < count; i++) {
    final a = values[i];
    final b = values[i + lag];
    cross += a * b;
    energyA += a * a;
    energyB += b * b;
  }
  final denom = math.sqrt(energyA * energyB);
  return denom <= 0 ? 0 : cross / denom;
}

void _smoothInPlace(Float32List values, int radius) {
  if (radius <= 0 || values.length <= 1) {
    return;
  }
  final source = Float32List.fromList(values);
  for (var i = 0; i < source.length; i++) {
    var sum = 0.0;
    var count = 0;
    for (var offset = -radius; offset <= radius; offset++) {
      final index = i + offset;
      if (index < 0 || index >= source.length) {
        continue;
      }
      sum += source[index];
      count++;
    }
    values[i] = sum / count;
  }
}
