package app.silencecut

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.nio.ByteOrder
import kotlin.coroutines.coroutineContext
import kotlin.math.sqrt

object MediaProbe {

    suspend fun probe(ctx: Context, uri: Uri): MediaInfo = withContext(Dispatchers.IO) {
        val name = displayName(ctx, uri)
        val ext = name.substringAfterLast('.', "mp4").lowercase()
        val ex = MediaExtractor()
        val mmr = MediaMetadataRetriever()
        try {
            ex.setDataSource(ctx, uri, null)
            mmr.setDataSource(ctx, uri)
            var video: VideoFormat? = null
            var audio: AudioFormat? = null
            var durationUs = 0L
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (f.containsKey(MediaFormat.KEY_DURATION)) durationUs = maxOf(durationUs, f.getLong(MediaFormat.KEY_DURATION))
                if (mime.startsWith("video/") && video == null) {
                    val rotation = if (f.containsKey(MediaFormat.KEY_ROTATION)) f.getInteger(MediaFormat.KEY_ROTATION)
                    else mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                    var fps = number(f, MediaFormat.KEY_FRAME_RATE)?.toFloat() ?: 0f
                    if (fps <= 0f) {
                        val frames = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toFloatOrNull()
                        val durMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toFloatOrNull()
                        if (frames != null && durMs != null && durMs > 0) fps = frames / (durMs / 1000f)
                    }
                    fps = snapFps(fps)
                    val tenBit = mime == "video/hevc" && f.containsKey(MediaFormat.KEY_PROFILE) &&
                        f.getInteger(MediaFormat.KEY_PROFILE) >= 2
                    video = VideoFormat(
                        mime, f.getInteger(MediaFormat.KEY_WIDTH), f.getInteger(MediaFormat.KEY_HEIGHT), rotation,
                        fps, number(f, MediaFormat.KEY_BIT_RATE)?.toInt() ?: 0, tenBit,
                        number(f, MediaFormat.KEY_PROFILE)?.toInt() ?: -1,
                        number(f, MediaFormat.KEY_LEVEL)?.toInt() ?: -1,
                    )
                } else if (mime.startsWith("audio/") && audio == null) {
                    audio = AudioFormat(
                        mime, f.getInteger(MediaFormat.KEY_SAMPLE_RATE), f.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
                        number(f, MediaFormat.KEY_BIT_RATE)?.toInt() ?: 0,
                    )
                }
            }
            if (durationUs <= 0) {
                durationUs = (mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L) * 1000
            }
            require(durationUs > 0 && (video != null || audio != null)) { "The file has no playable video or audio." }

            // Containers often omit per-track bitrates: derive the video one from the overall rate.
            if (video != null && video.bitrate <= 0) {
                val total = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toIntOrNull()
                    ?: fileBitrate(ctx, uri, durationUs)
                val est = (total - (audio?.bitrate ?: 128_000)).coerceAtLeast(500_000)
                video = VideoFormat(video.mime, video.width, video.height, video.rotation, video.fps, est, video.tenBit, video.profile, video.level)
            }
            if (audio != null && audio.bitrate <= 0) {
                audio = AudioFormat(audio.mime, audio.sampleRate, audio.channels, if (audio.channels > 1) 192_000 else 128_000)
            }
            MediaInfo(newId(), uri, name, durationUs, video, audio, ext)
        } finally {
            ex.release()
            mmr.release()
        }
    }

    private fun number(f: MediaFormat, key: String): Number? {
        if (!f.containsKey(key)) return null
        return try { f.getInteger(key) } catch (_: Exception) {
            try { f.getFloat(key) } catch (_: Exception) { null }
        }
    }

    private fun snapFps(fps: Float): Float {
        val standards = floatArrayOf(23.976f, 24f, 25f, 29.97f, 30f, 48f, 50f, 59.94f, 60f, 90f, 120f)
        if (fps <= 0f) return 30f
        val nearest = standards.minByOrNull { kotlin.math.abs(it - fps) }!!
        return if (kotlin.math.abs(nearest - fps) < 0.15f) nearest else fps
    }

    private fun fileBitrate(ctx: Context, uri: Uri, durationUs: Long): Int {
        val size = ctx.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: return 8_000_000
        return (size * 8 * 1_000_000 / durationUs).toInt()
    }

    fun displayName(ctx: Context, uri: Uri): String {
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.let { return it }
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "video.mp4"
    }

    /** RMS level in 10 ms windows (mono mixdown) of the first audio track. */
    suspend fun analyzeAudio(ctx: Context, info: MediaInfo, onProgress: (Float) -> Unit): FloatArray =
        withContext(Dispatchers.Default) {
            val ex = MediaExtractor()
            ex.setDataSource(ctx, info.uri, null)
            val track = (0 until ex.trackCount).firstOrNull {
                ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: run { ex.release(); return@withContext FloatArray(0) }
            ex.selectTrack(track)
            val inFormat = ex.getTrackFormat(track)
            val codec = MediaCodec.createDecoderByType(inFormat.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(inFormat, null, null, 0)
            codec.start()

            var sampleRate = inFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = inFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var isFloat = false
            var window = sampleRate / info.envelopeRate
            val out = FloatArrayBuilder((info.durationUs / 10_000 + 16).toInt())
            var sum = 0.0
            var count = 0
            val bufInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            try {
                while (!outputDone) {
                    coroutineContext.ensureActive()
                    if (!inputDone) {
                        val ii = codec.dequeueInputBuffer(5_000)
                        if (ii >= 0) {
                            val buf = codec.getInputBuffer(ii)!!
                            val n = ex.readSampleData(buf, 0)
                            if (n < 0) {
                                codec.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(ii, 0, n, ex.sampleTime, 0)
                                if (info.durationUs > 0) onProgress((ex.sampleTime.toFloat() / info.durationUs).coerceIn(0f, 1f))
                                ex.advance()
                            }
                        }
                    }
                    val oi = codec.dequeueOutputBuffer(bufInfo, 5_000)
                    when {
                        oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val f = codec.outputFormat
                            sampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            isFloat = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                                f.getInteger(MediaFormat.KEY_PCM_ENCODING) == android.media.AudioFormat.ENCODING_PCM_FLOAT
                            window = maxOf(1, sampleRate / info.envelopeRate)
                        }
                        oi >= 0 -> {
                            val buf = codec.getOutputBuffer(oi)!!
                            buf.position(bufInfo.offset)
                            buf.limit(bufInfo.offset + bufInfo.size)
                            val ordered = buf.slice().order(ByteOrder.nativeOrder())
                            if (isFloat) {
                                val fb = ordered.asFloatBuffer()
                                while (fb.remaining() >= channels) {
                                    var v = 0f
                                    for (c in 0 until channels) v += fb.get()
                                    v /= channels
                                    sum += v * v; count++
                                    if (count == window) { out.add(sqrt(sum / count).toFloat()); sum = 0.0; count = 0 }
                                }
                            } else {
                                val sb = ordered.asShortBuffer()
                                while (sb.remaining() >= channels) {
                                    var v = 0f
                                    for (c in 0 until channels) v += sb.get() / 32768f
                                    v /= channels
                                    sum += v * v; count++
                                    if (count == window) { out.add(sqrt(sum / count).toFloat()); sum = 0.0; count = 0 }
                                }
                            }
                            codec.releaseOutputBuffer(oi, false)
                            if (bufInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                        }
                    }
                }
                if (count > 0) out.add(sqrt(sum / count).toFloat())
            } finally {
                codec.stop(); codec.release(); ex.release()
            }
            out.toArray()
        }

    /** Small frames for the timeline strip, delivered one by one. */
    suspend fun thumbnails(ctx: Context, info: MediaInfo, onImage: (android.graphics.Bitmap) -> Unit) =
        withContext(Dispatchers.IO) {
            val v = info.video ?: return@withContext
            val mmr = MediaMetadataRetriever()
            try {
                mmr.setDataSource(ctx, info.uri)
                val h = 96
                val w = (h * v.displayWidth.toFloat() / v.displayHeight).toInt().coerceAtLeast(16)
                var t = info.thumbIntervalUs / 2
                while (t < info.durationUs) {
                    coroutineContext.ensureActive()
                    val bmp = mmr.getScaledFrameAtTime(t, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, w, h)
                    if (bmp != null) withContext(Dispatchers.Main) { onImage(bmp) }
                    t += info.thumbIntervalUs
                }
            } catch (_: Exception) {
            } finally {
                mmr.release()
            }
        }

    fun asImage(b: android.graphics.Bitmap) = b.asImageBitmap()
}

private class FloatArrayBuilder(initial: Int) {
    private var data = FloatArray(maxOf(16, initial))
    private var size = 0
    fun add(v: Float) {
        if (size == data.size) data = data.copyOf(data.size * 2)
        data[size++] = v
    }
    fun toArray(): FloatArray = data.copyOf(size)
}
