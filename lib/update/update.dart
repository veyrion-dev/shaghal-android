/// Manual, user-initiated delta updates (ApkDiffPatch) — Ahmed's usual
/// update system, same pattern as Sarfti.
///
/// Nothing here runs until Ahmed taps "check for updates" in Settings.
/// The manifest is a JSON file published as a GitHub Release asset; it
/// lists, per ABI, the full APK and (when available) a small patch from
/// the previous release APK of the same ABI. A patch is only used when
/// it matches the installed versionCode and ABI exactly, its SHA-256
/// verifies, and the reconstructed APK's SHA-256, package name,
/// versionCode and signing certificate all match the manifest and the
/// installed app. Every failure falls back to downloading the full
/// APK, verified the same way before the system installer is offered.
/// Verification failure never installs and never touches the working
/// installed copy. Nothing is installed silently.
///
/// The channel below is embedded (the user never pastes a link). It
/// resolves once the first GitHub Release carrying update.json is
/// published; before that a check honestly fails with an HTTP error.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const String kUpdateManifestUrl =
    'https://github.com/veyrion-dev/shaghal-android/releases/latest/download/update.json';

/// Current release identity; keep in step with pubspec.yaml.
const String kCurrentVersionName = '1.0.0';
const int kCurrentVersionCode = 1;

class UpdateArtifact {
  const UpdateArtifact({
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String url;
  final int sizeBytes;
  final String sha256;

  factory UpdateArtifact.fromJson(Map<String, dynamic> j) {
    final url = j['url'] as String? ?? '';
    final size = (j['size'] as num?)?.toInt() ?? 0;
    final hash = (j['sha256'] as String? ?? '').toLowerCase();
    if (!url.startsWith('https://') ||
        size <= 0 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FormatException('invalid update artifact');
    }
    return UpdateArtifact(url: url, sizeBytes: size, sha256: hash);
  }
}

class AbiUpdate {
  const AbiUpdate({
    required this.abi,
    required this.versionCode,
    required this.fullApk,
    this.patch,
    this.patchFromVersionCode,
  });

  final String abi;

  /// versionCode of this ABI's split APK (Flutter encodes the ABI in
  /// the thousands digit, e.g. arm64-v8a 2.0.0+2 -> 2002).
  final int versionCode;
  final UpdateArtifact fullApk;

  /// Delta patch from [patchFromVersionCode] (same ABI) to this release.
  final UpdateArtifact? patch;
  final int? patchFromVersionCode;
}

class UpdateManifest {
  const UpdateManifest({
    required this.versionName,
    required this.minSupportedVersionCode,
    required this.notesAr,
    required this.notesEn,
    required this.abis,
    this.packageName = '',
  });

  final String versionName;

  /// Installs older than this must take the full APK (no patch path).
  final int minSupportedVersionCode;
  final String notesAr;
  final String notesEn;
  final Map<String, AbiUpdate> abis;

  /// Expected applicationId when the manifest carries one.
  final String packageName;

  factory UpdateManifest.fromJson(Map<String, dynamic> j) {
    // Sarfti contract used "version"; Shaghal publishes "versionName"
    // and accepts either so manifests stay interchangeable.
    final version =
        (j['versionName'] as String?) ?? (j['version'] as String?) ?? '';
    final rawAbis = j['abis'];
    if (version.isEmpty || rawAbis is! Map) {
      throw const FormatException('invalid update manifest');
    }
    final abis = <String, AbiUpdate>{};
    rawAbis.forEach((key, value) {
      if (value is! Map) throw const FormatException('invalid abi entry');
      final entry = value.cast<String, dynamic>();
      final versionCode = (entry['versionCode'] as num?)?.toInt() ?? 0;
      if (versionCode <= 0 || entry['fullApk'] is! Map) {
        throw const FormatException('invalid abi entry');
      }
      final patchJson = entry['patch'];
      abis['$key'] = AbiUpdate(
        abi: '$key',
        versionCode: versionCode,
        fullApk: UpdateArtifact.fromJson(
          (entry['fullApk'] as Map).cast<String, dynamic>(),
        ),
        patch: patchJson is Map
            ? UpdateArtifact.fromJson(patchJson.cast<String, dynamic>())
            : null,
        patchFromVersionCode: (entry['patchFromVersionCode'] as num?)?.toInt(),
      );
    });
    if (abis.isEmpty) throw const FormatException('manifest has no abis');
    final notes = j['releaseNotes'];
    return UpdateManifest(
      versionName: version,
      minSupportedVersionCode:
          (j['minSupportedVersionCode'] as num?)?.toInt() ?? 0,
      notesAr: notes is Map ? '${notes['ar'] ?? ''}' : '',
      notesEn: notes is Map ? '${notes['en'] ?? ''}' : '',
      abis: abis,
      packageName: j['package'] as String? ?? '',
    );
  }

  static UpdateManifest parse(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw const FormatException('invalid manifest');
    return UpdateManifest.fromJson(decoded.cast<String, dynamic>());
  }
}

/// Compares dotted version names ("2.1.0" vs "2.0.9"). Non-numeric
/// suffixes are ignored per segment. Returns <0, 0 or >0.
int compareVersionNames(String a, String b) {
  List<int> parts(String v) => v
      .split('.')
      .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9].*$'), '')) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

enum UpdatePlanKind { upToDate, patch, full }

class UpdatePlan {
  const UpdatePlan(this.kind, {this.abiUpdate, this.reason = ''});
  final UpdatePlanKind kind;
  final AbiUpdate? abiUpdate;

  /// Machine-readable reason a patch was not chosen (for messages/tests).
  final String reason;
}

/// Chooses patch vs full APK. [deviceAbis] is the device's supported ABI
/// list in preference order; the first ABI present in the manifest wins.
/// A patch requires an exact installed-versionCode and ABI match.
UpdatePlan planUpdate(
  UpdateManifest manifest, {
  required int installedVersionCode,
  required List<String> deviceAbis,
}) {
  AbiUpdate? chosen;
  for (final abi in deviceAbis) {
    chosen = manifest.abis[abi];
    if (chosen != null) break;
  }
  if (chosen == null) {
    return const UpdatePlan(UpdatePlanKind.full, reason: 'no-matching-abi');
  }
  if (chosen.versionCode <= installedVersionCode) {
    return UpdatePlan(
      UpdatePlanKind.upToDate,
      abiUpdate: chosen,
      reason: 'not-newer',
    );
  }
  if (installedVersionCode < manifest.minSupportedVersionCode) {
    return UpdatePlan(
      UpdatePlanKind.full,
      abiUpdate: chosen,
      reason: 'below-min-supported',
    );
  }
  if (chosen.patch == null || chosen.patchFromVersionCode == null) {
    return UpdatePlan(
      UpdatePlanKind.full,
      abiUpdate: chosen,
      reason: 'no-patch',
    );
  }
  if (chosen.patchFromVersionCode != installedVersionCode) {
    return UpdatePlan(
      UpdatePlanKind.full,
      abiUpdate: chosen,
      reason: 'patch-version-mismatch',
    );
  }
  return UpdatePlan(UpdatePlanKind.patch, abiUpdate: chosen);
}

class InstalledInfo {
  const InstalledInfo({
    required this.packageName,
    required this.versionCode,
    required this.abis,
    required this.sourceDir,
    required this.certSha256,
  });

  final String packageName;
  final int versionCode;
  final List<String> abis;
  final String sourceDir;
  final String certSha256;
}

/// Platform side of the updater; injectable so the whole pipeline is
/// testable against fakes (fallback, verification failures).
abstract class UpdatePlatformApi {
  Future<InstalledInfo> installedInfo();

  /// Applies an ApkDiffPatch patch natively. Returns 0 on success.
  /// Throws [PlatformException] when the native patch library is not
  /// bundled in this build; callers fall back to the full APK.
  Future<int> patchApk({
    required String oldApkPath,
    required String patchPath,
    required String outPath,
  });

  /// Package name, versionCode and signing-cert SHA-256 of an APK file,
  /// read without installing it.
  Future<InstalledInfo> inspectApk(String path);

  Future<bool> canInstall();
  Future<void> openInstallSettings();

  /// Hands a verified APK to the system installer (user confirms there).
  Future<void> installApk(String path);

  Future<int> freeBytes();
}

/// MethodChannel implementation (MainActivity, dev.ahmed.shaghal/update).
class UpdatePlatform implements UpdatePlatformApi {
  const UpdatePlatform();

  static const _channel = MethodChannel('dev.ahmed.shaghal/update');

  InstalledInfo _fromMap(Map<String, Object?> r, String sourceDir) =>
      InstalledInfo(
        packageName: r['packageName'] as String? ?? '',
        versionCode: (r['versionCode'] as num?)?.toInt() ?? 0,
        abis: (r['abis'] as List?)?.map((e) => '$e').toList() ?? const [],
        sourceDir: r['sourceDir'] as String? ?? sourceDir,
        certSha256: (r['certSha256'] as String? ?? '').toLowerCase(),
      );

  @override
  Future<InstalledInfo> installedInfo() async {
    final r = await _channel.invokeMapMethod<String, Object?>('installedInfo');
    if (r == null) throw StateError('installedInfo unavailable');
    return _fromMap(r, '');
  }

  @override
  Future<int> patchApk({
    required String oldApkPath,
    required String patchPath,
    required String outPath,
  }) async {
    final code = await _channel.invokeMethod<int>('patchApk', {
      'oldApkPath': oldApkPath,
      'patchPath': patchPath,
      'outPath': outPath,
    });
    return code ?? -1;
  }

  @override
  Future<InstalledInfo> inspectApk(String path) async {
    final r = await _channel.invokeMapMethod<String, Object?>('inspectApk', {
      'path': path,
    });
    if (r == null) throw StateError('inspectApk unavailable');
    return _fromMap(r, path);
  }

  @override
  Future<bool> canInstall() async =>
      await _channel.invokeMethod<bool>('canInstall') ?? false;

  @override
  Future<void> openInstallSettings() =>
      _channel.invokeMethod<void>('openInstallSettings');

  @override
  Future<void> installApk(String path) =>
      _channel.invokeMethod<void>('installApk', {'path': path});

  @override
  Future<int> freeBytes() async =>
      await _channel.invokeMethod<int>('freeBytes') ?? 0;
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.code);
  final String code;
  @override
  String toString() => 'UpdateFailure($code)';
}

Future<String> sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

/// Downloads [artifact] to [file], resuming a previous partial download
/// (`<file>.part`) with an HTTP Range request when the server allows
/// it, then verifies exact size + SHA-256 before renaming into place.
///
/// A network failure keeps the `.part` file so the next attempt resumes
/// instead of restarting (Ahmed's internet is limited). A size/hash
/// mismatch deletes the partial: corrupt bytes are never resumed from
/// and never installed.
Future<File> downloadVerified(
  UpdateArtifact artifact,
  File file, {
  void Function(int received, int total)? onProgress,
  HttpClient Function()? clientFactory,
}) async {
  final part = File('${file.path}.part');
  await part.parent.create(recursive: true);
  var existing = await part.exists() ? await part.length() : 0;
  if (existing > artifact.sizeBytes) {
    await part.delete();
    existing = 0;
  }
  if (existing == artifact.sizeBytes && existing > 0) {
    if (await sha256OfFile(part) == artifact.sha256) {
      onProgress?.call(existing, artifact.sizeBytes);
      return await part.rename(file.path);
    }
    await part.delete();
    existing = 0;
  }

  final client = (clientFactory?.call() ?? HttpClient())
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'Shaghal-Updater';
  try {
    final request = await client.getUrl(Uri.parse(artifact.url));
    if (existing > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
    }
    final response = await request.close();
    final resumed = existing > 0 && response.statusCode == 206;
    if (response.statusCode != 200 && !resumed) {
      throw UpdateFailure('http-${response.statusCode}');
    }
    var received = resumed ? existing : 0;
    final sink = part.openWrite(
      mode: resumed ? FileMode.append : FileMode.write,
    );
    try {
      await for (final chunk in response) {
        received += chunk.length;
        if (received > artifact.sizeBytes) {
          throw const UpdateFailure('size-mismatch');
        }
        sink.add(chunk);
        onProgress?.call(received, artifact.sizeBytes);
      }
    } finally {
      await sink.close();
    }
    if (received != artifact.sizeBytes) {
      // Short read: keep the .part for a later resume.
      throw const UpdateFailure('network');
    }
    if (await sha256OfFile(part) != artifact.sha256) {
      await part.delete();
      throw const UpdateFailure('hash-mismatch');
    }
    return await part.rename(file.path);
  } on UpdateFailure catch (e) {
    if (e.code == 'size-mismatch' && await part.exists()) {
      await part.delete();
    }
    rethrow;
  } finally {
    client.close(force: true);
  }
}

Future<UpdateManifest> fetchManifest(
  String url, {
  HttpClient Function()? clientFactory,
}) async {
  final client = (clientFactory?.call() ?? HttpClient())
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'Shaghal-Updater';
  try {
    final request = await client.getUrl(Uri.parse(url));
    final response = await request.close();
    if (response.statusCode != 200) {
      throw UpdateFailure('http-${response.statusCode}');
    }
    final text = await response.transform(utf8.decoder).join();
    if (text.length > 1024 * 1024) {
      throw const UpdateFailure('manifest-too-large');
    }
    return UpdateManifest.parse(text);
  } on FormatException {
    throw const UpdateFailure('bad-manifest');
  } finally {
    client.close(force: true);
  }
}

/// Verifies a candidate APK against the manifest entry and the installed
/// app: SHA-256, package name, versionCode, signing certificate.
Future<void> verifyCandidateApk(
  File file,
  AbiUpdate entry,
  InstalledInfo installed, {
  UpdatePlatformApi platform = const UpdatePlatform(),
  String expectedPackage = '',
}) async {
  if (await sha256OfFile(file) != entry.fullApk.sha256) {
    throw const UpdateFailure('hash-mismatch');
  }
  final info = await platform.inspectApk(file.path);
  if (info.packageName != installed.packageName ||
      (expectedPackage.isNotEmpty && info.packageName != expectedPackage)) {
    throw const UpdateFailure('package-mismatch');
  }
  if (info.versionCode != entry.versionCode) {
    throw const UpdateFailure('version-mismatch');
  }
  if (info.certSha256.isEmpty || info.certSha256 != installed.certSha256) {
    throw const UpdateFailure('signature-mismatch');
  }
}

typedef ArtifactDownloader = Future<File> Function(
  UpdateArtifact artifact,
  File file, {
  void Function(int received, int total)? onProgress,
});

/// Runs the download/reconstruct/verify pipeline for [plan] and returns
/// the verified APK ready for the system installer. A patch plan that
/// fails at any step (download, native patch, hash/package/version/
/// signature verification) transparently retries as a full download;
/// [onFallback] is notified with the failure code so the UI can explain.
/// The installed app is never touched by a failed attempt.
Future<File> prepareUpdateApk(
  UpdatePlan plan,
  InstalledInfo installed, {
  void Function(int received, int total)? onProgress,
  void Function(String code)? onFallback,
  UpdatePlatformApi platform = const UpdatePlatform(),
  Directory? directory,
  ArtifactDownloader downloader = downloadVerified,
  String expectedPackage = '',
}) async {
  final entry = plan.abiUpdate;
  if (entry == null || plan.kind == UpdatePlanKind.upToDate) {
    throw const UpdateFailure('nothing-to-install');
  }
  final dir =
      directory ??
      Directory('${(await getApplicationSupportDirectory()).path}/updates');
  await dir.create(recursive: true);
  final outFile = File('${dir.path}/shaghal-${entry.abi}.apk');

  final free = await platform.freeBytes();
  if (free > 0 && free < entry.fullApk.sizeBytes * 2) {
    throw const UpdateFailure('low-storage');
  }

  if (plan.kind == UpdatePlanKind.patch && entry.patch != null) {
    try {
      final patchFile = File('${dir.path}/shaghal-${entry.abi}.patch');
      await downloader(entry.patch!, patchFile, onProgress: onProgress);
      final code = await platform.patchApk(
        oldApkPath: installed.sourceDir,
        patchPath: patchFile.path,
        outPath: outFile.path,
      );
      if (code != 0) throw UpdateFailure('patch-failed-$code');
      await verifyCandidateApk(
        outFile,
        entry,
        installed,
        platform: platform,
        expectedPackage: expectedPackage,
      );
      return outFile;
    } on UpdateFailure catch (e) {
      onFallback?.call(e.code);
    } on PlatformException catch (e) {
      onFallback?.call(e.code);
    } on SocketException {
      onFallback?.call('network');
    }
    if (await outFile.exists()) await outFile.delete();
  }

  await downloader(entry.fullApk, outFile, onProgress: onProgress);
  await verifyCandidateApk(
    outFile,
    entry,
    installed,
    platform: platform,
    expectedPackage: expectedPackage,
  );
  return outFile;
}

/// Result of one manual check, handed from the service to the UI.
class UpdateCheck {
  const UpdateCheck({
    required this.manifest,
    required this.plan,
    required this.installed,
  });
  final UpdateManifest manifest;
  final UpdatePlan plan;
  final InstalledInfo installed;
}

/// Injectable update operations for the Settings UI (real by default,
/// fakes in widget tests so every state renders without a network).
abstract class UpdateActions {
  Future<UpdateCheck> check();
  Future<File> download(
    UpdateCheck check, {
    void Function(int received, int total)? onProgress,
    void Function(String code)? onFallback,
  });
  Future<bool> canInstall();
  Future<void> openInstallSettings();
  Future<void> install(File apk);
}

class RealUpdateActions implements UpdateActions {
  const RealUpdateActions({
    this.platform = const UpdatePlatform(),
    this.manifestUrl = kUpdateManifestUrl,
  });

  final UpdatePlatformApi platform;
  final String manifestUrl;

  @override
  Future<UpdateCheck> check() async {
    final installed = await platform.installedInfo();
    final manifest = await fetchManifest(manifestUrl);
    if (manifest.packageName.isNotEmpty &&
        manifest.packageName != installed.packageName) {
      throw const UpdateFailure('package-mismatch');
    }
    final plan = planUpdate(
      manifest,
      installedVersionCode: installed.versionCode,
      deviceAbis: installed.abis,
    );
    return UpdateCheck(manifest: manifest, plan: plan, installed: installed);
  }

  @override
  Future<File> download(
    UpdateCheck check, {
    void Function(int received, int total)? onProgress,
    void Function(String code)? onFallback,
  }) => prepareUpdateApk(
    check.plan,
    check.installed,
    onProgress: onProgress,
    onFallback: onFallback,
    platform: platform,
    expectedPackage: check.manifest.packageName,
  );

  @override
  Future<bool> canInstall() => platform.canInstall();

  @override
  Future<void> openInstallSettings() => platform.openInstallSettings();

  @override
  Future<void> install(File apk) => platform.installApk(apk.path);
}
