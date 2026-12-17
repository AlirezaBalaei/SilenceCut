package app.silencecut

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import java.util.UUID
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.roundToInt

fun newId(): String = UUID.randomUUID().toString()

/** A piece of a source file placed on the timeline. All times are microseconds. */
data class Clip(
    val id: String = newId(),
    val mediaId: String,
    val sourceStartUs: Long,
    val durationUs: Long,
    val startUs: Long,
) {
    val endUs get() = startUs + durationUs
    val sourceEndUs get() = sourceStartUs + durationUs
}

/** A timeline track. layers[0] is drawn on top of every other layer. */
data class Layer(
    val id: String = newId(),
    val name: String,
    val clips: List<Clip> = emptyList(),
    val muted: Boolean = false,
    val hidden: Boolean = false,
)

class VideoFormat(
    val mime: String,
    val width: Int,
    val height: Int,
    val rotation: Int,
    val fps: Float,
    val bitrate: Int,
    val tenBit: Boolean,
    val profile: Int = -1,
    val level: Int = -1,
) {
    val displayWidth get() = if (rotation % 180 == 0) width else height
    val displayHeight get() = if (rotation % 180 == 0) height else width
    val frameUs: Long get() = (1_000_000.0 / (if (fps > 0) fps else 30f)).roundToInt().toLong()

    val codecName: String
        get() = when (mime) {
            "video/avc" -> "H.264"
            "video/hevc" -> "HEVC"
            "video/x-vnd.on2.vp9" -> "VP9"
            "video/av01" -> "AV1"
            "video/3gpp" -> "H.263"
            "video/mp4v-es" -> "MPEG-4"
            else -> mime.removePrefix("video/")
        }

    val summary: String
        get() {
            val f = if (abs(fps - fps.roundToInt()) < 0.01f) "${fps.roundToInt()}" else String.format("%.2f", fps)
            val mbps = if (bitrate > 0) String.format(" · %.1f Mbps", bitrate / 1_000_000f) else ""
            return "${displayWidth}×${displayHeight} · $f fps · $codecName${if (tenBit) " 10-bit" else ""}$mbps"
        }
}

class AudioFormat(val mime: String, val sampleRate: Int, val channels: Int, val bitrate: Int) {
    val summary: String
        get() {
            val codec = when (mime) {
                "audio/mp4a-latm" -> "AAC"
                "audio/raw" -> "PCM"
                "audio/opus" -> "Opus"
                "audio/mpeg" -> "MP3"
                else -> mime.removePrefix("audio/")
            }
            val ch = when (channels) { 1 -> "Mono"; 2 -> "Stereo"; else -> "$channels ch" }
            val kbps = if (bitrate > 0) " ${bitrate / 1000} kbps" else ""
            return "$codec ${sampleRate / 1000.0} kHz $ch$kbps".replace(".0 kHz", " kHz")
        }
}

/** An imported file. Analysis results arrive later and are observable by Compose. */
class MediaInfo(
    val id: String,
    val uri: Uri,
    val name: String,
    val durationUs: Long,
    val video: VideoFormat?,
    val audio: AudioFormat?,
    val ext: String,
) {
    val envelopeRate = 100 // RMS windows per second
    var envelope by mutableStateOf<FloatArray?>(null)
    var audioAnalyzed by mutableStateOf(false)
    var analysisProgress by mutableFloatStateOf(0f)
    val thumbnails = mutableStateListOf<ImageBitmap>()
    var thumbIntervalUs by mutableStateOf(1_000_000L)
    var revision by mutableIntStateOf(0)

    val formatSummary: String
        get() = listOfNotNull(video?.summary, audio?.summary, ext.uppercase()).joinToString(" · ")

    fun thumbnailAt(us: Long): ImageBitmap? {
        if (thumbnails.isEmpty()) return null
        val i = (us / thumbIntervalUs).toInt().coerceIn(0, thumbnails.size - 1)
        return thumbnails[i]
    }

    /** Loudest RMS value between two source times. */
    fun peak(env: FloatArray, t0Us: Long, t1Us: Long): Float {
        val i0 = (t0Us * envelopeRate / 1_000_000L).toInt().coerceAtLeast(0)
        val i1 = ceil(t1Us * envelopeRate / 1_000_000.0).toInt().coerceAtMost(env.size).coerceAtLeast(i0 + 1)
        var m = 0f
        var i = i0
        while (i < i1 && i < env.size) {
            if (env[i] > m) m = env[i]
            i++
        }
        return m
    }
}

data class SilenceSettings(
    val thresholdDb: Float = -40f,
    val minSilenceSec: Float = 0.5f,
    val marginBeforeSec: Float = 0.15f,
    val marginAfterSec: Float = 0.2f,
    val closeGaps: Boolean = true,
) {
    fun save(ctx: Context) {
        ctx.getSharedPreferences("silence", Context.MODE_PRIVATE).edit()
            .putFloat("thresholdDb", thresholdDb)
            .putFloat("minSilence", minSilenceSec)
            .putFloat("marginBefore", marginBeforeSec)
            .putFloat("marginAfter", marginAfterSec)
            .putBoolean("closeGaps", closeGaps)
            .apply()
    }

    companion object {
        fun load(ctx: Context): SilenceSettings {
            val p = ctx.getSharedPreferences("silence", Context.MODE_PRIVATE)
            val d = SilenceSettings()
            return SilenceSettings(
                p.getFloat("thresholdDb", d.thresholdDb),
                p.getFloat("minSilence", d.minSilenceSec),
                p.getFloat("marginBefore", d.marginBeforeSec),
                p.getFloat("marginAfter", d.marginAfterSec),
                p.getBoolean("closeGaps", d.closeGaps),
            )
        }
    }
}

object SilenceDetector {
    /**
     * The parts of the source range [fromUs, toUs] to keep, in source time, with the configured
     * margin left around every non-silent part. Returns an empty list when everything is silent.
     */
    fun keepRanges(
        env: FloatArray, rate: Int, fromUs: Long, toUs: Long, s: SilenceSettings, frameUs: Long,
    ): List<Pair<Long, Long>> {
        if (toUs <= fromUs) return emptyList()
        val sec = { us: Long -> us / 1_000_000.0 }
        val start = sec(fromUs)
        val end = sec(toUs)
        val threshold = Math.pow(10.0, s.thresholdDb / 20.0).toFloat()
        val i0 = (start * rate).toInt().coerceAtLeast(0)
        val i1 = ceil(end * rate).toInt().coerceAtMost(env.size)

        // 1. Runs of loud windows.
        val runs = ArrayList<DoubleArray>()
        var runStart = -1
        for (i in i0 until i1) {
            val loud = env[i] >= threshold
            if (loud && runStart < 0) runStart = i
            if (!loud && runStart >= 0) {
                runs.add(doubleArrayOf(runStart.toDouble() / rate, i.toDouble() / rate)); runStart = -1
            }
        }
        if (runStart >= 0) runs.add(doubleArrayOf(runStart.toDouble() / rate, i1.toDouble() / rate))
        if (runs.isEmpty()) return emptyList()

        // 2. Silences shorter than the minimum are not cut.
        val merged = ArrayList<DoubleArray>()
        for (r in runs) {
            val last = merged.lastOrNull()
            if (last != null && r[0] - last[1] < s.minSilenceSec) last[1] = r[1] else merged.add(r)
        }
        if (merged.first()[0] - start < s.minSilenceSec) merged.first()[0] = start
        if (end - merged.last()[1] < s.minSilenceSec) merged.last()[1] = end

        // 3. Margins around speech, snapped to whole frames, then merge overlaps.
        val frame = frameUs / 1_000_000.0
        val out = ArrayList<Pair<Long, Long>>()
        for (r in merged) {
            var a = maxOf(start, r[0] - s.marginBeforeSec)
            var b = minOf(end, r[1] + s.marginAfterSec)
            a = maxOf(start, Math.floor(a / frame) * frame)
            b = minOf(end, Math.ceil(b / frame) * frame)
            val aUs = (a * 1_000_000).toLong()
            val bUs = (b * 1_000_000).toLong()
            val last = out.lastOrNull()
            if (last != null && aUs <= last.second + frameUs / 2) {
                out[out.size - 1] = last.first to maxOf(last.second, bUs)
            } else if (bUs - aUs >= frameUs) {
                out.add(aUs to bUs)
            }
        }
        return out
    }
}
