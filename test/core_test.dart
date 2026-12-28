import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shaghal/core/media_formats.dart';
import 'package:shaghal/models/convert_item.dart';
import 'package:shaghal/models/download_item.dart';
import 'package:shaghal/models/media_item.dart';
import 'package:shaghal/services/library_scanner.dart';
import 'package:shaghal/services/thumbnails.dart';
import 'package:shaghal/state/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MediaFormats', () {
    test('recognizes the headline audio formats incl. opus/flac', () {
      for (final ext in ['opus', 'flac', 'ogg', 'mp3', 'm4a', 'wav', 'aac']) {
        expect(MediaFormats.isVideo('song.$ext'), isFalse, reason: ext);
      }
    });

    test('recognizes video formats incl. mkv/webm', () {
      for (final ext in ['mkv', 'webm', 'mp4', 'mov', 'avi', 'ts']) {
        expect(MediaFormats.isVideo('clip.$ext'), isTrue, reason: ext);
      }
    });

    test('extension match is case-insensitive and path-safe', () {
      expect(MediaFormats.isVideo('/a/b/Track.OPUS'), isFalse);
      expect(MediaFormats.isVideo('movie.MKV'), isTrue);
    });

    test('non-media and extensionless files are rejected', () {
      expect(MediaFormats.isVideo('notes.txt'), isNull);
      expect(MediaFormats.isVideo('README'), isNull);
      expect(MediaFormats.isVideo('trailing.'), isNull);
      expect(MediaFormats.isVideo('cover.jpg'), isNull);
    });
  });

  group('library scanner (folder-per-artist)', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('shaghal_scan_');
      Future<void> write(String rel) async {
        final f = File(p.join(root.path, rel));
        await f.parent.create(recursive: true);
        await f.writeAsBytes([1, 2, 3]);
      }

      await write('Amr Diab/track 2.opus');
      await write('Amr Diab/track 10.flac');
      await write('Films/movie.mkv');
      await write('loose.mp3');
      await write('Amr Diab/cover.jpg');
      await write('.hidden/secret.mp3');
      await write('README.txt');
    });
    tearDown(() async => root.delete(recursive: true));

    test('finds media with relative artist folders, skips the rest', () {
      final items = scanDirectory(root.path);
      expect(items, hasLength(4));
      final byName = {for (final i in items) i.name: i};
      expect(byName['track 2']!.folder, 'Amr Diab');
      expect(byName['track 2']!.isVideo, isFalse);
      expect(byName['movie']!.folder, 'Films');
      expect(byName['movie']!.isVideo, isTrue);
      expect(byName['loose']!.folder, '');
    });

    test('missing root scans empty instead of throwing', () {
      expect(scanDirectory(p.join(root.path, 'nope')), isEmpty);
    });
  });

  group('naturalCompare / manual order', () {
    test('track 2 sorts before track 10', () {
      final names = ['track 10', 'track 2', 'track 1']..sort(naturalCompare);
      expect(names, ['track 1', 'track 2', 'track 10']);
    });

    test('manual order wins, new items fall to the end alphabetically', () {
      const state = ManualOrderState(
        files: {
          'Artist': ['b.mp3', 'a.mp3'],
        },
      );
      final sorted = state.sortFiles('Artist', [
        'a.mp3',
        'c.mp3',
        'b.mp3',
      ], (x) => x);
      expect(sorted, ['b.mp3', 'a.mp3', 'c.mp3']);
    });

    test('downloads folder detection', () {
      expect(isDownloadsFolder('Downloads'), isTrue);
      expect(isDownloadsFolder('Downloads/YouTube'), isTrue);
      expect(isDownloadsFolder('Artist'), isFalse);
    });
  });

  group('language choice (Auto/Arabic/English)', () {
    test('auto follows the device language', () {
      expect(
        resolveLang(LangChoice.auto, deviceLanguageCode: 'ar_EG'),
        AppLang.ar,
      );
      expect(
        resolveLang(LangChoice.auto, deviceLanguageCode: 'en_US'),
        AppLang.en,
      );
      expect(
        resolveLang(LangChoice.auto, deviceLanguageCode: 'fr_FR'),
        AppLang.en,
      );
    });

    test('explicit choice overrides the device', () {
      expect(
        resolveLang(LangChoice.ar, deviceLanguageCode: 'en_US'),
        AppLang.ar,
      );
      expect(
        resolveLang(LangChoice.en, deviceLanguageCode: 'ar_EG'),
        AppLang.en,
      );
    });
  });

  group('converter presets', () {
    test('audio formats cover the upstream set with lossless flags', () {
      final ids = ConvertFormat.audioFormats.map((f) => f.id).toSet();
      expect(
        ids,
        containsAll(['mp3', 'm4a', 'opus', 'ogg', 'flac', 'wav', 'aac']),
      );
      final flac = ConvertFormat.audioFormats.firstWhere((f) => f.id == 'flac');
      expect(flac.isLossless, isTrue);
      expect(ConvertFormat.audioFormats.every((f) => !f.isVideo), isTrue);
    });

    test('video formats cover mp4/mkv/webm and are all video', () {
      final ids = ConvertFormat.videoFormats.map((f) => f.id).toSet();
      expect(ids, containsAll(['mp4', 'mkv', 'mov', 'webm', 'avi']));
      expect(ConvertFormat.videoFormats.every((f) => f.isVideo), isTrue);
    });

    test('convert task copyWith keeps identity fields', () {
      final task = ConvertTask(
        id: '1',
        sourcePath: '/x/song.opus',
        title: 'song',
        targetRelFolder: 'Converted MP3',
        format: ConvertFormat.audioFormats.first,
        audioBitrateKbps: 192,
        videoQuality: VideoQualityPreset.original,
        status: ConvertTaskStatus.queued,
        createdAt: DateTime(2026),
      );
      final done = task.copyWith(
        status: ConvertTaskStatus.completed,
        progress: 1,
        outputPath: '/x/song.mp3',
      );
      expect(done.id, '1');
      expect(done.status, ConvertTaskStatus.completed);
      expect(done.outputPath, '/x/song.mp3');
    });
  });

  group('download options model', () {
    test('needsMux only for split video+audio pairs', () {
      const split = MediaFormatOption(
        id: 'v1',
        label: '1080p',
        isVideo: true,
        ext: 'mp4',
        codecLabel: 'avc1',
        audioPairUrl: 'https://example.com/audio.m4a',
      );
      const muxed = MediaFormatOption(
        id: 'v2',
        label: '360p',
        isVideo: true,
        ext: 'mp4',
        codecLabel: 'avc1',
        url: 'https://example.com/video.mp4',
      );
      const audio = MediaFormatOption(
        id: 'a1',
        label: '128k',
        isVideo: false,
        ext: 'm4a',
        codecLabel: 'aac',
      );
      expect(split.needsMux, isTrue);
      expect(muxed.needsMux, isFalse);
      expect(audio.needsMux, isFalse);
    });

    test('extracted media splits video/audio options', () {
      const media = ExtractedMedia(
        title: 't',
        sourceUrl: 'https://example.com/watch',
        options: [
          MediaFormatOption(
            id: 'v',
            label: '720p',
            isVideo: true,
            ext: 'mp4',
            codecLabel: 'avc1',
          ),
          MediaFormatOption(
            id: 'a',
            label: '128k',
            isVideo: false,
            ext: 'm4a',
            codecLabel: 'aac',
          ),
        ],
      );
      expect(media.videoOptions, hasLength(1));
      expect(media.audioOptions, hasLength(1));
    });
  });

  group('MediaItem', () {
    test('name/ext derive from the path', () {
      final item = MediaItem(
        path: '/lib/Artist/My Song.opus',
        folder: 'Artist',
        modified: DateTime(2026),
        size: 10,
        isVideo: false,
      );
      expect(item.name, 'My Song');
      expect(item.ext, 'OPUS');
    });
  });

  group('video thumbnail native channel', () {
    const channel = MethodChannel('dev.ahmed.shaghal/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test(
      'asks MainActivity for a bounded JPEG frame and returns bytes',
      () async {
        MethodCall? seen;
        messenger.setMockMethodCallHandler(channel, (call) async {
          seen = call;
          return Uint8List.fromList([0xFF, 0xD8, 0xFF]);
        });
        final bytes = await videoFrame('/lib/Artist/clip.mkv');
        expect(bytes, [0xFF, 0xD8, 0xFF]);
        expect(seen?.method, 'videoThumbnail');
        expect(seen?.arguments, {
          'path': '/lib/Artist/clip.mkv',
          'maxWidth': 360,
          'quality': 75,
          'timeMs': 1000,
        });
      },
    );

    test('native failure falls back to null (gradient placeholder)', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'thumbnail-failed');
      });
      expect(await videoFrame('/lib/Artist/clip.mkv'), isNull);
    });

    test('no decodable frame (null from native) stays null', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      expect(await videoFrame('/lib/Artist/clip.avi'), isNull);
    });
  });
}
