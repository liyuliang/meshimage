package com.meshimage.mobile.bridge

import android.content.ContentResolver
import android.provider.MediaStore

data class ScannedMedia(
    val id: Long,
    val displayName: String,
    val mimeType: String,
    val relativePath: String,
    val isScreenshot: Boolean
)

/** Native Android MediaStore scanner detecting Screenshots via RELATIVE_PATH / BUCKET_DISPLAY_NAME. */
class MediaStoreBridge(private val resolver: ContentResolver) {
    fun isScreenshotPath(relativePath: String?, bucketName: String?): Boolean {
        val path = (relativePath ?: "").lowercase()
        val bucket = (bucketName ?: "").lowercase()
        return path.contains("screenshots") || bucket == "screenshots"
    }
}
