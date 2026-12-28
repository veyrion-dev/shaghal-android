// Screenshot harness (not part of CI tests): renders core screens with
// real fonts and demo data into build-evidence/.
// Run: flutter test tools/screenshot_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shaghal/models/media_item.dart';
import 'package:shaghal/state/providers.dart';
import 'package:shaghal/ui/library_page.dart';
import 'package:shaghal/ui/now_playing.dart';

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final bytes = await File(path).readAsBytes();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  const material =
      '/home/hatch/workspace/tools/flutter/bin/cache/artifacts/material_fonts';
  await load('Roboto', [
    '$material/Roboto-Regular.ttf',
    '$material/Roboto-Medium.ttf',
    '$material/Roboto-Bold.ttf',
  ]);
  await load('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);
  await load('Noto Kufi Arabic', [
    '/usr/share/fonts/truetype/noto/NotoKufiArabic-Regular.ttf',
    '/usr/share/fonts/truetype/noto/NotoKufiArabic-Bold.ttf',
  ]);
}

MediaItem _item(
  String folder,
  String name, {
  bool video = false,
  int? durationMs,
  int sizeMb = 8,
}) => MediaItem(
  path: '/demo/$folder/$name',
  folder: folder,
  modified: DateTime(2026, 12, 20),
  size: sizeMb * 1024 * 1024,
  isVideo: video,
  durationMs: durationMs,
);

final _demoItems = <MediaItem>[
  _item('Amr Diab', 'Tamally Maak.opus'),
  _item('Amr Diab', 'Nour El Ain.flac'),
  _item('Amr Diab', 'Leily Nahary.mp3'),
  _item('Fairuz', 'Nassam Alayna El Hawa.opus'),
  _item('Fairuz', 'Saalouni El Nas.flac'),
  _item('Mohamed Mounir', 'Shababek.opus'),
  _item(
    'Films',
    'The Message.mkv',
    video: true,
    durationMs: 10740000,
    sizeMb: 1400,
  ),
  _item(
    'Films',
    'Interstellar.webm',
    video: true,
    durationMs: 10140000,
    sizeMb: 1800,
  ),
  _item(
    'DCIM/Camera',
    'VID_20261228.mp4',
    video: true,
    durationMs: 45000,
    sizeMb: 24,
  ),
  _item(
    'Download',
    'clip قصير.mp4',
    video: true,
    durationMs: 125000,
    sizeMb: 38,
  ),
  _item(
    'Movies',
    'episode 1.mkv',
    video: true,
    durationMs: 1420000,
    sizeMb: 350,
  ),
];

class _FakeLibrary extends LibraryNotifier {
  @override
  Future<List<MediaItem>> build() async => _demoItems;
}

class _FixedLang extends LangChoiceNotifier {
  _FixedLang(this.choice);
  final LangChoice choice;
  @override
  LangChoice build() => choice;
}

class _FixedViewMode extends LibraryViewModeNotifier {
  _FixedViewMode(this.mode);
  final LibraryViewMode mode;
  @override
  LibraryViewMode build() => mode;
}

class _FixedPermission extends MediaPermissionNotifier {
  _FixedPermission(this.status);
  final MediaPermissionStatus status;
  @override
  MediaPermissionStatus build() => status;
}

class _FixedKind extends KindFilterNotifier {
  _FixedKind(this.kind);
  final KindFilter kind;
  @override
  KindFilter build() => kind;
}

class _FakeStream implements PlayerStream {
  @override
  Stream<int?> get width => Stream.value(1920);
  @override
  Stream<int?> get height => Stream.value(1080);
  @override
  Stream<bool> get playing => Stream.value(true);
  @override
  Stream<List<String>> get subtitle => Stream.value(const []);
  @override
  dynamic noSuchMethod(Invocation invocation) => Stream.value(null);
}

class _FakePlayerState implements PlayerState {
  @override
  bool get playing => true;
  @override
  Duration get position => const Duration(minutes: 10);
  @override
  Duration get duration => const Duration(minutes: 23, seconds: 40);
  @override
  double get volume => 80;
  @override
  int? get width => 1920;
  @override
  int? get height => 1080;
  @override
  List<String> get subtitle => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakePlayer implements Player {
  @override
  PlayerStream get stream => _FakeStream();
  @override
  PlayerState get state => _FakePlayerState();
  @override
  PlatformPlayer? get platform => null;
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> next() async {}
  @override
  Future<void> previous() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) {
    // Tear-offs used by the mini/full player (playOrPause, next, ...)
    return () async {};
  }
}

class _FakeVideoController implements VideoController {
  @override
  Player get player => _FakePlayer();
  @override
  ValueNotifier<int?> get id => ValueNotifier<int?>(null);
  @override
  ValueNotifier<Rect?> get rect => ValueNotifier<Rect?>(null);
  @override
  ValueNotifier<PlatformVideoController?> get notifier =>
      ValueNotifier<PlatformVideoController?>(null);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeController implements PlayerController {
  @override
  Player get player => _FakePlayer();
  @override
  VideoController get video => _FakeVideoController();
  @override
  List<MediaItem> get queue => _demoItems;
  @override
  List<MediaItem> get queueEntries => _demoItems;
  @override
  int get currentQueueIndex => 0;
  @override
  bool get hasNextInQueue => true;
  @override
  MediaItem? get nextInQueue => _demoItems[7];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FixedProgress extends ProgressNotifier {
  _FixedProgress(this.entries);
  final Map<String, ProgressEntry> entries;
  @override
  Map<String, ProgressEntry> build() => entries;
}

ProgressEntry _progress(
  MediaItem item, {
  required double fraction,
  bool watched = false,
}) => ProgressEntry(
  key: favKey(item),
  path: item.path,
  positionMs: ((item.durationMs ?? 0) * fraction).round(),
  durationMs: item.durationMs ?? 0,
  updatedAt: DateTime(2026, 12, 28),
  watched: watched,
);

Widget _app({
  required bool arabic,
  KindFilter kind = KindFilter.audio,
  Widget home = const LibraryPage(),
  MediaItem? current,
  MediaPermissionStatus permission = const MediaPermissionStatus(
    audio: true,
    video: true,
  ),
  LibraryViewMode viewMode = LibraryViewMode.sections,
  Map<String, ProgressEntry> progress = const {},
  Duration position = const Duration(minutes: 1, seconds: 23),
  Duration duration = const Duration(minutes: 4, seconds: 5),
  PlaylistMode repeat = PlaylistMode.loop,
}) {
  return ProviderScope(
    overrides: [
      langChoiceProvider.overrideWith(
        () => _FixedLang(arabic ? LangChoice.ar : LangChoice.en),
      ),
      libraryProvider.overrideWith(_FakeLibrary.new),
      libraryFoldersProvider.overrideWith(
        (ref) async => ['Amr Diab', 'Fairuz', 'Mohamed Mounir', 'Films'],
      ),
      kindFilterProvider.overrideWith(() => _FixedKind(kind)),
      mediaPermissionProvider.overrideWith(() => _FixedPermission(permission)),
      libraryViewModeProvider.overrideWith(() => _FixedViewMode(viewMode)),
      playlistProvider.overrideWith(
        (ref) =>
            Stream.value(Playlist([for (final i in _demoItems) Media(i.path)])),
      ),
      repeatModeProvider.overrideWith((ref) => Stream.value(repeat)),
      progressProvider.overrideWith(() => _FixedProgress(progress)),
      playerProvider.overrideWithValue(_FakeController()),
      currentItemProvider.overrideWith((ref) => Stream.value(current)),
      playingProvider.overrideWith((ref) => Stream.value(true)),
      shuffleProvider.overrideWith((ref) => Stream.value(false)),
      positionProvider.overrideWith((ref) => Stream.value(position)),
      durationProvider.overrideWith((ref) => Stream.value(duration)),
      thumbProvider.overrideWith((ref, path) async => null),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['Noto Kufi Arabic'],
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF0A84FF),
          surface: Colors.black,
        ),
      ),
      home: home,
    ),
  );
}

Future<void> _shot(
  WidgetTester tester,
  String name,
  Widget app, {
  Future<void> Function(WidgetTester)? interact,
}) async {
  tester.view.physicalSize = const Size(1080, 2460);
  tester.view.devicePixelRatio = 2.75;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 600));
  if (interact != null) {
    await interact(tester);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
  }
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('../build-evidence/$name.png'),
  );
}

void main() {
  setUpAll(_loadFonts);

  testWidgets('library ar', (tester) async {
    await _shot(
      tester,
      '01-library-ar',
      _app(arabic: true, current: _demoItems.first),
    );
  });

  testWidgets('library en', (tester) async {
    await _shot(
      tester,
      '02-library-en',
      _app(arabic: false, current: _demoItems.first),
    );
  });

  testWidgets('folder ar', (tester) async {
    await _shot(
      tester,
      '03-folder-ar',
      _app(arabic: true, viewMode: LibraryViewMode.folders),
      interact: (tester) async {
        await tester.tap(find.text('Amr Diab').first);
      },
    );
  });

  testWidgets('now playing ar', (tester) async {
    await _shot(
      tester,
      '04-now-playing-ar',
      _app(
        arabic: true,
        home: const FullPlayerPage(),
        current: _demoItems.first,
      ),
    );
  });

  testWidgets('downloads ar', (tester) async {
    await _shot(
      tester,
      '05-downloads-ar',
      _app(arabic: true, kind: KindFilter.download),
    );
  });

  testWidgets('downloads en', (tester) async {
    await _shot(
      tester,
      '06-downloads-en',
      _app(arabic: false, kind: KindFilter.download),
    );
  });

  testWidgets('converter ar', (tester) async {
    await _shot(
      tester,
      '07-converter-ar',
      _app(arabic: true, kind: KindFilter.converter),
    );
  });

  testWidgets('settings ar', (tester) async {
    await _shot(
      tester,
      '08-settings-ar',
      _app(arabic: true, kind: KindFilter.settings),
    );
  });

  testWidgets('settings en', (tester) async {
    await _shot(
      tester,
      '09-settings-en',
      _app(arabic: false, kind: KindFilter.settings),
    );
  });

  testWidgets('settings updates ar', (tester) async {
    await _shot(
      tester,
      '11-settings-updates-ar',
      _app(arabic: true, kind: KindFilter.settings),
      interact: (tester) async {
        await tester.drag(find.byType(ListView).first, const Offset(0, -1400));
      },
    );
  });

  testWidgets('permission card ar', (tester) async {
    await _shot(
      tester,
      '12-permission-ar',
      _app(
        arabic: true,
        permission: const MediaPermissionStatus(audio: false, video: false),
      ),
    );
  });

  testWidgets('permission card en', (tester) async {
    await _shot(
      tester,
      '13-permission-en',
      _app(
        arabic: false,
        kind: KindFilter.video,
        permission: const MediaPermissionStatus(audio: false, video: false),
      ),
    );
  });

  testWidgets('favorites empty ar', (tester) async {
    await _shot(
      tester,
      '14-favorites-empty-ar',
      _app(arabic: true, kind: KindFilter.favorites),
    );
  });

  testWidgets('video library en', (tester) async {
    await _shot(
      tester,
      '10-video-en',
      _app(arabic: false, kind: KindFilter.video),
    );
  });

  testWidgets('queue sheet ar', (tester) async {
    await _shot(
      tester,
      '15-queue-ar',
      _app(arabic: true, current: _demoItems.first),
      interact: (tester) async {
        await tester.tap(find.byIcon(Icons.queue_music_rounded).first);
      },
    );
  });

  testWidgets('video sections ar', (tester) async {
    await _shot(
      tester,
      '16-video-sections-ar',
      _app(arabic: true, kind: KindFilter.video),
    );
  });

  testWidgets('search ar', (tester) async {
    await _shot(
      tester,
      '17-search-ar',
      _app(arabic: true),
      interact: (tester) async {
        await tester.tapAt(
          tester.getCenter(find.byIcon(Icons.search_rounded).first),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Tamally');
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('layout dialog ar', (tester) async {
    await _shot(
      tester,
      '18-layout-ar',
      _app(arabic: true, kind: KindFilter.video),
      interact: (tester) async {
        await tester.tap(find.byIcon(Icons.tune_rounded).first);
      },
    );
  });

  testWidgets('grid ar', (tester) async {
    await _shot(
      tester,
      '19-grid-ar',
      _app(
        arabic: true,
        kind: KindFilter.video,
        viewMode: LibraryViewMode.grid,
      ),
    );
  });

  testWidgets('continue watching ar', (tester) async {
    await _shot(
      tester,
      '20-continue-ar',
      _app(
        arabic: true,
        kind: KindFilter.video,
        progress: {
          favKey(_demoItems[10]): _progress(_demoItems[10], fraction: 0.45),
          favKey(_demoItems[6]): _progress(_demoItems[6], fraction: 0.2),
        },
      ),
    );
  });

  testWidgets('watched badges ar', (tester) async {
    await _shot(
      tester,
      '23-watched-ar',
      _app(
        arabic: true,
        kind: KindFilter.video,
        progress: {
          favKey(_demoItems[6]): _progress(
            _demoItems[6],
            fraction: 1,
            watched: true,
          ),
          favKey(_demoItems[7]): _progress(
            _demoItems[7],
            fraction: 0.99,
            watched: true,
          ),
        },
      ),
    );
  });

  testWidgets('autoplay countdown ar', (tester) async {
    await _shot(
      tester,
      '21-countdown-ar',
      _app(
        arabic: true,
        home: const FullPlayerPage(),
        current: _demoItems[10],
        position: const Duration(minutes: 23, seconds: 37),
        duration: const Duration(minutes: 23, seconds: 40),
        repeat: PlaylistMode.none,
      ),
    );
  });

  testWidgets('gesture seek indicator ar', (tester) async {
    TestGesture? gesture;
    await _shot(
      tester,
      '22-gesture-ar',
      _app(
        arabic: true,
        home: const FullPlayerPage(),
        current: _demoItems[10],
        position: const Duration(minutes: 10),
        duration: const Duration(minutes: 23, seconds: 40),
        repeat: PlaylistMode.none,
      ),
      interact: (tester) async {
        gesture = await tester.startGesture(const Offset(110, 340));
        await gesture!.moveBy(const Offset(60, 0));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture!.moveBy(const Offset(90, 0));
        await tester.pump(const Duration(milliseconds: 100));
      },
    );
    await gesture?.up();
  });
}
