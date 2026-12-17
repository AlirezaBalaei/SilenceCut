@file:OptIn(androidx.media3.common.util.UnstableApi::class)

package app.silencecut

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.media3.common.MimeTypes
import android.media.MediaCodecList
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import java.io.File

/**
 * Renders the timeline and re-encodes it with the codec, resolution, frame rate, bitrate and
 * audio format of the project's source video, then saves it to Movies/SilenceCut.
 */
class Exporter(private val ctx: Context) {
    private var transformer: Transformer? = null
    private val handler = Handler(Looper.getMainLooper())
    private var poll: Runnable? = null
    private var tmp: File? = null

    fun start(
        composition: Composition,
        project: MediaInfo,
        onProgress: (Float) -> Unit,
        onDone: (Uri, String) -> Unit,
        onError: (String) -> Unit,
    ) {
        val v = project.video ?: return onError("The first imported file has no video.")
        val ext = if (project.ext in listOf("mp4", "m4v", "mov", "3gp")) project.ext else "mp4"
        val out = File(ctx.cacheDir, "export.$ext").also { it.delete() }
        tmp = out

        val supportedVideo = v.mime in listOf(MimeTypes.VIDEO_H264, MimeTypes.VIDEO_H265, MimeTypes.VIDEO_AV1, MimeTypes.VIDEO_VP9)
        val outMime = if (supportedVideo) v.mime else MimeTypes.VIDEO_H264
        val videoSettings = VideoEncoderSettings.Builder().setBitrate(v.bitrate)
        // Keep the source's profile (e.g. H.264 High, HEVC Main10) when the phone's encoder can do it.
        profileLevel(outMime, v.profile, v.level)?.let { (p, l) -> videoSettings.setEncodingProfileLevel(p, l) }
        val audioBitrate = project.audio?.bitrate?.takeIf { it > 0 }
        val encoders = DefaultEncoderFactory.Builder(ctx)
            .setRequestedVideoEncoderSettings(videoSettings.build())
            .apply {
                if (audioBitrate != null) {
                    setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(audioBitrate).build())
                }
            }
            .setEnableFallback(true)
            .build()
        val t = Transformer.Builder(ctx)
            .setVideoMimeType(outMime)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoders)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    stopPolling()
                    try {
                        val name = project.name.substringBeforeLast('.') + " (edited).$ext"
                        val uri = saveToGallery(out, name, if (ext == "mov") "video/quicktime" else "video/mp4")
                        onDone(uri, name)
                    } catch (e: Exception) {
                        onError("Could not save the video: ${e.message}")
                    } finally {
                        out.delete()
                    }
                }

                override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) {
                    stopPolling()
                    out.delete()
                    onError(exportException.message ?: exportException.errorCodeName)
                }
            })
            .build()
        transformer = t
        t.start(composition, out.absolutePath)

        val holder = ProgressHolder()
        poll = object : Runnable {
            override fun run() {
                if (t.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) onProgress(holder.progress / 100f)
                handler.postDelayed(this, 300)
            }
        }.also { handler.post(it) }
    }

    fun cancel() {
        stopPolling()
        transformer?.cancel()
        tmp?.delete()
    }

    private fun stopPolling() {
        poll?.let { handler.removeCallbacks(it) }
        poll = null
    }

    private fun saveToGallery(file: File, name: String, mime: String): Uri {
        val resolver = ctx.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, name)
            put(MediaStore.Video.Media.MIME_TYPE, mime)
            put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/SilenceCut")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
            ?: error("MediaStore refused the file")
        resolver.openOutputStream(uri)!!.use { os -> file.inputStream().use { it.copyTo(os, 1 shl 20) } }
        values.clear()
        values.put(MediaStore.Video.Media.IS_PENDING, 0)
        resolver.update(uri, values, null, null)
        return uri
    }

    /** The source's profile with a level the encoder supports, or null if no encoder offers that profile. */
    private fun profileLevel(mime: String, profile: Int, level: Int): Pair<Int, Int>? {
        if (profile <= 0) return null
        var best = -1
        for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
            if (!info.isEncoder || mime !in info.supportedTypes) continue
            val caps = try { info.getCapabilitiesForType(mime) } catch (_: Exception) { continue }
            for (pl in caps.profileLevels) if (pl.profile == profile) best = maxOf(best, pl.level)
        }
        if (best < 0) return null
        return profile to (if (level in 1..best) level else best)
    }
}
