import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart' show S, stringsProvider;
import '../ui/glass.dart';
import 'update.dart';

/// Settings update row: Ahmed's usual update system (embedded manifest
/// URL, manual check, ApkDiffPatch delta per ABI, hash/package/version/
/// signature verification, automatic full-APK fallback). Nothing runs
/// until the user taps; nothing installs without the system installer.
class UpdateSettingsGroup extends ConsumerStatefulWidget {
  const UpdateSettingsGroup({super.key, this.actions});

  /// Injectable for widget tests; real actions by default.
  final UpdateActions? actions;

  @override
  ConsumerState<UpdateSettingsGroup> createState() =>
      _UpdateSettingsGroupState();
}

enum _Phase { idle, checking, upToDate, available, downloading, ready, failed }

class _UpdateSettingsGroupState extends ConsumerState<UpdateSettingsGroup> {
  late final UpdateActions _actions =
      widget.actions ?? const RealUpdateActions();
  _Phase _phase = _Phase.idle;
  UpdateCheck? _check;
  File? _apk;
  double? _progress;
  bool _fellBack = false;
  String _error = '';

  Future<void> _runCheck() async {
    setState(() {
      _phase = _Phase.checking;
      _error = '';
      _fellBack = false;
    });
    try {
      final check = await _actions.check();
      if (!mounted) return;
      setState(() {
        _check = check;
        _phase = check.plan.kind == UpdatePlanKind.upToDate
            ? _Phase.upToDate
            : _Phase.available;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _error = '$e';
      });
    }
  }

  Future<void> _download() async {
    final check = _check;
    if (check == null) return;
    setState(() {
      _phase = _Phase.downloading;
      _progress = null;
      _fellBack = false;
      _error = '';
    });
    try {
      final apk = await _actions.download(
        check,
        onProgress: (received, total) {
          if (!mounted || total <= 0) return;
          setState(() => _progress = received / total);
        },
        onFallback: (_) {
          if (mounted) setState(() => _fellBack = true);
        },
      );
      if (!mounted) return;
      setState(() {
        _apk = apk;
        _phase = _Phase.ready;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.failed;
        _error = '$e';
      });
    }
  }

  Future<void> _install(S s) async {
    final apk = _apk;
    if (apk == null) return;
    if (!await _actions.canInstall()) {
      if (!mounted) return;
      final open = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(s.t('إذن التثبيت', 'Install permission')),
          content: Text(
            s.t(
              'أندرويد محتاج إذن «تثبيت تطبيقات غير معروفة» لشغّل عشان يثبّت التحديث. افتح الإعدادات وفعّله، وبعدين ارجع واضغط تثبيت.',
              'Android needs the "install unknown apps" permission for Shaghal to install the update. Open Settings, allow it, then come back and tap Install.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.t('إلغاء', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.t('فتح الإعدادات', 'Open Settings')),
            ),
          ],
        ),
      );
      if (open == true) await _actions.openInstallSettings();
      return;
    }
    await _actions.install(apk);
  }

  String _statusText(S s) {
    final check = _check;
    return switch (_phase) {
      _Phase.idle => s.t(
        'الإصدار الحالي $kCurrentVersionName. اضغط للتحقق من وجود تحديث.',
        'Current version $kCurrentVersionName. Tap to check for updates.',
      ),
      _Phase.checking => s.t('جارٍ التحقق…', 'Checking…'),
      _Phase.upToDate => s.t(
        'أنت على أحدث إصدار (${check?.manifest.versionName ?? kCurrentVersionName}).',
        'You are on the latest version (${check?.manifest.versionName ?? kCurrentVersionName}).',
      ),
      _Phase.available => () {
        final notes = s.ar ? check!.manifest.notesAr : check!.manifest.notesEn;
        final kind = check.plan.kind == UpdatePlanKind.patch
            ? s.t('تحديث صغير (باتش)', 'Small delta patch')
            : s.t('تنزيل كامل', 'Full download');
        return '${s.t('متاح إصدار', 'Version')} ${check.manifest.versionName} — $kind'
            '${notes.isEmpty ? '' : '\n$notes'}';
      }(),
      _Phase.downloading =>
        _fellBack
            ? s.t(
                'الباتش ما نفعش، بننزّل النسخة الكاملة…',
                'Patch failed, downloading the full APK…',
              )
            : s.t('جارٍ التنزيل والتحقق…', 'Downloading and verifying…'),
      _Phase.ready => s.t(
        'التحديث جاهز ومتحقق منه. اضغط تثبيت وأكّد في مثبّت النظام.',
        'Update ready and verified. Tap Install and confirm in the system installer.',
      ),
      _Phase.failed => s.t(
        'ما قدرناش نتحقق من التحديث. اتأكد من النت وحاول تاني.',
        'Could not check for updates. Check your connection and try again.',
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final busy = _phase == _Phase.checking || _phase == _Phase.downloading;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(
              s.t('التحديثات', 'Updates'),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: context.fg54,
                letterSpacing: 0.4,
              ),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: context.fgA(0.07),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: context.fgA(0.10), width: 0.5),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.system_update_rounded,
                        size: 22,
                        color: context.fg,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          _statusText(s),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_phase == _Phase.downloading) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: _progress,
                      color: const Color(0xFF0A84FF),
                      backgroundColor: context.fgA(0.12),
                    ),
                  ],
                  if (_phase == _Phase.failed && _error.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error,
                      style: TextStyle(fontSize: 12, color: context.fg54),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  const SizedBox(height: 14),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton(
                      onPressed: busy
                          ? null
                          : switch (_phase) {
                              _Phase.available => _download,
                              _Phase.ready => () => _install(s),
                              _ => _runCheck,
                            },
                      child: Text(switch (_phase) {
                        _Phase.available => s.t(
                          'تنزيل التحديث',
                          'Download update',
                        ),
                        _Phase.ready => s.t('تثبيت', 'Install'),
                        _Phase.failed => s.t('حاول تاني', 'Retry'),
                        _ => s.t('التحقق من التحديثات', 'Check for updates'),
                      }),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
