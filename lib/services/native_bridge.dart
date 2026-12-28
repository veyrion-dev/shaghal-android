import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/services.dart';

/// Android bridge replacing the iOS Share Extension / AVFoundation
/// bridge of the original Shaghal:
///  - shared links arrive as ACTION_SEND intents collected natively in
///    MainActivity and handed over this channel (queued on cold start,
///    pushed while running), plus shaghal:// deep links via app_links;
///  - muxing / audio extraction run through FFmpegKit (the same engine
///    the converter uses) instead of AVFoundation.
class NativeBridge {
  NativeBridge._();
  static final NativeBridge instance = NativeBridge._();

  static const _channel = MethodChannel('dev.ahmed.shaghal/native');
  final _appLinks = AppLinks();

  /// أحداث PiP من النيتف (الصفحة الكاملة بتسجل نفسها هنا عشان
  /// القناة ليها handler واحد بس).
  void Function(bool inPip)? onPipModeChanged;
  void Function(String action)? onPipAction;

  Future<bool> pipSupported() async {
    try {
      return await _channel.invokeMethod<bool>('pipSupported') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> enterPip({required int aspectW, required int aspectH}) async {
    try {
      return await _channel.invokeMethod<bool>('enterPip', {
            'aspectW': aspectW,
            'aspectH': aspectH,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setPipState({
    required bool playing,
    required bool isVideo,
    required int aspectW,
    required int aspectH,
  }) async {
    try {
      await _channel.invokeMethod('setPipState', {
        'playing': playing,
        'isVideo': isVideo,
        'aspectW': aspectW,
        'aspectH': aspectH,
      });
    } catch (_) {}
  }

  Future<double> getBrightness() async {
    try {
      return await _channel.invokeMethod<double>('getBrightness') ?? 0.5;
    } catch (_) {
      return 0.5;
    }
  }

  Future<void> setBrightness(double value) async {
    try {
      await _channel.invokeMethod('setBrightness', {'value': value});
    } catch (_) {}
  }

  StreamSubscription<Uri>? _linkSub;
  bool _initialized = false;

  Future<void> initShareListener(
    void Function(List<String> urls) onSharedUrls,
  ) async {
    if (_initialized) return;
    _initialized = true;

    void handleUri(Uri? uri) {
      if (uri == null) return;
      final q = uri.queryParameters['url'];
      if (q != null && q.trim().isNotEmpty) {
        onSharedUrls([q.trim()]);
        return;
      }
      if (uri.scheme == 'http' || uri.scheme == 'https') {
        onSharedUrls([uri.toString()]);
      }
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onSharedUrls') {
        final arg = call.arguments;
        if (arg is List) {
          final urls = arg
              .whereType<String>()
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          if (urls.isNotEmpty) onSharedUrls(urls);
        }
      } else if (call.method == 'onPipModeChanged') {
        onPipModeChanged?.call(call.arguments == true);
      } else if (call.method == 'onPipAction') {
        final arg = call.arguments;
        if (arg is String) onPipAction?.call(arg);
      } else if (call.method == 'onSharedUrl') {
        final arg = call.arguments;
        if (arg is String && arg.trim().isNotEmpty) {
          onSharedUrls([arg.trim()]);
        }
      }
    });
    try {
      final pending = await _channel.invokeListMethod<String>(
        'consumePendingSharedUrls',
      );
      final urls = (pending ?? const <String>[])
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (urls.isNotEmpty) onSharedUrls(urls);
    } catch (_) {}

    try {
      handleUri(await _appLinks.getInitialLink());
    } catch (_) {}

    _linkSub = _appLinks.uriLinkStream.listen(handleUri, onError: (_) {});
  }

  Future<void> _runFfmpeg(List<String> args, String what) async {
    final session = await FFmpegKit.executeWithArguments(args);
    final rc = await session.getReturnCode();
    if (!ReturnCode.isSuccess(rc)) {
      final logs = await session.getAllLogsAsString();
      final tail = logs == null || logs.length <= 240
          ? (logs ?? 'FFmpeg $what failed ($rc)')
          : logs.substring(logs.length - 240);
      throw Exception(tail.trim());
    }
  }

  /// Merges a video-only and an audio-only file (stream copy), the
  /// Android equivalent of the iOS AVFoundation mux.
  Future<void> muxVideoAndAudio({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) => _runFfmpeg([
    '-y',
    '-i',
    videoPath,
    '-i',
    audioPath,
    '-c',
    'copy',
    '-map',
    '0:v:0',
    '-map',
    '1:a:0',
    outputPath,
  ], 'mux');

  /// Extracts the audio track as AAC (.m4a), the Android equivalent of
  /// the iOS AVFoundation audio extraction.
  Future<void> extractAudio({
    required String inputPath,
    required String outputPath,
  }) => _runFfmpeg([
    '-y',
    '-i',
    inputPath,
    '-vn',
    '-c:a',
    'aac',
    '-b:a',
    '192k',
    outputPath,
  ], 'audio extract');

  void dispose() {
    _linkSub?.cancel();
    _linkSub = null;
  }
}
