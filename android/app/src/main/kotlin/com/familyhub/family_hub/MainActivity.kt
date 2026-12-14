package com.familyhub.family_hub

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.view.WindowManager
import android.webkit.MimeTypeMap
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val SECURITY_CHANNEL = "com.familyhub.family_hub/security"
        private const val SHARE_CHANNEL = "com.familyhub.family_hub/share_intent"
        private const val CALL_SERVICE_CHANNEL = "com.familyhub.family_hub/call_service"
    }

    private var shareChannel: MethodChannel? = null
    private var pendingColdStartShare: Map<String, Any?>? = null
    private val shareExecutor = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingShareIntent(intent, notifyFlutter = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingShareIntent(intent, notifyFlutter = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SECURITY_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setFlagSecure" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val share = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARE_CHANNEL,
        )
        shareChannel = share
        share.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialShare" -> {
                    val payload = pendingColdStartShare
                    pendingColdStartShare = null
                    result.success(payload)
                }
                "clearInitialShare" -> {
                    pendingColdStartShare = null
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CALL_SERVICE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startCallService", "updateCallService" -> {
                    val isUpdateOnly = call.method == "updateCallService"
                    if (isUpdateOnly && !CallForegroundService.isRunning) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val peerName = call.argument<String>("peerName") ?: "Family Member"
                    val isVideo = call.argument<Boolean>("isVideo") ?: false
                    val statusText = call.argument<String>("statusText") ?: ""
                    val serviceIntent = Intent(this, CallForegroundService::class.java).apply {
                        action = CallForegroundService.ACTION_START_OR_UPDATE
                        putExtra(CallForegroundService.EXTRA_PEER_NAME, peerName)
                        putExtra(CallForegroundService.EXTRA_IS_VIDEO, isVideo)
                        putExtra(CallForegroundService.EXTRA_STATUS_TEXT, statusText)
                    }
                    try {
                        ContextCompat.startForegroundService(this, serviceIntent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "stopCallService" -> {
                    try {
                        stopService(Intent(this, CallForegroundService::class.java))
                    } catch (_: Exception) {
                        // Ignore if service was not running.
                    }
                    result.success(true)
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        shareExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun handleIncomingShareIntent(intent: Intent?, notifyFlutter: Boolean) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            return
        }

        val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()?.takeIf { it.isNotEmpty() }
        val sharedSubject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim()?.takeIf { it.isNotEmpty() }
        val mimeType = intent.type
        val uris = extractSharedUris(intent, action)

        // Prevent activity recreation / hot-resume from re-processing the same Intent.
        intent.action = Intent.ACTION_MAIN

        if (sharedText == null && uris.isEmpty()) {
            return
        }

        if (uris.isEmpty()) {
            val payload = mapOf<String, Any?>(
                "text" to sharedText,
                "subject" to sharedSubject,
                "mimeType" to (mimeType ?: "text/plain"),
                "mediaFiles" to emptyList<Map<String, Any?>>(),
            )
            deliverSharePayload(payload, notifyFlutter)
            return
        }

        shareExecutor.execute {
            val copiedFiles = uris.mapNotNull { copyUriToShareCache(it, mimeType) }
            if (sharedText == null && copiedFiles.isEmpty()) {
                return@execute
            }
            val payload = mapOf<String, Any?>(
                "text" to sharedText,
                "subject" to sharedSubject,
                "mimeType" to mimeType,
                "mediaFiles" to copiedFiles,
            )
            runOnUiThread {
                deliverSharePayload(payload, notifyFlutter)
            }
        }
    }

    private fun deliverSharePayload(payload: Map<String, Any?>, notifyFlutter: Boolean) {
        val channel = shareChannel
        if (notifyFlutter && channel != null) {
            channel.invokeMethod("onShareReceived", payload)
        } else {
            pendingColdStartShare = payload
        }
    }

    private fun extractSharedUris(intent: Intent, action: String): List<Uri> {
        val uris = mutableListOf<Uri>()
        if (action == Intent.ACTION_SEND) {
            val streamUri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (streamUri != null) {
                uris.add(streamUri)
            }
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            val streamUris: ArrayList<Uri>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (streamUris != null) {
                uris.addAll(streamUris)
            }
        }

        if (uris.isEmpty()) {
            val clipData = intent.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    clipData.getItemAt(i)?.uri?.let { uris.add(it) }
                }
            }
        }
        return uris
    }

    private fun copyUriToShareCache(uri: Uri, fallbackMime: String?): Map<String, Any?>? {
        return try {
            val resolvedMime = contentResolver.getType(uri) ?: fallbackMime
            val displayName = queryDisplayName(uri)
            val ext = resolveExtension(displayName, resolvedMime)
            val safeName = sanitizeFileName(displayName, ext)

            val shareDir = File(cacheDir, "shared_media")
            if (!shareDir.exists()) {
                shareDir.mkdirs()
            }
            val targetFile = File(shareDir, "${UUID.randomUUID()}_$safeName")

            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(targetFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return null

            if (!targetFile.exists() || targetFile.length() <= 0L) {
                targetFile.delete()
                return null
            }

            mapOf<String, Any?>(
                "path" to targetFile.absolutePath,
                "name" to safeName,
                "mimeType" to resolvedMime,
            )
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else {
                        null
                    }
                }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveExtension(displayName: String?, mimeType: String?): String {
        val fromName = displayName?.substringAfterLast('.', "")?.lowercase()?.takeIf {
            it.isNotEmpty() && it.length <= 8 && it.all { ch -> ch.isLetterOrDigit() }
        }
        if (fromName != null) return fromName

        val fromMime = mimeType?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
            ?.lowercase()
        if (!fromMime.isNullOrEmpty()) return fromMime

        return when {
            mimeType?.startsWith("image/") == true -> "jpg"
            mimeType?.startsWith("video/") == true -> "mp4"
            mimeType?.startsWith("audio/") == true -> "mp3"
            else -> "bin"
        }
    }

    private fun sanitizeFileName(rawName: String?, ext: String): String {
        val base = (rawName ?: "shared_file")
            .replace(Regex("""[\\/:*?"<>|]"""), "_")
            .trim()
            .ifEmpty { "shared_file" }
        return if (base.contains('.')) base else "$base.$ext"
    }
}
