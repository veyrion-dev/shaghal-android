import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_design/liquid_design.dart'
    show LiquidGlassService, LiquidGlassStyle;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/media_item.dart';
import '../services/device_media.dart';

export '../services/device_media.dart' show MediaPermissionStatus;
import '../services/importer.dart' as importer;
import '../services/importer.dart' show ImportResult;
import '../services/library_scanner.dart';
import '../services/thumbnails.dart';

// ───────────────────────── المكتبة ─────────────────────────

final libraryProvider = AsyncNotifierProvider<LibraryNotifier, List<MediaItem>>(
  LibraryNotifier.new,
);

class LibraryNotifier extends AsyncNotifier<List<MediaItem>> {
  @override
  Future<List<MediaItem>> build() => _scan();

  /// مسح المكتبة: ملفات فولدر التطبيق (من القرص، في isolate) +
  /// ملفات الجهاز المكتشفة تلقائياً من MediaStore لو الإذن ممنوح،
  /// مدموجين من غير تكرار. من غير إذن، مكتبة التطبيق بتشتغل عادي
  /// وبطاقة الشرح في الواجهة بتعرض طلب الإذن. التحديث (refresh)
  /// بيعيد الاستعلامين، فالملفات الجديدة على الجهاز بتظهر.
  Future<List<MediaItem>> _scan() async {
    final appItems = await compute(scanDirectory, await libraryRootPath());
    final permission = await DeviceMedia.checkPermission();
    ref.read(mediaPermissionProvider.notifier).setStatus(permission);
    if (!permission.anyGranted) return appItems;
    final deviceItems = await DeviceMedia.scanDeviceMedia(permission);
    if (deviceItems.isEmpty) return appItems;
    return mergeLibraryItems(appItems, deviceItems);
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(_scan);
  }

  Future<ImportResult> importFiles() async {
    final r = await importer.importFiles(await libraryRootPath());
    await refresh();
    return r;
  }

  Future<ImportResult> importFolder() async {
    final r = await importer.importFolder(await libraryRootPath());
    await refresh();
    return r;
  }

  /// يضيف ملفات جوّه فولدر معيّن (مسار نسبي من جذر المكتبة).
  Future<ImportResult> importFilesInto(String relFolder) async {
    final root = await libraryRootPath();
    final r = await importer.importFiles(p.join(root, relFolder));
    await refresh();
    return r;
  }

  /// ينشئ فولدر جديد داخل المكتبة (أو داخل فولدر أب) ويحدّث القائمة.
  Future<String?> createFolder(String rawName, {String parent = ''}) async {
    final clean = rawName
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) return null;
    final root = await libraryRootPath();
    final rel = parent.isEmpty ? clean : p.join(parent, clean);
    await Directory(p.join(root, rel)).create(recursive: true);
    await refresh();
    return rel;
  }

  /// يحذف فولدر فارغ من الجهاز.
  Future<bool> deleteEmptyFolder(String relFolder) async {
    if (relFolder.isEmpty || isDownloadsFolder(relFolder)) return false;
    final root = await libraryRootPath();
    final dir = Directory(p.join(root, relFolder));
    if (!await dir.exists()) return false;
    try {
      await dir.delete(recursive: false);
      await ref.read(folderIconsProvider.notifier).removeFolder(relFolder);
      await refresh();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// يحذف ملف نهائياً من الجهاز ويحدّث الحالة والمفضلة والمشغّل فوراً.
  /// ملفات الجهاز (MediaStore) حذفها بطلب نظامي بيأكده المستخدم؛
  /// بيرجع false لو الحذف ما تمش (رفض التأكيد أو خطأ) وساعتها
  /// الحالة ما بتتلمسش.
  Future<bool> deleteItem(MediaItem item) async {
    if (item.fromDevice) {
      final ok = await DeviceMedia.deleteDeviceMedia(item);
      if (!ok) return false;
    } else {
      try {
        final f = File(item.path);
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        return false;
      }
    }
    await ref.read(playerProvider).onFileDeleted(item.path);
    await ref.read(favoritesProvider.notifier).removeKey(favKey(item));
    final cur = state.value;
    if (cur != null) {
      state = AsyncData(cur.where((x) => x.path != item.path).toList());
    } else {
      await refresh();
    }
    return true;
  }

  /// ينقل ملف أو مجموعة ملفات إلى فولدر آخر ('' = المجلد الرئيسي).
  Future<int> moveItems(List<MediaItem> items, String destRelFolder) async {
    if (items.isEmpty) return 0;
    final root = await libraryRootPath();
    final destDir = destRelFolder.isEmpty ? root : p.join(root, destRelFolder);
    await Directory(destDir).create(recursive: true);

    var moved = 0;
    final updatedByOldPath = <String, MediaItem>{};

    for (final item in items) {
      // ملفات الجهاز برّه فولدر التطبيق: نقلها من جوّه التطبيق مش
      // متاح في التخزين المقيّد، فبنتخطاها بدل نسخ+حذف يسيب نسختين.
      if (item.fromDevice) continue;
      if (item.folder == destRelFolder) continue;
      final src = File(item.path);
      if (!await src.exists()) continue;

      final newPath = _uniqueMovePath(destDir, p.basename(item.path));
      try {
        await src.rename(newPath);
      } on FileSystemException {
        await src.copy(newPath);
        await src.delete();
      }

      final newItem = MediaItem(
        path: newPath,
        folder: destRelFolder,
        modified: item.modified,
        size: item.size,
        isVideo: item.isVideo,
      );
      updatedByOldPath[item.path] = newItem;
      await ref
          .read(favoritesProvider.notifier)
          .remapKey(favKey(item), favKey(newItem));
      await ref.read(playerProvider).onFileMoved(item.path, newItem);
      moved++;
    }

    if (moved > 0) {
      final cur = state.value;
      if (cur != null) {
        state = AsyncData([for (final x in cur) updatedByOldPath[x.path] ?? x]);
      } else {
        await refresh();
      }
    }
    return moved;
  }

  String _uniqueMovePath(String dir, String fileName) {
    final base = p.basenameWithoutExtension(fileName);
    final ext = p.extension(fileName);
    var candidate = p.join(dir, fileName);
    var n = 2;
    while (File(candidate).existsSync()) {
      candidate = p.join(dir, '$base ($n)$ext');
      n++;
    }
    return candidate;
  }
}

/// جذر المكتبة على أندرويد: فولدر Shaghal جوّه مجلد التطبيق الخارجي
/// (Android/data/dev.ahmed.shaghal/files/Shaghal) — بيظهر في مدير
/// الملفات من غير أي إذن تخزين، والمستخدم يقدر ينقل ملفاته بنفسه.
/// لو التخزين الخارجي مش متاح بنرجع لمجلد مستندات التطبيق الداخلي.
Future<String> libraryRootPath() async {
  Directory? base;
  try {
    base = await getExternalStorageDirectory();
  } catch (_) {}
  base ??= await getApplicationDocumentsDirectory();
  final root = p.join(base.path, 'Shaghal');
  Directory(root).createSync(recursive: true);
  final readme = File(p.join(root, 'README.txt'));
  if (!readme.existsSync()) {
    readme.writeAsStringSync(
      'Put your music and videos here (folders are kept). '
      'One folder per artist works best.\n'
      'حط أغانيك وفيديوهاتك هنا (الفولدرات بتتحفظ). '
      'فولدر لكل فنان هو الأحسن.\n',
    );
  }
  return root;
}

/// يجمع كل الفولدرات الموجودة داخل جذر المكتبة (بما فيها الفولدرات الفاضية).
Future<List<String>> listLibraryFolders() async {
  final root = await libraryRootPath();
  final out = <String>{};
  final pending = <Directory>[Directory(root)];
  while (pending.isNotEmpty) {
    final dir = pending.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final e in entries) {
      if (e is! Directory) continue;
      if (p.basename(e.path).startsWith('.')) continue;
      final rel = p.relative(e.path, from: root);
      if (rel != '.' && rel.isNotEmpty) out.add(rel);
      pending.add(e);
    }
  }
  return out.toList()..sort(naturalCompare);
}

// ───────────────────── إذن ملفات الجهاز ─────────────────────

/// حالة إذن الوصول لملفات الجهاز (صوت/فيديو). بتتحدّث مع كل مسح
/// مكتبة، وبطاقة الشرح في الواجهة بتظهر بس لما الحالة معروفة وفيه
/// نوع لسه مش مأذون. الإذن ما بيوقفش التطبيق أبداً: من غيره مكتبة
/// التطبيق (المستورد والمنزّل) بتشتغل عادي.
class MediaPermissionNotifier extends Notifier<MediaPermissionStatus> {
  @override
  MediaPermissionStatus build() => MediaPermissionStatus.unknown;

  void setStatus(MediaPermissionStatus status) {
    if (state != status) state = status;
  }

  /// المستخدم داس «اسمح» في بطاقة الشرح: حوار نظام، وبعده إعادة
  /// مسح فالملفات تظهر فوراً لو وافق.
  Future<void> request() async {
    final status = await DeviceMedia.requestPermission();
    setStatus(status);
    await ref.read(libraryProvider.notifier).refresh();
  }

  Future<void> openSettings() => DeviceMedia.openAppSettings();
}

final mediaPermissionProvider =
    NotifierProvider<MediaPermissionNotifier, MediaPermissionStatus>(
      MediaPermissionNotifier.new,
    );

// ───────────────────────── اللغة ─────────────────────────

enum AppLang { ar, en }

/// اختيار اللغة في الإعدادات: تلقائي (لغة الجهاز) / عربي / English.
/// بيطبّق فوراً وبيتحفظ بين التشغيلات (قاعدة أحمد العامة).
enum LangChoice { auto, ar, en }

AppLang resolveLang(LangChoice choice, {String? deviceLanguageCode}) {
  return switch (choice) {
    LangChoice.ar => AppLang.ar,
    LangChoice.en => AppLang.en,
    LangChoice.auto =>
      (deviceLanguageCode ?? Platform.localeName).toLowerCase().startsWith('ar')
          ? AppLang.ar
          : AppLang.en,
  };
}

class LangChoiceNotifier extends Notifier<LangChoice> {
  @override
  LangChoice build() {
    _load();
    return LangChoice.auto;
  }

  Future<File> _file() async {
    final d = await getApplicationSupportDirectory();
    await d.create(recursive: true);
    return File(p.join(d.path, 'lang.txt'));
  }

  Future<void> _load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        state = switch ((await f.readAsString()).trim()) {
          'ar' => LangChoice.ar,
          'en' => LangChoice.en,
          _ => LangChoice.auto,
        };
      }
    } catch (_) {}
  }

  Future<void> set(LangChoice choice) async {
    state = choice;
    try {
      await (await _file()).writeAsString(choice.name);
    } catch (_) {}
  }
}

final langChoiceProvider = NotifierProvider<LangChoiceNotifier, LangChoice>(
  LangChoiceNotifier.new,
);

/// اللغة الفعلية المعروضة (بعد حلّ «تلقائي» على لغة الجهاز).
final langProvider = Provider<AppLang>(
  (ref) => resolveLang(ref.watch(langChoiceProvider)),
);

/// ترجمة بسيطة: s.t('عربي', 'English').
class S {
  const S(this.lang);
  final AppLang lang;
  bool get ar => lang == AppLang.ar;
  String t(String arabic, String english) => ar ? arabic : english;
}

final stringsProvider = Provider<S>((ref) => S(ref.watch(langProvider)));

// ───────────────────────── المظهر ─────────────────────────

/// ملف إعدادات صغير (نص واحد) في مجلد التطبيق.
Future<File> _prefFile(String name) async {
  final d = await getApplicationSupportDirectory();
  await d.create(recursive: true);
  return File(p.join(d.path, name));
}

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    _load();
    return ThemeMode.dark;
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile('theme.txt');
      if (await f.exists()) {
        state = switch ((await f.readAsString()).trim()) {
          'light' => ThemeMode.light,
          'system' => ThemeMode.system,
          _ => ThemeMode.dark,
        };
      }
    } catch (_) {}
  }

  Future<void> set(ThemeMode m) async {
    state = m;
    try {
      await (await _prefFile('theme.txt')).writeAsString(m.name);
    } catch (_) {}
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

/// نمط الزجاج: شفاف (clear) أو عادي (regular). بيتحفظ ويتطبّق على كل الزجاج في التطبيق.
class GlassStyleNotifier extends Notifier<LiquidGlassStyle> {
  @override
  LiquidGlassStyle build() {
    _load();
    return LiquidGlassStyle.clear;
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile('glass.txt');
      if (await f.exists()) {
        final v = (await f.readAsString()).trim() == 'regular'
            ? LiquidGlassStyle.regular
            : LiquidGlassStyle.clear;
        state = v;
        LiquidGlassService.instance.setStyle(v);
      }
    } catch (_) {}
  }

  Future<void> set(LiquidGlassStyle v) async {
    state = v;
    LiquidGlassService.instance.setStyle(v);
    try {
      await (await _prefFile('glass.txt')).writeAsString(v.name);
    } catch (_) {}
  }
}

final glassStyleProvider =
    NotifierProvider<GlassStyleNotifier, LiquidGlassStyle>(
      GlassStyleNotifier.new,
    );

// ───────────────────────── الفرز والفلترة ─────────────────────────

const kDownloadsFolder = 'Downloads';

bool isDownloadsFolder(String folder) {
  final norm = folder.replaceAll('\\', '/');
  return norm == kDownloadsFolder || norm.startsWith('$kDownloadsFolder/');
}

enum SortMode { folder, date, name }

enum KindFilter { all, audio, video, download, converter, favorites, settings }

class SortModeNotifier extends Notifier<SortMode> {
  @override
  SortMode build() => SortMode.folder;
  void set(SortMode m) => state = m;
}

class KindFilterNotifier extends Notifier<KindFilter> {
  @override
  KindFilter build() => KindFilter.audio; // التابات: مزيكا / فيديو / مفضلة
  void set(KindFilter k) => state = k;
}

final sortModeProvider = NotifierProvider<SortModeNotifier, SortMode>(
  SortModeNotifier.new,
);
final kindFilterProvider = NotifierProvider<KindFilterNotifier, KindFilter>(
  KindFilterNotifier.new,
);

const _months = [
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'مايو',
  'يونيو',
  'يوليو',
  'أغسطس',
  'سبتمبر',
  'أكتوبر',
  'نوفمبر',
  'ديسمبر',
];

const _monthsEn = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// مقارنة طبيعية: "track 2" قبل "track 10".
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+|\D+)');
  final pa = re.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final pb = re.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final nx = int.tryParse(pa[i]);
    final ny = int.tryParse(pb[i]);
    final c = (nx != null && ny != null)
        ? nx.compareTo(ny)
        : pa[i].compareTo(pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

final sectionsProvider = Provider<AsyncValue<List<MediaSection>>>((ref) {
  final lib = ref.watch(libraryProvider);
  final sort = ref.watch(sortModeProvider);
  final kind = ref.watch(kindFilterProvider);
  final s = ref.watch(stringsProvider);

  return lib.whenData((all) {
    final items = all.where((i) {
      switch (kind) {
        case KindFilter.all:
        case KindFilter.download:
        case KindFilter.converter:
        case KindFilter.favorites:
        case KindFilter.settings:
          return true;
        case KindFilter.audio:
          return !i.isVideo;
        case KindFilter.video:
          return i.isVideo;
      }
    }).toList();

    switch (sort) {
      case SortMode.folder:
        final byFolder = SplayTreeMap<String, List<MediaItem>>(
          (a, b) => a.isEmpty
              ? (b.isEmpty ? 0 : -1)
              : (b.isEmpty ? 1 : naturalCompare(a, b)),
        );
        for (final i in items) {
          byFolder.putIfAbsent(i.folder, () => []).add(i);
        }
        return [
          for (final e in byFolder.entries)
            MediaSection(
              e.key.isEmpty
                  ? s.t('المجلد الرئيسي', 'Main folder')
                  : (e.key == kDownloadsFolder
                        ? s.t('التحميلات', 'Downloads')
                        : e.key),
              e.value..sort((a, b) => naturalCompare(a.name, b.name)),
            ),
        ];
      case SortMode.date:
        items.sort((a, b) => b.modified.compareTo(a.modified));
        final groups = LinkedHashMap<String, List<MediaItem>>();
        for (final i in items) {
          final m = (s.ar ? _months : _monthsEn)[i.modified.month - 1];
          final key = '$m ${i.modified.year}';
          groups.putIfAbsent(key, () => []).add(i);
        }
        return [for (final e in groups.entries) MediaSection(e.key, e.value)];
      case SortMode.name:
        items.sort((a, b) => naturalCompare(a.name, b.name));
        return [
          if (items.isNotEmpty)
            MediaSection(s.t('كل الملفات', 'All files'), items),
        ];
    }
  });
});

// ───────────────────────── المفضلة ─────────────────────────

/// مفتاح ثابت للملف (الفولدر النسبي + اسم الملف) عشان المفضلة تفضل صح
/// حتى لو مسار الـ Documents على الجهاز اتغيّر بعد تحديث التطبيق.
String favKey(MediaItem i) => i.fromDevice
    // ملف جهاز: المسار الكامل هو المفتاح، عشان نسخة منقولة لفولدر
    // التطبيق بنفس الاسم والفولدر ما تشاركش نفس المفضلة.
    ? 'device:${i.path}'
    : p.posix.join(i.folder.replaceAll('\\', '/'), p.basename(i.path));

class FavoritesNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    _load();
    return <String>{};
  }

  Future<File> _file() async {
    final d = await getApplicationSupportDirectory();
    await d.create(recursive: true);
    return File(p.join(d.path, 'favorites.json'));
  }

  Future<void> _load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final list = jsonDecode(await f.readAsString()) as List;
        state = {...state, ...list.cast<String>()};
      }
    } catch (_) {}
  }

  Future<void> toggle(MediaItem item) async {
    final k = favKey(item);
    final next = {...state};
    if (!next.remove(k)) next.add(k);
    state = next;
    try {
      await (await _file()).writeAsString(jsonEncode(next.toList()));
    } catch (_) {}
  }

  Future<void> removeKey(String key) async {
    if (!state.contains(key)) return;
    final next = {...state}..remove(key);
    state = next;
    try {
      await (await _file()).writeAsString(jsonEncode(next.toList()));
    } catch (_) {}
  }

  Future<void> remapKey(String oldKey, String newKey) async {
    if (!state.contains(oldKey) || oldKey == newKey) return;
    final next = {...state}
      ..remove(oldKey)
      ..add(newKey);
    state = next;
    try {
      await (await _file()).writeAsString(jsonEncode(next.toList()));
    } catch (_) {}
  }
}

final favoritesProvider = NotifierProvider<FavoritesNotifier, Set<String>>(
  FavoritesNotifier.new,
);

/// كل الملفات المفضّلة (اللي لسه موجودة في المكتبة).
final favoriteItemsProvider = Provider<AsyncValue<List<MediaItem>>>((ref) {
  final lib = ref.watch(libraryProvider);
  final favs = ref.watch(favoritesProvider);
  return lib.whenData(
    (all) => all.where((i) => favs.contains(favKey(i))).toList(),
  );
});

// ───────────────────── سجل التشغيل (مؤخراً) ─────────────────────

/// آخر ملفات اتشغّلت (لحد ٥٠)، محفوظة بمساراتها ووقتها. العرض
/// بيطابقها بعناصر المكتبة الحالية، فاللي اتحذف بيختفي بهدوء.
class HistoryEntry {
  const HistoryEntry({required this.path, required this.at, this.count = 1});
  final String path;
  final DateTime at;

  /// مرات التشغيل الفعلية للملف ده (بيزيد لما التراك يبدأ).
  final int count;
}

class HistoryNotifier extends Notifier<List<HistoryEntry>> {
  @override
  List<HistoryEntry> build() {
    _load();
    return const [];
  }

  Future<File> _file() async => _prefFile('history.json');

  Future<void> _load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final list = jsonDecode(await f.readAsString()) as List;
      final loaded = <HistoryEntry>[
        for (final e in list)
          if (e is Map && e['path'] is String)
            HistoryEntry(
              path: e['path'] as String,
              at: DateTime.fromMillisecondsSinceEpoch(
                (e['at'] as num?)?.toInt() ?? 0,
              ),
              count: (e['count'] as num?)?.toInt() ?? 1,
            ),
      ];
      // اللي اتسجل قبل ما التحميل يخلص بيبقى في الأول، وعدّاداته
      // بتتجمع مع المحفوظة.
      final byPath = {for (final e in loaded) e.path: e};
      final merged = <HistoryEntry>[
        for (final e in state)
          HistoryEntry(
            path: e.path,
            at: e.at,
            count: e.count + (byPath.remove(e.path)?.count ?? 0),
          ),
        ...byPath.values,
      ];
      state = merged.take(50).toList();
    } catch (_) {}
  }

  /// تراك بدأ يتشغّل فعلاً: بيطلع أول السجل وعدّاد مرات تشغيله بيزيد.
  void record(MediaItem item) {
    final prev = state.where((e) => e.path == item.path).firstOrNull;
    state = [
      HistoryEntry(
        path: item.path,
        at: DateTime.now(),
        count: (prev?.count ?? 0) + 1,
      ),
      ...state.where((e) => e.path != item.path),
    ].take(50).toList();
    _save();
  }

  Future<void> _save() async {
    try {
      await (await _file()).writeAsString(
        jsonEncode([
          for (final e in state)
            {
              'path': e.path,
              'at': e.at.millisecondsSinceEpoch,
              'count': e.count,
            },
        ]),
      );
    } catch (_) {}
  }

  Future<void> clear() async {
    state = const [];
    await _save();
  }
}

final historyProvider = NotifierProvider<HistoryNotifier, List<HistoryEntry>>(
  HistoryNotifier.new,
);

/// عناصر السجل اللي لسه موجودة في المكتبة، الأحدث الأول.
final historyItemsProvider = Provider<List<MediaItem>>((ref) {
  final history = ref.watch(historyProvider);
  final all = ref.watch(libraryProvider).value ?? const <MediaItem>[];
  final byPath = {for (final i in all) i.path: i};
  return [
    for (final e in history)
      if (byPath[e.path] != null) byPath[e.path]!,
  ];
});

/// مرات تشغيل كل ملف (لفرز «مرات التشغيل»).
final playCountsProvider = Provider<Map<String, int>>((ref) {
  return {for (final e in ref.watch(historyProvider)) e.path: e.count};
});

// ───────────────── تقدم المشاهدة / أكمل المشاهدة / اتشاف ─────────────────

/// تقدم تشغيل ملف واحد: الموضع والمدة وآخر تحديث وحالة «اتشاف».
/// المفتاح نفس مفتاح المفضلة الثابت (device: + المسار لملفات الجهاز،
/// فولدر/اسم لملفات التطبيق) عشان الحالة تفضل صح بعد التحديثات.
class ProgressEntry {
  const ProgressEntry({
    required this.key,
    required this.path,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.watched = false,
  });
  final String key;
  final String path;
  final int positionMs;
  final int durationMs;
  final DateTime updatedAt;
  final bool watched;

  double get fraction =>
      durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0;
  int get remainingMs => durationMs > positionMs ? durationMs - positionMs : 0;

  ProgressEntry copyWith({
    int? positionMs,
    int? durationMs,
    DateTime? updatedAt,
    bool? watched,
  }) => ProgressEntry(
    key: key,
    path: path,
    positionMs: positionMs ?? this.positionMs,
    durationMs: durationMs ?? this.durationMs,
    updatedAt: updatedAt ?? this.updatedAt,
    watched: watched ?? this.watched,
  );

  Map<String, dynamic> toJson() => {
    'path': path,
    'pos': positionMs,
    'dur': durationMs,
    'at': updatedAt.millisecondsSinceEpoch,
    'watched': watched,
  };

  static ProgressEntry? fromJson(String key, Object? v) {
    if (v is! Map) return null;
    return ProgressEntry(
      key: key,
      path: v['path'] as String? ?? '',
      positionMs: (v['pos'] as num?)?.toInt() ?? 0,
      durationMs: (v['dur'] as num?)?.toInt() ?? 0,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (v['at'] as num?)?.toInt() ?? 0,
      ),
      watched: v['watched'] == true,
    );
  }
}

/// حد «اتشاف»: ٩٥٪ أو أكتر من المدة.
const double kWatchedFraction = 0.95;

/// أقل موضع يخلي الملف يظهر في «أكمل المشاهدة» (٣٠ ثانية).
const int kContinueMinPositionMs = 30 * 1000;

bool isWatchedAt(int positionMs, int durationMs) =>
    durationMs > 0 && positionMs / durationMs >= kWatchedFraction;

/// مؤهل لصف «أكمل المشاهدة»: بدأ فعلاً (٣٠ ثانية+) ولسه ما خلّصش
/// (أقل من ٩٥٪) ومش متعلم اتشاف.
bool isContinueEligible(ProgressEntry e) =>
    !e.watched &&
    e.durationMs > 0 &&
    e.positionMs >= kContinueMinPositionMs &&
    !isWatchedAt(e.positionMs, e.durationMs);

/// موضع الاستئناف لملف: الموضع المحفوظ لو مؤهل، وإلا صفر (من الأول).
Duration resumePositionFor(ProgressEntry? e) =>
    e != null && isContinueEligible(e)
    ? Duration(milliseconds: e.positionMs)
    : Duration.zero;

class ProgressNotifier extends Notifier<Map<String, ProgressEntry>> {
  @override
  Map<String, ProgressEntry> build() {
    _load();
    return const {};
  }

  Future<File> _file() async => _prefFile('progress.json');

  Future<void> _load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final map = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final loaded = <String, ProgressEntry>{};
      map.forEach((k, v) {
        final e = ProgressEntry.fromJson(k, v);
        if (e != null) loaded[k] = e;
      });
      // اللي اتسجل قبل ما التحميل يخلص أحدث وبيكسب.
      state = {...loaded, ...state};
    } catch (_) {}
  }

  Timer? _saveTimer;
  void _save({bool immediate = false}) {
    _saveTimer?.cancel();
    if (immediate) {
      _write();
    } else {
      // كتابة مكتومة: التقدم بيتسجل كل ثواني، فالقرص بيتلحق مرة
      // واحدة بعد ما الحركة تهدا بدل كتابة مع كل نبضة.
      _saveTimer = Timer(const Duration(seconds: 2), _write);
    }
  }

  Future<void> _write() async {
    try {
      await (await _file()).writeAsString(
        jsonEncode({for (final e in state.entries) e.key: e.value.toJson()}),
      );
    } catch (_) {}
  }

  /// تسجيل تقدم تشغيل (من المشغّل، مكتوم الكتابة). عند ٩٥٪ الملف
  /// بيبقى «اتشاف» وبيخرج من «أكمل المشاهدة».
  void record(MediaItem item, Duration position, Duration duration) {
    final durMs = duration.inMilliseconds > 0
        ? duration.inMilliseconds
        : (item.durationMs ?? 0);
    if (durMs <= 0) return;
    final key = favKey(item);
    final prev = state[key];
    final posMs = position.inMilliseconds.clamp(0, durMs);
    final watched = (prev?.watched ?? false) || isWatchedAt(posMs, durMs);
    // من غير تغيير حقيقي (نفس الثانية) ما نعيدش بناء الواجهة.
    if (prev != null &&
        (prev.positionMs - posMs).abs() < 1000 &&
        prev.watched == watched &&
        prev.durationMs == durMs) {
      return;
    }
    state = {
      ...state,
      key: ProgressEntry(
        key: key,
        path: item.path,
        positionMs: posMs,
        durationMs: durMs,
        updatedAt: DateTime.now(),
        watched: watched,
      ),
    };
    _save();
  }

  void setWatched(MediaItem item, bool watched) {
    final key = favKey(item);
    final prev = state[key];
    state = {
      ...state,
      key: ProgressEntry(
        key: key,
        path: item.path,
        positionMs: watched
            ? (prev?.durationMs ?? item.durationMs ?? prev?.positionMs ?? 0)
            : 0,
        durationMs: prev?.durationMs ?? item.durationMs ?? 0,
        updatedAt: DateTime.now(),
        watched: watched,
      ),
    };
    _save(immediate: true);
  }

  /// شيل من «أكمل المشاهدة» من غير ما يبقى اتشاف (الموضع بيتصفّر).
  void removeFromContinue(MediaItem item) {
    final key = favKey(item);
    final prev = state[key];
    if (prev == null) return;
    state = {
      ...state,
      key: prev.copyWith(positionMs: 0, updatedAt: DateTime.now()),
    };
    _save(immediate: true);
  }

  void restart(MediaItem item) => removeFromContinue(item);

  bool isWatched(MediaItem item) => state[favKey(item)]?.watched ?? false;
  ProgressEntry? entryFor(MediaItem item) => state[favKey(item)];
}

final progressProvider =
    NotifierProvider<ProgressNotifier, Map<String, ProgressEntry>>(
      ProgressNotifier.new,
    );

/// عناصر «أكمل المشاهدة» اللي لسه موجودة، الأحدث تحديثاً الأول.
/// فيديو بس افتراضياً؛ الصوت بيظهر لو [includeAudio].
List<(MediaItem, ProgressEntry)> continueWatchingItems(
  List<MediaItem> all,
  Map<String, ProgressEntry> progress, {
  bool includeAudio = false,
}) {
  final out = <(MediaItem, ProgressEntry)>[];
  for (final item in all) {
    if (!item.isVideo && !includeAudio) continue;
    final e = progress[favKey(item)];
    if (e != null && isContinueEligible(e)) out.add((item, e));
  }
  out.sort((a, b) => b.$2.updatedAt.compareTo(a.$2.updatedAt));
  return out;
}

final continueWatchingProvider = Provider<List<(MediaItem, ProgressEntry)>>((
  ref,
) {
  final all = ref.watch(libraryProvider).value ?? const <MediaItem>[];
  return continueWatchingItems(all, ref.watch(progressProvider));
});

/// عدد غير المشاهَد في مجموعة عناصر (لشارة الفولدرات).
int unwatchedCount(
  Iterable<MediaItem> items,
  Map<String, ProgressEntry> progress,
) => items
    .where((i) => i.isVideo && !(progress[favKey(i)]?.watched ?? false))
    .length;

// ───────────────── إعدادات التشغيل (عدّاد التالي / إيماءات) ─────────────────

/// مفتاح إعداد بوليني محفوظ في ملف نصي صغير، الافتراضي شغّال.
class _BoolPrefNotifier extends Notifier<bool> {
  _BoolPrefNotifier(this.fileName);
  final String fileName;

  @override
  bool build() {
    _load();
    return true;
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile(fileName);
      if (await f.exists()) state = (await f.readAsString()).trim() != '0';
    } catch (_) {}
  }

  Future<void> set(bool v) async {
    state = v;
    try {
      await (await _prefFile(fileName)).writeAsString(v ? '1' : '0');
    } catch (_) {}
  }
}

/// تشغيل الحلقة اللي بعدها تلقائياً بعد عدّاد (فيديو بس).
final autoplayNextProvider = NotifierProvider<_BoolPrefNotifier, bool>(
  () => _BoolPrefNotifier('autoplay_next.txt'),
);

/// إيماءات المشغّل الكامل (سحب/ضغطتين/ضغطة مطولة).
final playerGesturesProvider = NotifierProvider<_BoolPrefNotifier, bool>(
  () => _BoolPrefNotifier('player_gestures.txt'),
);

/// حسابات الإيماءات النقية (قابلة للاختبار):
/// سحب أفقي بعرض الشاشة كله = ±٩٠ ثانية كحد أقصى.
Duration gestureSeekDelta(double dxPixels, double widthPixels) {
  if (widthPixels <= 0) return Duration.zero;
  final seconds = (dxPixels / widthPixels * 90).clamp(-90.0, 90.0);
  return Duration(milliseconds: (seconds * 1000).round());
}

/// سحب رأسي: قيمة جديدة ٠..١ من قيمة بداية وحركة رأسية (فوق = زيادة).
double gestureLevel(double start, double dyPixels, double heightPixels) {
  if (heightPixels <= 0) return start.clamp(0.0, 1.0);
  return (start - dyPixels / heightPixels).clamp(0.0, 1.0);
}

/// هل يظهر عدّاد الحلقة اللي بعدها دلوقتي؟ آخر ٥ ثواني، فيديو،
/// في عنصر تالي، والإعداد شغّال، ومفيش تكرار (التكرار بيكسب).
bool shouldShowAutoplayCountdown({
  required bool enabled,
  required bool isVideo,
  required bool hasNext,
  required bool repeatActive,
  required Duration position,
  required Duration duration,
  required bool cancelled,
}) {
  if (!enabled || !isVideo || !hasNext || repeatActive || cancelled) {
    return false;
  }
  if (duration <= Duration.zero) return false;
  final remaining = duration - position;
  return remaining > Duration.zero && remaining <= const Duration(seconds: 5);
}

// ───────────────────── وضع عرض المكتبة ─────────────────────

/// الكل (أقسام: قصيرة + قائمة) / المجلدات / قائمة مسطّحة.
/// بيتحفظ بين التشغيلات، والافتراضي «الكل».
enum LibraryViewMode { sections, folders, list, grid }

class LibraryViewModeNotifier extends Notifier<LibraryViewMode> {
  @override
  LibraryViewMode build() {
    _load();
    return LibraryViewMode.sections;
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile('view_mode.txt');
      if (await f.exists()) {
        state = switch ((await f.readAsString()).trim()) {
          'folders' => LibraryViewMode.folders,
          'list' => LibraryViewMode.list,
          'grid' => LibraryViewMode.grid,
          _ => LibraryViewMode.sections,
        };
      }
    } catch (_) {}
  }

  Future<void> set(LibraryViewMode mode) async {
    state = mode;
    try {
      await (await _prefFile('view_mode.txt')).writeAsString(mode.name);
    } catch (_) {}
  }
}

final libraryViewModeProvider =
    NotifierProvider<LibraryViewModeNotifier, LibraryViewMode>(
      LibraryViewModeNotifier.new,
    );

/// حقل ترتيب القوائم المسطّحة/الأقسام/الشبكة. ترتيب المجلدات
/// اليدوي جوّه عرض المجلدات ليه الأسبقية وما بيتأثرش بده.
enum LibrarySortField { date, name, duration, size, playCount }

class LibrarySort {
  const LibrarySort({
    this.field = LibrarySortField.date,
    this.ascending = false,
  });
  final LibrarySortField field;
  final bool ascending;

  LibrarySort copyWith({LibrarySortField? field, bool? ascending}) =>
      LibrarySort(
        field: field ?? this.field,
        ascending: ascending ?? this.ascending,
      );

  @override
  bool operator ==(Object other) =>
      other is LibrarySort &&
      other.field == field &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(field, ascending);
}

/// ترتيب عام (مش لكل تاب) بيتحفظ بين التشغيلات. الافتراضي: التاريخ
/// تنازلي (الأحدث الأول).
class LibrarySortNotifier extends Notifier<LibrarySort> {
  @override
  LibrarySort build() {
    _load();
    return const LibrarySort();
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile('sort.txt');
      if (!await f.exists()) return;
      final parts = (await f.readAsString()).trim().split(':');
      state = LibrarySort(
        field: LibrarySortField.values.firstWhere(
          (v) => v.name == parts.first,
          orElse: () => LibrarySortField.date,
        ),
        ascending: parts.length > 1 && parts[1] == 'asc',
      );
    } catch (_) {}
  }

  Future<void> set(LibrarySort sort) async {
    state = sort;
    try {
      await (await _prefFile(
        'sort.txt',
      )).writeAsString('${sort.field.name}:${sort.ascending ? 'asc' : 'desc'}');
    } catch (_) {}
  }
}

final librarySortProvider = NotifierProvider<LibrarySortNotifier, LibrarySort>(
  LibrarySortNotifier.new,
);

/// ترتيب عناصر المكتبة حسب الحقل والاتجاه، والتعادل بيتحسم بالاسم.
/// المدة المجهولة بتتعامل كصفر.
List<MediaItem> sortMediaItems(
  List<MediaItem> items,
  LibrarySort sort, {
  Map<String, int> playCounts = const {},
}) {
  int compare(MediaItem a, MediaItem b) {
    final c = switch (sort.field) {
      LibrarySortField.date => a.modified.compareTo(b.modified),
      LibrarySortField.name => naturalCompare(a.name, b.name),
      LibrarySortField.duration => (a.durationMs ?? 0).compareTo(
        b.durationMs ?? 0,
      ),
      LibrarySortField.size => a.size.compareTo(b.size),
      LibrarySortField.playCount => (playCounts[a.path] ?? 0).compareTo(
        playCounts[b.path] ?? 0,
      ),
    };
    if (c != 0) return sort.ascending ? c : -c;
    return naturalCompare(a.name, b.name);
  }

  return [...items]..sort(compare);
}

// ───────────────────────── المشغّل ─────────────────────────

class PlayerController {
  PlayerController() {
    player = Player();
    video = VideoController(player);
    // بنحفظ مكان التشغيل عشان نكمّل منه بعد ما التطبيق يتقفل
    player.stream.playlist.listen((pl) {
      // العنصر اللي خلّص/اتبدّل: سجّل تقدمه النهائي قبل ما ننساه.
      final prev = _progressItem;
      if (prev != null && _progressPos > Duration.zero) {
        onProgress?.call(prev, _progressPos, _progressDur);
      }
      // إلغاء عدّاد الحلقة اللي بعدها: لو mpv تقدّم لوحده رغم
      // الإلغاء، ارجع للحلقة اللي كانت شغّالة واقف عند آخرها.
      final hold = _autoplayHoldKey;
      if (hold != null) {
        final cur0 = itemFor(pl);
        if (cur0 != null && _key(cur0) != hold) {
          _autoplayHoldKey = null;
          final idx = queueEntries.indexWhere((t) => _key(t) == hold);
          if (idx >= 0) {
            unawaited(() async {
              await player.jump(idx);
              await player.pause();
              final dur = player.state.duration;
              if (dur > const Duration(seconds: 2)) {
                await player.seek(dur - const Duration(seconds: 1));
              }
            }());
          }
        }
      }
      saveState();
      final cur = itemFor(pl);
      _progressItem = cur;
      _progressPos = Duration.zero;
      _progressDur = player.state.duration;
      if (cur != null && cur.path != _lastHistoryPath) {
        _lastHistoryPath = cur.path;
        onTrackStarted?.call(cur);
      }
    });
    player.stream.position.listen((pos) {
      _progressPos = pos;
      final dur = player.state.duration;
      if (dur > Duration.zero) _progressDur = dur;
    });
    player.stream.completed.listen((done) {
      final cur = _progressItem ?? itemFor(player.state.playlist);
      if (done && cur != null && _progressDur > Duration.zero) {
        // خلّص للآخر: اتشاف (٩٥٪+) وبرّه «أكمل المشاهدة».
        onProgress?.call(cur, _progressDur, _progressDur);
      }
    });
    player.stream.playing.listen((playing) {
      saveState();
      _recordProgress();
      _ticker?.cancel();
      if (playing) {
        _ticker = Timer.periodic(const Duration(seconds: 4), (_) {
          saveState();
          _recordProgress();
        });
      }
    });
  }

  Timer? _ticker;
  String? _lastKey;
  String? _lastHistoryPath;

  /// آخر عنصر وموضعه ومدته (لتسجيل التقدم عند التبديل/الإيقاف).
  MediaItem? _progressItem;
  Duration _progressPos = Duration.zero;
  Duration _progressDur = Duration.zero;

  /// مفتاح حلقة أُلغي عدّاد «التالي» بتاعها: التقدّم التلقائي ممنوع.
  String? _autoplayHoldKey;

  /// بيتنادى لما تراك جديد يبدأ (لسجل «اللي اتشغّل مؤخراً»).
  void Function(MediaItem item)? onTrackStarted;

  /// تسجيل تقدم المشاهدة (أكمل المشاهدة / اتشاف).
  void Function(MediaItem item, Duration position, Duration duration)?
  onProgress;

  /// موضع استئناف محفوظ لعنصر (صفر = من الأول).
  Duration Function(MediaItem item)? resumeLookup;

  bool _restored = false;

  void _recordProgress() {
    final cur = itemFor(player.state.playlist) ?? _progressItem;
    if (cur == null) return;
    final pos = player.state.position;
    final dur = player.state.duration;
    if (pos > Duration.zero && dur > Duration.zero) {
      onProgress?.call(cur, pos, dur);
    }
  }

  /// إلغاء تشغيل الحلقة اللي بعدها للعنصر الحالي (من عدّاد الواجهة).
  void cancelAutoplayNext() {
    final cur = itemFor(player.state.playlist);
    if (cur != null) _autoplayHoldKey = _key(cur);
  }

  /// هل في عنصر تالي فعلي في قائمة التشغيل؟
  bool get hasNextInQueue =>
      currentQueueIndex >= 0 && currentQueueIndex < queueEntries.length - 1;

  MediaItem? get nextInQueue =>
      hasNextInQueue ? queueEntries[currentQueueIndex + 1] : null;

  /// مفتاح ثابت للأغنية: مسار التطبيق على iOS بيتغيّر مع كل تثبيت، فبنستخدم
  /// الفولدر + اسم الملف بدل المسار الكامل.
  String _key(MediaItem t) =>
      t.fromDevice ? 'device:${t.path}' : p.join(t.folder, p.basename(t.path));

  Future<void> saveState() async {
    final cur = itemFor(player.state.playlist);
    if (cur == null || queue.isEmpty) return;
    final key = _key(cur);
    // لو الأغنية اتغيّرت، الـ position القديم بتاع اللي قبلها
    final pos = key == _lastKey ? player.state.position.inMilliseconds : 0;
    _lastKey = key;
    try {
      final f = await _prefFile('last_play.json');
      await f.writeAsString(
        jsonEncode({
          'queue': [for (final t in queue) _key(t)],
          'current': key,
          'pos': pos,
        }),
      );
    } catch (_) {}
  }

  /// بيرجّع آخر أغنية كانت شغّالة (واقفة، من غير تشغيل تلقائي) عند فتح التطبيق.
  Future<void> restore(List<MediaItem> all) async {
    if (_restored) return;
    _restored = true;
    if (player.state.playlist.medias.isNotEmpty) return;
    try {
      final f = await _prefFile('last_play.json');
      if (!await f.exists()) return;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final byKey = {for (final t in all) _key(t): t};
      final items = <MediaItem>[
        for (final k in (m['queue'] as List))
          if (byKey[k] != null) byKey[k]!,
      ];
      final current = m['current'] as String?;
      final idx = items.indexWhere((t) => _key(t) == current);
      if (idx < 0) return;
      final pos = Duration(milliseconds: (m['pos'] as num?)?.toInt() ?? 0);

      queue = items;
      _lastKey = current;
      await player.open(
        Playlist([for (final i in items) Media(i.path)], index: idx),
        play: false,
      );
      if (pos <= Duration.zero) return;
      if (player.state.duration == Duration.zero) {
        await player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(const Duration(seconds: 6));
      }
      // لو المستخدم شغّل حاجة تانية في الأثناء منكمّلش
      final now = itemFor(player.state.playlist);
      if (now != null && _key(now) == current) await player.seek(pos);
    } catch (_) {}
  }

  late final Player player;
  late final VideoController video;
  List<MediaItem> queue = const [];

  static bool _notificationAsked = false;

  Future<void> playQueue(List<MediaItem> items, int index) async {
    queue = items;
    if (!_notificationAsked) {
      _notificationAsked = true;
      // إذن إشعار التشغيل بيُطلب عند أول تشغيل (مش عند فتح التطبيق).
      try {
        await const MethodChannel('dev.ahmed.shaghal/native')
            .invokeMethod('requestNotifications');
      } catch (_) {}
    }
    await _activateSession();
    await player.open(
      Playlist([for (final i in items) Media(i.path)], index: index),
    );
    // استئناف من الموضع المحفوظ لو الملف في «أكمل المشاهدة».
    final target = items[index];
    final resume = resumeLookup?.call(target) ?? Duration.zero;
    if (resume > Duration.zero) {
      try {
        if (player.state.duration == Duration.zero) {
          await player.stream.duration
              .firstWhere((d) => d > Duration.zero)
              .timeout(const Duration(seconds: 6));
        }
        final now = itemFor(player.state.playlist);
        if (now != null && now.path == target.path) {
          await player.seek(resume);
        }
      } catch (_) {}
    }
  }

  /// تشغيل من الأول صراحة (من قائمة «أكمل المشاهدة»: ابدأ من جديد).
  Future<void> playQueueFromStart(List<MediaItem> items, int index) async {
    final saved = resumeLookup;
    resumeLookup = null;
    try {
      await playQueue(items, index);
    } finally {
      resumeLookup = saved;
    }
  }

  /// ترتيب قائمة التشغيل الفعلي عند المشغّل (بيشمل تأثير الـ shuffle)،
  /// مترجم لعناصر مكتبة. دي القايمة اللي ورقة «التشغيل الحالي» بتعرضها.
  List<MediaItem> get queueEntries =>
      queueEntriesFor(queue, player.state.playlist.medias.map((m) => m.uri));

  int get currentQueueIndex => player.state.playlist.index;

  /// قفز لعنصر في قائمة التشغيل وتشغيله.
  Future<void> jumpToQueueIndex(int index) async {
    if (index < 0 || index >= queueEntries.length) return;
    await player.jump(index);
    await player.play();
    await saveState();
  }

  /// إعادة ترتيب قائمة التشغيل بالسحب؛ ترتيب التشغيل بيتبع الجديد.
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    final entries = queueEntries;
    final reordered = reorderQueueEntries(entries, oldIndex, newIndex);
    if (reordered == null) return;
    final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    await player.move(oldIndex, target);
    queue = reordered;
    await saveState();
  }

  /// إزالة عنصر من قائمة التشغيل من غير ما التشغيل الحالي يقف، إلا
  /// لو العنصر الحالي نفسه اتشال: بنتقدم للي بعده (أو اللي قبله لو
  /// آخر واحد)، ولو القايمة فضيت التشغيل بيقف خالص.
  Future<void> removeQueueIndex(int index) async {
    final entries = queueEntries;
    if (index < 0 || index >= entries.length) return;
    if (entries.length == 1) {
      await stopAndClear();
      return;
    }
    final current = currentQueueIndex;
    if (index == current) {
      // اتقدم الأول عشان الحذف ما يوقفش التشغيل فجأة.
      await player.jump(index < entries.length - 1 ? index + 1 : index - 1);
      await player.play();
    }
    await player.remove(index);
    queue = [...entries]..removeAt(index);
    await saveState();
  }

  /// إضافة ملف لآخر قائمة التشغيل (أو بدء تشغيله لو مفيش قايمة).
  Future<void> addToQueue(MediaItem item) async {
    if (queue.isEmpty) {
      await playQueue([item], 0);
      return;
    }
    queue = [...queue, item];
    await player.add(Media(item.path));
    await saveState();
  }

  /// «شغّل التالي»: إدخال الملف بعد العنصر الحالي مباشرة.
  Future<void> playNext(MediaItem item) async {
    if (queue.isEmpty) {
      await playQueue([item], 0);
      return;
    }
    final entries = queueEntries;
    final insertAt = (currentQueueIndex + 1).clamp(0, entries.length);
    await player.add(Media(item.path));
    if (insertAt < entries.length) {
      await player.move(entries.length, insertAt);
    }
    queue = [...entries]..insert(insertAt, item);
    await saveState();
  }

  /// تبديل وضع التكرار: مقفول ← الكل ← واحد.
  Future<PlaylistMode> cycleRepeat() async {
    final next = switch (player.state.playlistMode) {
      PlaylistMode.none => PlaylistMode.loop,
      PlaylistMode.loop => PlaylistMode.single,
      PlaylistMode.single => PlaylistMode.none,
    };
    await player.setPlaylistMode(next);
    return next;
  }

  /// يوقف التشغيل تماماً ويمسح التراك الحالي ليختفي شريط التشغيل المصغّر.
  Future<void> stopAndClear() async {
    _ticker?.cancel();
    queue = const [];
    _lastKey = null;
    await player.stop();
    if (Platform.isIOS || Platform.isAndroid || Platform.isMacOS) {
      try {
        await (await AudioSession.instance).setActive(false);
      } catch (_) {}
    }
    try {
      final f = await _prefFile('last_play.json');
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> onFileDeleted(String path) async {
    final cur = itemFor(player.state.playlist);
    if (cur?.path == path) {
      queue = const [];
      _lastKey = null;
      await player.stop();
      try {
        final f = await _prefFile('last_play.json');
        if (await f.exists()) await f.delete();
      } catch (_) {}
      return;
    }
    if (queue.any((t) => t.path == path)) {
      queue = queue.where((t) => t.path != path).toList();
      await saveState();
    }
  }

  Future<void> onFileMoved(String oldPath, MediaItem updated) async {
    if (!queue.any((t) => t.path == oldPath)) return;
    final wasCurrent = itemFor(player.state.playlist)?.path == oldPath;
    final pos = player.state.position;
    final wasPlaying = player.state.playing;
    queue = [
      for (final t in queue)
        if (t.path == oldPath) updated else t,
    ];
    if (wasCurrent) {
      final idx = queue.indexWhere((t) => t.path == updated.path);
      if (idx >= 0) {
        await player.open(
          Playlist([for (final i in queue) Media(i.path)], index: idx),
          play: wasPlaying,
        );
        if (pos > Duration.zero) {
          try {
            if (player.state.duration == Duration.zero) {
              await player.stream.duration
                  .firstWhere((d) => d > Duration.zero)
                  .timeout(const Duration(seconds: 4));
            }
            await player.seek(pos);
          } catch (_) {}
        }
      }
    }
    await saveState();
  }

  /// العنصر الحالي من الـ playlist. بنطابق بالمسار (مش بالرقم) عشان الـ shuffle
  /// بيغيّر ترتيب الـ playlist عن ترتيب القايمة الأصلية.
  MediaItem? itemFor(Playlist pl) {
    if (queue.isEmpty) return null;
    final i = pl.index;
    if (i < 0 || i >= pl.medias.length) return null;
    final uri = pl.medias[i].uri;
    for (final t in queue) {
      if (t.path == uri) return t;
    }
    final decoded = Uri.decodeFull(uri);
    for (final t in queue) {
      if (t.path == decoded || Uri.file(t.path).toString() == uri) return t;
    }
    return i < queue.length ? queue[i] : null;
  }

  Future<void> _activateSession() async {
    if (!(Platform.isIOS || Platform.isAndroid || Platform.isMacOS)) return;
    try {
      await (await AudioSession.instance).setActive(true);
    } catch (_) {}
  }

  Future<void> dispose() {
    _ticker?.cancel();
    return player.dispose();
  }
}

final playerProvider = Provider<PlayerController>((ref) {
  final c = PlayerController();
  c.onTrackStarted = (item) => ref.read(historyProvider.notifier).record(item);
  c.onProgress = (item, pos, dur) =>
      ref.read(progressProvider.notifier).record(item, pos, dur);
  c.resumeLookup = (item) =>
      resumePositionFor(ref.read(progressProvider)[favKey(item)]);
  ref.onDispose(c.dispose);
  return c;
});

/// ترتيب قائمة التشغيل الفعلي: بنطابق روابط المشغّل بعناصر المكتبة
/// بالمسار (مع استهلاك التكرارات) عشان الـ shuffle يبان زي ما هو.
List<MediaItem> queueEntriesFor(List<MediaItem> queue, Iterable<String> uris) {
  final pool = [...queue];
  final out = <MediaItem>[];
  for (final uri in uris) {
    var idx = pool.indexWhere((t) => t.path == uri);
    if (idx < 0) {
      final decoded = Uri.decodeFull(uri);
      idx = pool.indexWhere(
        (t) => t.path == decoded || Uri.file(t.path).toString() == uri,
      );
    }
    if (idx >= 0) out.add(pool.removeAt(idx));
  }
  // أي عناصر لسه ما ظهرتش في روابط المشغّل (حالة انتقالية) بتفضل
  // في الآخر بدل ما تختفي من الورقة.
  out.addAll(pool);
  return out;
}

/// إعادة ترتيب بمعنى ReorderableListView (newIndex بعد الإزالة).
/// بيرجع null لو الترتيب ما اتغيّرش أو الأرقام برّه النطاق.
List<MediaItem>? reorderQueueEntries(
  List<MediaItem> entries,
  int oldIndex,
  int newIndex,
) {
  if (oldIndex < 0 || oldIndex >= entries.length) return null;
  var target = newIndex;
  if (target > oldIndex) target -= 1;
  if (target < 0 || target >= entries.length || target == oldIndex) {
    return null;
  }
  final out = [...entries];
  out.insert(target, out.removeAt(oldIndex));
  return out;
}

/// فيديوهات قصيرة: لحد ٣ دقائق، الأحدث الأول. المدة لازم تكون
/// معروفة (من MediaStore) عشان ما نخمّنش.
List<MediaItem> shortVideos(List<MediaItem> all) {
  final shorts =
      all
          .where(
            (i) =>
                i.isVideo &&
                i.durationMs != null &&
                i.durationMs! > 0 &&
                i.durationMs! <= 3 * 60 * 1000,
          )
          .toList()
        ..sort((a, b) => b.modified.compareTo(a.modified));
  return shorts;
}

/// بحث في المكتبة بالعنوان أو الفولدر، صوت وفيديو مع بعض.
List<MediaItem> searchLibrary(List<MediaItem> all, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  return all
      .where(
        (i) =>
            i.name.toLowerCase().contains(q) ||
            i.folder.toLowerCase().contains(q),
      )
      .toList()
    ..sort((a, b) => naturalCompare(a.name, b.name));
}

// الـ streams بتاعة media_kit مش بتعيد آخر قيمة، فبنبدأ كل provider بالحالة الحالية
// (وإلا الوقت والمدة بيفضلوا 00:00 لو الصفحة اتفتحت بعد ما القيمة اتبعتت).
final currentItemProvider = StreamProvider<MediaItem?>((ref) async* {
  final c = ref.watch(playerProvider);
  yield c.itemFor(c.player.state.playlist);
  yield* c.player.stream.playlist.map(c.itemFor);
});

final shuffleProvider = StreamProvider<bool>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.shuffle;
  yield* pl.stream.shuffle;
});

final playlistProvider = StreamProvider<Playlist>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.playlist;
  yield* pl.stream.playlist;
});

final repeatModeProvider = StreamProvider<PlaylistMode>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.playlistMode;
  yield* pl.stream.playlistMode;
});

final playingProvider = StreamProvider<bool>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.playing;
  yield* pl.stream.playing;
});

final positionProvider = StreamProvider<Duration>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.position;
  yield* pl.stream.position;
});

final durationProvider = StreamProvider<Duration>((ref) async* {
  final pl = ref.watch(playerProvider).player;
  yield pl.state.duration;
  yield* pl.stream.duration;
});

/// true وقت ما المستخدم بيسكرول (الخلفية بتوقف حركتها عشان السكرول يفضل ناعم).
class ScrollingNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool v) {
    if (state != v) state = v;
  }
}

final scrollingProvider = NotifierProvider<ScrollingNotifier, bool>(
  ScrollingNotifier.new,
);

/// مسار الصورة المصغّرة لملف (أو null). بتتولّد مرة واحدة وبتتخزّن.
final thumbProvider = FutureProvider.family<String?, String>(
  (ref, path) => Thumbnails.get(path),
);

// ───────────────────────── التحميل والمشاركة ─────────────────────────

/// رابط جاي من Share Sheet أو Deep Link (shaghal://download?url=...).
class IncomingShareUrlNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? url) => state = url;
  void clear() => state = null;
}

final incomingShareUrlProvider =
    NotifierProvider<IncomingShareUrlNotifier, String?>(
      IncomingShareUrlNotifier.new,
    );

/// كل الفولدرات الموجودة داخل المكتبة (بما فيها الفولدرات الفاضية).
final libraryFoldersProvider = FutureProvider<List<String>>((ref) async {
  ref.watch(libraryProvider);
  return listLibraryFolders();
});

List<String> _foldersForKind(Ref ref, {required bool wantVideo}) {
  final all = ref.watch(libraryProvider).value ?? const <MediaItem>[];
  final diskFolders =
      ref.watch(libraryFoldersProvider).value ?? const <String>[];
  final nonEmptyFolders = <String>{};
  final matchingFolders = <String>{};

  for (final i in all) {
    if (i.folder.isEmpty || isDownloadsFolder(i.folder)) continue;
    nonEmptyFolders.add(i.folder);
    if (i.isVideo == wantVideo) {
      matchingFolders.add(i.folder);
    }
  }

  for (final f in diskFolders) {
    if (f.isEmpty || isDownloadsFolder(f)) continue;
    final hasAnyMedia = nonEmptyFolders.any(
      (nf) => nf == f || nf.startsWith('$f/') || nf.startsWith('$f\\'),
    );
    if (!hasAnyMedia) {
      matchingFolders.add(f);
    }
  }

  return matchingFolders.toList()..sort(naturalCompare);
}

/// فولدرات الصوت المتاحة في المكتبة (باستثناء Downloads، مع الفولدرات الفاضية).
final audioFoldersProvider = Provider<List<String>>(
  (ref) => _foldersForKind(ref, wantVideo: false),
);

/// فولدرات الفيديو المتاحة في المكتبة (باستثناء Downloads، مع الفولدرات الفاضية).
final videoFoldersProvider = Provider<List<String>>(
  (ref) => _foldersForKind(ref, wantVideo: true),
);

/// رابط سيرفر استخراج خارجي اختياري (Cobalt / yt-dlp API) لو المستخدم أضافه في الإعدادات.
class CustomApiUrlNotifier extends Notifier<String> {
  @override
  String build() {
    _load();
    return '';
  }

  Future<void> _load() async {
    try {
      final f = await _prefFile('extractor_api.txt');
      if (await f.exists()) {
        state = (await f.readAsString()).trim();
      }
    } catch (_) {}
  }

  Future<void> set(String url) async {
    final clean = url.trim();
    state = clean;
    try {
      await (await _prefFile('extractor_api.txt')).writeAsString(clean);
    } catch (_) {}
  }
}

final customApiUrlProvider = NotifierProvider<CustomApiUrlNotifier, String>(
  CustomApiUrlNotifier.new,
);

// ───────────────────────── أيقونات وصور الفولدرات ─────────────────────────

/// شكل الفولدر المخصّص: إما أيقونة + لون من المجموعة المدمجة أو صورة مخصّصة.
class FolderIconStyle {
  const FolderIconStyle({this.iconId, this.colorHex, this.imageFileName});

  final String? iconId;
  final int? colorHex;
  final String? imageFileName;

  bool get isEmpty =>
      iconId == null && colorHex == null && imageFileName == null;

  factory FolderIconStyle.fromJson(Map<String, dynamic> m) => FolderIconStyle(
    iconId: m['icon'] as String?,
    colorHex: (m['color'] as num?)?.toInt(),
    imageFileName: m['image'] as String?,
  );

  Map<String, dynamic> toJson() => {
    if (iconId != null) 'icon': iconId,
    if (colorHex != null) 'color': colorHex,
    if (imageFileName != null) 'image': imageFileName,
  };
}

class FolderIconsState {
  const FolderIconsState({this.styles = const {}, this.imagesDir = ''});

  final Map<String, FolderIconStyle> styles;
  final String imagesDir;

  String _norm(String relFolder) => relFolder.replaceAll('\\', '/').trim();

  FolderIconStyle? styleFor(String relFolder) => styles[_norm(relFolder)];

  String? imagePathFor(String relFolder) {
    final name = styleFor(relFolder)?.imageFileName;
    if (name == null || name.isEmpty || imagesDir.isEmpty) return null;
    final full = p.join(imagesDir, name);
    return File(full).existsSync() ? full : null;
  }
}

class FolderIconsNotifier extends Notifier<FolderIconsState> {
  @override
  FolderIconsState build() {
    _load();
    return const FolderIconsState();
  }

  String _norm(String relFolder) => relFolder.replaceAll('\\', '/').trim();

  Future<Directory> _imagesDir() async {
    final d = await getApplicationSupportDirectory();
    final dir = Directory(p.join(d.path, 'folder_icons'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _load() async {
    try {
      final dir = await _imagesDir();
      final f = await _prefFile('folder_icons.json');
      var styles = <String, FolderIconStyle>{};
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          styles = {
            for (final e in decoded.entries)
              if (e.value is Map<String, dynamic>)
                _norm(e.key): FolderIconStyle.fromJson(
                  e.value as Map<String, dynamic>,
                ),
          };
        }
      }
      state = FolderIconsState(styles: styles, imagesDir: dir.path);
    } catch (_) {}
  }

  Future<void> _save(Map<String, FolderIconStyle> styles) async {
    try {
      final f = await _prefFile('folder_icons.json');
      await f.writeAsString(
        jsonEncode({for (final e in styles.entries) e.key: e.value.toJson()}),
      );
    } catch (_) {}
  }

  Future<void> _deleteImageFile(String? fileName, String imagesDir) async {
    if (fileName == null || fileName.isEmpty || imagesDir.isEmpty) return;
    try {
      final f = File(p.join(imagesDir, fileName));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> setPreset(
    String relFolder, {
    String? iconId,
    int? colorHex,
  }) async {
    final key = _norm(relFolder);
    if (key.isEmpty) return;
    final dir = state.imagesDir.isEmpty
        ? (await _imagesDir()).path
        : state.imagesDir;
    final prev = state.styles[key];
    await _deleteImageFile(prev?.imageFileName, dir);

    final nextStyle = FolderIconStyle(iconId: iconId, colorHex: colorHex);
    final nextMap = {...state.styles};
    if (nextStyle.isEmpty) {
      nextMap.remove(key);
    } else {
      nextMap[key] = nextStyle;
    }
    state = FolderIconsState(styles: nextMap, imagesDir: dir);
    await _save(nextMap);
  }

  Future<bool> setImage(String relFolder, String sourcePath) async {
    final key = _norm(relFolder);
    if (key.isEmpty) return false;
    final src = File(sourcePath);
    if (!await src.exists()) return false;
    final dir = await _imagesDir();
    final ext = p.extension(sourcePath).isEmpty
        ? '.jpg'
        : p.extension(sourcePath);
    final fileName = 'folder_${DateTime.now().microsecondsSinceEpoch}$ext';
    await src.copy(p.join(dir.path, fileName));

    final prev = state.styles[key];
    await _deleteImageFile(prev?.imageFileName, dir.path);

    final nextMap = {
      ...state.styles,
      key: FolderIconStyle(imageFileName: fileName),
    };
    state = FolderIconsState(styles: nextMap, imagesDir: dir.path);
    await _save(nextMap);
    return true;
  }

  /// صورة الفولدر من رابط أونلاين: بتتحمّل جوّه التطبيق (من غير ما تتحفظ في الصور).
  Future<void> setImageFromUrl(String relFolder, String url) async {
    final key = _norm(relFolder);
    if (key.isEmpty) throw const FormatException('bad_folder');
    final dir = await _imagesDir();
    final fileName = await downloadImageFromUrl(
      url,
      dir.path,
      prefix: 'folder',
    );

    final prev = state.styles[key];
    await _deleteImageFile(prev?.imageFileName, dir.path);

    final nextMap = {
      ...state.styles,
      key: FolderIconStyle(imageFileName: fileName),
    };
    state = FolderIconsState(styles: nextMap, imagesDir: dir.path);
    await _save(nextMap);
  }

  Future<void> removeFolder(String relFolder) async {
    final key = _norm(relFolder);
    final prev = state.styles[key];
    if (prev == null) return;
    await _deleteImageFile(prev.imageFileName, state.imagesDir);
    final nextMap = {...state.styles}..remove(key);
    state = FolderIconsState(styles: nextMap, imagesDir: state.imagesDir);
    await _save(nextMap);
  }
}

final folderIconsProvider =
    NotifierProvider<FolderIconsNotifier, FolderIconsState>(
      FolderIconsNotifier.new,
    );

// ───────────────────────── تحميل صورة من رابط ─────────────────────────

/// بيحمّل صورة من رابط (http/https) جوّه التطبيق ويحفظها في [destDir].
/// بيرجّع اسم الملف اللي اتحفظ، أو بيرمي [Exception] برسالة واضحة.
Future<String> downloadImageFromUrl(
  String rawUrl,
  String destDir, {
  String prefix = 'img',
}) async {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('bad_url');
  }
  const maxBytes = 25 * 1024 * 1024;
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent =
        'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';
  try {
    final req = await client.getUrl(uri);
    req.followRedirects = true;
    req.maxRedirects = 8;
    req.headers.set(HttpHeaders.acceptHeader, 'image/*,*/*;q=0.8');
    final res = await req.close().timeout(const Duration(seconds: 30));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('HTTP ${res.statusCode}');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      builder.add(chunk);
      if (builder.length > maxBytes) throw const HttpException('too_large');
    }
    final bytes = builder.takeBytes();
    final ext = _imageExt(bytes);
    if (ext == null) throw const FormatException('not_image');
    await Directory(destDir).create(recursive: true);
    final name = '${prefix}_${DateTime.now().microsecondsSinceEpoch}$ext';
    await File(p.join(destDir, name)).writeAsBytes(bytes, flush: true);
    return name;
  } finally {
    client.close(force: true);
  }
}

/// بيتعرّف على نوع الصورة من أول بايتات الملف (مش من الرابط، لأن روابط كتير مالهاش امتداد).
String? _imageExt(Uint8List b) {
  bool at(int i, List<int> sig) {
    if (b.length < i + sig.length) return false;
    for (var k = 0; k < sig.length; k++) {
      if (b[i + k] != sig[k]) return false;
    }
    return true;
  }

  if (at(0, [0xFF, 0xD8, 0xFF])) return '.jpg';
  if (at(0, [0x89, 0x50, 0x4E, 0x47])) return '.png';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return '.gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) {
    return '.webp';
  }
  if (at(0, [0x42, 0x4D])) return '.bmp';
  if (at(4, [0x66, 0x74, 0x79, 0x70])) {
    // ftyp: HEIC/HEIF/AVIF
    final brand = String.fromCharCodes(b.sublist(8, 12));
    if (brand.startsWith('avi')) return '.avif';
    return '.heic';
  }
  return null;
}

// ───────────────────────── الترتيب اليدوي ─────────────────────────

/// ترتيب يدوي لكل فولدر: ترتيب الفولدرات الفرعية وترتيب الملفات اللي جوّاه.
/// المفتاح = مسار الفولدر النسبي ('' = الجذر)، والقيمة = أسماء (فولدرات أو ملفات).
/// أي حاجة مش موجودة في الترتيب (جديدة) بتتحط في الآخر بالترتيب الأبجدي.
class ManualOrderState {
  const ManualOrderState({this.folders = const {}, this.files = const {}});

  final Map<String, List<String>> folders;
  final Map<String, List<String>> files;

  static String norm(String rel) => rel.replaceAll('\\', '/').trim();

  /// بيرتّب [items] حسب الترتيب المحفوظ، والباقي أبجدياً في الآخر.
  List<T> _apply<T>(
    List<String>? order,
    List<T> items,
    String Function(T) nameOf,
  ) {
    final sorted = [...items]
      ..sort((a, b) => naturalCompare(nameOf(a), nameOf(b)));
    if (order == null || order.isEmpty) return sorted;
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    final ranked = <T>[];
    final rest = <T>[];
    for (final x in sorted) {
      (rank.containsKey(nameOf(x)) ? ranked : rest).add(x);
    }
    ranked.sort((a, b) => rank[nameOf(a)]!.compareTo(rank[nameOf(b)]!));
    return [...ranked, ...rest];
  }

  List<T> sortFolders<T>(
    String parent,
    List<T> items,
    String Function(T) name,
  ) => _apply(folders[norm(parent)], items, name);

  List<T> sortFiles<T>(String folder, List<T> items, String Function(T) name) =>
      _apply(files[norm(folder)], items, name);

  bool hasOrder(String folder) =>
      (folders[norm(folder)]?.isNotEmpty ?? false) ||
      (files[norm(folder)]?.isNotEmpty ?? false);
}

class ManualOrderNotifier extends Notifier<ManualOrderState> {
  @override
  ManualOrderState build() {
    _load();
    return const ManualOrderState();
  }

  static Map<String, List<String>> _readMap(Object? m) => {
    if (m is Map)
      for (final e in m.entries)
        if (e.value is List)
          ManualOrderState.norm('${e.key}'): (e.value as List)
              .map((x) => '$x')
              .toList(),
  };

  Future<void> _load() async {
    try {
      final f = await _prefFile('manual_order.json');
      if (!await f.exists()) return;
      final m = jsonDecode(await f.readAsString());
      if (m is! Map) return;
      state = ManualOrderState(
        folders: _readMap(m['folders']),
        files: _readMap(m['files']),
      );
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      await (await _prefFile('manual_order.json')).writeAsString(
        jsonEncode({'folders': state.folders, 'files': state.files}),
      );
    } catch (_) {}
  }

  /// [visible] = الأسماء بالترتيب الجديد. الأسماء القديمة اللي مش ظاهرة دلوقتي
  /// (مثلاً فيديوهات وإنت في تاب المزيكا) بتفضل محفوظة بعدهم.
  List<String> _merge(List<String>? old, List<String> visible) {
    final seen = visible.toSet();
    return [
      ...visible,
      for (final x in old ?? const <String>[])
        if (!seen.contains(x)) x,
    ];
  }

  Future<void> setOrder(
    String folder, {
    List<String>? folderNames,
    List<String>? fileNames,
  }) async {
    final key = ManualOrderState.norm(folder);
    final nf = {...state.folders};
    final nfi = {...state.files};
    if (folderNames != null) nf[key] = _merge(nf[key], folderNames);
    if (fileNames != null) nfi[key] = _merge(nfi[key], fileNames);
    state = ManualOrderState(folders: nf, files: nfi);
    await _save();
  }

  /// يرجّع الفولدر للترتيب الأبجدي.
  Future<void> reset(String folder) async {
    final key = ManualOrderState.norm(folder);
    final nf = {...state.folders}..remove(key);
    final nfi = {...state.files}..remove(key);
    state = ManualOrderState(folders: nf, files: nfi);
    await _save();
  }
}

final manualOrderProvider =
    NotifierProvider<ManualOrderNotifier, ManualOrderState>(
      ManualOrderNotifier.new,
    );

// ───────────────────────── خلفية التطبيق ─────────────────────────

/// الخلفية: preset جاهز (id) أو wallpaper (صورة محفوظة جوّه التطبيق).
class AppBackground {
  const AppBackground({
    this.preset = 'default',
    this.wallpaper,
    this.dim = 0.35,
    this.blur = 0,
    this.wallpapersDir = '',
  });

  final String preset;

  /// اسم ملف الـ wallpaper جوّه [wallpapersDir] (null = بنستخدم الـ preset).
  final String? wallpaper;

  /// تعتيم فوق الـ wallpaper (0 = من غير، 0.8 = غامق جداً) عشان الكلام يتقري.
  final double dim;

  /// طمس الـ wallpaper (0 = من غير).
  final double blur;
  final String wallpapersDir;

  String? get wallpaperPath {
    if (wallpaper == null || wallpapersDir.isEmpty) return null;
    final full = p.join(wallpapersDir, wallpaper!);
    return File(full).existsSync() ? full : null;
  }

  AppBackground copyWith({
    String? preset,
    String? wallpaper,
    bool clearWallpaper = false,
    double? dim,
    double? blur,
    String? wallpapersDir,
  }) => AppBackground(
    preset: preset ?? this.preset,
    wallpaper: clearWallpaper ? null : (wallpaper ?? this.wallpaper),
    dim: dim ?? this.dim,
    blur: blur ?? this.blur,
    wallpapersDir: wallpapersDir ?? this.wallpapersDir,
  );
}

class AppBackgroundNotifier extends Notifier<AppBackground> {
  @override
  AppBackground build() {
    _load();
    return const AppBackground();
  }

  Future<Directory> _dir() async {
    final d = await getApplicationSupportDirectory();
    final dir = Directory(p.join(d.path, 'wallpapers'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _load() async {
    try {
      final dir = await _dir();
      var next = state.copyWith(wallpapersDir: dir.path);
      final f = await _prefFile('background.json');
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString());
        if (m is Map) {
          next = AppBackground(
            preset: (m['preset'] as String?) ?? 'default',
            wallpaper: m['wallpaper'] as String?,
            dim: ((m['dim'] as num?) ?? 0.35).toDouble(),
            blur: ((m['blur'] as num?) ?? 0).toDouble(),
            wallpapersDir: dir.path,
          );
        }
      }
      state = next;
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      await (await _prefFile('background.json')).writeAsString(
        jsonEncode({
          'preset': state.preset,
          if (state.wallpaper != null) 'wallpaper': state.wallpaper,
          'dim': state.dim,
          'blur': state.blur,
        }),
      );
    } catch (_) {}
  }

  Future<void> _deleteOldWallpaper() async {
    final old = state.wallpaperPath;
    if (old == null) return;
    try {
      await File(old).delete();
    } catch (_) {}
  }

  /// يختار preset ويشيل الـ wallpaper.
  Future<void> setPreset(String id) async {
    await _deleteOldWallpaper();
    state = state.copyWith(preset: id, clearWallpaper: true);
    await _save();
  }

  /// wallpaper من ملف على الجهاز (Photos / Files): بننسخه جوّه التطبيق.
  Future<bool> setWallpaperFile(String sourcePath) async {
    final src = File(sourcePath);
    if (!await src.exists()) return false;
    final dir = await _dir();
    final ext = p.extension(sourcePath).isEmpty
        ? '.jpg'
        : p.extension(sourcePath);
    final name = 'wall_${DateTime.now().microsecondsSinceEpoch}$ext';
    await src.copy(p.join(dir.path, name));
    await _deleteOldWallpaper();
    state = state.copyWith(wallpaper: name, wallpapersDir: dir.path);
    await _save();
    return true;
  }

  /// wallpaper من رابط: بيتحمّل جوّه التطبيق.
  Future<void> setWallpaperUrl(String url) async {
    final dir = await _dir();
    final name = await downloadImageFromUrl(url, dir.path, prefix: 'wall');
    await _deleteOldWallpaper();
    state = state.copyWith(wallpaper: name, wallpapersDir: dir.path);
    await _save();
  }

  Future<void> removeWallpaper() async {
    await _deleteOldWallpaper();
    state = state.copyWith(clearWallpaper: true);
    await _save();
  }

  /// بيتغيّر وانت بتسحب الـ slider؛ [persist] = true لما تسيبه.
  Future<void> setDim(double v, {bool persist = true}) async {
    state = state.copyWith(dim: v.clamp(0.0, 0.85));
    if (persist) await _save();
  }

  Future<void> setBlur(double v, {bool persist = true}) async {
    state = state.copyWith(blur: v.clamp(0.0, 30.0));
    if (persist) await _save();
  }
}

final appBackgroundProvider =
    NotifierProvider<AppBackgroundNotifier, AppBackground>(
      AppBackgroundNotifier.new,
    );
