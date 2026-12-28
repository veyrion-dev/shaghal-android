import 'package:file_picker/file_picker.dart';

import '../core/media_formats.dart';
import 'picked_files.dart';

class ImportResult {
  const ImportResult(this.copied, this.skipped);
  final int copied;
  final int skipped;
}

/// يختار المستخدم ملفات (صوت/فيديو) وتتنسخ لمكتبة التطبيق.
/// Android: الملفات المختارة بتيجي content:// فبننسخها بالـstream.
Future<ImportResult> importFiles(String destRoot) async {
  final files = await FilePicker.pickFiles(type: FileType.any);
  if (files.isEmpty) return const ImportResult(0, 0);

  var copied = 0;
  var skipped = 0;
  for (final f in files) {
    if (MediaFormats.isVideo(f.name) == null) {
      skipped++;
      continue;
    }
    try {
      await copyPickedFile(f, destRoot);
      copied++;
    } catch (_) {
      skipped++;
    }
  }
  return ImportResult(copied, skipped);
}

/// يختار المستخدم فولدر كامل، وتتنسخ ملفات الميديا اللي فيه بنفس
/// هيكل الفولدرات. Android: الاختيار SAF tree URI والنسخ بيحصل
/// نيتيف في MainActivity (importTree).
Future<ImportResult> importFolder(String destRoot) async {
  final uri = await FilePicker.pickDirectory();
  if (uri == null) return const ImportResult(0, 0);
  final r = await importTree(
    uri,
    destRoot,
    extensions: {...MediaFormats.audio, ...MediaFormats.video},
  );
  return ImportResult(r.copied, r.skipped);
}
