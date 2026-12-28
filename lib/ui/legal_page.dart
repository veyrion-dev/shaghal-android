import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/providers.dart';
import 'glass.dart';

// Android port attribution: Shaghal was created by Youssef Alkhodary
// (github.com/UserJoo9/Shaghal, Apache-2.0). This Android build is a
// port of that work; the original copyright and license are kept in
// LICENSE/NOTICE in the repository.
const kDeveloperName = 'Youssef Alkhodary';
const kPortRepo = 'github.com/veyrion-dev/shaghal-android';
const kGoverningLaw = 'Egypt';
const kTermsUpdated = '2026-12-28';

class _Sec {
  const _Sec(this.title, this.body, [this.bullets = const []]);
  final String title;
  final String body;
  final List<String> bullets;
}

List<_Sec> _sections(bool ar) => ar
    ? const [
        _Sec(
          '1. الأصل والترخيص',
          'Shaghal «شغّل» من إنشاء $kDeveloperName (github.com/UserJoo9/Shaghal) ومنشور برخصة Apache 2.0. نسخة الأندرويد دي نقل (port) من نفس العمل، والكود المصدري بتاعها منشور على $kPortRepo بنفس الرخصة، مع الحفاظ على حقوق النشر الأصلية في ملفي LICENSE وNOTICE.',
        ),
        _Sec(
          '2. ملفاتك وخصوصيتك',
          'يشغّل Shaghal ملفات الوسائط المخزّنة على جهازك. لا توجد حسابات ولا إعلانات ولا أدوات تحليل، ولا يرفع التطبيق ملفاتك ولا يجمع بيانات شخصية. إذا منحت إذن الوصول إلى ملفات الجهاز (صوت/فيديو) يستخدمه التطبيق فقط لعرض وتشغيل الملفات الموجودة أصلاً على هاتفك مقسومة حسب النوع، ولا يغادر أيٌّ منها جهازك. مكتبة الاستيراد والتنزيل في مجلد التطبيق على جهازك (Android/data/dev.ahmed.shaghal/files/Shaghal) ومفضلتك وإعداداتك على جهازك. أنت وحدك المسؤول عن الملفات التي تستوردها أو تنزّلها وعن امتلاكك الحق في تشغيلها.',
        ),
        _Sec('3. الاستخدام المقبول', 'توافق على عدم:', [
          'استخدام التطبيق لانتهاك حقوق النشر أو أي حقوق أخرى لأي شخص.',
          'استخدام التطبيق بما يخالف أي قانون معمول به.',
        ]),
        _Sec(
          '4. البرمجيات التابعة لجهات خارجية',
          'يتضمن التطبيق مكوّنات مفتوحة المصدر، منها Flutter وmedia_kit/libmpv للتشغيل وFFmpeg (عبر ffmpeg_kit_flutter_new) للتحويل والدمج. تُقدَّم هذه المكوّنات برخصها الخاصة (منها LGPL/GPL لبعض مكوّنات FFmpeg) التي تسري عليها، ونصوصها في مستودع الكود.',
        ),
        _Sec(
          '5. إخلاء الضمانات',
          'يُقدَّم التطبيق "كما هو" و"حسب التوفر" دون أي ضمانات، صريحة أو ضمنية، بما فيها الملاءمة لغرض معين أو عمل التطبيق دون انقطاع أو أخطاء. لا نضمن تشغيل كل صيغة ملف على كل جهاز، ولا استمرار عمل التنزيل من كل موقع.',
        ),
        _Sec(
          '6. تحديد المسؤولية',
          'بأقصى حد يسمح به القانون، لا يتحمل المطوّر ولا ناقل نسخة الأندرويد المسؤولية عن أي أضرار غير مباشرة أو عرضية أو تبعية، ولا عن فقدان البيانات أو الملفات، الناتجة عن استخدامك التطبيق. لا تحدّ هذه الشروط من أي مسؤولية لا يجوز تحديدها قانونًا.',
        ),
        _Sec(
          '7. الإنهاء',
          'يمكنك التوقف عن استخدام التطبيق في أي وقت بحذفه. تنتهي هذه الشروط تلقائيًا إذا خالفتها، وتبقى البنود 5 و6 سارية بعد الإنهاء.',
        ),
        _Sec(
          '8. التعديلات',
          'قد تُحدَّث هذه الشروط. يبيّن تاريخ "آخر تحديث" النسخة الحالية، ويعني استمرارك في الاستخدام بعد التحديث موافقتك عليه.',
        ),
        _Sec(
          '9. القانون الواجب التطبيق',
          'تخضع هذه الشروط لقوانين $kGoverningLaw دون اعتبار لقواعد تنازع القوانين، ولا يُسقط ذلك حقوق المستهلك الإلزامية في بلد إقامتك.',
        ),
        _Sec(
          '10. التواصل',
          'للاستفسار عن نسخة الأندرويد أو الإبلاغ عن مشكلة: افتح Issue على $kPortRepo.',
        ),
      ]
    : const [
        _Sec(
          '1. Origin and license',
          'Shaghal was created by $kDeveloperName (github.com/UserJoo9/Shaghal) and is released under the Apache License 2.0. This Android build is a port of that work; its source is published at $kPortRepo under the same license, keeping the original copyright in the LICENSE and NOTICE files.',
        ),
        _Sec(
          '2. Your files and privacy',
          'Shaghal plays media files stored on your device. It has no accounts, no ads and no analytics, and it does not upload your files or collect personal data. If you grant media access (audio/video), the App uses it only to list and play files already on your phone, split by type; none of them leave your device. Your imported/downloaded library lives in the app folder on your device (Android/data/dev.ahmed.shaghal/files/Shaghal); favorites and settings stay on your device. You remain solely responsible for the files you import or download and for having the right to play them.',
        ),
        _Sec('3. Acceptable use', 'You agree not to:', [
          'use the App to infringe copyright or other rights of anyone;',
          'use the App in violation of any applicable law.',
        ]),
        _Sec(
          '4. Third-party software',
          'The App includes open-source components, including Flutter, media_kit/libmpv for playback and FFmpeg (via ffmpeg_kit_flutter_new) for conversion and muxing. They are provided under their own licenses (including LGPL/GPL for some FFmpeg components), which apply to those components; the texts are in the source repository.',
        ),
        _Sec(
          '5. Disclaimer of warranties',
          'The App is provided "as is" and "as available", without warranties of any kind, express or implied, including fitness for a particular purpose and uninterrupted or error-free operation. Playback of every format on every device, and downloads from every site, are not guaranteed.',
        ),
        _Sec(
          '6. Limitation of liability',
          'To the maximum extent permitted by law, neither the original developer nor the Android porter is liable for any indirect, incidental or consequential damages, or for loss of data or files, arising from your use of the App. Nothing in these Terms limits liability that cannot be limited by law.',
        ),
        _Sec(
          '7. Termination',
          'You may stop using the App at any time by deleting it. These Terms end automatically if you breach them, and Sections 5 and 6 survive termination.',
        ),
        _Sec(
          '8. Changes',
          'These Terms may be updated. The "Last updated" date shows the current version; continued use after an update means you accept it.',
        ),
        _Sec(
          '9. Governing law',
          'These Terms are governed by the laws of $kGoverningLaw, without regard to conflict-of-law rules. This does not remove mandatory consumer rights you have in your country of residence.',
        ),
        _Sec(
          '10. Contact',
          'Questions about the Android build or bug reports: open an issue at $kPortRepo.',
        ),
      ];

class TermsPage extends ConsumerWidget {
  const TermsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final secs = _sections(s.ar);

    return Rtl(
      child: Scaffold(
        body: GlassBackground(
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: Row(
                    textDirection: TextDirection.ltr,
                    children: [
                      GlassIconButton(
                        icon: Icons.chevron_left_rounded,
                        size: 46,
                        iconSize: 30,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          s.t('شروط الخدمة', 'Terms of Service'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      8,
                      20,
                      40 + MediaQuery.paddingOf(context).bottom,
                    ),
                    children: [
                      Text(
                        s.t(
                          'آخر تحديث: $kTermsUpdated',
                          'Last updated: $kTermsUpdated',
                        ),
                        style: TextStyle(fontSize: 13, color: context.fg54),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        s.t(
                          'تحكم هذه الشروط استخدامك لتطبيق Shaghal على أندرويد، وهو نقل (port) لتطبيق الآيفون الأصلي من Youssef Alkhodary. باستخدامك التطبيق فأنت توافق عليها.',
                          'These Terms govern your use of Shaghal for Android, a port of the original iPhone app by Youssef Alkhodary. By using the App you agree to them.',
                        ),
                        style: const TextStyle(fontSize: 15, height: 1.5),
                      ),
                      for (final sec in secs) ...[
                        const SizedBox(height: 22),
                        Text(
                          sec.title,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          sec.body,
                          style: const TextStyle(fontSize: 15, height: 1.5),
                        ),
                        for (final b in sec.bullets)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '•  ',
                                  style: TextStyle(fontSize: 15),
                                ),
                                Expanded(
                                  child: Text(
                                    b,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      height: 1.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
