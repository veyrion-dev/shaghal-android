import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shaghal/state/providers.dart';
import 'package:shaghal/update/update_card.dart';
import 'package:shaghal/update/update.dart';

String hash(String c) => c * 64;
String shaOf(List<int> bytes) => sha256.convert(bytes).toString();

Map<String, Object?> manifestJson({
  bool withPatch = true,
  int patchFrom = 2002,
  int minSupported = 0,
  String versionKey = 'versionName',
}) => {
  versionKey: '2.1.0',
  'package': 'dev.ahmed.shaghal',
  'minSupportedVersionCode': minSupported,
  'releaseNotes': {'ar': 'جديد', 'en': 'New'},
  'abis': {
    'arm64-v8a': {
      'versionCode': 2003,
      'fullApk': {
        'url': 'https://example.com/shaghal-v2.1.0-arm64-v8a.apk',
        'size': 10000000,
        'sha256': hash('a'),
      },
      if (withPatch) ...{
        'patch': {
          'url': 'https://example.com/shaghal-v2.1.0-arm64-v8a.patch',
          'size': 500000,
          'sha256': hash('b'),
        },
        'patchFromVersionCode': patchFrom,
      },
    },
    'armeabi-v7a': {
      'versionCode': 1003,
      'fullApk': {
        'url': 'https://example.com/shaghal-v2.1.0-armeabi-v7a.apk',
        'size': 9000000,
        'sha256': hash('c'),
      },
    },
  },
};

UpdateManifest manifest({
  bool withPatch = true,
  int patchFrom = 2002,
  int minSupported = 0,
}) => UpdateManifest.parse(
  jsonEncode(
    manifestJson(
      withPatch: withPatch,
      patchFrom: patchFrom,
      minSupported: minSupported,
    ),
  ),
);

const installed = InstalledInfo(
  packageName: 'dev.ahmed.shaghal',
  versionCode: 2002,
  abis: ['arm64-v8a', 'armeabi-v7a'],
  sourceDir: '/data/app/shaghal/base.apk',
  certSha256:
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
);

class FakePlatform implements UpdatePlatformApi {
  int patchCode = 0;
  bool patchThrows = false;
  String cert = installed.certSha256;
  String pkg = installed.packageName;
  int vc = 2003;

  @override
  Future<InstalledInfo> installedInfo() async => installed;

  @override
  Future<int> patchApk({
    required String oldApkPath,
    required String patchPath,
    required String outPath,
  }) async {
    if (patchThrows) {
      throw PlatformException(code: 'patch-unavailable');
    }
    // "Reconstruct" the new APK bytes the fake downloader expects.
    await File(outPath).writeAsBytes(fullBytes);
    return patchCode;
  }

  @override
  Future<InstalledInfo> inspectApk(String path) async => InstalledInfo(
    packageName: pkg,
    versionCode: vc,
    abis: const [],
    sourceDir: path,
    certSha256: cert,
  );

  @override
  Future<bool> canInstall() async => true;

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<void> installApk(String path) async {}

  @override
  Future<int> freeBytes() async => 1 << 30;
}

final fullBytes = utf8.encode('FULL-APK-BYTES-v2.1.0');
final patchBytes = utf8.encode('PATCH-BYTES');

UpdateManifest pipelineManifest({required String patchHash}) =>
    UpdateManifest.parse(
      jsonEncode({
        'versionName': '2.1.0',
        'package': 'dev.ahmed.shaghal',
        'abis': {
          'arm64-v8a': {
            'versionCode': 2003,
            'fullApk': {
              'url': 'https://example.com/shaghal.apk',
              'size': fullBytes.length,
              'sha256': shaOf(fullBytes),
            },
            'patch': {
              'url': 'https://example.com/shaghal.patch',
              'size': patchBytes.length,
              'sha256': patchHash,
            },
            'patchFromVersionCode': 2002,
          },
        },
      }),
    );

void main() {
  group('update manifest parsing', () {
    test('parses versionName, package, per-abi artifacts and notes', () {
      final m = manifest();
      expect(m.versionName, '2.1.0');
      expect(m.packageName, 'dev.ahmed.shaghal');
      expect(m.notesAr, 'جديد');
      expect(m.abis['arm64-v8a']!.patch!.sizeBytes, 500000);
      expect(m.abis['armeabi-v7a']!.patch, isNull);
    });

    test('accepts the Sarfti "version" key too', () {
      final m = UpdateManifest.parse(
        jsonEncode(manifestJson(versionKey: 'version')),
      );
      expect(m.versionName, '2.1.0');
    });

    test('rejects non-https urls and bad hashes', () {
      final bad = manifestJson();
      ((bad['abis'] as Map)['arm64-v8a'] as Map)['fullApk'] = {
        'url': 'http://example.com/x.apk',
        'size': 10,
        'sha256': hash('a'),
      };
      expect(
        () => UpdateManifest.parse(jsonEncode(bad)),
        throwsFormatException,
      );
      final badHash = manifestJson();
      (((badHash['abis'] as Map)['arm64-v8a'] as Map)['fullApk']
              as Map)['sha256'] =
          'xyz';
      expect(
        () => UpdateManifest.parse(jsonEncode(badHash)),
        throwsFormatException,
      );
    });

    test('embedded manifest URL is the latest-release update.json', () {
      expect(
        kUpdateManifestUrl,
        'https://github.com/veyrion-dev/shaghal-android/releases/latest/download/update.json',
      );
    });

    test('version name comparison', () {
      expect(compareVersionNames('2.1.0', '2.0.9'), greaterThan(0));
      expect(compareVersionNames('2.0.0', '2.0.0'), 0);
      expect(compareVersionNames('1.9.9', '2.0.0'), lessThan(0));
      expect(compareVersionNames('2.0', '2.0.1'), lessThan(0));
    });
  });

  group('patch selection / fallback planning', () {
    test('exact versionCode + ABI match chooses the patch', () {
      final plan = planUpdate(
        manifest(),
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a', 'armeabi-v7a'],
      );
      expect(plan.kind, UpdatePlanKind.patch);
      expect(plan.abiUpdate!.abi, 'arm64-v8a');
    });

    test('version mismatch falls back to full APK', () {
      final plan = planUpdate(
        manifest(patchFrom: 1999),
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a'],
      );
      expect(plan.kind, UpdatePlanKind.full);
      expect(plan.reason, 'patch-version-mismatch');
    });

    test('missing patch falls back to full APK', () {
      final plan = planUpdate(
        manifest(withPatch: false),
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a'],
      );
      expect(plan.kind, UpdatePlanKind.full);
      expect(plan.reason, 'no-patch');
    });

    test('below min supported forces full APK', () {
      final plan = planUpdate(
        manifest(minSupported: 2002),
        installedVersionCode: 2001,
        deviceAbis: ['arm64-v8a'],
      );
      expect(plan.kind, UpdatePlanKind.full);
      expect(plan.reason, 'below-min-supported');
    });

    test('same or newer installed version is up to date', () {
      final plan = planUpdate(
        manifest(),
        installedVersionCode: 2003,
        deviceAbis: ['arm64-v8a'],
      );
      expect(plan.kind, UpdatePlanKind.upToDate);
    });

    test('device ABI preference order picks first manifest match', () {
      final plan = planUpdate(
        manifest(),
        installedVersionCode: 1002,
        deviceAbis: ['armeabi-v7a', 'arm64-v8a'],
      );
      expect(plan.abiUpdate!.abi, 'armeabi-v7a');
      expect(plan.kind, UpdatePlanKind.full); // no patch for this ABI
    });

    test('unknown ABI never selects a patch', () {
      final plan = planUpdate(
        manifest(),
        installedVersionCode: 2002,
        deviceAbis: ['riscv64'],
      );
      expect(plan.kind, UpdatePlanKind.full);
      expect(plan.abiUpdate, isNull);
    });
  });

  group('prepare pipeline with fakes', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('shaghal-update-test');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    ArtifactDownloader fakeDownloader(List<String> downloaded) {
      return (artifact, file, {onProgress}) async {
        downloaded.add(artifact.url);
        final bytes = artifact.url.endsWith('.patch') ? patchBytes : fullBytes;
        // Simulate the real verified downloader's hash gate.
        if (shaOf(bytes) != artifact.sha256) {
          throw const UpdateFailure('hash-mismatch');
        }
        await file.writeAsBytes(bytes);
        onProgress?.call(bytes.length, bytes.length);
        return file;
      };
    }

    test('patch path reconstructs and verifies', () async {
      final m = pipelineManifest(patchHash: shaOf(patchBytes));
      final plan = planUpdate(
        m,
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a'],
      );
      final downloaded = <String>[];
      final apk = await prepareUpdateApk(
        plan,
        installed,
        platform: FakePlatform(),
        directory: dir,
        downloader: fakeDownloader(downloaded),
        expectedPackage: m.packageName,
      );
      expect(await apk.readAsBytes(), fullBytes);
      expect(downloaded, ['https://example.com/shaghal.patch']);
    });

    test('wrong patch hash falls back to full APK automatically', () async {
      final m = pipelineManifest(patchHash: hash('f'));
      final plan = planUpdate(
        m,
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a'],
      );
      final downloaded = <String>[];
      String? fallback;
      final apk = await prepareUpdateApk(
        plan,
        installed,
        platform: FakePlatform(),
        directory: dir,
        downloader: fakeDownloader(downloaded),
        expectedPackage: m.packageName,
        onFallback: (code) => fallback = code,
      );
      expect(fallback, 'hash-mismatch');
      expect(await apk.readAsBytes(), fullBytes);
      expect(downloaded, [
        'https://example.com/shaghal.patch',
        'https://example.com/shaghal.apk',
      ]);
    });

    test('native patch unavailable falls back to full APK', () async {
      final m = pipelineManifest(patchHash: shaOf(patchBytes));
      final plan = planUpdate(
        m,
        installedVersionCode: 2002,
        deviceAbis: ['arm64-v8a'],
      );
      String? fallback;
      final apk = await prepareUpdateApk(
        plan,
        installed,
        platform: FakePlatform()..patchThrows = true,
        directory: dir,
        downloader: fakeDownloader([]),
        onFallback: (code) => fallback = code,
      );
      expect(fallback, 'patch-unavailable');
      expect(await apk.readAsBytes(), fullBytes);
    });

    test('signature mismatch on full APK refuses (never installs)', () async {
      final m = pipelineManifest(patchHash: shaOf(patchBytes));
      final plan = planUpdate(
        m,
        installedVersionCode: 2001, // no patch path -> full
        deviceAbis: ['arm64-v8a'],
      );
      await expectLater(
        prepareUpdateApk(
          plan,
          installed,
          platform: FakePlatform()..cert = hash('e'),
          directory: dir,
          downloader: fakeDownloader([]),
        ),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.code,
            'code',
            'signature-mismatch',
          ),
        ),
      );
    });

    test('package mismatch refuses', () async {
      final m = pipelineManifest(patchHash: shaOf(patchBytes));
      final plan = planUpdate(
        m,
        installedVersionCode: 2001,
        deviceAbis: ['arm64-v8a'],
      );
      await expectLater(
        prepareUpdateApk(
          plan,
          installed,
          platform: FakePlatform()..pkg = 'dev.evil.clone',
          directory: dir,
          downloader: fakeDownloader([]),
        ),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.code,
            'code',
            'package-mismatch',
          ),
        ),
      );
    });
  });

  group('resumable verified download', () {
    late HttpServer server;
    late Directory dir;
    final payload = List<int>.generate(10000, (i) => i % 251);
    String? seenRange;
    var honorRange = true;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('shaghal-dl-test');
      seenRange = null;
      honorRange = true;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        seenRange = request.headers.value(HttpHeaders.rangeHeader);
        final range = seenRange;
        if (honorRange && range != null) {
          final start = int.parse(
            RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
          );
          request.response.statusCode = 206;
          request.response.add(payload.sublist(start));
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    UpdateArtifact artifact() => UpdateArtifact(
      url: 'http://127.0.0.1:${server.port}/file.bin',
      sizeBytes: payload.length,
      sha256: shaOf(payload),
    );

    // flutter_test replaces HttpClient with a 400-returning mock; these
    // tests run a real loopback server, so restore the real client.
    Future<File> realDownload(UpdateArtifact a, File f) =>
        HttpOverrides.runWithHttpOverrides(
          () => downloadVerified(a, f),
          _RealHttpOverrides(),
        );

    test('resumes from an existing .part with a Range request', () async {
      final file = File('${dir.path}/file.bin');
      await File('${file.path}.part').writeAsBytes(payload.sublist(0, 4000));
      final out = await realDownload(artifact(), file);
      expect(seenRange, 'bytes=4000-');
      expect(await out.readAsBytes(), payload);
      expect(await File('${file.path}.part').exists(), isFalse);
    });

    test('restarts cleanly when the server ignores Range', () async {
      honorRange = false;
      final file = File('${dir.path}/file.bin');
      await File('${file.path}.part').writeAsBytes(payload.sublist(0, 4000));
      final out = await realDownload(artifact(), file);
      expect(await out.readAsBytes(), payload);
    });

    test('hash mismatch deletes the partial and throws', () async {
      final file = File('${dir.path}/file.bin');
      final bad = UpdateArtifact(
        url: artifact().url,
        sizeBytes: payload.length,
        sha256: hash('f'),
      );
      await expectLater(
        realDownload(bad, file),
        throwsA(
          isA<UpdateFailure>().having((e) => e.code, 'code', 'hash-mismatch'),
        ),
      );
      expect(await file.exists(), isFalse);
      expect(await File('${file.path}.part').exists(), isFalse);
    });
  });

  group('update card states', () {
    Future<void> pumpCard(
      WidgetTester tester,
      FakeActions actions, {
      bool arabic = true,
    }) async {
      tester.view.physicalSize = const Size(1080, 2460);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            langChoiceProvider.overrideWith(
              () => _FixedLang(arabic ? LangChoice.ar : LangChoice.en),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Directionality(
              textDirection: arabic ? TextDirection.rtl : TextDirection.ltr,
              child: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [UpdateSettingsGroup(actions: actions)],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('Arabic: check -> available (patch) -> ready -> install', (
      tester,
    ) async {
      final actions = FakeActions();
      await pumpCard(tester, actions);
      expect(find.text('التحديثات'), findsOneWidget);
      await tester.tap(find.text('التحقق من التحديثات'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('متاح إصدار 2.1.0'), findsOneWidget);
      expect(find.textContaining('تحديث صغير (باتش)'), findsOneWidget);
      await tester.tap(find.text('تنزيل التحديث'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('التحديث جاهز'), findsOneWidget);
      await tester.tap(find.text('تثبيت'));
      await tester.pump();
      expect(actions.installCalled, isTrue);
    });

    testWidgets('Arabic: up to date state', (tester) async {
      final actions = FakeActions()..upToDate = true;
      await pumpCard(tester, actions);
      await tester.tap(find.text('التحقق من التحديثات'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('أحدث إصدار'), findsOneWidget);
    });

    testWidgets('Arabic: failure is honest + retry', (tester) async {
      final actions = FakeActions()..failCode = 'http-404';
      await pumpCard(tester, actions);
      await tester.tap(find.text('التحقق من التحديثات'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('ما قدرناش نتحقق'), findsOneWidget);
      expect(find.text('حاول تاني'), findsOneWidget);
    });

    testWidgets('English LTR: check -> full download -> ready', (tester) async {
      final actions = FakeActions()..patch = false;
      await pumpCard(tester, actions, arabic: false);
      expect(find.text('Updates'), findsOneWidget);
      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Version 2.1.0'), findsOneWidget);
      expect(find.textContaining('Full download'), findsOneWidget);
      await tester.tap(find.text('Download update'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('ready and verified'), findsOneWidget);
      final direction = Directionality.of(tester.element(find.text('Updates')));
      expect(direction, TextDirection.ltr);
    });
  });
}

class FakeActions implements UpdateActions {
  bool upToDate = false;
  bool patch = true;
  String? failCode;
  bool installCalled = false;

  @override
  Future<UpdateCheck> check() async {
    if (failCode != null) throw UpdateFailure(failCode!);
    final m = manifest(withPatch: patch);
    return UpdateCheck(
      manifest: m,
      installed: installedInfo,
      plan: planUpdate(
        m,
        installedVersionCode: upToDate ? 2003 : 2002,
        deviceAbis: ['arm64-v8a'],
      ),
    );
  }

  static const installedInfo = installed;

  @override
  Future<File> download(
    UpdateCheck check, {
    void Function(int received, int total)? onProgress,
    void Function(String code)? onFallback,
  }) async {
    onProgress?.call(50, 100);
    onProgress?.call(100, 100);
    return File('/tmp/shaghal-fake-update.apk');
  }

  @override
  Future<bool> canInstall() async => true;

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<void> install(File apk) async {
    installCalled = true;
  }
}

class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

class _FixedLang extends LangChoiceNotifier {
  _FixedLang(this.choice);
  final LangChoice choice;
  @override
  LangChoice build() => choice;
}
