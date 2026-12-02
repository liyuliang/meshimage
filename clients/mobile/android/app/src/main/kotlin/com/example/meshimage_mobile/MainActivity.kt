package com.example.meshimage_mobile

import android.annotation.SuppressLint
import android.app.Dialog
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.ByteArrayOutputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL

class MainActivity : FlutterActivity() {
    private var pendingOidcResult: MethodChannel.Result? = null
    private var oidcChannel: MethodChannel? = null
    private var oidcDialog: Dialog? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.data
        if (data != null && data.scheme == "ltd.kutu.meshimage" && data.host == "callback") {
            completeOidcCallback(data.toString())
        }
    }

    override fun onDestroy() {
        oidcDialog?.dismiss()
        oidcDialog = null
        super.onDestroy()
    }

    private fun completeOidcCallback(cbUrl: String) {
        oidcDialog?.let { dlg ->
            oidcDialog = null
            if (dlg.isShowing) dlg.dismiss()
        }
        pendingOidcResult?.let { res ->
            pendingOidcResult = null
            res.success(cbUrl)
        } ?: oidcChannel?.invokeMethod("onCallback", cbUrl)
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun showInAppOidcDialog(authUrl: String, redirectUri: String) {
        oidcDialog?.dismiss()

        val dialog = Dialog(this, android.R.style.Theme_Black_NoTitleBar_Fullscreen)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0F1117"))
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        }

        val dp = { v: Int ->
            TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()
        }

        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#151822"))
            setPadding(dp(14), dp(10), dp(14), dp(10))
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        }

        val titleView = TextView(this).apply {
            text = "Logto 安全登录"
            setTextColor(Color.parseColor("#E7EAF2"))
            textSize = 15f
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }

        val closeBtn = TextView(this).apply {
            text = "取消"
            setTextColor(Color.parseColor("#99A1B7"))
            textSize = 14f
            setPadding(dp(12), dp(6), dp(4), dp(6))
            setOnClickListener { dialog.cancel() }
        }

        topBar.addView(titleView)
        topBar.addView(closeBtn)

        val progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3))
        }

        val webView = WebView(this).apply {
            setBackgroundColor(Color.parseColor("#0F1117"))
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            settings.userAgentString = settings.userAgentString.replace("; wv)", ")")
        }

        val cookieMgr = CookieManager.getInstance()
        cookieMgr.setAcceptCookie(true)
        cookieMgr.setAcceptThirdPartyCookies(webView, true)

        val isCallbackUrl = { target: String? ->
            target != null && (target.startsWith(redirectUri) ||
                (Uri.parse(target).scheme == "ltd.kutu.meshimage" && Uri.parse(target).host == "callback"))
        }

        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                progressBar.progress = newProgress
                progressBar.visibility = if (newProgress >= 100) View.GONE else View.VISIBLE
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val u = request?.url?.toString()
                if (isCallbackUrl(u)) {
                    completeOidcCallback(u!!)
                    return true
                }
                return false
            }

            @Deprecated("Deprecated in Java")
            override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean {
                if (isCallbackUrl(url)) {
                    completeOidcCallback(url!!)
                    return true
                }
                return false
            }

            override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
                if (isCallbackUrl(url)) {
                    view?.stopLoading()
                    completeOidcCallback(url!!)
                    return
                }
                super.onPageStarted(view, url, favicon)
            }
        }

        root.addView(topBar)
        root.addView(progressBar)
        root.addView(webView)
        dialog.setContentView(root)

        dialog.setOnCancelListener {
            pendingOidcResult?.let { res ->
                pendingOidcResult = null
                res.error("CANCELLED", "已取消登录", null)
            }
            oidcDialog = null
            webView.destroy()
        }
        dialog.setOnDismissListener {
            oidcDialog = null
            webView.destroy()
        }

        oidcDialog = dialog
        dialog.show()
        webView.loadUrl(authUrl)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/updater")
        val oChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/oidc")
        val thumbChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/video_thumb")
        oidcChannel = oChannel
        val mainHandler = Handler(Looper.getMainLooper())

        thumbChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "extractThumbnail" -> {
                    val url = call.argument<String>("url") ?: ""
                    val rawHeaders = call.argument<Map<*, *>>("headers")
                    val headers = rawHeaders?.entries
                        ?.mapNotNull { (k, v) -> if (k != null && v != null) k.toString() to v.toString() else null }
                        ?.toMap() ?: emptyMap()
                    val maxEdge = (call.argument<Number>("maxEdge")?.toInt() ?: 360).coerceIn(120, 720)
                    if (url.isEmpty()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    Thread {
                        val retriever = MediaMetadataRetriever()
                        try {
                            retriever.setDataSource(url, headers)
                            val bmp = retriever.getFrameAtTime(100_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                                ?: retriever.getFrameAtTime(0L)
                            if (bmp == null) {
                                mainHandler.post { result.success(null) }
                                return@Thread
                            }
                            val w = bmp.width
                            val h = bmp.height
                            val scaled = if (w > maxEdge || h > maxEdge) {
                                val scale = maxEdge.toFloat() / maxOf(w, h).toFloat()
                                Bitmap.createScaledBitmap(
                                    bmp,
                                    maxOf(1, (w * scale).toInt()),
                                    maxOf(1, (h * scale).toInt()),
                                    true
                                )
                            } else {
                                bmp
                            }
                            val out = ByteArrayOutputStream()
                            scaled.compress(Bitmap.CompressFormat.JPEG, 80, out)
                            if (scaled !== bmp) scaled.recycle()
                            bmp.recycle()
                            val bytes = out.toByteArray()
                            mainHandler.post { result.success(bytes) }
                        } catch (_: Exception) {
                            mainHandler.post { result.success(null) }
                        } finally {
                            try {
                                retriever.release()
                            } catch (_: Exception) {}
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

        oChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "launchOidcAuth" -> {
                    val url = call.argument<String>("url") ?: ""
                    val redirectUri = call.argument<String>("redirectUri") ?: "meshimage://oidc-callback"
                    if (url.isEmpty()) {
                        result.error("INVALID_URL", "oidc url is empty", null)
                        return@setMethodCallHandler
                    }
                    pendingOidcResult?.error("CANCELLED", "superseded by new login", null)
                    pendingOidcResult = result
                    mainHandler.post {
                        showInAppOidcDialog(url, redirectUri)
                    }
                }
                else -> result.notImplemented()
            }
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getCacheDir" -> {
                    val dir = File(cacheDir, "media_cache")
                    if (!dir.exists()) dir.mkdirs()
                    result.success(dir.absolutePath)
                }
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
