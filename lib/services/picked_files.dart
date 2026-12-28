import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Android picker helpers. Under scoped storage a picked file/folder
/// arrives as a content:// URI, not a readable path, so anything the
/// app (or FFmpeg) needs as a real file is copied first: picked files
/// stream-copy into the cache, picked folders are walked natively
/// (MainActivity importTree) preserving their structure.

const _channel = MethodChannel('dev.ahmed.shaghal/native');

/// Copies a picked file into [destDir] (created if needed) under its
/// original name and returns the destination path. Streams, so large
/// media files never sit whole in memory.
Future<String> copyPickedFile(PlatformFile file, String destDir) async {
  await Directory(destDir).create(recursive: true);
  final dest = p.join(destDir, file.name);
  final sink = File(dest).openWrite();
  try {
    await sink.addStream(file.readAsByteStream());
    await sink.flush();
  } finally {
    await sink.close();
  }
  return dest;
}

/// Picks one file and copies it into the app cache, returning a real
/// path the rest of the app can read (folder cover / wallpaper).
Future<String?> pickSingleFileToCache({
  required FileType type,
  List<String>? allowedExtensions,
}) async {
  final files = await FilePicker.pickFiles(
    type: type,
    allowedExtensions: allowedExtensions,
  );
  if (files.isEmpty) return null;
  final cache = await getApplicationCacheDirectory();
  final dir = p.join(cache.path, 'picked');
  return copyPickedFile(files.first, dir);
}

class TreeImportResult {
  const TreeImportResult({
    required this.copied,
    required this.skipped,
    required this.rootName,
    required this.rootPath,
  });
  final int copied;
  final int skipped;
  final String rootName;
  final String rootPath;
}

/// Copies a SAF document tree ([uri] from FilePicker.pickDirectory)
/// into [destParent]/<folder name>/..., keeping subfolders. Only files
/// whose extension is in [extensions] are copied (empty = all).
Future<TreeImportResult> importTree(
  Uri uri,
  String destParent, {
  Set<String> extensions = const {},
}) async {
  await Directory(destParent).create(recursive: true);
  final res = await _channel.invokeMapMethod<String, dynamic>('importTree', {
    'uri': uri.toString(),
    'destParent': destParent,
    'extensions': extensions.toList(),
  });
  if (res == null) throw StateError('importTree returned nothing');
  return TreeImportResult(
    copied: (res['copied'] as num?)?.toInt() ?? 0,
    skipped: (res['skipped'] as num?)?.toInt() ?? 0,
    rootName: res['rootName'] as String? ?? '',
    rootPath: res['rootPath'] as String? ?? '',
  );
}
