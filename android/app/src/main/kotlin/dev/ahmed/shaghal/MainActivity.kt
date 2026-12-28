package dev.ahmed.shaghal

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.drawable.Icon
import android.util.Rational
import android.media.MediaMetadataRetriever
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Native bridges for the Android port of Shaghal:
 *  - share-intent receiving (ACTION_SEND / SEND_MULTIPLE text/plain),
 *    replacing the iOS Share Extension + App Group queue: shared links
 *    queue in [pendingSharedUrls] and are handed to Dart through the
 *    native channel (consumePendingSharedUrls on start, onSharedUrls
 *    pushes while running);
 *  - video thumbnails (videoThumbnail): a JPEG frame via
 *    MediaMetadataRetriever, replacing the unmaintained
 *    video_thumbnail plugin whose build.gradle calls jcenter()
 *    (removed in Gradle 9, so it cannot build on this toolchain);
 *  - SAF folder import (importTree): walk a user-picked document tree
 *    and copy matching media files into the library, preserving the
 *    folder structure — Android scoped storage gives no real path for
 *    a picked folder, so this is the honest equivalent of the iOS
 *    folder import;
 *  - the usual in-app updater (ApkDiffPatch delta + verified full-APK
 *    fallback): installed-app info, native patch, APK archive
 *    verification and the system installer intent. Nothing installs
 *    silently; the system installer always asks the user to confirm.
 *
 * Extends AudioServiceActivity so audio_service shares its engine for
 * background playback / media-session controls.
 */
class MainActivity : AudioServiceActivity() {

    private val patchExecutor = Executors.newSingleThreadExecutor()
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var nativeChannel: MethodChannel? = null
    private val pendingSharedUrls = mutableListOf<String>()
    // Pending Dart results for system dialogs (permission request and
    // MediaStore delete confirmation), completed in the callbacks.
    private var permissionResult: MethodChannel.Result? = null
    private var deleteResult: MethodChannel.Result? = null

    // PiP state pushed from Dart (setPipState): only a playing video
    // auto-enters picture-in-picture when the user leaves the app.
    private var pipPlaying = false
    private var pipIsVideo = false
    private var pipAspectW = 16
    private var pipAspectH = 9
    private var pipReceiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        collectSharedUrls(intent)
        registerPipReceiver()
    }

    override fun onDestroy() {
        pipReceiver?.let {
            try { unregisterReceiver(it) } catch (_: Exception) {}
        }
        pipReceiver = null
        super.onDestroy()
    }

    private fun registerPipReceiver() {
        if (Build.VERSION.SDK_INT < 26) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                nativeChannel?.invokeMethod("onPipAction", action)
            }
        }
        pipReceiver = receiver
        val filter = IntentFilter().apply {
            addAction(ACTION_PIP_PLAY_PAUSE)
            addAction(ACTION_PIP_NEXT)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= 26 &&
            packageManager.hasSystemFeature(
                PackageManager.FEATURE_PICTURE_IN_PICTURE
            )

    private fun pipParams(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < 26) return null
        // Android requires the aspect ratio within [1/2.39, 2.39].
        val ratio = (pipAspectW.toFloat() / pipAspectH.coerceAtLeast(1))
            .coerceIn(0.42f, 2.39f)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational((ratio * 1000).toInt(), 1000))
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setAutoEnterEnabled(pipIsVideo && pipPlaying)
            builder.setSeamlessResizeEnabled(true)
        }
        builder.setActions(pipActions())
        return builder.build()
    }

    private fun pipActions(): List<RemoteAction> {
        if (Build.VERSION.SDK_INT < 26) return emptyList()
        fun action(
            iconRes: Int, title: String, actionName: String, code: Int,
        ): RemoteAction {
            val intent = Intent(actionName).setPackage(packageName)
            val pending = PendingIntent.getBroadcast(
                this, code, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
            return RemoteAction(
                Icon.createWithResource(this, iconRes), title, title, pending,
            )
        }
        return listOf(
            action(
                if (pipPlaying) android.R.drawable.ic_media_pause
                else android.R.drawable.ic_media_play,
                if (pipPlaying) "Pause" else "Play",
                ACTION_PIP_PLAY_PAUSE, 7101,
            ),
            action(
                android.R.drawable.ic_media_next, "Next",
                ACTION_PIP_NEXT, 7102,
            ),
        )
    }

    private fun refreshPipParams() {
        if (!pipSupported()) return
        try {
            pipParams()?.let { setPictureInPictureParams(it) }
        } catch (_: Exception) {
            // Params can be rejected mid-transition; PiP entry retries.
        }
    }

    private fun enterPip(): Boolean {
        if (!pipSupported()) return false
        return try {
            val params = pipParams() ?: return false
            enterPictureInPictureMode(params)
        } catch (_: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // API 31+ auto-enters via setAutoEnterEnabled; older versions
        // enter here when a video is playing.
        if (Build.VERSION.SDK_INT < 31 && pipIsVideo && pipPlaying) {
            enterPip()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(
            isInPictureInPictureMode, newConfig,
        )
        nativeChannel?.invokeMethod(
            "onPipModeChanged", isInPictureInPictureMode,
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val urls = collectSharedUrls(intent)
        if (urls.isNotEmpty()) {
            // Engine already running: push immediately. If Dart has not
            // registered its handler yet the urls also stay queued for
            // consumePendingSharedUrls.
            nativeChannel?.invokeMethod("onSharedUrls", urls)
        }
    }

    /** Extracts http(s) links from a share intent; queues and returns them. */
    private fun collectSharedUrls(intent: Intent?): List<String> {
        if (intent == null) return emptyList()
        val texts = mutableListOf<String>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                intent.getStringExtra(Intent.EXTRA_TEXT)?.let { texts.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                val list = intent.getParcelableArrayListExtra<Intent>(
                    Intent.EXTRA_STREAM
                )
                // Text shares arrive as EXTRA_TEXT entries in some apps;
                // stream shares of files are not links, so only text is read.
                intent.getStringArrayListExtra(Intent.EXTRA_TEXT)
                    ?.let { texts.addAll(it) }
                if (texts.isEmpty() && list != null) {
                    // Nothing link-like; ignore file shares.
                }
            }
            else -> return emptyList()
        }
        val urls = texts.flatMap { extractUrls(it) }.distinct()
        synchronized(pendingSharedUrls) { pendingSharedUrls.addAll(urls) }
        return urls
    }

    private fun extractUrls(text: String): List<String> =
        URL_REGEX.findAll(text).map { it.value.trimEnd('.', ',', ')', ']') }
            .filter { it.isNotEmpty() }.toList()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        nativeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, NATIVE_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingSharedUrls" -> {
                        val urls = synchronized(pendingSharedUrls) {
                            val copy = pendingSharedUrls.toList()
                            pendingSharedUrls.clear()
                            copy
                        }
                        result.success(urls)
                    }
                    "requestNotifications" -> {
                        // Playback notification permission, asked on
                        // first play (contextual), never at launch.
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(
                                Manifest.permission.POST_NOTIFICATIONS
                            ) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                7001,
                            )
                        }
                        result.success(null)
                    }
                    "videoThumbnail" -> {
                        val path = call.argument<String>("path") ?: ""
                        val maxWidth = call.argument<Int>("maxWidth") ?: 360
                        val quality = call.argument<Int>("quality") ?: 75
                        val timeMs = call.argument<Int>("timeMs") ?: 1000
                        // Frame extraction is IO/CPU work: never on the UI thread.
                        ioExecutor.execute {
                            try {
                                val bytes = videoThumbnail(
                                    path, maxWidth, quality, timeMs,
                                )
                                runOnUiThread { result.success(bytes) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "thumbnail-failed", e.message, null
                                    )
                                }
                            }
                        }
                    }
                    "importTree" -> {
                        val uri = call.argument<String>("uri") ?: ""
                        val destParent = call.argument<String>("destParent") ?: ""
                        val extensions =
                            (call.argument<List<String>>("extensions")
                                ?: emptyList()).map { it.lowercase() }.toSet()
                        ioExecutor.execute {
                            try {
                                val out = importTree(uri, destParent, extensions)
                                runOnUiThread { result.success(out) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "import-failed", e.message, null
                                    )
                                }
                            }
                        }
                    }
                    "checkMediaPermission" ->
                        result.success(mediaPermissionStatus())
                    "requestMediaPermission" -> {
                        val missing = missingMediaPermissions()
                        if (missing.isEmpty()) {
                            result.success(mediaPermissionStatus())
                        } else {
                            permissionResult?.success(mediaPermissionStatus())
                            permissionResult = result
                            requestPermissions(
                                missing.toTypedArray(), REQ_MEDIA_PERMISSION,
                            )
                        }
                    }
                    "openAppSettings" -> {
                        startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                    }
                    "queryMediaStore" -> {
                        val isVideo = call.argument<Boolean>("isVideo") ?: true
                        // Cursor walk over possibly thousands of rows:
                        // IO thread, one compact list back to Dart.
                        ioExecutor.execute {
                            try {
                                val rows = queryMediaStore(isVideo)
                                runOnUiThread { result.success(rows) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "mediastore-failed", e.message, null,
                                    )
                                }
                            }
                        }
                    }
                    "pipSupported" -> result.success(pipSupported())
                    "enterPip" -> {
                        pipAspectW = call.argument<Int>("aspectW") ?: 16
                        pipAspectH = call.argument<Int>("aspectH") ?: 9
                        result.success(enterPip())
                    }
                    "setPipState" -> {
                        pipPlaying = call.argument<Boolean>("playing") ?: false
                        pipIsVideo = call.argument<Boolean>("isVideo") ?: false
                        pipAspectW = call.argument<Int>("aspectW") ?: pipAspectW
                        pipAspectH = call.argument<Int>("aspectH") ?: pipAspectH
                        refreshPipParams()
                        result.success(null)
                    }
                    "getBrightness" -> {
                        val attr = window.attributes.screenBrightness
                        val value = if (attr >= 0f) attr else try {
                            Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS,
                            ) / 255f
                        } catch (_: Exception) {
                            0.5f
                        }
                        result.success(value.toDouble())
                    }
                    "setBrightness" -> {
                        val value = call.argument<Double>("value") ?: -1.0
                        val attrs = window.attributes
                        attrs.screenBrightness = if (value < 0) -1f
                            else value.toFloat().coerceIn(0.01f, 1f)
                        window.attributes = attrs
                        result.success(null)
                    }
                    "deleteMedia" -> {
                        val id = call.argument<Number>("id")?.toLong()
                        val isVideo = call.argument<Boolean>("isVideo") ?: true
                        val path = call.argument<String>("path") ?: ""
                        deleteDeviceMedia(id, isVideo, path, result)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installedInfo" -> result.success(installedInfo())
                    "inspectApk" -> {
                        val path = call.argument<String>("path")
                        val info = path?.let { inspectApk(it) }
                        if (info == null) {
                            result.error("bad-apk", "Cannot read APK archive", null)
                        } else {
                            result.success(info)
                        }
                    }
                    "patchApk" -> {
                        val oldPath = call.argument<String>("oldApkPath") ?: ""
                        val patchPath = call.argument<String>("patchPath") ?: ""
                        val outPath = call.argument<String>("outPath") ?: ""
                        // Native patching is CPU/IO heavy: never on the UI thread.
                        patchExecutor.execute {
                            try {
                                val code = applyApkPatch(oldPath, patchPath, outPath)
                                runOnUiThread { result.success(code) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "patch-unavailable",
                                        e.message ?: "Native patch library unavailable",
                                        null,
                                    )
                                }
                            }
                        }
                    }
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < 26 ||
                            packageManager.canRequestPackageInstalls(),
                    )
                    "openInstallSettings" -> {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName"),
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(null)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            installApk(path)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("install-failed", e.message, null)
                        }
                    }
                    "freeBytes" -> {
                        val stat = StatFs(filesDir.absolutePath)
                        result.success(stat.availableBytes)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MEDIA_PERMISSION) {
            permissionResult?.success(mediaPermissionStatus())
            permissionResult = null
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_DELETE_MEDIA) {
            deleteResult?.success(resultCode == Activity.RESULT_OK)
            deleteResult = null
        }
    }

    private fun granted(permission: String): Boolean =
        checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /**
     * Device-media permission state, split audio/video (Android 13+),
     * with Android 14 partial video access reported separately.
     * Android 12 and below use the single storage read permission.
     */
    private fun mediaPermissionStatus(): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < 33) {
            val legacy = granted(Manifest.permission.READ_EXTERNAL_STORAGE)
            return mapOf(
                "audio" to legacy, "video" to legacy, "partialVideo" to false,
            )
        }
        val video = granted(Manifest.permission.READ_MEDIA_VIDEO)
        val partial = Build.VERSION.SDK_INT >= 34 && !video &&
            granted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
        return mapOf(
            "audio" to granted(Manifest.permission.READ_MEDIA_AUDIO),
            "video" to video,
            "partialVideo" to partial,
        )
    }

    private fun missingMediaPermissions(): List<String> {
        if (Build.VERSION.SDK_INT < 33) {
            return if (granted(Manifest.permission.READ_EXTERNAL_STORAGE)) {
                emptyList()
            } else {
                listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        }
        val missing = mutableListOf<String>()
        if (!granted(Manifest.permission.READ_MEDIA_AUDIO)) {
            missing.add(Manifest.permission.READ_MEDIA_AUDIO)
        }
        if (!granted(Manifest.permission.READ_MEDIA_VIDEO)) {
            missing.add(Manifest.permission.READ_MEDIA_VIDEO)
            // Asking for both together is what lets Android 14 offer
            // "select photos and videos" partial access in the dialog.
            if (Build.VERSION.SDK_INT >= 34) {
                missing.add(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            }
        }
        return missing
    }

    /**
     * All device audio or video from MediaStore, one compact map per
     * file from cursor columns only (no per-file stat), so libraries
     * of thousands return in a single channel call. Trashed/pending
     * items are excluded where the columns exist. Runs on ioExecutor.
     */
    private fun queryMediaStore(isVideo: Boolean): List<Map<String, Any?>> {
        val uri = if (isVideo) {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }
        val projection = mutableListOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DATA,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATE_ADDED,
            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
        )
        if (Build.VERSION.SDK_INT >= 29) {
            projection.add(MediaStore.MediaColumns.RELATIVE_PATH)
            projection.add(MediaStore.MediaColumns.DURATION)
        }
        val selection = when {
            Build.VERSION.SDK_INT >= 30 ->
                "${MediaStore.MediaColumns.IS_TRASHED} = 0 AND " +
                    "${MediaStore.MediaColumns.IS_PENDING} = 0"
            Build.VERSION.SDK_INT >= 29 ->
                "${MediaStore.MediaColumns.IS_PENDING} = 0"
            else -> null
        }
        val rows = mutableListOf<Map<String, Any?>>()
        contentResolver.query(uri, projection.toTypedArray(), selection, null, null)
            ?.use { cursor ->
                fun col(name: String) = cursor.getColumnIndex(name)
                val idCol = col(MediaStore.MediaColumns._ID)
                val dataCol = col(MediaStore.MediaColumns.DATA)
                val nameCol = col(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeCol = col(MediaStore.MediaColumns.SIZE)
                val modifiedCol = col(MediaStore.MediaColumns.DATE_MODIFIED)
                val addedCol = col(MediaStore.MediaColumns.DATE_ADDED)
                val bucketCol = col(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                val relativeCol = col(MediaStore.MediaColumns.RELATIVE_PATH)
                val durationCol = col(MediaStore.MediaColumns.DURATION)
                while (cursor.moveToNext()) {
                    val name = if (nameCol >= 0) cursor.getString(nameCol) else null
                    var path = if (dataCol >= 0) cursor.getString(dataCol) else null
                    if (path.isNullOrEmpty() && relativeCol >= 0 &&
                        !name.isNullOrEmpty()
                    ) {
                        // Scoped storage fallback: RELATIVE_PATH is
                        // relative to the primary storage root.
                        val relative = cursor.getString(relativeCol) ?: ""
                        @Suppress("DEPRECATION")
                        val root = Environment.getExternalStorageDirectory().path
                        path = "$root/$relative$name"
                    }
                    if (path.isNullOrEmpty()) continue
                    rows.add(
                        mapOf(
                            "id" to if (idCol >= 0) cursor.getLong(idCol) else null,
                            "path" to path,
                            "name" to name,
                            "size" to if (sizeCol >= 0) {
                                cursor.getLong(sizeCol)
                            } else {
                                0L
                            },
                            "duration" to if (durationCol >= 0 &&
                                !cursor.isNull(durationCol)
                            ) {
                                cursor.getLong(durationCol)
                            } else {
                                null
                            },
                            "modified" to if (modifiedCol >= 0) {
                                cursor.getLong(modifiedCol)
                            } else {
                                0L
                            },
                            "added" to if (addedCol >= 0) {
                                cursor.getLong(addedCol)
                            } else {
                                0L
                            },
                            "bucket" to if (bucketCol >= 0) {
                                cursor.getString(bucketCol)
                            } else {
                                null
                            },
                        )
                    )
                }
            }
        return rows
    }

    /**
     * Deletes a device media file the scoped-storage way: Android 11+
     * shows the system delete-confirmation dialog
     * (MediaStore.createDeleteRequest) and Dart hears the real
     * outcome; older versions delete through the resolver/file.
     */
    private fun deleteDeviceMedia(
        id: Long?,
        isVideo: Boolean,
        path: String,
        result: MethodChannel.Result,
    ) {
        val collection = if (isVideo) {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }
        if (Build.VERSION.SDK_INT >= 30 && id != null) {
            try {
                val itemUri = ContentUris.withAppendedId(collection, id)
                val pendingIntent = MediaStore.createDeleteRequest(
                    contentResolver, listOf(itemUri),
                )
                deleteResult?.success(false)
                deleteResult = result
                startIntentSenderForResult(
                    pendingIntent.intentSender, REQ_DELETE_MEDIA,
                    null, 0, 0, 0,
                )
                return
            } catch (e: Exception) {
                result.success(false)
                return
            }
        }
        ioExecutor.execute {
            val ok = try {
                (id != null && contentResolver.delete(
                    ContentUris.withAppendedId(collection, id), null, null,
                ) > 0) || (path.isNotEmpty() && File(path).delete())
            } catch (e: Exception) {
                false
            }
            runOnUiThread { result.success(ok) }
        }
    }

    /**
     * Extracts one video frame as JPEG bytes, scaled down to at most
     * [maxWidth] px wide (aspect preserved, never upscaled), skipping
     * black intro frames (tries 1s, 10% and 25% of the duration).
     * Returns null when the file has no decodable non-black frame
     * (unsupported codec / container) so Dart keeps its
     * gradient-placeholder fallback;
     * throws only for unreadable input, surfaced as a typed
     * "thumbnail-failed" channel error. Runs on [ioExecutor].
     */
    private fun videoThumbnail(
        path: String,
        maxWidth: Int,
        quality: Int,
        timeMs: Int,
    ): ByteArray? {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION,
            )?.toLongOrNull() ?: 0L
            // Many episodes open on a black intro frame, so a single
            // 1s frame renders as a pure black rectangle. Try a few
            // timestamps and keep the first frame that is not (nearly)
            // black; if every candidate is black, return null so Dart
            // shows its gradient placeholder instead of a black box.
            val candidates = linkedSetOf(
                timeMs.coerceAtLeast(0).toLong(),
                durationMs / 10,
                durationMs / 4,
                0L,
            ).filter { durationMs <= 0 || it < durationMs }
            val bound = maxWidth.coerceIn(16, 1920)
            for (candidateMs in candidates) {
                val raw = retriever.getFrameAtTime(
                    candidateMs * 1000L,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                ) ?: continue
                var frame = raw
                if (frame.width > bound) {
                    val scaledHeight =
                        (frame.height.toLong() * bound / frame.width)
                            .toInt().coerceAtLeast(1)
                    val scaled = Bitmap.createScaledBitmap(
                        frame, bound, scaledHeight, true,
                    )
                    if (scaled !== frame) {
                        frame.recycle()
                        frame = scaled
                    }
                }
                if (averageLuminance(frame) <= BLACK_LUMINANCE) {
                    frame.recycle()
                    continue
                }
                val out = ByteArrayOutputStream()
                val ok = frame.compress(
                    Bitmap.CompressFormat.JPEG, quality.coerceIn(1, 100), out,
                )
                frame.recycle()
                return if (ok && out.size() > 0) out.toByteArray() else null
            }
            return null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    /** Mean luminance (0..255) over a coarse pixel grid. */
    private fun averageLuminance(bitmap: Bitmap): Double {
        val stepX = (bitmap.width / 16).coerceAtLeast(1)
        val stepY = (bitmap.height / 16).coerceAtLeast(1)
        var sum = 0.0
        var count = 0
        var y = stepY / 2
        while (y < bitmap.height) {
            var x = stepX / 2
            while (x < bitmap.width) {
                val pixel = bitmap.getPixel(x, y)
                sum += 0.2126 * android.graphics.Color.red(pixel) +
                    0.7152 * android.graphics.Color.green(pixel) +
                    0.0722 * android.graphics.Color.blue(pixel)
                count++
                x += stepX
            }
            y += stepY
        }
        return if (count == 0) 0.0 else sum / count
    }

    /**
     * Copies media files from a SAF document tree into
     * [destParent]/<picked folder name>/..., preserving subfolders.
     * Returns copied/skipped counts and the created root path.
     */
    private fun importTree(
        uriString: String,
        destParent: String,
        extensions: Set<String>,
    ): Map<String, Any?> {
        val tree = DocumentFile.fromTreeUri(this, Uri.parse(uriString))
            ?: throw IllegalArgumentException("Cannot open picked folder")
        val rootName = sanitize(tree.name ?: "Imported")
        val root = File(destParent, rootName)
        root.mkdirs()
        var copied = 0
        var skipped = 0

        fun walk(doc: DocumentFile, destDir: File) {
            for (child in doc.listFiles()) {
                val name = child.name ?: continue
                if (child.isDirectory) {
                    if (name.startsWith(".")) continue
                    val sub = File(destDir, sanitize(name))
                    sub.mkdirs()
                    walk(child, sub)
                } else if (child.isFile) {
                    val ext = name.substringAfterLast('.', "").lowercase()
                    if (extensions.isNotEmpty() && ext !in extensions) {
                        skipped++
                        continue
                    }
                    try {
                        val dest = File(destDir, sanitize(name))
                        contentResolver.openInputStream(child.uri)?.use { input ->
                            dest.outputStream().use { output ->
                                input.copyTo(output, 256 * 1024)
                            }
                        } ?: throw IllegalStateException("No stream for $name")
                        copied++
                    } catch (e: Exception) {
                        skipped++
                    }
                }
            }
        }
        walk(tree, root)
        return mapOf(
            "copied" to copied,
            "skipped" to skipped,
            "rootName" to rootName,
            "rootPath" to root.absolutePath,
        )
    }

    private fun sanitize(name: String): String =
        name.replace(Regex("[\\\\/:*?\"<>|]"), " ").trim().ifEmpty { "Imported" }

    private fun certSha256(info: PackageInfo): String {
        val signatures = if (Build.VERSION.SDK_INT >= 28) {
            info.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        }
        val cert = signatures?.firstOrNull() ?: return ""
        val digest = MessageDigest.getInstance("SHA-256").digest(cert.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }

    private fun packageInfoMap(info: PackageInfo, sourceDir: String): Map<String, Any?> {
        val versionCode = if (Build.VERSION.SDK_INT >= 28) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        return mapOf(
            "packageName" to info.packageName,
            "versionCode" to versionCode,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "sourceDir" to sourceDir,
            "certSha256" to certSha256(info),
        )
    }

    private fun signingFlags(): Int =
        if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }

    private fun installedInfo(): Map<String, Any?> {
        val info = packageManager.getPackageInfo(packageName, signingFlags())
        return packageInfoMap(info, applicationInfo.sourceDir)
    }

    private fun inspectApk(path: String): Map<String, Any?>? {
        val info = packageManager.getPackageArchiveInfo(path, signingFlags())
            ?: return null
        return packageInfoMap(info, path)
    }

    /**
     * Applies an ApkDiffPatch delta via com.github.sisong.ApkPatch
     * (libapkpatch.so, built from pinned source in CI). Looked up
     * reflectively so builds without the native library still compile
     * and run; the Dart side then falls back to the full APK download.
     */
    private fun applyApkPatch(oldPath: String, patchPath: String, outPath: String): Int {
        val clazz = Class.forName("com.github.sisong.ApkPatch")
        val method = clazz.getMethod(
            "patch",
            String::class.java,
            String::class.java,
            String::class.java,
            Long::class.javaPrimitiveType,
            String::class.java,
            Int::class.javaPrimitiveType,
        )
        val tempPath = File(cacheDir, "apkpatch-temp").absolutePath
        return method.invoke(
            null,
            oldPath,
            patchPath,
            outPath,
            64L * 1024 * 1024,
            tempPath,
            1,
        ) as Int
    }

    private fun installApk(path: String) {
        val file = File(path)
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
    }

    companion object {
        private const val NATIVE_CHANNEL = "dev.ahmed.shaghal/native"
        private const val UPDATE_CHANNEL = "dev.ahmed.shaghal/update"
        private val URL_REGEX = Regex("https?://[^\\s<>\"']+")
        private const val REQ_MEDIA_PERMISSION = 7002
        private const val REQ_DELETE_MEDIA = 7003
        // Frames at or below this mean luminance count as black intro.
        private const val BLACK_LUMINANCE = 10.0
        private const val ACTION_PIP_PLAY_PAUSE =
            "dev.ahmed.shaghal.PIP_PLAY_PAUSE"
        private const val ACTION_PIP_NEXT = "dev.ahmed.shaghal.PIP_NEXT"
    }
}
