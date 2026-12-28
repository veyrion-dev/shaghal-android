package dev.ahmed.shaghal

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.StatFs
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        collectSharedUrls(intent)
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

    /**
     * Extracts one video frame as JPEG bytes, scaled down to at most
     * [maxWidth] px wide (aspect preserved, never upscaled). Returns
     * null when the file has no decodable frame (unsupported codec /
     * container) so Dart keeps its gradient-placeholder fallback;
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
            val timeUs = timeMs.coerceAtLeast(0) * 1000L
            var frame = retriever.getFrameAtTime(
                timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            ) ?: retriever.getFrameAtTime(
                0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            ) ?: return null
            val bound = maxWidth.coerceIn(16, 1920)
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
            val out = ByteArrayOutputStream()
            val ok = frame.compress(
                Bitmap.CompressFormat.JPEG, quality.coerceIn(1, 100), out,
            )
            frame.recycle()
            return if (ok && out.size() > 0) out.toByteArray() else null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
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
    }
}
