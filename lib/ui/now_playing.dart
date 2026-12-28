import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' show PlaylistMode;
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_item.dart';
import '../services/native_bridge.dart';
import '../state/providers.dart';
import 'artwork.dart';
import 'glass.dart';

String formatSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var v = bytes.toDouble();
  var u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return '${v.toStringAsFixed(u == 0 ? 0 : 1)} ${units[u]}';
}

String formatDuration(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

void openFullPlayer(BuildContext context) {
  Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const FullPlayerPage()));
}

class MiniPlayer extends ConsumerStatefulWidget {
  const MiniPlayer({super.key});

  @override
  ConsumerState<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends ConsumerState<MiniPlayer> {
  double _dragY = 0;
  bool _dragging = false;

  Future<void> _dismissTrack(PlayerController ctrl) async {
    HapticFeedback.mediumImpact();
    setState(() {
      _dragging = false;
      _dragY = 0;
    });
    await ctrl.stopAndClear();
    ref.invalidate(currentItemProvider);
  }

  @override
  Widget build(BuildContext context) {
    final item = ref.watch(currentItemProvider).value;
    final playing = ref.watch(playingProvider).value ?? false;
    final ctrl = ref.watch(playerProvider);
    if (item == null) return const SizedBox.shrink();

    final opacity = (1 - (_dragY / 110)).clamp(0.35, 1.0);

    // opaque: المنطقة الشفافة/الـ platform view بتخلّي اللمس يعدّي للقايمة اللي وراها
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => openFullPlayer(context),
      onVerticalDragStart: (_) => setState(() => _dragging = true),
      onVerticalDragUpdate: (d) {
        final next = (_dragY + d.delta.dy).clamp(0.0, 120.0);
        if (next != _dragY) setState(() => _dragY = next);
      },
      onVerticalDragEnd: (d) {
        final vy = d.velocity.pixelsPerSecond.dy;
        if (_dragY > 28 || vy > 240) {
          _dismissTrack(ctrl);
        } else {
          setState(() {
            _dragging = false;
            _dragY = 0;
          });
        }
      },
      onVerticalDragCancel: () => setState(() {
        _dragging = false;
        _dragY = 0;
      }),
      child: AnimatedOpacity(
        duration: _dragging ? Duration.zero : const Duration(milliseconds: 180),
        opacity: opacity,
        child: AnimatedContainer(
          duration: _dragging
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _dragY, 0),
          child: Glass(
            interactive: true,
            radius: 34,
            padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
            child: Row(
              children: [
                Artwork(
                  path: item.path,
                  size: 46,
                  radius: 23,
                  isVideo: item.isVideo,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.queue_music_rounded, size: 26),
                  color: context.fg,
                  tooltip: 'Queue',
                  onPressed: () => openQueueSheet(context),
                ),
                IconButton(
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 30,
                  ),
                  color: context.fg,
                  onPressed: ctrl.player.playOrPause,
                ),
                IconButton(
                  icon: const Icon(Icons.skip_next_rounded, size: 30),
                  color: context.fg,
                  onPressed: ctrl.player.next,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class FullPlayerPage extends ConsumerStatefulWidget {
  const FullPlayerPage({super.key});

  @override
  ConsumerState<FullPlayerPage> createState() => _FullPlayerPageState();
}

class _FullPlayerPageState extends ConsumerState<FullPlayerPage> {
  static const _rates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
  int _rateIndex = 2;

  /// ملء الشاشة (cover) ولا احتواء (contain) للفيديو.
  bool _fill = false;
  BoxFit get _fit => _fill ? BoxFit.cover : BoxFit.contain;

  bool _controlsVisible = true;
  Timer? _hideTimer;
  bool _inPip = false;
  bool _pipSupported = false;
  String? _lastPipState;

  // حالة الإيماءات والمؤشر المؤقت.
  String? _indicatorText;
  IconData? _indicatorIcon;
  Timer? _indicatorTimer;
  Offset? _panStart;
  String? _panMode; // seek | brightness | volume
  Duration _panStartPos = Duration.zero;
  Duration _panSeekDelta = Duration.zero;
  double _panStartLevel = 0.5;
  double _brightness = 0.5;
  bool _longPressRate = false;

  @override
  void initState() {
    super.initState();
    final bridge = NativeBridge.instance;
    bridge.onPipModeChanged = (inPip) {
      if (mounted) setState(() => _inPip = inPip);
    };
    bridge.onPipAction = (action) {
      final ctrl = ref.read(playerProvider);
      if (action.endsWith('PIP_PLAY_PAUSE')) {
        ctrl.player.playOrPause();
      } else if (action.endsWith('PIP_NEXT')) {
        ctrl.player.next();
      }
    };
    bridge.pipSupported().then((v) {
      if (mounted) setState(() => _pipSupported = v);
    });
    bridge.getBrightness().then((v) => _brightness = v);
    _armHideTimer();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _indicatorTimer?.cancel();
    final bridge = NativeBridge.instance;
    bridge.onPipModeChanged = null;
    bridge.onPipAction = null;
    bridge.setPipState(playing: false, isVideo: false, aspectW: 16, aspectH: 9);
    bridge.setBrightness(-1);
    super.dispose();
  }

  void _armHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      final playing = ref.read(playingProvider).value ?? false;
      final item = ref.read(currentItemProvider).value;
      if (playing && (item?.isVideo ?? false)) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _armHideTimer();
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _armHideTimer();
  }

  void _showIndicator(IconData icon, String text, {bool sticky = false}) {
    _indicatorTimer?.cancel();
    setState(() {
      _indicatorIcon = icon;
      _indicatorText = text;
    });
    if (!sticky) {
      _indicatorTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _indicatorText = null);
      });
    }
  }

  void _hideIndicator() {
    _indicatorTimer?.cancel();
    if (mounted) setState(() => _indicatorText = null);
  }

  (int, int) _aspect(PlayerController ctrl) {
    try {
      final w = ctrl.player.state.width;
      final h = ctrl.player.state.height;
      if (w != null && h != null && w > 0 && h > 0) return (w, h);
    } catch (_) {}
    return (16, 9);
  }

  void _pushPipState(PlayerController ctrl, MediaItem? item, bool playing) {
    final (w, h) = _aspect(ctrl);
    final key = '$playing|${item?.isVideo}|$w|$h|${item?.path}';
    if (key == _lastPipState) return;
    _lastPipState = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      NativeBridge.instance.setPipState(
        playing: playing,
        isVideo: item?.isVideo ?? false,
        aspectW: w,
        aspectH: h,
      );
    });
  }

  /// طبقة الإيماءات فوق الفيديو/الغلاف وتحت التحكم، فالأزرار وشريط
  /// التقدم ما بيتصارعوش معاها. الشمال/اليمين فيزيائي دايماً.
  Widget _gestureLayer(PlayerController ctrl, Widget child) {
    final gesturesOn = ref.watch(playerGesturesProvider);
    return LayoutBuilder(
      builder: (context, bc) {
        final width = bc.maxWidth;
        final height = bc.maxHeight;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: gesturesOn
              ? (d) => _doubleTapAt = d.localPosition
              : null,
          onDoubleTap: gesturesOn
              ? () {
                  final right = (_doubleTapAt?.dx ?? 0) > width / 2;
                  final delta = Duration(seconds: right ? 10 : -10);
                  ctrl.player.seek(ctrl.player.state.position + delta);
                  _showIndicator(
                    right ? Icons.forward_10_rounded : Icons.replay_10_rounded,
                    right ? '+10s' : '-10s',
                  );
                  _showControls();
                }
              : null,
          onLongPressStart: gesturesOn
              ? (_) {
                  _longPressRate = true;
                  ctrl.player.setRate(2.0);
                  _showIndicator(
                    Icons.fast_forward_rounded,
                    '2x',
                    sticky: true,
                  );
                }
              : null,
          onLongPressEnd: gesturesOn
              ? (_) {
                  if (_longPressRate) {
                    _longPressRate = false;
                    ctrl.player.setRate(_rates[_rateIndex]);
                    _hideIndicator();
                  }
                }
              : null,
          onPanStart: gesturesOn
              ? (d) {
                  _panStart = d.localPosition;
                  _panMode = null;
                  _panStartPos = ctrl.player.state.position;
                  _panSeekDelta = Duration.zero;
                }
              : null,
          onPanUpdate: gesturesOn
              ? (d) {
                  final start = _panStart;
                  if (start == null) return;
                  final dx = d.localPosition.dx - start.dx;
                  final dy = d.localPosition.dy - start.dy;
                  if (_panMode == null) {
                    if (dx.abs() < 14 && dy.abs() < 14) return;
                    if (dx.abs() >= dy.abs()) {
                      _panMode = 'seek';
                    } else {
                      _panMode = start.dx < width / 2 ? 'brightness' : 'volume';
                      _panStartLevel = _panMode == 'brightness'
                          ? _brightness
                          : (ctrl.player.state.volume / 100).clamp(0.0, 1.0);
                    }
                  }
                  if (_panMode == 'seek') {
                    _panSeekDelta = gestureSeekDelta(dx, width);
                    final target = _panStartPos + _panSeekDelta;
                    final sign = _panSeekDelta.isNegative ? '-' : '+';
                    _showIndicator(
                      _panSeekDelta.isNegative
                          ? Icons.fast_rewind_rounded
                          : Icons.fast_forward_rounded,
                      '$sign${formatDuration(_panSeekDelta.abs())} · '
                      '${formatDuration(target < Duration.zero ? Duration.zero : target)}',
                      sticky: true,
                    );
                  } else {
                    final level = gestureLevel(_panStartLevel, dy, height);
                    if (_panMode == 'brightness') {
                      _brightness = level;
                      NativeBridge.instance.setBrightness(level);
                      _showIndicator(
                        Icons.brightness_6_rounded,
                        '${(level * 100).round()}%',
                        sticky: true,
                      );
                    } else {
                      ctrl.player.setVolume(level * 100);
                      _showIndicator(
                        level == 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        '${(level * 100).round()}%',
                        sticky: true,
                      );
                    }
                  }
                }
              : null,
          onPanEnd: gesturesOn
              ? (_) {
                  if (_panMode == 'seek' && _panSeekDelta != Duration.zero) {
                    ctrl.player.seek(_panStartPos + _panSeekDelta);
                  }
                  _panStart = null;
                  _panMode = null;
                  _hideIndicator();
                  _showControls();
                }
              : null,
          onPanCancel: gesturesOn
              ? () {
                  _panStart = null;
                  _panMode = null;
                  _hideIndicator();
                }
              : null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              child,
              if (_indicatorText != null)
                Center(
                  child: IgnorePointer(
                    child: Glass(
                      radius: 24,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(_indicatorIcon, size: 26),
                          const SizedBox(width: 10),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              _indicatorText!,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Offset? _doubleTapAt;

  Widget _fadeControls(Widget child) => AnimatedOpacity(
    opacity: _controlsVisible ? 1 : 0,
    duration: const Duration(milliseconds: 220),
    child: IgnorePointer(ignoring: !_controlsVisible, child: child),
  );

  @override
  Widget build(BuildContext context) {
    final ctrl = ref.watch(playerProvider);
    final item = ref.watch(currentItemProvider).value;
    final playing = ref.watch(playingProvider).value ?? false;
    final shuffle = ref.watch(shuffleProvider).value ?? false;
    final s = ref.watch(stringsProvider);
    final isFav =
        item != null &&
        ref.watch(favoritesProvider.select((f) => f.contains(favKey(item))));
    final isVideo = item?.isVideo ?? false;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    _pushPipState(ctrl, item, playing);

    // في وضع PiP: الفيديو بس، من غير أي تحكم (النظام بيحط أزراره).
    if (_inPip && isVideo) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Video(
          controller: ctrl.video,
          controls: NoVideoControls,
          fit: _fit,
        ),
      );
    }

    // أفقي + فيديو: الفيديو يملأ الشاشة كلها والتحكم طبقة فوقه
    // مستقيمة. قبل كده التخطيط العمودي كان بيتلف زي ما هو، فالفيديو
    // يبقى شريط أسود صغير والتحكم واخد باقي الشاشة.
    if (landscape && isVideo) {
      return Rtl(
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              _gestureLayer(
                ctrl,
                Video(
                  controller: ctrl.video,
                  controls: NoVideoControls,
                  fit: _fit,
                ),
              ),
              SafeArea(
                child: _fadeControls(
                  Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: _topBar(context, s, item, isFav),
                      ),
                      const Spacer(),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: _controls(
                          context,
                          s,
                          ctrl,
                          playing: playing,
                          shuffle: shuffle,
                          isVideo: true,
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const _AutoplayCountdown(),
            ],
          ),
        ),
      );
    }

    return Rtl(
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            GlassBackground(
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      _fadeControls(_topBar(context, s, item, isFav)),
                      const SizedBox(height: 16),
                      Expanded(
                        child: _gestureLayer(
                          ctrl,
                          isVideo
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(24),
                                  child: Video(
                                    controller: ctrl.video,
                                    controls: NoVideoControls,
                                    fit: _fit,
                                  ),
                                )
                              : item == null
                              ? const SizedBox.shrink()
                              : Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 340,
                                      maxHeight: 340,
                                    ),
                                    child: AspectRatio(
                                      aspectRatio: 1,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            36,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                              color: Colors.black54,
                                              blurRadius: 40,
                                              offset: Offset(0, 20),
                                            ),
                                          ],
                                        ),
                                        child: LayoutBuilder(
                                          builder: (context, bc) => Artwork(
                                            path: item.path,
                                            size: bc.maxWidth,
                                            radius: 36,
                                            iconSize: bc.maxWidth * 0.35,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      _fadeControls(
                        _controls(
                          context,
                          s,
                          ctrl,
                          playing: playing,
                          shuffle: shuffle,
                          isVideo: isVideo,
                          compact: false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const _AutoplayCountdown(),
          ],
        ),
      ),
    );
  }

  /// الرجوع دايماً على الشمال (زي iOS وسحب الحافة)، والعنوان بيتبع اتجاه اللغة.
  Widget _topBar(BuildContext context, S s, MediaItem? item, bool isFav) {
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        GlassIconButton(
          icon: Icons.chevron_left_rounded,
          size: 46,
          iconSize: 30,
          onPressed: () => Navigator.of(context).pop(),
        ),
        const SizedBox(width: 10),
        if (item != null) ...[
          GlassIconButton(
            icon: isFav
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            size: 46,
            tint: isFav ? const Color(0xFFFF2D55) : null,
            onPressed: () => ref.read(favoritesProvider.notifier).toggle(item),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Text(
            item?.name ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }

  /// الشريط والأزرار دايماً LTR: السابق شمال والتالي يمين، والتقدّم
  /// من الشمال لليمين. [compact] للوضع الأفقي (أزرار أصغر فوق الفيديو).
  Widget _controls(
    BuildContext context,
    S s,
    PlayerController ctrl, {
    required bool playing,
    required bool shuffle,
    required bool isVideo,
    required bool compact,
  }) {
    final btn = compact ? 46.0 : 54.0;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Glass(
            radius: 28,
            padding: EdgeInsets.fromLTRB(12, 6, 12, 12),
            child: _SeekBody(),
          ),
          SizedBox(height: compact ? 10 : 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              GlassIconButton(
                icon: Icons.skip_previous_rounded,
                size: btn,
                iconSize: 30,
                onPressed: ctrl.player.previous,
              ),
              GlassIconButton(
                icon: Icons.replay_10_rounded,
                size: btn,
                iconSize: 28,
                onPressed: () => ctrl.player.seek(
                  ctrl.player.state.position - const Duration(seconds: 10),
                ),
              ),
              GlassIconButton(
                icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: compact ? 62 : 76,
                iconSize: 42,
                tint: const Color(0xFF0A84FF),
                onPressed: ctrl.player.playOrPause,
              ),
              GlassIconButton(
                icon: Icons.forward_10_rounded,
                size: btn,
                iconSize: 28,
                onPressed: () => ctrl.player.seek(
                  ctrl.player.state.position + const Duration(seconds: 10),
                ),
              ),
              GlassIconButton(
                icon: Icons.skip_next_rounded,
                size: btn,
                iconSize: 30,
                onPressed: ctrl.player.next,
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 14,
            runSpacing: 10,
            children: [
              GlassIconButton(
                icon: Icons.shuffle_rounded,
                size: 46,
                iconSize: 22,
                tint: shuffle ? const Color(0xFF0A84FF) : null,
                onPressed: () => ctrl.player.setShuffle(!shuffle),
              ),
              GlassIconButton(
                icon: Icons.queue_music_rounded,
                size: 46,
                iconSize: 24,
                onPressed: () => openQueueSheet(context),
              ),
              GestureDetector(
                onTap: () {
                  setState(() => _rateIndex = (_rateIndex + 1) % _rates.length);
                  ctrl.player.setRate(_rates[_rateIndex]);
                },
                child: Glass(
                  interactive: true,
                  radius: 20,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  child: Text(
                    '${s.t('السرعة', 'Speed')} \u2066${_rates[_rateIndex]}x\u2069',
                    style: TextStyle(
                      color: context.fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (isVideo) ...[
                GlassIconButton(
                  icon: Icons.picture_in_picture_alt_rounded,
                  size: 46,
                  iconSize: 24,
                  tint: _pipSupported ? null : context.fg38,
                  onPressed: _pipSupported
                      ? () {
                          final (w, h) = _aspect(ctrl);
                          NativeBridge.instance.enterPip(
                            aspectW: w,
                            aspectH: h,
                          );
                        }
                      : () {},
                ),
                GestureDetector(
                  onTap: () => setState(() => _fill = !_fill),
                  child: Glass(
                    interactive: true,
                    radius: 20,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    child: Text(
                      _fill
                          ? s.t('احتواء', 'Contain')
                          : s.t('ملء الشاشة', 'Fill'),
                      style: TextStyle(
                        color: context.fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// عدّاد الحلقة اللي بعدها: بيظهر في آخر ٥ ثواني من الفيديو لو في
/// عنصر تالي والإعداد شغّال ومفيش تكرار. الإلغاء بيمنع التقدّم
/// التلقائي، و«شغّل دلوقتي» بيقفز فوراً.
class _AutoplayCountdown extends ConsumerStatefulWidget {
  const _AutoplayCountdown();

  @override
  ConsumerState<_AutoplayCountdown> createState() => _AutoplayCountdownState();
}

class _AutoplayCountdownState extends ConsumerState<_AutoplayCountdown> {
  String? _cancelledKey;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final ctrl = ref.watch(playerProvider);
    final item = ref.watch(currentItemProvider).value;
    final pos = ref.watch(positionProvider).value ?? Duration.zero;
    final dur = ref.watch(durationProvider).value ?? Duration.zero;
    final enabled = ref.watch(autoplayNextProvider);
    final repeat = ref.watch(repeatModeProvider).value ?? PlaylistMode.none;
    final next = ctrl.nextInQueue;
    final show = shouldShowAutoplayCountdown(
      enabled: enabled,
      isVideo: item?.isVideo ?? false,
      hasNext: next != null,
      repeatActive: repeat != PlaylistMode.none,
      position: pos,
      duration: dur,
      cancelled: item != null && _cancelledKey == favKey(item),
    );
    if (!show || item == null || next == null) {
      return const SizedBox.shrink();
    }
    final remaining = (dur - pos).inSeconds + 1;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return PositionedDirectional(
      end: 16,
      bottom: landscape ? 150 : 330,
      child: Glass(
        radius: 24,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: SizedBox(
          width: 270,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.t(
                  'الحلقة اللي بعدها بعد $remaining ثواني',
                  'Next episode in ${remaining}s',
                ),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                next.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: context.fg70),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () {
                      ctrl.cancelAutoplayNext();
                      setState(() => _cancelledKey = favKey(item));
                    },
                    child: Text(s.t('إلغاء', 'Cancel')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => ctrl.player.next(),
                    child: Text(s.t('شغّل دلوقتي', 'Play now')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// الشريط والأوقات لوحدهم عشان تحديث الموضع (كل أجزاء من الثانية) ما يعيدش بناء
/// باقي الصفحة والزجاج النيتيف، وده كان من أسباب الرعشة.
class _SeekBody extends ConsumerStatefulWidget {
  const _SeekBody();

  @override
  ConsumerState<_SeekBody> createState() => _SeekBodyState();
}

class _SeekBodyState extends ConsumerState<_SeekBody> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final ctrl = ref.watch(playerProvider);
    final pos = ref.watch(positionProvider).value ?? Duration.zero;
    final dur = ref.watch(durationProvider).value ?? Duration.zero;

    final max = dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
    final value = (_drag ?? pos.inMilliseconds.toDouble())
        .clamp(0.0, max)
        .toDouble();
    final shown = Duration(milliseconds: value.round());

    return Column(
      children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: SliderComponentShape.noOverlay,
            activeTrackColor: context.fg,
            inactiveTrackColor: context.fg24,
            thumbColor: context.fg,
          ),
          child: Slider(
            value: value,
            min: 0,
            max: max,
            onChanged: (v) => setState(() => _drag = v),
            onChangeEnd: (v) {
              ctrl.player.seek(Duration(milliseconds: v.round()));
              setState(() => _drag = null);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                formatDuration(shown),
                style: TextStyle(fontSize: 12, color: context.fg70),
              ),
              Text(
                formatDuration(dur),
                style: TextStyle(fontSize: 12, color: context.fg70),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// ورقة «التشغيل الحالي»: قائمة التشغيل الفعلية بترتيبها، العنصر
/// الحالي مميّز، دوس للقفز، اسحب من المقبض لإعادة الترتيب، وزر
/// التكرار (مقفول/الكل/واحد) في الرأس.
void openQueueSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => const _QueueSheet(),
  );
}

class _QueueSheet extends ConsumerWidget {
  const _QueueSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final ctrl = ref.watch(playerProvider);
    // إعادة البناء مع كل تغيير في قائمة التشغيل أو وضع التكرار.
    ref.watch(playlistProvider);
    final repeat = ref.watch(repeatModeProvider).value ?? PlaylistMode.none;
    final playing = ref.watch(playingProvider).value ?? false;
    final entries = ctrl.queueEntries;
    final current = ctrl.currentQueueIndex;
    final height = MediaQuery.sizeOf(context).height * 0.78;

    return Rtl(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        child: Glass(
          radius: 30,
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
          child: SizedBox(
            height: height,
            child: Column(
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: context.fg38,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.t('التشغيل الحالي', 'Now playing queue'),
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              s.t(
                                '${entries.length} ملف في القائمة',
                                '${entries.length} in queue',
                              ),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: context.fg54,
                              ),
                            ),
                          ],
                        ),
                      ),
                      // وضع التكرار: مقفول ← الكل ← واحد.
                      GestureDetector(
                        onTap: () => ctrl.cycleRepeat(),
                        child: Glass(
                          interactive: true,
                          radius: 18,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 9,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                repeat == PlaylistMode.single
                                    ? Icons.repeat_one_rounded
                                    : Icons.repeat_rounded,
                                size: 19,
                                color: repeat == PlaylistMode.none
                                    ? context.fg54
                                    : const Color(0xFF0A84FF),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                switch (repeat) {
                                  PlaylistMode.none => s.t(
                                    'التكرار مقفول',
                                    'Repeat off',
                                  ),
                                  PlaylistMode.loop => s.t(
                                    'تكرار الكل',
                                    'Repeat all',
                                  ),
                                  PlaylistMode.single => s.t(
                                    'تكرار واحد',
                                    'Repeat one',
                                  ),
                                },
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: repeat == PlaylistMode.none
                                      ? context.fg54
                                      : const Color(0xFF0A84FF),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              s.t(
                                'قائمة التشغيل فاضية.\nشغّل أي أغنية أو فيديو وهتلاقي القائمة هنا.',
                                'The queue is empty.\nPlay any track or video and the queue will appear here.',
                              ),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                height: 1.7,
                                color: context.fg70,
                              ),
                            ),
                          ),
                        )
                      : ReorderableListView.builder(
                          buildDefaultDragHandles: false,
                          padding: EdgeInsets.fromLTRB(
                            4,
                            4,
                            4,
                            16 + MediaQuery.paddingOf(context).bottom,
                          ),
                          itemCount: entries.length,
                          onReorder: (oldIndex, newIndex) =>
                              ctrl.reorderQueue(oldIndex, newIndex),
                          itemBuilder: (context, index) {
                            final item = entries[index];
                            final active = index == current;
                            return Container(
                              key: ValueKey('queue_${index}_${item.path}'),
                              margin: const EdgeInsets.symmetric(vertical: 2),
                              decoration: BoxDecoration(
                                color: active
                                    ? const Color(0xFF0A84FF)
                                          .withValues(alpha: 0.16)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: Material(
                                type: MaterialType.transparency,
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  leading: SizedBox(
                                    width: 50,
                                    height: 50,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        Artwork(
                                          path: item.path,
                                          size: 50,
                                          radius: 12,
                                          isVideo: item.isVideo,
                                        ),
                                        if (active)
                                          DecoratedBox(
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              color: Colors.black54,
                                            ),
                                            child: Center(
                                              child: _WaveBars(
                                                playing: playing,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  title: Text(
                                    item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: active
                                          ? const Color(0xFF0A84FF)
                                          : context.fg,
                                    ),
                                  ),
                                  subtitle: Text(
                                    [
                                      if (item.folder.isNotEmpty) item.folder,
                                      if (item.durationMs != null &&
                                          item.durationMs! > 0)
                                        formatDuration(
                                          Duration(
                                            milliseconds: item.durationMs!,
                                          ),
                                        )
                                      else
                                        formatSize(item.size),
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: context.fg54,
                                    ),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 20,
                                        ),
                                        color: context.fg54,
                                        tooltip: s.t(
                                          'إزالة من القائمة',
                                          'Remove from queue',
                                        ),
                                        onPressed: () =>
                                            ctrl.removeQueueIndex(index),
                                      ),
                                      ReorderableDragStartListener(
                                        index: index,
                                        child: Icon(
                                          Icons.drag_handle_rounded,
                                          color: context.fg38,
                                        ),
                                      ),
                                    ],
                                  ),
                                  onTap: () => ctrl.jumpToQueueIndex(index),
                                ),
                              ),
                            );
                          },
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

/// أعمدة موجة صغيرة بتتحرك وقت التشغيل وتقف وقت الإيقاف المؤقت.
class _WaveBars extends StatefulWidget {
  const _WaveBars({required this.playing});
  final bool playing;

  @override
  State<_WaveBars> createState() => _WaveBarsState();
}

class _WaveBarsState extends State<_WaveBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _ctrl.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_WaveBars old) {
    super.didUpdateWidget(old);
    if (widget.playing && !_ctrl.isAnimating) {
      _ctrl.repeat(reverse: true);
    } else if (!widget.playing && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = _ctrl.value;
        final heights = [
          8 + 10 * (0.5 + 0.5 * (t * 2 - 1).abs()),
          16 - 9 * t,
          7 + 11 * t,
          13 - 6 * (t * 2 - 1).abs(),
        ];
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (final h in heights)
              Container(
                width: 3,
                height: h,
                margin: const EdgeInsets.symmetric(horizontal: 1.2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
          ],
        );
      },
    );
  }
}
