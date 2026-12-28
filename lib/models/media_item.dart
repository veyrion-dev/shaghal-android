import 'package:path/path.dart' as p;

class MediaItem {
  const MediaItem({
    required this.path,
    required this.folder,
    required this.modified,
    required this.size,
    required this.isVideo,
    this.fromDevice = false,
    this.mediaId,
    this.durationMs,
  });

  final String path;

  /// مسار الفولدر نسبةً لجذر المكتبة (لملفات التطبيق) أو نسبةً لجذر
  /// تخزين الجهاز (لملفات الجهاز المكتشفة تلقائياً). فاضي = الرئيسي.
  final String folder;
  final DateTime modified;
  final int size;
  final bool isVideo;

  /// true = الملف اكتُشف تلقائياً من مكتبة الجهاز (MediaStore) ومش
  /// موجود جوّه فولدر التطبيق. ملفات الجهاز ما بتتنقلش من جوّه
  /// التطبيق، وحذفها بيتم بطلب حذف نظامي (MediaStore) مش حذف مباشر.
  final bool fromDevice;

  /// رقم الملف في MediaStore (لملفات الجهاز بس) — بيُستخدم في الحذف.
  final int? mediaId;

  /// مدة الملف بالملي ثانية لو معروفة من MediaStore.
  final int? durationMs;

  String get name => p.basenameWithoutExtension(path);
  String get ext => p.extension(path).replaceFirst('.', '').toUpperCase();
}

class MediaSection {
  const MediaSection(this.title, this.items);
  final String title;
  final List<MediaItem> items;
}
