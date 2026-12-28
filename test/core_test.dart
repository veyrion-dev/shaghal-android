import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shaghal/core/media_formats.dart';
import 'package:shaghal/models/convert_item.dart';
import 'package:shaghal/models/download_item.dart';
import 'package:shaghal/models/media_item.dart';
import 'package:shaghal/services/device_media.dart';
import 'package:shaghal/services/library_scanner.dart';
import 'package:shaghal/services/thumbnails.dart';
import 'package:shaghal/state/providers.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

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

  group('device media discovery (MediaStore)', () {
    Map<String, Object?> row(
      String path, {
      int id = 1,
      int size = 1000,
      int modified = 1766000000,
      int? duration = 60000,
    }) => {
      'id': id,
      'path': path,
      'name': p.basename(path),
      'size': size,
      'duration': duration,
      'modified': modified,
      'added': modified,
      'bucket': p.basename(p.dirname(path)),
    };

    test('rows parse to device items with nested folder structure', () {
      final items = parseMediaStoreRows([
        row('/storage/emulated/0/DCIM/Camera/VID_1.mp4', id: 7),
        row('/storage/emulated/0/ملفاتي/أنمي/الحلقة 1.mkv', id: 8),
        row('/storage/emulated/0/Movies/film.webm', id: 9),
        row('/storage/emulated/0/loose.mp4', id: 10),
      ], isVideo: true);
      expect(items, hasLength(4));
      expect(items[0].folder, 'DCIM/Camera');
      expect(items[1].folder, 'ملفاتي/أنمي');
      expect(items[2].folder, 'Movies');
      expect(items[3].folder, '');
      expect(items.every((i) => i.fromDevice && i.isVideo), isTrue);
      expect(items[0].mediaId, 7);
      expect(items[0].durationMs, 60000);
      expect(
        items[0].modified,
        DateTime.fromMillisecondsSinceEpoch(1766000000 * 1000),
      );
    });

    test('audio rows, external card, hidden and broken rows', () {
      final items = parseMediaStoreRows([
        row('/storage/emulated/0/Music/Amr Diab/song.opus'),
        row('/storage/1234-ABCD/Music/card.flac'),
        row('/storage/emulated/0/Download/.trashed-123-clip.mp4'),
        row('/storage/emulated/0/.hidden/secret.mp3'),
        {'id': 3, 'path': '', 'name': 'x.mp3'},
        {'id': 4, 'name': 'no-path.mp3'},
        'not-a-map',
      ], isVideo: false);
      expect(items, hasLength(2));
      expect(items[0].folder, 'Music/Amr Diab');
      expect(items[0].isVideo, isFalse);
      expect(items[1].folder, 'Music');
    });

    test('merge dedupes by path, app-folder copy wins', () {
      MediaItem app(String path, String folder) => MediaItem(
        path: path,
        folder: folder,
        modified: DateTime(2026),
        size: 1,
        isVideo: true,
      );
      const root =
          '/storage/emulated/0/Android/data/dev.ahmed.shaghal/files/Shaghal';
      final appItems = [
        app('$root/Downloads/clip.mp4', 'Downloads'),
        app('$root/Films/movie.mkv', 'Films'),
      ];
      final deviceItems = parseMediaStoreRows([
        row('$root/Downloads/clip.mp4', id: 1),
        row('/storage/emulated/0/Movies/movie.mkv', id: 2),
        row('/storage/emulated/0/Movies/movie.mkv', id: 2),
      ], isVideo: true);
      final merged = mergeLibraryItems(appItems, deviceItems);
      expect(merged, hasLength(3));
      final clip = merged.firstWhere((i) => i.name == 'clip');
      expect(clip.folder, 'Downloads');
      expect(clip.fromDevice, isFalse);
      expect(merged.where((i) => i.path.contains('/Movies/')), hasLength(1));
    });

    test('strict type split counts on a mixed library', () {
      final all = [
        ...parseMediaStoreRows([
          row('/storage/emulated/0/DCIM/a.mp4'),
          row('/storage/emulated/0/Movies/b.mkv'),
          row('/storage/emulated/0/ملفاتي/c.webm'),
        ], isVideo: true),
        ...parseMediaStoreRows([
          row('/storage/emulated/0/Music/d.opus'),
          row('/storage/emulated/0/Download/e.mp3'),
        ], isVideo: false),
        MediaItem(
          path: '/app/Downloads/f.mp4',
          folder: 'Downloads',
          modified: DateTime(2026),
          size: 1,
          isVideo: true,
        ),
        MediaItem(
          path: '/app/Artist/g.flac',
          folder: 'Artist',
          modified: DateTime(2026),
          size: 1,
          isVideo: false,
        ),
      ];
      final split = splitByKind(all);
      expect(split.video, hasLength(4));
      expect(split.audio, hasLength(3));
      expect(split.video.every((i) => i.isVideo), isTrue);
      expect(split.audio.every((i) => !i.isVideo), isTrue);
    });

    test('permission status drives the explanation card', () {
      expect(MediaPermissionStatus.unknown.showCard, isFalse);
      expect(
        const MediaPermissionStatus(audio: true, video: true).showCard,
        isFalse,
      );
      expect(
        const MediaPermissionStatus(audio: false, video: false).showCard,
        isTrue,
      );
      // Partial video access still offers full access, audio granted.
      const partial = MediaPermissionStatus(
        audio: true,
        video: false,
        partialVideo: true,
      );
      expect(partial.showCard, isTrue);
      expect(partial.anyGranted, isTrue);
      expect(
        MediaPermissionStatus.fromMap({
          'audio': true,
          'video': false,
          'partialVideo': true,
        }),
        partial,
      );
    });

    test('device favorites key by full path, app favorites unchanged', () {
      final device = parseMediaStoreRows([
        row('/storage/emulated/0/Music/song.opus'),
      ], isVideo: false).single;
      final appCopy = MediaItem(
        path: '/app/Music/song.opus',
        folder: 'Music',
        modified: DateTime(2026),
        size: 1,
        isVideo: false,
      );
      expect(favKey(device), 'device:/storage/emulated/0/Music/song.opus');
      expect(favKey(appCopy), 'Music/song.opus');
      expect(favKey(device), isNot(favKey(appCopy)));
    });
  });

  group('queue, shorts, search, history', () {
    MediaItem item(
      String name, {
      bool video = false,
      int? dur,
      int size = 1,
      DateTime? modified,
      String folder = 'F',
    }) => MediaItem(
      path: '/lib/$folder/$name',
      folder: folder,
      modified: modified ?? DateTime(2026),
      size: size,
      isVideo: video,
      durationMs: dur,
    );

    test('queue entries follow player order incl. shuffle and duplicates', () {
      final a = item('a.mp3'), b = item('b.mp3'), c = item('c.mp3');
      final entries = queueEntriesFor(
        [a, b, c, a],
        ['/lib/F/c.mp3', '/lib/F/a.mp3', '/lib/F/a.mp3', '/lib/F/b.mp3'],
      );
      expect(entries.map((e) => e.name), ['c', 'a', 'a', 'b']);
      // Unknown uri is skipped, missing queue items stay at the end.
      expect(queueEntriesFor([a, b], ['/nope.mp3']).map((e) => e.name), [
        'a',
        'b',
      ]);
    });

    test('reorder uses ReorderableListView index semantics', () {
      final items = [
        item('a.mp3'),
        item('b.mp3'),
        item('c.mp3'),
        item('d.mp3'),
      ];
      expect(reorderQueueEntries(items, 0, 3)!.map((e) => e.name), [
        'b',
        'c',
        'a',
        'd',
      ]);
      expect(reorderQueueEntries(items, 3, 0)!.map((e) => e.name), [
        'd',
        'a',
        'b',
        'c',
      ]);
      expect(reorderQueueEntries(items, 1, 1), isNull);
      expect(reorderQueueEntries(items, 1, 2), isNull);
      expect(reorderQueueEntries(items, 9, 0), isNull);
    });

    test('short videos: <=3min known duration, newest first', () {
      final all = [
        item(
          'old-short.mp4',
          video: true,
          dur: 60000,
          modified: DateTime(2026, 1, 1),
        ),
        item(
          'new-short.mp4',
          video: true,
          dur: 179000,
          modified: DateTime(2026, 2, 1),
        ),
        item('long.mp4', video: true, dur: 3600000),
        item('unknown.mp4', video: true),
        item('song.mp3', dur: 60000),
        item(
          'edge.mp4',
          video: true,
          dur: 180000,
          modified: DateTime(2026, 1, 15),
        ),
      ];
      expect(shortVideos(all).map((e) => e.name), [
        'new-short',
        'edge',
        'old-short',
      ]);
    });

    test('search matches title and folder across types', () {
      final all = [
        item('Tamally Maak.opus', folder: 'Amr Diab'),
        item('episode 1.mkv', video: true, folder: 'أنمي'),
        item('other.mp3', folder: 'Fairuz'),
      ];
      expect(searchLibrary(all, 'tamally').single.name, 'Tamally Maak');
      expect(searchLibrary(all, 'أنمي').single.isVideo, isTrue);
      expect(searchLibrary(all, '  '), isEmpty);
      expect(searchLibrary(all, 'zzz'), isEmpty);
    });
  });

  group('layout sort + play counts', () {
    MediaItem item(String name, {int size = 1, int? dur, DateTime? modified}) =>
        MediaItem(
          path: '/lib/$name',
          folder: '',
          modified: modified ?? DateTime(2026),
          size: size,
          isVideo: true,
          durationMs: dur,
        );

    final items = [
      item('b.mp4', size: 30, dur: 3000, modified: DateTime(2026, 1, 2)),
      item('a.mp4', size: 10, dur: 1000, modified: DateTime(2026, 1, 3)),
      item('c.mp4', size: 20, modified: DateTime(2026, 1, 1)),
    ];
    const counts = {'/lib/a.mp4': 5, '/lib/c.mp4': 9};

    List<String> names(LibrarySort sort) => sortMediaItems(
      items,
      sort,
      playCounts: counts,
    ).map((e) => e.name).toList();

    test('all five fields, both directions', () {
      expect(
        names(const LibrarySort(field: LibrarySortField.date, ascending: true)),
        ['c', 'b', 'a'],
      );
      expect(names(const LibrarySort(field: LibrarySortField.date)), [
        'a',
        'b',
        'c',
      ]);
      expect(
        names(const LibrarySort(field: LibrarySortField.name, ascending: true)),
        ['a', 'b', 'c'],
      );
      expect(names(const LibrarySort(field: LibrarySortField.name)), [
        'c',
        'b',
        'a',
      ]);
      // Unknown duration counts as zero.
      expect(
        names(
          const LibrarySort(field: LibrarySortField.duration, ascending: true),
        ),
        ['c', 'a', 'b'],
      );
      expect(names(const LibrarySort(field: LibrarySortField.duration)), [
        'b',
        'a',
        'c',
      ]);
      expect(
        names(const LibrarySort(field: LibrarySortField.size, ascending: true)),
        ['a', 'c', 'b'],
      );
      expect(names(const LibrarySort(field: LibrarySortField.size)), [
        'b',
        'c',
        'a',
      ]);
      expect(
        names(
          const LibrarySort(field: LibrarySortField.playCount, ascending: true),
        ),
        ['b', 'a', 'c'],
      );
      expect(names(const LibrarySort(field: LibrarySortField.playCount)), [
        'c',
        'a',
        'b',
      ]);
    });

    test('history record increments play count and reorders', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final history = container.read(historyProvider.notifier);
      final a = item('a.mp4');
      final b = item('b.mp4');
      history.record(a);
      history.record(b);
      history.record(a);
      final entries = container.read(historyProvider);
      expect(entries.map((e) => e.path), ['/lib/a.mp4', '/lib/b.mp4']);
      expect(entries.first.count, 2);
      expect(container.read(playCountsProvider), {
        '/lib/a.mp4': 2,
        '/lib/b.mp4': 1,
      });
    });

    test('layout mode + sort persist through pref files', () async {
      final dir = await Directory.systemTemp.createTemp('shaghal_prefs_');
      addTearDown(() => dir.delete(recursive: true));
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProvider(dir.path);
      addTearDown(() => PathProviderPlatform.instance = original);

      final first = ProviderContainer();
      await first
          .read(libraryViewModeProvider.notifier)
          .set(LibraryViewMode.grid);
      await first
          .read(librarySortProvider.notifier)
          .set(
            const LibrarySort(
              field: LibrarySortField.playCount,
              ascending: true,
            ),
          );
      first.dispose();

      final second = ProviderContainer();
      addTearDown(second.dispose);
      // Load is async in build(); trigger it, then let it land.
      second.read(libraryViewModeProvider);
      second.read(librarySortProvider);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(second.read(libraryViewModeProvider), LibraryViewMode.grid);
      expect(
        second.read(librarySortProvider),
        const LibrarySort(field: LibrarySortField.playCount, ascending: true),
      );
    });
  });

  group('v1.2.0 continue watching / watched / countdown / gestures', () {
    MediaItem vid(String name, {String folder = 'Anime'}) => MediaItem(
      path: '/lib/$folder/$name',
      folder: folder,
      modified: DateTime(2026),
      size: 1,
      isVideo: true,
      durationMs: 24 * 60 * 1000,
    );

    ProgressEntry entry(
      MediaItem i, {
      required int posMin,
      int durMin = 24,
      bool watched = false,
      DateTime? at,
    }) => ProgressEntry(
      key: favKey(i),
      path: i.path,
      positionMs: posMin * 60 * 1000,
      durationMs: durMin * 60 * 1000,
      updatedAt: at ?? DateTime(2026),
      watched: watched,
    );

    test('continue eligibility: 30s floor, 95% ceiling, watched out', () {
      final ep = vid('ep1.mkv');
      // 0 min in: not started.
      expect(isContinueEligible(entry(ep, posMin: 0)), isFalse);
      // Half way: eligible, resumes there.
      final half = entry(ep, posMin: 12);
      expect(isContinueEligible(half), isTrue);
      expect(half.fraction, 0.5);
      expect(resumePositionFor(half), const Duration(minutes: 12));
      // 23/24 = 95.8%: watched territory, drops out, no resume.
      final done = entry(ep, posMin: 23);
      expect(isWatchedAt(done.positionMs, done.durationMs), isTrue);
      expect(isContinueEligible(done), isFalse);
      expect(resumePositionFor(done), Duration.zero);
      // Manually watched mid-episode: out.
      expect(isContinueEligible(entry(ep, posMin: 12, watched: true)), isFalse);
      // Unknown duration: never eligible.
      expect(
        isContinueEligible(
          ProgressEntry(
            key: 'k',
            path: '/x',
            positionMs: 60000,
            durationMs: 0,
            updatedAt: DateTime(2026),
          ),
        ),
        isFalse,
      );
    });

    test('continue row: video only, newest first, matched to library', () {
      final a = vid('a.mkv');
      final b = vid('b.mkv');
      final song = MediaItem(
        path: '/lib/M/s.mp3',
        folder: 'M',
        modified: DateTime(2026),
        size: 1,
        isVideo: false,
      );
      final progress = {
        favKey(a): entry(a, posMin: 5, at: DateTime(2026, 1, 1)),
        favKey(b): entry(b, posMin: 6, at: DateTime(2026, 1, 2)),
        favKey(song): entry(song, posMin: 2, durMin: 4),
      };
      final rows = continueWatchingItems([a, b, song], progress);
      expect(rows.map((r) => r.$1.name), ['b', 'a']);
      final withAudio = continueWatchingItems(
        [a, b, song],
        progress,
        includeAudio: true,
      );
      expect(withAudio.length, 3);
    });

    test('progress notifier records, marks watched at 95%, restarts', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(progressProvider.notifier);
      final ep = vid('ep2.mkv');
      notifier.record(
        ep,
        const Duration(minutes: 10),
        const Duration(minutes: 24),
      );
      expect(notifier.isWatched(ep), isFalse);
      expect(
        isContinueEligible(container.read(progressProvider)[favKey(ep)]!),
        isTrue,
      );
      notifier.record(
        ep,
        const Duration(minutes: 23, seconds: 30),
        const Duration(minutes: 24),
      );
      expect(notifier.isWatched(ep), isTrue);
      notifier.restart(ep);
      final e = container.read(progressProvider)[favKey(ep)]!;
      expect(e.positionMs, 0);
      // Restart clears position; watched flag survives until unmarked.
      notifier.setWatched(ep, false);
      expect(notifier.isWatched(ep), isFalse);
      expect(unwatchedCount([ep], container.read(progressProvider)), 1);
    });

    test('autoplay countdown shows only in last 5s with a next item', () {
      bool show({
        bool enabled = true,
        bool isVideo = true,
        bool hasNext = true,
        bool repeat = false,
        int posSec = 1437,
        int durSec = 1440,
        bool cancelled = false,
      }) => shouldShowAutoplayCountdown(
        enabled: enabled,
        isVideo: isVideo,
        hasNext: hasNext,
        repeatActive: repeat,
        position: Duration(seconds: posSec),
        duration: Duration(seconds: durSec),
        cancelled: cancelled,
      );
      expect(show(), isTrue); // 3s left
      expect(show(posSec: 1435), isTrue); // exactly 5s left
      expect(show(posSec: 1434), isFalse); // 6s left: too early
      expect(show(posSec: 1440), isFalse); // already ended
      expect(show(enabled: false), isFalse);
      expect(show(isVideo: false), isFalse);
      expect(show(hasNext: false), isFalse);
      expect(show(repeat: true), isFalse);
      expect(show(cancelled: true), isFalse);
      expect(show(durSec: 0, posSec: 0), isFalse);
    });

    test('gesture seek/level math is bounded and directional', () {
      // Full-width drag = 90s, half width = 45s, sign follows direction.
      expect(gestureSeekDelta(400, 400), const Duration(seconds: 90));
      expect(gestureSeekDelta(-200, 400), const Duration(seconds: -45));
      expect(gestureSeekDelta(9999, 400), const Duration(seconds: 90));
      expect(gestureSeekDelta(10, 0), Duration.zero);
      // Drag up increases, down decreases, clamped 0..1.
      expect(gestureLevel(0.5, -400, 800), 1.0);
      expect(gestureLevel(0.5, 200, 800), 0.25);
      expect(gestureLevel(0.5, 9999, 800), 0.0);
      expect(gestureLevel(0.5, 10, 0), 0.5);
    });
  });
}
