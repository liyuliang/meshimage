package com.example.meshimage_mobile

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

class MainActivity : FlutterActivity() {
    private var pendingOidcResult: MethodChannel.Result? = null
    private var oidcChannel: MethodChannel? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.data
        if (data != null && data.scheme == "meshimage" && data.host == "oidc-callback") {
            val cbUrl = data.toString()
            pendingOidcResult?.let { res ->
                pendingOidcResult = null
                res.success(cbUrl)
            } ?: oidcChannel?.invokeMethod("onCallback", cbUrl)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/updater")
        val oChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/oidc")
        oidcChannel = oChannel
        val mainHandler = Handler(Looper.getMainLooper())

        oChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "launchOidcAuth" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isEmpty()) {
                        result.error("INVALID_URL", "oidc url is empty", null)
                        return@setMethodCallHandler
                    }
                    pendingOidcResult?.error("CANCELLED", "superseded by new login", null)
                    pendingOidcResult = result
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                }
                else -> result.notImplemented()
            }
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isNotEmpty()) {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                    }
                    result.success(true)
                }
                "downloadAndInstall" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isEmpty()) {
                        result.error("INVALID_URL", "download url is empty", null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        try {
                            val dir = File(cacheDir, "updates")
                            if (!dir.exists()) dir.mkdirs()
                            val apkFile = File(dir, "meshimage-update.apk")

                            var currentUrl = url
                            var conn: HttpURLConnection
                            var redirects = 0
                            while (true) {
                                conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                                    instanceFollowRedirects = false
                                    connectTimeout = 15000
                                    readTimeout = 60000
                                }
                                conn.connect()
                                val code = conn.responseCode
                                if (code in 300..399 && redirects < 8) {
                                    val loc = conn.getHeaderField("Location") ?: break
                                    conn.disconnect()
                                    currentUrl = URL(URL(currentUrl), loc).toString()
                                    redirects++
                                } else {
                                    break
                                }
                            }
                            if (conn.responseCode >= 400) {
                                throw RuntimeException("HTTP ${conn.responseCode}")
                            }

                            val total = conn.contentLengthLong
                            var downloaded = 0L
                            var lastPct = -1
                            conn.inputStream.use { input ->
                                FileOutputStream(apkFile).use { output ->
                                    val buf = ByteArray(16 * 1024)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n <= 0) break
                                        output.write(buf, 0, n)
                                        downloaded += n
                                        if (total > 0) {
                                            val pct = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                                            if (pct != lastPct) {
                                                lastPct = pct
                                                mainHandler.post {
                                                    channel.invokeMethod("onProgress", pct)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            conn.disconnect()

                            mainHandler.post {
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "$packageName.fileprovider",
                                    apkFile
                                )
                                val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                                startActivity(installIntent)
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("DOWNLOAD_FAILED", e.message ?: "download error", null)
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }
}
