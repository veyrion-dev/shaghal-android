import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/media_formats.dart';
import '../models/media_item.dart';

/// اكتشاف ملفات الجهاز تلقائياً (MediaStore) ودمجها مع مكتبة التطبيق.
///
/// الاستعلام نفسه بيتم في MainActivity (Kotlin) على خيط IO ويرجع
/// صفوفاً مدمجة في نداء واحد — مكتبة فيها آلاف الملفات بتعدي كقائمة
/// خرائط واحدة من غير أي stat لكل ملف. هنا بنحوّل الصفوف لعناصر
/// مكتبة وبندمجها مع ملفات فولدر التطبيق من غير تكرار.

const _channel = MethodChannel('dev.ahmed.shaghal/native');

/// حالة إذن الوصول لملفات الجهاز، منفصلة للصوت والفيديو لأن
/// أندرويد 13+ بيفصلهم، وأندرويد 14 بيضيف وصولاً جزئياً للفيديو.
class MediaPermissionStatus {
  const MediaPermissionStatus({
    required this.audio,
    required this.video,
    this.partialVideo = false,
    this.known = true,
  });

  /// لسه ما سألناش النظام (أو القناة مش متاحة، زي الاختبارات).
  static const unknown = MediaPermissionStatus(
    audio: false,
    video: false,
    known: false,
  );

  final bool audio;
  final bool video;

  /// أندرويد 14+: المستخدم اختار فيديوهات معينة بس
  /// (READ_MEDIA_VISUAL_USER_SELECTED) بدل الوصول الكامل.
  final bool partialVideo;

  /// false = الحالة لسه ما اتعرفتش، فما نظهرش بطاقة الإذن لحد ما نعرف.
  final bool known;

  bool get allGranted => audio && video;
  bool get anyGranted => audio || video || partialVideo;

  /// هل نعرض بطاقة شرح الإذن؟ بس لما نعرف الحالة فعلاً وفيه نوع
  /// لسه مش مأذون (الصوت أو الفيديو الكامل).
  bool get showCard => known && !allGranted;

  factory MediaPermissionStatus.fromMap(Map<dynamic, dynamic> m) =>
      MediaPermissionStatus(
        audio: m['audio'] == true,
        video: m['video'] == true,
        partialVideo: m['partialVideo'] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is MediaPermissionStatus &&
      other.audio == audio &&
      other.video == video &&
      other.partialVideo == partialVideo &&
      other.known == known;

  @override
  int get hashCode => Object.hash(audio, video, partialVideo, known);
}

class DeviceMedia {
  DeviceMedia._();

  /// حالة الإذن الحالية من غير ما نظهر أي حوار نظام.
  static Future<MediaPermissionStatus> checkPermission() async {
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>(
        'checkMediaPermission',
      );
      if (m == null) return MediaPermissionStatus.unknown;
      return MediaPermissionStatus.fromMap(m);
    } catch (_) {
      return MediaPermissionStatus.unknown;
    }
  }

  /// يطلب الإذن من النظام (حوار أندرويد) ويرجع الحالة بعد اختيار
  /// المستخدم. ما بيتناداش إلا لما المستخدم يدوس زرار البطاقة.
  static Future<MediaPermissionStatus> requestPermission() async {
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>(
        'requestMediaPermission',
      );
      if (m == null) return await checkPermission();
      return MediaPermissionStatus.fromMap(m);
    } catch (_) {
      return checkPermission();
    }
  }

  /// يفتح صفحة إعدادات التطبيق في النظام (لو الإذن اترفض نهائياً).
  static Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod('openAppSettings');
    } catch (_) {}
  }

  /// كل ملفات الصوت والفيديو على الجهاز من MediaStore، مقسومة حسب
  /// النوع أصلاً (استعلام للفيديو واستعلام للصوت). النوع اللي إذنه
  /// مش ممنوح ما بيتسألش عنه. أي خطأ في نوع ما بيوقعش التاني ولا
  /// مكتبة التطبيق.
  static Future<List<MediaItem>> scanDeviceMedia(
    MediaPermissionStatus permission,
  ) async {
    final out = <MediaItem>[];
    if (permission.video || permission.partialVideo) {
      out.addAll(await _query(isVideo: true));
    }
    if (permission.audio) {
      out.addAll(await _query(isVideo: false));
    }
    return out;
  }

  static Future<List<MediaItem>> _query({required bool isVideo}) async {
    try {
      final rows = await _channel.invokeListMethod<dynamic>('queryMediaStore', {
        'isVideo': isVideo,
      });
      if (rows == null) return const [];
      return parseMediaStoreRows(rows, isVideo: isVideo);
    } catch (_) {
      return const [];
    }
  }

  /// حذف ملف جهاز بطلب حذف نظامي (MediaStore.createDeleteRequest
  /// على أندرويد 11+؛ النظام بيطلب تأكيد المستخدم). بيرجع true بس
  /// لو الحذف تم فعلاً.
  static Future<bool> deleteDeviceMedia(MediaItem item) async {
    try {
      final ok = await _channel.invokeMethod<bool>('deleteMedia', {
        'id': item.mediaId,
        'isVideo': item.isVideo,
        'path': item.path,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// جذور تخزين أندرويد المعروفة؛ الفولدر بيتحسب نسبةً ليها عشان
/// «DCIM/Camera» تظهر بنفس بنيتها المتداخلة زي مدير الملفات.
const _storageRoots = [
  '/storage/emulated/0',
  '/storage/self/primary',
  '/sdcard',
];

/// فولدر الملف نسبةً لجذر التخزين، أو اسم فولدره الأب بس لو المسار
/// برّه الجذور المعروفة (كارت خارجي مثلاً: /storage/XXXX-XXXX/Music
/// ← Music). فاضي = الملف في جذر التخزين نفسه.
String deviceFolderFor(String path) {
  final dir = p.dirname(path);
  for (final root in _storageRoots) {
    if (dir == root) return '';
    if (dir.startsWith('$root/')) return dir.substring(root.length + 1);
  }
  // كارت خارجي أو مسار غير معتاد: شيل أول جزأين (/storage/<volume>)
  final parts = p.split(dir);
  if (parts.length > 3 && parts[1] == 'storage') {
    return p.joinAll(parts.sublist(3));
  }
  return p.basename(dir);
}

/// تحويل صفوف MediaStore (خرائط من القناة الأصلية) لعناصر مكتبة.
/// الصفوف الناقصة أو اللي امتدادها مش ميديا معروفة بتتخطى بهدوء.
/// النوع بييجي من الاستعلام نفسه (فيديو/صوت) مش من الامتداد، فحتى
/// ملف بامتداد غريب النظام مصنّفه فيديو بيظهر في تاب الفيديو.
List<MediaItem> parseMediaStoreRows(
  List<dynamic> rows, {
  required bool isVideo,
}) {
  final items = <MediaItem>[];
  for (final row in rows) {
    if (row is! Map) continue;
    final path = (row['path'] as String?)?.trim() ?? '';
    if (path.isEmpty) continue;
    // ملفات مخفية أو في فولدرات مخفية ما بتظهرش (زي مسح فولدر التطبيق).
    if (p.split(path).any((seg) => seg.startsWith('.') && seg.length > 1)) {
      continue;
    }
    // فولدر التطبيق نفسه بيتمسح من القرص؛ ملفاته اللي MediaStore
    // يعرفها هتتدمج وتتشال بالتكرار في mergeLibraryItems، لكن
    // ملفات التحميلات/المحوّل جوّه Shaghal/Downloads لازم تفضل
    // بفولدرها النسبي «Downloads» مش بمسار الجهاز الطويل، فبنسيب
    // نسخة القرص تكسب في الدمج.
    final size = (row['size'] as num?)?.toInt() ?? 0;
    final modifiedSec = (row['modified'] as num?)?.toInt() ?? 0;
    final addedSec = (row['added'] as num?)?.toInt() ?? 0;
    final stamp = modifiedSec > 0 ? modifiedSec : addedSec;
    items.add(
      MediaItem(
        path: path,
        folder: deviceFolderFor(path),
        modified: stamp > 0
            ? DateTime.fromMillisecondsSinceEpoch(stamp * 1000)
            : DateTime.fromMillisecondsSinceEpoch(0),
        size: size,
        isVideo: isVideo,
        fromDevice: true,
        mediaId: (row['id'] as num?)?.toInt(),
        durationMs: (row['duration'] as num?)?.toInt(),
      ),
    );
  }
  return items;
}

/// دمج ملفات فولدر التطبيق مع ملفات الجهاز من غير تكرار: نفس
/// المسار المطلق بيظهر مرة واحدة، ونسخة فولدر التطبيق تكسب (عشان
/// فولدرها النسبي «Downloads» واسم الفنان يفضلوا زي ما هما).
/// المقارنة بمسار مُطبّع (من غير // أو ./) وحساسية حالة الأحرف
/// زي نظام ملفات أندرويد بالظبط.
List<MediaItem> mergeLibraryItems(
  List<MediaItem> appItems,
  List<MediaItem> deviceItems,
) {
  String key(String path) => p.normalize(path);
  final seen = <String>{};
  final out = <MediaItem>[];
  for (final item in appItems) {
    if (seen.add(key(item.path))) out.add(item);
  }
  for (final item in deviceItems) {
    if (seen.add(key(item.path))) out.add(item);
  }
  return out;
}

/// تقسيم صارم حسب النوع: تاب الفيديو فيديو بس، تاب المزيكا صوت
/// بس، والمفضلة من النوعين. دي نفس القاعدة اللي الواجهة بتطبقها،
/// مكشوفة هنا عشان تتختبر على مكتبة مخلوطة.
({List<MediaItem> audio, List<MediaItem> video}) splitByKind(
  List<MediaItem> all,
) {
  final audio = <MediaItem>[];
  final video = <MediaItem>[];
  for (final item in all) {
    (item.isVideo ? video : audio).add(item);
  }
  return (audio: audio, video: video);
}

/// هل الامتداد ده ميديا معروفة عندنا؟ (للفلترة الاحتياطية بس —
/// تصنيف MediaStore هو الأساس في ملفات الجهاز.)
bool isKnownMediaPath(String path) => MediaFormats.isVideo(path) != null;

/// للاختبارات: تحويل صف واحد.
@visibleForTesting
MediaItem? parseMediaStoreRow(Map<dynamic, dynamic> row, bool isVideo) {
  final items = parseMediaStoreRows([row], isVideo: isVideo);
  return items.isEmpty ? null : items.first;
}
