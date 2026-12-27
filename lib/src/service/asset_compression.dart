import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// 压缩后的图片字节及对应的 Content-Type / 扩展名。
class ScaledAssetBytes {
  const ScaledAssetBytes(this.bytes, this.contentType, this.extension);

  final Uint8List bytes;
  final String contentType;
  final String extension;
}

/// 按目标尺寸缩放并重新编码图片；不放大，编码后更大时保留原图。
/// 不透明图片统一转 JPEG，照片类背景体积通常只有原 PNG 的十分之一。
ScaledAssetBytes scaleImageBytes(
  Uint8List original,
  int targetWidth,
  int targetHeight,
  bool isPng,
) {
  final fallbackType = isPng ? 'image/png' : 'image/jpeg';
  final fallbackExt = isPng ? '.png' : '.jpg';
  ScaledAssetBytes unchanged() =>
      ScaledAssetBytes(original, fallbackType, fallbackExt);
  try {
    final decoded = img.decodeImage(original);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return unchanged();
    }
    final ratio = math.min(
      targetWidth / decoded.width,
      targetHeight / decoded.height,
    );
    // 尺寸已经合适时不缩放，但仍尝试重编码：不透明大 PNG 转 JPEG 通常小一个数量级
    final resized = (!ratio.isFinite || ratio >= 0.95)
        ? decoded
        : img.copyResize(
            decoded,
            width: math.max(1, (decoded.width * ratio).round()),
            height: math.max(1, (decoded.height * ratio).round()),
            interpolation: img.Interpolation.linear,
          );
    final keepAlpha = _hasAlpha(resized);
    // WebP 对照片与带透明贴图都明显更小，作为首选；再与 PNG/JPEG 取更小者
    final webp = img.encodeWebP(resized, lossless: false, quality: 82);
    var best = Uint8List.fromList(webp);
    var contentType = 'image/webp';
    var extension = '.webp';
    final fallback = keepAlpha
        ? img.encodePng(resized, level: 6)
        : img.encodeJpg(resized, quality: 90);
    if (fallback.length < best.length) {
      best = Uint8List.fromList(fallback);
      contentType = keepAlpha ? 'image/png' : 'image/jpeg';
      extension = keepAlpha ? '.png' : '.jpg';
    }
    if (best.length >= original.length) {
      return unchanged();
    }
    return ScaledAssetBytes(best, contentType, extension);
  } catch (_) {
    // 损坏或带异常头的图片直接保留原字节，不能因压缩失败丢失资源
    return unchanged();
  }
}

// 隔行采样即可判断是否含透明通道，避免全量遍历
bool _hasAlpha(img.Image image) {
  if (image.numChannels < 4) {
    return false;
  }
  for (var y = 0; y < image.height; y += 2) {
    for (var x = 0; x < image.width; x += 2) {
      if (image.getPixel(x, y).a < 255) {
        return true;
      }
    }
  }
  return false;
}

/// 项目包内嵌图片：不缩小尺寸，仅重编码；更小才采用压缩结果。
({Uint8List bytes, String extension}) compressImageForStorage(
  Uint8List original,
  String originalExt,
) {
  final normalizedExt = originalExt.toLowerCase().startsWith('.')
      ? originalExt.toLowerCase()
      : '.${originalExt.toLowerCase()}';
  final isPng = normalizedExt == '.png';
  final result = scaleImageBytes(original, 1 << 20, 1 << 20, isPng);
  if (identical(result.bytes, original) ||
      result.bytes.length >= original.length) {
    return (bytes: original, extension: normalizedExt);
  }
  return (bytes: result.bytes, extension: result.extension);
}

/// 用 ffmpeg 转成 128k MP3；ffmpeg 不可用或转换失败时返回 null。
Future<Uint8List?> compressAudioToMp3(String sourcePath) async {
  Directory? tempDir;
  try {
    tempDir = await Directory.systemTemp.createTemp('gmhub_bgm_');
    final outputPath = p.join(tempDir.path, 'track.mp3');
    final result = await Process.run('ffmpeg', [
      '-y',
      '-hide_banner',
      '-loglevel',
      'error',
      '-i',
      sourcePath,
      '-vn',
      '-map_metadata',
      '-1',
      '-ac',
      '2',
      '-ar',
      '44100',
      '-c:a',
      'libmp3lame',
      '-b:a',
      '128k',
      outputPath,
    ]).timeout(const Duration(seconds: 120));
    if (result.exitCode != 0) return null;
    final output = File(outputPath);
    if (!output.existsSync()) return null;
    final bytes = await output.readAsBytes();
    return bytes.isEmpty ? null : bytes;
  } catch (_) {
    return null;
  } finally {
    if (tempDir != null) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// 项目包内嵌音频：转码后更小才采用，否则保留原字节。
Future<({Uint8List bytes, String extension})> compressAudioFileForStorage(
  String sourcePath,
  Uint8List original,
) async {
  final compressed = await compressAudioToMp3(sourcePath);
  if (compressed != null && compressed.length < original.length) {
    return (bytes: compressed, extension: '.mp3');
  }
  final ext = p.extension(sourcePath).toLowerCase();
  return (bytes: original, extension: ext.isEmpty ? '.mp3' : ext);
}

/// 在后台 isolate 中压缩图片，避免编码大图阻塞界面。
Future<({Uint8List bytes, String extension})> compressImageForStorageAsync(
  Uint8List original,
  String originalExt,
) {
  return Isolate.run(() => compressImageForStorage(original, originalExt));
}
