@file:OptIn(androidx.media3.common.util.UnstableApi::class)

package app.silencecut

import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects

/**
 * Turns the layers into a Media3 Composition (used for both preview and export).
 *
 * Media3 draws its first sequence on top and times the output from it, and fills video gaps
 * with black. So the video is flattened into one sequence that shows, at every moment, the
 * top-most visible clip (exactly what the layers look like), and each unmuted layer gets its
 * own audio sequence; Media3 mixes them.
 */
object CompositionFactory {

    fun build(layers: List<Layer>, media: Map<String, MediaInfo>, project: MediaInfo?): Composition? {
        val totalUs = layers.flatMap { it.clips }.maxOfOrNull { it.endUs } ?: return null
        if (totalUs <= 0) return null
        val pv = project?.video
        val outW = pv?.displayWidth ?: 1280
        val outH = pv?.displayHeight ?: 720
        val presentation = Presentation.createForWidthAndHeight(outW, outH, Presentation.LAYOUT_SCALE_TO_FIT)

        fun item(m: MediaInfo, startUs: Long, durUs: Long, keepAudio: Boolean, keepVideo: Boolean): EditedMediaItem {
            val mi = MediaItem.Builder()
                .setUri(m.uri)
                .setClippingConfiguration(
                    MediaItem.ClippingConfiguration.Builder()
                        .setStartPositionUs(startUs)
                        .setEndPositionUs(startUs + durUs)
                        .build()
                )
                .build()
            return EditedMediaItem.Builder(mi)
                .setDurationUs(m.durationUs)
                .setRemoveAudio(!keepAudio)
                .setRemoveVideo(!keepVideo)
                .setEffects(Effects(emptyList(), if (keepVideo) listOf(presentation) else emptyList()))
                .build()
        }

        val sequences = ArrayList<EditedMediaItemSequence>()
        val used = layers.filter { it.clips.isNotEmpty() }

        // Fast path (the common case): one layer whose files all have picture and sound.
        val single = used.singleOrNull()
        if (single != null && !single.muted && !single.hidden &&
            single.clips.all { media[it.mediaId]?.let { m -> m.video != null && m.audio != null } == true }
        ) {
            val b = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_AUDIO, C.TRACK_TYPE_VIDEO))
            var cursor = 0L
            for (c in single.clips.sortedBy { it.startUs }) {
                val m = media[c.mediaId] ?: continue
                if (c.startUs > cursor) b.addGap(c.startUs - cursor)
                b.addItem(item(m, c.sourceStartUs, c.durationUs, keepAudio = true, keepVideo = true))
                cursor = maxOf(cursor, c.endUs)
            }
            sequences.add(b.build())
        } else {
            flattenVideo(layers, media, totalUs)?.let { segments ->
                val b = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_VIDEO))
                for (s in segments) {
                    if (s.clip == null) b.addGap(s.endUs - s.startUs)
                    else {
                        val m = media.getValue(s.clip.mediaId)
                        val src = s.clip.sourceStartUs + (s.startUs - s.clip.startUs)
                        b.addItem(item(m, src, s.endUs - s.startUs, keepAudio = false, keepVideo = true))
                    }
                }
                sequences.add(b.build())
            }
            for (layer in layers) {
                if (layer.muted) continue
                val clips = layer.clips.sortedBy { it.startUs }.filter { media[it.mediaId]?.audio != null }
                if (clips.isEmpty()) continue
                val b = EditedMediaItemSequence.Builder(setOf(C.TRACK_TYPE_AUDIO))
                var cursor = 0L
                for (c in clips) {
                    if (c.startUs > cursor) b.addGap(c.startUs - cursor)
                    b.addItem(item(media.getValue(c.mediaId), c.sourceStartUs, c.durationUs, keepAudio = true, keepVideo = false))
                    cursor = maxOf(cursor, c.endUs)
                }
                if (cursor < totalUs) b.addGap(totalUs - cursor)
                sequences.add(b.build())
            }
        }
        if (sequences.isEmpty()) return null

        val audio = project?.audio
        val processors = ArrayList<AudioProcessor>()
        if (audio != null) {
            processors.add(SonicAudioProcessor().apply { setOutputSampleRateHz(audio.sampleRate) })
            if (audio.channels in 1..2) {
                processors.add(ChannelMixingAudioProcessor().apply {
                    for (inCh in 1..2) putChannelMixingMatrix(ChannelMixingMatrix.createForConstantGain(inCh, audio.channels))
                })
            }
        }
        return Composition.Builder(sequences)
            .setEffects(Effects(processors, listOf(presentation)))
            .build()
    }

    class Segment(val startUs: Long, val endUs: Long, val clip: Clip?)

    /** One run of video: the top-most visible clip with a picture at every moment. */
    fun flattenVideo(layers: List<Layer>, media: Map<String, MediaInfo>, totalUs: Long): List<Segment>? {
        val visible = layers.filter { !it.hidden }.map { l -> l.clips.filter { media[it.mediaId]?.video != null } }
        if (visible.all { it.isEmpty() }) return null
        val cuts = sortedSetOf(0L, totalUs)
        visible.flatten().forEach { cuts.add(it.startUs); cuts.add(it.endUs) }
        val times = cuts.toList()
        val out = ArrayList<Segment>()
        for (i in 0 until times.size - 1) {
            val a = times[i]
            val b = times[i + 1]
            if (b <= a) continue
            val mid = a + (b - a) / 2
            var top: Clip? = null
            for (clips in visible) {
                top = clips.firstOrNull { mid >= it.startUs && mid < it.endUs }
                if (top != null) break
            }
            val last = out.lastOrNull()
            if (last != null && last.clip?.id == top?.id) out[out.size - 1] = Segment(last.startUs, b, top)
            else out.add(Segment(a, b, top))
        }
        return out
    }
}
