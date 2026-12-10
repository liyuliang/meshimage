package com.example.meshimage_mobile

import android.Manifest
import android.annotation.SuppressLint
import android.app.Dialog
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.media.FaceDetector
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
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
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLConnection
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity() {
    private var pendingOidcResult: MethodChannel.Result? = null
    private var oidcChannel: MethodChannel? = null
    private var oidcDialog: Dialog? = null
    private var pendingMediaLocationResult: MethodChannel.Result? = null

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 9001) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingMediaLocationResult?.success(granted)
            pendingMediaLocationResult = null
        }
    }

    private fun hasMediaLocationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return true
        return ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_MEDIA_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun readOriginalMediaLocation(mediaId: String, isVideo: Boolean, path: String): Map<String, Any?> {
        val hasPerm = hasMediaLocationPermission()
        val numId = mediaId.toLongOrNull()
        if (numId != null) {
            try {
                val baseUri = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                val uri = ContentUris.withAppendedId(baseUri, numId)
                val targetUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    MediaStore.setRequireOriginal(uri)
                } else {
                    uri
                }
                if (!isVideo) {
                    contentResolver.openInputStream(targetUri)?.use { input ->
                        val exif = ExifInterface(input)
                        val ll = exif.latLong
                        if (ll != null && (kotlin.math.abs(ll[0]) > 0.0001 || kotlin.math.abs(ll[1]) > 0.0001)) {
                            return mapOf("lat" to ll[0], "lng" to ll[1], "hasPerm" to hasPerm, "source" to "mediastore_original")
                        }
                    }
                } else {
                    val mmr = MediaMetadataRetriever()
                    try {
                        mmr.setDataSource(this, targetUri)
                        val loc = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION)
                        if (!loc.isNullOrBlank()) {
                            val m = Regex("([+-]\\d+(?:\\.\\d+)?)([+-]\\d+(?:\\.\\d+)?)").find(loc)
                            if (m != null) {
                                val lat = m.groupValues[1].toDoubleOrNull()
                                val lng = m.groupValues[2].toDoubleOrNull()
                                if (lat != null && lng != null && (kotlin.math.abs(lat) > 0.0001 || kotlin.math.abs(lng) > 0.0001)) {
                                    return mapOf("lat" to lat, "lng" to lng, "hasPerm" to hasPerm, "source" to "video_original")
                                }
                            }
                        }
                    } finally {
                        try { mmr.release() } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {}
        }
        if (path.isNotEmpty() && File(path).exists() && !isVideo) {
            try {
                val exif = ExifInterface(path)
                val ll = exif.latLong
                if (ll != null && (kotlin.math.abs(ll[0]) > 0.0001 || kotlin.math.abs(ll[1]) > 0.0001)) {
                    return mapOf("lat" to ll[0], "lng" to ll[1], "hasPerm" to hasPerm, "source" to "file_exif")
                }
            } catch (_: Exception) {}
        }
        return mapOf("lat" to null, "lng" to null, "hasPerm" to hasPerm, "source" to "none")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.data
        if (data != null && data.scheme == "ltd.kutu.meshimage" && data.host == "callback") {
            completeOidcCallback(data.toString())
        }
    }

    private fun isWifiConnected(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val net = cm.activeNetwork ?: return false
                val caps = cm.getNetworkCapabilities(net) ?: return false
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
            } else {
                @Suppress("DEPRECATION")
                val info = cm.activeNetworkInfo ?: return false
                @Suppress("DEPRECATION")
                info.isConnected && info.type == ConnectivityManager.TYPE_WIFI
            }
        } catch (_: Exception) {
            true
        }
    }

    private fun isPlausibleFaceRegion(bmp: Bitmap, face: FaceDetector.Face): Boolean {
        return try {
            val mid = android.graphics.PointF()
            face.getMidPoint(mid)
            val r = (face.eyesDistance() * 0.7f).toInt().coerceAtLeast(6)
            val x0 = (mid.x.toInt() - r).coerceIn(0, bmp.width - 1)
            val y0 = (mid.y.toInt() - r).coerceIn(0, bmp.height - 1)
            val x1 = (mid.x.toInt() + r).coerceIn(x0 + 1, bmp.width)
            val y1 = (mid.y.toInt() + r).coerceIn(y0 + 1, bmp.height)
            var total = 0
            var skin = 0
            var gray = 0
            val step = maxOf(1, (x1 - x0) / 16)
            var y = y0
            while (y < y1) {
                var x = x0
                while (x < x1) {
                    val p = bmp.getPixel(x, y)
                    val red = (p shr 16) and 0xFF
                    val green = (p shr 8) and 0xFF
                    val blue = p and 0xFF
                    if (maxOf(red, maxOf(green, blue)) - minOf(red, minOf(green, blue)) <= 10) {
                        gray++
                    }
                    val cb = 128 - 0.168736 * red - 0.331264 * green + 0.5 * blue
                    val cr = 128 + 0.5 * red - 0.418688 * green - 0.081312 * blue
                    if (cb in 74.0..132.0 && cr in 131.0..178.0) {
                        skin++
                    }
                    total++
                    x += step
                }
                y += step
            }
            if (total == 0) return false
            val skinRatio = skin.toDouble() / total.toDouble()
            val grayRatio = gray.toDouble() / total.toDouble()
            // Grayscale photos bypass skin-tone check but require higher confidence.
            if (grayRatio > 0.85) return face.confidence() >= 0.56f
            skinRatio >= 0.22
        } catch (_: Exception) {
            true
        }
    }

    private fun detectFacesInImage(path: String, bytes: ByteArray?): Int {
        var decoded: Bitmap? = null
        var rgb565: Bitmap? = null
        try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            if (path.isNotEmpty() && File(path).exists()) {
                BitmapFactory.decodeFile(path, opts)
            } else if (bytes != null && bytes.isNotEmpty()) {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            }
            if (opts.outWidth <= 0 || opts.outHeight <= 0) return 0

            val maxDim = maxOf(opts.outWidth, opts.outHeight)
            var sample = 1
            while (maxDim / sample > 1080) {
                sample *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            decoded = if (path.isNotEmpty() && File(path).exists()) {
                BitmapFactory.decodeFile(path, decodeOpts)
            } else if (bytes != null && bytes.isNotEmpty()) {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
            } else {
                null
            } ?: return 0

            val srcW = decoded.width
            val srcH = decoded.height
            val evenW = if (srcW % 2 == 0) srcW else srcW - 1
            if (evenW < 2 || srcH < 2) return 0

            rgb565 = if (decoded.config == Bitmap.Config.RGB_565 && evenW == srcW) {
                decoded
            } else {
                val cropped = Bitmap.createBitmap(decoded, 0, 0, evenW, srcH)
                val converted = cropped.copy(Bitmap.Config.RGB_565, false)
                if (cropped !== decoded) cropped.recycle()
                converted
            }
            if (rgb565 == null) return 0

            val maxFaces = 5
            val faces = arrayOfNulls<FaceDetector.Face>(maxFaces)
            val detector = FaceDetector(rgb565.width, rgb565.height, maxFaces)
            val found = detector.findFaces(rgb565, faces)
            val minEyeDist = maxOf(14f, minOf(rgb565.width, rgb565.height) * 0.024f)
            var confident = 0
            for (i in 0 until found) {
                val f = faces[i] ?: continue
                if (f.confidence() < 0.50f || f.eyesDistance() < minEyeDist) continue
                if (isPlausibleFaceRegion(rgb565, f)) {
                    confident++
                }
            }
            return confident
        } catch (_: Exception) {
            return 0
        } finally {
            if (rgb565 != null && rgb565 !== decoded && !rgb565.isRecycled) {
                rgb565.recycle()
            }
            if (decoded != null && !decoded.isRecycled) {
                decoded.recycle()
            }
        }
    }

    private fun analyzeImageContent(path: String, bytes: ByteArray?): Map<String, Any> {
        var decoded: Bitmap? = null
        try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            if (path.isNotEmpty() && File(path).exists()) {
                BitmapFactory.decodeFile(path, opts)
            } else if (bytes != null && bytes.isNotEmpty()) {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            }
            if (opts.outWidth <= 0 || opts.outHeight <= 0) {
                return mapOf("suggested_group" to "")
            }

            val aspect = opts.outWidth.toDouble() / opts.outHeight.toDouble()
            val maxDim = maxOf(opts.outWidth, opts.outHeight)
            var sample = 1
            while (maxDim / sample > 320) {
                sample *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decoded = if (path.isNotEmpty() && File(path).exists()) {
                BitmapFactory.decodeFile(path, decodeOpts)
            } else if (bytes != null && bytes.isNotEmpty()) {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOpts)
            } else {
                null
            } ?: return mapOf("suggested_group" to "")

            val w = decoded.width
            val h = decoded.height
            if (w < 16 || h < 16) return mapOf("suggested_group" to "")

            val pixels = IntArray(w * h)
            decoded.getPixels(pixels, 0, w, 0, 0, w, h)

            var total = 0
            var brightNeutral = 0
            var textEdge = 0
            var satSum = 0.0

            val luma = IntArray(w * h)
            for (i in pixels.indices) {
                val c = pixels[i]
                val r = (c shr 16) and 0xFF
                val g = (c shr 8) and 0xFF
                val b = c and 0xFF
                val y = (r * 299 + g * 587 + b * 114) / 1000
                luma[i] = y
                val maxC = maxOf(r, maxOf(g, b))
                val minC = minOf(r, minOf(g, b))
                val chroma = maxC - minC
                val sat = if (maxC > 0) chroma.toDouble() / maxC.toDouble() else 0.0
                satSum += sat
                total++
                if (y >= 175 && chroma <= 42) {
                    brightNeutral++
                }
            }

            for (row in 0 until h - 2) {
                val rowOff = row * w
                val row2Off = (row + 2) * w
                for (col in 0 until w - 2) {
                    val idx = rowOff + col
                    val y0 = luma[idx]
                    val yx = luma[idx + 2]
                    val yy = luma[row2Off + col]
                    val dx = kotlin.math.abs(y0 - yx)
                    val dy = kotlin.math.abs(y0 - yy)
                    if (dx + dy >= 75) {
                        val minY = minOf(y0, minOf(yx, yy))
                        val maxY = maxOf(y0, maxOf(yx, yy))
                        if (minY < 135 && maxY >= 165) {
                            textEdge++
                        }
                    }
                }
            }

            val brightNeutralRatio = if (total > 0) brightNeutral.toDouble() / total.toDouble() else 0.0
            val textEdgeRatio = if (total > 0) textEdge.toDouble() / total.toDouble() else 0.0
            val avgSat = if (total > 0) satSum / total.toDouble() else 1.0

            val isCardAspect = (aspect in 1.48..1.72) || (aspect in 0.58..0.68)
            var suggested = ""
            if (brightNeutralRatio >= 0.45 && textEdgeRatio >= 0.028 && avgSat < 0.23) {
                suggested = if (isCardAspect) "idcard" else "document"
            } else if (isCardAspect && brightNeutralRatio >= 0.36 && textEdgeRatio >= 0.020 && avgSat < 0.28) {
                suggested = "idcard"
            }

            return mapOf(
                "suggested_group" to suggested,
                "bright_neutral" to brightNeutralRatio,
                "text_edge" to textEdgeRatio,
                "avg_sat" to avgSat,
                "aspect" to aspect
            )
        } catch (_: Exception) {
            return mapOf("suggested_group" to "")
        } finally {
            if (decoded != null && !decoded.isRecycled) {
                decoded.recycle()
            }
        }
    }

    private fun detectDefaultCameraRelativePath(): String {
        return detectDefaultCameraRelativePathDetailed().first
    }

    private fun detectDefaultCameraRelativePathDetailed(): Pair<String, List<String>> {
        val trace = mutableListOf<String>()
        trace.add("device=${Build.MANUFACTURER}/${Build.BRAND}/${Build.MODEL} sdk=${Build.VERSION.SDK_INT}(${Build.VERSION.RELEASE})")
        try {
            val cr = contentResolver
            val projection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                arrayOf(
                    MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
                    MediaStore.Images.Media.RELATIVE_PATH,
                    MediaStore.Images.Media.DISPLAY_NAME
                )
            } else {
                arrayOf(
                    MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
                    MediaStore.Images.Media.DATA,
                    MediaStore.Images.Media.DISPLAY_NAME
                )
            }
            val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"
            val selection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                "(${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} IN (?, ?, ?) OR ${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR ${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?)"
            } else {
                "(${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} IN (?, ?, ?) OR ${MediaStore.Images.Media.DATA} LIKE ?)"
            }
            val selArgs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                arrayOf("Camera", "相机", "camera", "DCIM/Camera%", "DCIM/100%")
            } else {
                arrayOf("Camera", "相机", "camera", "%/DCIM/%")
            }
            cr.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, selection, selArgs, sortOrder)?.use { c ->
                var scanned = 0
                while (c.moveToNext() && scanned < 30) {
                    scanned++
                    val bucket = c.getString(0)?.trim() ?: ""
                    val rawPath = c.getString(1)?.trim() ?: ""
                    val sampleName = c.getString(2)?.trim() ?: ""
                    val rel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        rawPath.trim('/')
                    } else {
                        val parent = File(rawPath).parentFile?.absolutePath ?: ""
                        val root = Environment.getExternalStorageDirectory().absolutePath.trimEnd('/')
                        if (parent.startsWith(root)) parent.removePrefix(root).trim('/') else ""
                    }
                    if (rel.isEmpty()) continue
                    val lowerRel = rel.lowercase(Locale.ROOT)
                    val lowerBucket = bucket.lowercase(Locale.ROOT)
                    if (lowerRel.contains("screenshot") || lowerBucket.contains("screenshot")) {
                        trace.add("skip_screenshot rel=$rel bucket=$bucket")
                        continue
                    }
                    if (lowerBucket == "camera" || lowerBucket == "相机" || lowerRel == "dcim/camera" || lowerRel.startsWith("dcim/100")) {
                        trace.add("matched_mediastore rel=$rel bucket=$bucket sample=$sampleName")
                        return rel to trace
                    }
                    trace.add("candidate_unmatched rel=$rel bucket=$bucket sample=$sampleName")
                }
                trace.add("mediastore_query_rows_checked=$scanned")
            }
        } catch (e: Exception) {
            trace.add("mediastore_query_err=${e.javaClass.simpleName}:${e.message}")
        }

        val dcim = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM)
        val cameraDir = File(dcim, "Camera")
        trace.add("fs_dcim=${dcim.absolutePath} exists=${dcim.exists()} camera_exists=${cameraDir.exists()}")
        if (cameraDir.exists() && cameraDir.isDirectory) {
            return "DCIM/Camera" to trace
        }
        val knownSub = dcim.listFiles()?.firstOrNull {
            it.isDirectory && (it.name.equals("Camera", ignoreCase = true) ||
                it.name.equals("100ANDRO", ignoreCase = true) ||
                it.name.equals("100MEDIA", ignoreCase = true))
        }
        if (knownSub != null) {
            val chosen = "DCIM/${knownSub.name}"
            trace.add("matched_dcim_subdir=$chosen")
            return chosen to trace
        }
        trace.add("fallback_default=DCIM/Camera")
        return "DCIM/Camera" to trace
    }

    private fun inspectDeviceMediaLayout(): Map<String, Any> {
        val out = mutableMapOf<String, Any>()
        out["device"] = mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "brand" to Build.BRAND,
            "model" to Build.MODEL,
            "device" to Build.DEVICE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "release" to Build.VERSION.RELEASE
        )
        val (detected, detectTrace) = detectDefaultCameraRelativePathDetailed()
        out["detectedCameraRelativePath"] = detected
        out["detectTrace"] = detectTrace

        fun collectBuckets(uri: Uri, maxRows: Int): List<Map<String, Any>> {
            val map = linkedMapOf<String, MutableMap<String, Any>>()
            try {
                val proj = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    arrayOf(
                        MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                        MediaStore.MediaColumns.RELATIVE_PATH,
                        MediaStore.MediaColumns.DISPLAY_NAME
                    )
                } else {
                    arrayOf(
                        MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                        MediaStore.MediaColumns.DATA,
                        MediaStore.MediaColumns.DISPLAY_NAME
                    )
                }
                contentResolver.query(uri, proj, null, null, "${MediaStore.MediaColumns.DATE_ADDED} DESC")?.use { c ->
                    var count = 0
                    while (c.moveToNext() && count < maxRows) {
                        count++
                        val bucket = c.getString(0)?.trim() ?: ""
                        val rawPath = c.getString(1)?.trim() ?: ""
                        val sample = c.getString(2)?.trim() ?: ""
                        val rel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            rawPath.trim('/')
                        } else {
                            val parent = File(rawPath).parentFile?.absolutePath ?: ""
                            val root = Environment.getExternalStorageDirectory().absolutePath.trimEnd('/')
                            if (parent.startsWith(root)) parent.removePrefix(root).trim('/') else parent
                        }
                        val key = "$bucket|$rel"
                        val entry = map.getOrPut(key) {
                            mutableMapOf(
                                "bucket" to bucket,
                                "relPath" to rel,
                                "count" to 0,
                                "sample" to sample
                            )
                        }
                        entry["count"] = (entry["count"] as Int) + 1
                    }
                }
            } catch (e: Exception) {
                map["error"] = mutableMapOf("error" to "${e.javaClass.simpleName}:${e.message}")
            }
            return map.values.take(30)
        }

        fun listSubDirs(dirType: String): List<String> {
            return try {
                val root = Environment.getExternalStoragePublicDirectory(dirType)
                if (!root.exists()) return listOf("<missing:${root.absolutePath}>")
                root.listFiles()?.map { f ->
                    if (f.isDirectory) "${f.name}/(${f.listFiles()?.size ?: 0})" else f.name
                }?.sorted()?.take(40) ?: emptyList()
            } catch (e: Exception) {
                listOf("<err:${e.javaClass.simpleName}:${e.message}>")
            }
        }

        out["imageBuckets"] = collectBuckets(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, 300)
        out["videoBuckets"] = collectBuckets(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, 100)
        out["dcimDirs"] = listSubDirs(Environment.DIRECTORY_DCIM)
        out["picturesDirs"] = listSubDirs(Environment.DIRECTORY_PICTURES)
        return out
    }

    private fun saveMediaWithTimestamps(
        sourcePath: String,
        title: String,
        relativePath: String,
        mimeTypeArg: String,
        isVideo: Boolean,
        creationDateMs: Long?
    ): Boolean {
        return (saveMediaWithTimestampsDetailed(
            sourcePath = sourcePath,
            title = title,
            relativePath = relativePath,
            mimeTypeArg = mimeTypeArg,
            isVideo = isVideo,
            creationDateMs = creationDateMs
        )["ok"] as? Boolean) == true
    }

    private fun saveMediaWithTimestampsDetailed(
        sourcePath: String,
        title: String,
        relativePath: String,
        mimeTypeArg: String,
        isVideo: Boolean,
        creationDateMs: Long?
    ): Map<String, Any> {
        val logs = mutableListOf<String>()
        fun fail(err: String): Map<String, Any> {
            logs.add("fail=$err")
            return mapOf(
                "ok" to false,
                "requestedRelativePath" to relativePath,
                "actualRelativePath" to "",
                "actualBucket" to "",
                "error" to err,
                "logs" to logs
            )
        }

        val srcFile = File(sourcePath)
        if (!srcFile.exists()) return fail("source_missing:$sourcePath")
        var tempExifCopy: File? = null
        try {
            var inputFile = srcFile
            val tsMs = creationDateMs?.takeIf { it > 0L }
            val lowerName = title.lowercase(Locale.ROOT)
            val isJpeg = !isVideo && (lowerName.endsWith(".jpg") || lowerName.endsWith(".jpeg") || mimeTypeArg.lowercase(Locale.ROOT).contains("jpeg"))
            logs.add("start title=$title rel=$relativePath mimeArg=$mimeTypeArg isVideo=$isVideo isJpeg=$isJpeg tsMs=${tsMs ?: 0}")
            if (isJpeg && tsMs != null) {
                val copy = File(cacheDir, "dl_exif_${System.currentTimeMillis()}_${srcFile.name}")
                srcFile.copyTo(copy, overwrite = true)
                tempExifCopy = copy
                try {
                    val exif = ExifInterface(copy.absolutePath)
                    val existingExifDt = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
                    if (existingExifDt.isNullOrBlank()) {
                        val fmt = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US)
                        val formatted = fmt.format(Date(tsMs))
                        exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, formatted)
                        exif.setAttribute(ExifInterface.TAG_DATETIME_DIGITIZED, formatted)
                        exif.setAttribute(ExifInterface.TAG_DATETIME, formatted)
                        exif.saveAttributes()
                        logs.add("exif_injected=$formatted")
                    } else {
                        logs.add("exif_kept=$existingExifDt")
                    }
                } catch (e: Exception) {
                    logs.add("exif_err=${e.javaClass.simpleName}:${e.message}")
                }
                inputFile = copy
            }

            val effectiveMs = tsMs ?: System.currentTimeMillis()
            val resolvedMime = mimeTypeArg.takeIf { it.isNotBlank() && it != "application/octet-stream" }
                ?: URLConnection.guessContentTypeFromName(title)
                ?: (if (isVideo) "video/mp4" else "image/jpeg")
            logs.add("resolvedMime=$resolvedMime sdk=${Build.VERSION.SDK_INT}")

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val cr = contentResolver
                val collection = if (isVideo) {
                    MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                } else {
                    MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                }
                val cleanRel = relativePath.trim().trim('/')
                val cleanRelWithSlash = if (cleanRel.isNotEmpty()) "$cleanRel/" else ""
                if (cleanRelWithSlash.isNotEmpty()) {
                    var alreadyExists = false
                    var dupInfo = ""
                    runCatching {
                        val dupProj = arrayOf(
                            MediaStore.MediaColumns._ID,
                            MediaStore.MediaColumns.SIZE,
                            MediaStore.MediaColumns.DATE_TAKEN,
                            MediaStore.MediaColumns.RELATIVE_PATH,
                            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME
                        )
                        val dupSel = "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.RELATIVE_PATH} = ?"
                        cr.query(collection, dupProj, dupSel, arrayOf(title, cleanRelWithSlash), null)?.use { c ->
                            if (c.moveToFirst()) {
                                val existId = c.getLong(0)
                                val existSize = c.getLong(1)
                                val existTaken = c.getLong(2)
                                val existRel = c.getString(3) ?: ""
                                val existBucket = c.getString(4) ?: ""
                                if (existSize > 0L) {
                                    val existUri = ContentUris.withAppendedId(collection, existId)
                                    val dateMismatch = tsMs != null && kotlin.math.abs(existTaken - tsMs) > 60_000L
                                    if (dateMismatch) {
                                        val delErr = runCatching { cr.delete(existUri, null, null) }
                                        val deleted = (delErr.getOrNull() ?: 0) > 0
                                        dupInfo = "dup_id=$existId size=$existSize taken=$existTaken rel=$existRel bucket=$existBucket dateMismatch=true deleted=$deleted err=${delErr.exceptionOrNull()?.message ?: ""}"
                                        if (!deleted) alreadyExists = true
                                    } else {
                                        dupInfo = "dup_id=$existId size=$existSize taken=$existTaken rel=$existRel bucket=$existBucket skipped=true"
                                        alreadyExists = true
                                    }
                                }
                            }
                        }
                    }.onFailure {
                        dupInfo = "dup_query_err=${it.javaClass.simpleName}:${it.message}"
                    }
                    if (dupInfo.isNotEmpty()) logs.add(dupInfo)
                    if (alreadyExists) {
                        return mapOf(
                            "ok" to true,
                            "requestedRelativePath" to relativePath,
                            "actualRelativePath" to cleanRelWithSlash.trimEnd('/'),
                            "actualBucket" to "",
                            "error" to "",
                            "logs" to logs
                        )
                    }
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, title)
                    put(MediaStore.MediaColumns.TITLE, title)
                    put(MediaStore.MediaColumns.MIME_TYPE, resolvedMime)
                    if (tsMs != null) {
                        put(MediaStore.MediaColumns.DATE_TAKEN, tsMs)
                    }
                    if (cleanRelWithSlash.isNotEmpty()) {
                        put(MediaStore.MediaColumns.RELATIVE_PATH, cleanRelWithSlash)
                    }
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = cr.insert(collection, values)
                if (uri == null) {
                    return fail("cr_insert_returned_null rel=$cleanRelWithSlash")
                }
                logs.add("inserted_uri=$uri")
                try {
                    cr.openOutputStream(uri)?.use { out ->
                        FileInputStream(inputFile).use { it.copyTo(out) }
                    } ?: run {
                        runCatching { cr.delete(uri, null, null) }
                        return fail("openOutputStream_null")
                    }
                    val publish = ContentValues().apply {
                        put(MediaStore.MediaColumns.IS_PENDING, 0)
                    }
                    val pubRows = cr.update(uri, publish, null, null)
                    logs.add("published_rows=$pubRows")

                    // Best-effort post-publish timestamp sync (never roll back a succeeded save)
                    if (tsMs != null) {
                        runCatching {
                            cr.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use { c ->
                                if (c.moveToFirst()) {
                                    val destPath = c.getString(0)
                                    if (!destPath.isNullOrBlank()) {
                                        val lmOk = File(destPath).setLastModified(tsMs)
                                        logs.add("destPath=$destPath setLastModified=$lmOk")
                                    }
                                }
                            }
                        }
                        runCatching {
                            val fixTaken = ContentValues().apply {
                                put(MediaStore.MediaColumns.DATE_TAKEN, tsMs)
                            }
                            cr.update(uri, fixTaken, null, null)
                        }
                    }
                    cr.notifyChange(uri, null)

                    var actualRel = ""
                    var actualBucket = ""
                    var actualName = ""
                    var actualTaken = 0L
                    runCatching {
                        val verifyProj = arrayOf(
                            MediaStore.MediaColumns.DISPLAY_NAME,
                            MediaStore.MediaColumns.RELATIVE_PATH,
                            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                            MediaStore.MediaColumns.DATE_TAKEN
                        )
                        cr.query(uri, verifyProj, null, null, null)?.use { vc ->
                            if (vc.moveToFirst()) {
                                actualName = vc.getString(0) ?: ""
                                actualRel = (vc.getString(1) ?: "").trim('/')
                                actualBucket = vc.getString(2) ?: ""
                                actualTaken = vc.getLong(3)
                            }
                        }
                    }
                    logs.add("verified name=$actualName actualRel=$actualRel actualBucket=$actualBucket actualTaken=$actualTaken")
                    return mapOf(
                        "ok" to true,
                        "requestedRelativePath" to relativePath,
                        "actualRelativePath" to actualRel,
                        "actualBucket" to actualBucket,
                        "error" to "",
                        "logs" to logs
                    )
                } catch (e: Exception) {
                    runCatching { cr.delete(uri, null, null) }
                    return fail("write_err=${e.javaClass.simpleName}:${e.message}")
                }
            } else {
                val baseDir = Environment.getExternalStoragePublicDirectory(
                    if (isVideo) Environment.DIRECTORY_MOVIES else Environment.DIRECTORY_PICTURES
                )
                val subDir = relativePath.trim().trim('/').substringAfter('/', "MyPhoto").ifBlank { "MyPhoto" }
                val targetDir = File(baseDir, subDir)
                if (!targetDir.exists()) targetDir.mkdirs()
                val destFile = File(targetDir, title)
                inputFile.copyTo(destFile, overwrite = true)
                runCatching { destFile.setLastModified(effectiveMs) }
                MediaScannerConnection.scanFile(this, arrayOf(destFile.absolutePath), arrayOf(resolvedMime), null)
                logs.add("legacy_saved=${destFile.absolutePath}")
                return mapOf(
                    "ok" to true,
                    "requestedRelativePath" to relativePath,
                    "actualRelativePath" to destFile.parentFile?.name.orEmpty(),
                    "actualBucket" to (destFile.parentFile?.name ?: ""),
                    "error" to "",
                    "logs" to logs
                )
            }
        } catch (e: Exception) {
            return fail("outer_err=${e.javaClass.simpleName}:${e.message}")
        } finally {
            tempExifCopy?.let { runCatching { it.delete() } }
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
        val galleryChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "meshimage/gallery")
        oidcChannel = oChannel
        val mainHandler = Handler(Looper.getMainLooper())

        galleryChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "detectCameraAlbum" -> {
                    Thread {
                        val detected = detectDefaultCameraRelativePath()
                        mainHandler.post { result.success(detected) }
                    }.start()
                }
                "detectFaces" -> {
                    val path = call.argument<String>("path") ?: ""
                    val bytes = call.argument<ByteArray>("bytes")
                    Thread {
                        val count = detectFacesInImage(path, bytes)
                        mainHandler.post { result.success(count) }
                    }.start()
                }
                "analyzeImageContent" -> {
                    val path = call.argument<String>("path") ?: ""
                    val bytes = call.argument<ByteArray>("bytes")
                    Thread {
                        val analysis = analyzeImageContent(path, bytes)
                        mainHandler.post { result.success(analysis) }
                    }.start()
                }
                "ensureMediaLocationPermission" -> {
                    if (hasMediaLocationPermission()) {
                        result.success(true)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        pendingMediaLocationResult?.success(false)
                        pendingMediaLocationResult = result
                        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.ACCESS_MEDIA_LOCATION), 9001)
                    } else {
                        result.success(true)
                    }
                }
                "readOriginalMediaLocation" -> {
                    val mediaId = call.argument<String>("mediaId") ?: ""
                    val isVideo = call.argument<Boolean>("isVideo") ?: false
                    val path = call.argument<String>("path") ?: ""
                    Thread {
                        val info = readOriginalMediaLocation(mediaId, isVideo, path)
                        mainHandler.post { result.success(info) }
                    }.start()
                }
                "isWifiConnected" -> {
                    result.success(isWifiConnected())
                }
                "inspectDeviceMediaLayout" -> {
                    Thread {
                        val info = inspectDeviceMediaLayout()
                        mainHandler.post { result.success(info) }
                    }.start()
                }
                "saveToGallery", "saveToGalleryDetailed" -> {
                    val detailed = call.method == "saveToGalleryDetailed"
                    val filePath = call.argument<String>("path") ?: ""
                    val title = call.argument<String>("title") ?: ""
                    val relativePath = call.argument<String>("relativePath") ?: ""
                    val mimeTypeArg = call.argument<String>("mimeType") ?: ""
                    val isVideo = call.argument<Boolean>("isVideo") ?: false
                    val creationDateMs = call.argument<Number>("creationDateMs")?.toLong()
                    if (filePath.isEmpty() || !File(filePath).exists()) {
                        if (detailed) {
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "requestedRelativePath" to relativePath,
                                    "actualRelativePath" to "",
                                    "actualBucket" to "",
                                    "error" to "source_missing:$filePath",
                                    "logs" to listOf("source_missing:$filePath")
                                )
                            )
                        } else {
                            result.success(false)
                        }
                        return@setMethodCallHandler
                    }
                    Thread {
                        val resMap = saveMediaWithTimestampsDetailed(
                            sourcePath = filePath,
                            title = title.ifEmpty { File(filePath).name },
                            relativePath = relativePath,
                            mimeTypeArg = mimeTypeArg,
                            isVideo = isVideo,
                            creationDateMs = creationDateMs
                        )
                        mainHandler.post {
                            if (detailed) {
                                result.success(resMap)
                            } else {
                                result.success((resMap["ok"] as? Boolean) == true)
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }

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
