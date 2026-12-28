# Shaghal — شغّل (Android)

**English** · [العربية](README.ar.md)

A black, Liquid Glass audio/video player, downloader, and converter for
Android, built with Flutter. It plays almost any format—including
`.opus`, `.flac`, `.ogg`, `.mkv`, and `.webm`—and organizes your library
the way you actually keep it: **one folder per artist**.

> **This is an Android port** of [UserJoo9/Shaghal](https://github.com/UserJoo9/Shaghal),
> the iPhone app created by **Youssef Alkhodary**. The original design,
> features, name, and icon are his; this repository adapts the app to
> Android (background playback service, share-intent queue, SAF folder
> import, FFmpeg muxing) and adds an in-app updater. Licensed under the
> same [Apache License 2.0](LICENSE), with the original copyright kept in
> [NOTICE](NOTICE).

## Download

Grab the APK for your phone from the
[latest release](https://github.com/veyrion-dev/shaghal-android/releases/latest):

| File | For |
| --- | --- |
| `shaghal-vX.Y.Z-arm64-v8a.apk` | Most modern phones (start here) |
| `shaghal-vX.Y.Z-armeabi-v7a.apk` | Older 32-bit devices |
| `shaghal-vX.Y.Z-x86_64.apk` | Emulators / x86_64 devices |

Each file contains exactly one architecture. `SHA256SUMS.txt` in the
release lets you verify your download. The first releases are
**debug-signed test builds** until a fixed signing key is in place, and
the app is not yet proven on every device—your first install is the test.

Updates are built in: **Settings → Updates → Check for updates** reads
`update.json` from the latest release, downloads a small per-architecture
delta patch when one applies (verified by hash, package, version, and
signing certificate), and falls back to the full APK automatically if
anything does not verify. Nothing installs without the system
installer's confirmation.

## Features

- **Plays (almost) everything.** Powered by media_kit (libmpv / FFmpeg),
  so OPUS, MKV, FLAC, OGG, WebM and friends play directly, no conversion.
- **Background playback.** Foreground media service with notification,
  lock-screen and headset controls, shuffle, 0.5x–2.0x speed, ±10s skip,
  queue playback, and position/track resume across restarts.
- **Continue watching, next-episode countdown, gestures & PiP.**
  Playback position is saved per file: a «Continue watching» row (poster,
  progress bar, time left) resumes exactly where you stopped, watched
  episodes (≥95%) get a ✓ badge and folders show unwatched counts. In
  the last 5 seconds a countdown offers the next episode (cancel or play
  now; toggle in Settings → Playback). Full-player gestures: horizontal
  drag seeks, vertical drags set brightness (left) and volume (right),
  double-tap skips ±10s, long-press plays at 2x while held, tap toggles
  controls. Videos enter picture-in-picture from the player button or
  automatically when you leave the app while one is playing, with
  play/pause and next actions in the PiP window.
- **Automatic device discovery.** With your permission (asked in-app,
  never at launch), Shaghal finds the audio and video already on your
  phone via MediaStore and splits them strictly by type: the Video tab
  shows only videos, the Music tab only audio, Favorites both. Folders
  keep their real structure (DCIM, Movies, Download, Music…), nothing
  is copied or moved, and refresh re-scans. Android 14 partial video
  access is supported.
- **Queue, sections, layout & search.** «Now playing queue» sheet from the
  mini/full player (tap to jump, drag to reorder, repeat off/all/one,
  remove items); video tab opens with a Short videos row (≤3 min) over a
  flat Videos list, music gets the same flat list; layout dialog switches
  Sections / List / Grid and sorts by date, name, duration, size or play
  count (ascending/descending, persisted); search across video + audio
  and a recently-played history (last 50, with play counts). Folder view
  stays one chip away and manual folder order still wins inside it.
- **Folder-first library.** One folder per artist (nested folders kept),
  sort by folder/date/name, favorites, swipe to delete, move files
  between folders, manual drag ordering, folder icons/photos, and
  background presets or your own wallpaper.
- **Downloader & internal browser.** Paste a link, share one into Shaghal
  from YouTube/TikTok/Instagram/your browser (links queue up), or browse
  in-app and capture streams. Choose quality, format, bitrate, and target
  folder. Optional custom extractor API (e.g. Cobalt / yt-dlp) in
  Settings.
- **Batch converter.** FFmpeg-powered conversion of whole folders or
  picked files between MP3, M4A, OPUS, OGG, FLAC, WAV, AAC, MP4, MKV,
  MOV, WEBM, AVI and more.
- **Thumbnails.** Embedded cover art for audio, frame previews for video.
- **Arabic & English.** Auto (device language) / Arabic / English in
  Settings, applied immediately, full RTL/LTR.
- **Liquid Glass UI.** The original glass design, with the frosted-glass
  fallback rendering on Android; Clear/Regular styles, Dark/Light/System.

## Where your files live

Two sources merge into one library, split by type:

1. **Your device's own files** (automatic discovery): after you allow
   media access from the in-app card, everything MediaStore knows —
   DCIM, Movies, Download, Music, your anime folders — appears in
   place, videos in the Video tab and music in the Music tab. Files
   are not copied; deleting one asks through the system confirmation,
   and moving device files inside the app is not possible (use a file
   manager, or import a copy).
2. **The app folder** for imports, downloads, and conversions:

```
Android/data/dev.ahmed.shaghal/files/Shaghal/
```

You can copy music/videos there with any file manager (folders are
kept—one folder per artist works best), or use **Import files /
Import folder** inside the app, which copies through the system
picker. A file that is in both places appears once. Deleting the app
deletes the app folder, so keep your originals elsewhere. Without the
media permission, only the app folder shows — the app still works.

## Supported formats

Audio: mp3, m4a, aac, wav, flac, ogg, oga, **opus**, wma, aiff, aif,
aifc, caf, amr, ape, wv, mka, mpc, dsf, dff, alac, mp2, ac3, eac3, dts,
tta, m4b, m4r, spx, mid, midi, weba

Video: mp4, m4v, mov, mkv, avi, webm, wmv, flv, ts, mts, m2ts, 3gp, 3g2,
mpg, mpeg, ogv, vob, divx, asf, rm, rmvb, f4v, mxf

## Build it yourself

Requirements: Flutter (stable, 3.50.4 is what CI pins) and the Android SDK.

```bash
flutter pub get
python3 assets/icon/generate_icon.py   # launcher icons from the original artwork
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release --split-per-abi
```

CI (`.github/workflows/build-apk.yml`) runs format/analyze/test, builds
the split APKs, verifies each APK carries a single architecture plus the
libmpv/FFmpeg/ApkDiffPatch native libraries, and publishes a GitHub
Release with `SHA256SUMS.txt` and `update.json` on manual runs.

## Android port notes

What changed from the iPhone original, and why:

- **Share Extension → share intents.** `ACTION_SEND`/`SEND_MULTIPLE`
  (text/plain) queue shared links natively; `shaghal://download?url=…`
  deep links work too.
- **Files app → app folder + SAF.** The library lives in the app-specific
  external folder; folder import walks the system picker's document tree
  and copies media in, preserving structure.
- **AVFoundation → FFmpeg.** Muxing and audio extraction run through
  FFmpegKit, the same engine as the converter.
- **Control Center → media session.** audio_service foreground service
  (mediaPlayback) with notification and lock-screen controls; the
  notification permission is asked on first play, not at launch.
- **Native Liquid Glass → frosted fallback.** Apple's UIGlassEffect has
  no Android equivalent; the bundled `liquid_design` package renders its
  Flutter frosted-glass fallback on Android.
- **AirPlay** has no Android equivalent and is not included. Casting is
  not part of this port.

## Privacy

No accounts, no ads, no analytics. Your library, favorites, and settings
stay on your device. The media permission (audio/video) is used only to
list and play files already on your phone; nothing about them leaves
the device. The app only uses the network for links you paste or
share (downloader/browser/folder images), the optional extractor API you
configure, and the manual update check.

## License

[Apache License 2.0](LICENSE) © 2026 Youssef Alkhodary — see
[NOTICE](NOTICE). The bundled `liquid_design` package is MIT
(`packages/liquid_design/LICENSE`). Playback uses media_kit/libmpv;
conversion uses FFmpeg via `ffmpeg_kit_flutter_new` (LGPL/GPL texts in
[`LICENSES/`](LICENSES/)).
