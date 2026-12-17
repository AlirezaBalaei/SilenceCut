@file:OptIn(androidx.media3.common.util.UnstableApi::class)

package app.silencecut

import android.app.Application
import android.content.Intent
import android.net.Uri
import android.view.SurfaceView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.Player
import androidx.media3.transformer.CompositionPlayer
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToLong

class ExportState(val progress: Float = 0f, val doneUri: Uri? = null, val doneName: String? = null, val error: String? = null)

class EditorViewModel(app: Application) : AndroidViewModel(app) {
    private val ctx get() = getApplication<Application>()

    var layers by mutableStateOf<List<Layer>>(emptyList()); private set
    val media = mutableStateMapOf<String, MediaInfo>()
    private val mediaOrder = ArrayList<String>()
    var selection by mutableStateOf<Set<String>>(emptySet())
    var selectedLayerId by mutableStateOf<String?>(null)
    var playheadUs by mutableLongStateOf(0L); private set
    var isPlaying by mutableStateOf(false); private set
    var pxPerSec by mutableFloatStateOf(80f)
    var status by mutableStateOf(""); private set
    var export by mutableStateOf<ExportState?>(null); private set
    var settings by mutableStateOf(SilenceSettings.load(app)); private set
    var projectInfo by mutableStateOf<MediaInfo?>(null); private set
    var canUndo by mutableStateOf(false); private set
    var canRedo by mutableStateOf(false); private set
    /** Bumped to ask the timeline to fit the whole edit on screen. */
    var fitRequest by mutableStateOf(0); private set

    private val undoStack = ArrayList<List<Layer>>()
    private val redoStack = ArrayList<List<Layer>>()
    private var rebuildJob: Job? = null
    private var statusJob: Job? = null
    private var tickJob: Job? = null
    private var exporter: Exporter? = null

    val player: CompositionPlayer = CompositionPlayer.Builder(app).build().apply {
        addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_ENDED && this@EditorViewModel.isPlaying) {
                    this@EditorViewModel.isPlaying = false
                    playheadUs = durationUs
                }
            }
        })
    }

    fun attachSurface(view: SurfaceView) = player.setVideoSurfaceView(view)

    override fun onCleared() {
        exporter?.cancel()
        player.release()
    }

    // region Derived

    val allClips: List<Clip> get() = layers.flatMap { it.clips }
    val durationUs: Long get() = allClips.maxOfOrNull { it.endUs } ?: 0L
    val frameUs: Long get() = projectInfo?.video?.frameUs ?: 33_333L
    val fps: Float get() = projectInfo?.video?.fps ?: 30f

    fun snapToFrame(us: Long): Long = maxOf(0L, (us.toDouble() / frameUs).roundToLong() * frameUs)
    fun layerIndexOf(clipId: String) = layers.indexOfFirst { l -> l.clips.any { it.id == clipId } }

    fun timecode(us: Long): String {
        val r = maxOf(1, Math.round(fps))
        val f = Math.round(maxOf(0L, us) / 1_000_000.0 * fps)
        return String.format("%02d:%02d:%02d:%02d", f / r / 3600, (f / r / 60) % 60, (f / r) % 60, f % r)
    }

    /** The layer that layer-wide commands act on. */
    val activeLayer: Layer?
        get() {
            selectedLayerId?.let { id -> layers.firstOrNull { it.id == id }?.let { return it } }
            val rows = selection.map { layerIndexOf(it) }.filter { it >= 0 }.toSet()
            if (rows.size == 1) return layers[rows.first()]
            return layers.singleOrNull()
        }

    // endregion
    // region Undo

    /** Applies an edit as one undoable step. */
    fun commit(change: (List<Layer>) -> List<Layer>) {
        val before = layers
        val after = change(before)
        if (after == before) return
        pushUndo(before)
        layers = after
        val ids = after.flatMap { it.clips }.map { it.id }.toSet()
        selection = selection.intersect(ids)
        timelineChanged()
    }

    fun pushUndo(snapshot: List<Layer>) {
        undoStack.add(snapshot)
        if (undoStack.size > 300) undoStack.removeAt(0)
        redoStack.clear()
        updateUndoFlags()
    }

    fun undo() {
        val prev = undoStack.removeLastOrNull() ?: return
        redoStack.add(layers); layers = prev; updateUndoFlags(); timelineChanged()
    }

    fun redo() {
        val next = redoStack.removeLastOrNull() ?: return
        undoStack.add(layers); layers = next; updateUndoFlags(); timelineChanged()
    }

    private fun updateUndoFlags() { canUndo = undoStack.isNotEmpty(); canRedo = redoStack.isNotEmpty() }

    fun showStatus(s: String) {
        status = s
        statusJob?.cancel()
        statusJob = viewModelScope.launch { delay(6000); status = "" }
    }

    // endregion
    // region Import

    fun importUris(uris: List<Uri>, atUs: Long? = null, layerIndex: Int? = null) {
        if (uris.isEmpty()) return
        viewModelScope.launch {
            val loaded = ArrayList<MediaInfo>()
            for (uri in uris) {
                try {
                    try {
                        ctx.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } catch (_: Exception) { }
                    val info = MediaProbe.probe(ctx, uri)
                    media[info.id] = info
                    mediaOrder.add(info.id)
                    loaded.add(info)
                    startAnalysis(info)
                } catch (e: Exception) {
                    showStatus("Could not open ${MediaProbe.displayName(ctx, uri)}: ${e.message}")
                }
            }
            if (loaded.isEmpty()) return@launch
            projectInfo = mediaOrder.mapNotNull { media[it] }.let { all -> all.firstOrNull { it.video != null } ?: all.firstOrNull() }
            val wasEmpty = allClips.isEmpty()
            commit { old ->
                val ls = old.toMutableList()
                val target: Int
                if (layerIndex != null && layerIndex in ls.indices) target = layerIndex
                else if (wasEmpty && ls.isNotEmpty()) target = ls.size - 1
                else { ls.add(0, Layer(name = nextLayerName(ls))); target = 0 }
                var t = atUs?.let(::snapToFrame) ?: if (wasEmpty) 0L else snapToFrame(playheadUs)
                var clips = ls[target].clips
                for (info in loaded) {
                    val c = Clip(mediaId = info.id, sourceStartUs = 0, durationUs = info.durationUs, startUs = t)
                    val placed = c.copy(startUs = freeStart(c, clips, t))
                    clips = clips + placed
                    t = placed.endUs
                }
                ls[target] = ls[target].copy(clips = clips)
                ls
            }
            if (wasEmpty) fitRequest++
            showStatus("Imported ${loaded.joinToString { it.name }}")
        }
    }

    private fun nextLayerName(ls: List<Layer>): String {
        var n = ls.size + 1
        while (ls.any { it.name == "Layer $n" }) n++
        return "Layer $n"
    }

    private fun startAnalysis(info: MediaInfo) {
        info.thumbIntervalUs = maxOf(500_000L, info.durationUs / 150)
        viewModelScope.launch {
            if (info.audio == null) { info.audioAnalyzed = true; return@launch }
            val env = try {
                MediaProbe.analyzeAudio(ctx, info) { p -> info.analysisProgress = p }
            } catch (e: Exception) {
                FloatArray(0)
            }
            info.envelope = env
            info.audioAnalyzed = true
        }
        viewModelScope.launch {
            MediaProbe.thumbnails(ctx, info) { bmp -> info.thumbnails.add(MediaProbe.asImage(bmp)) }
        }
    }

    // endregion
    // region Editing

    private fun overlaps(a0: Long, a1: Long, b: Clip) = b.startUs < a1 - 100 && b.endUs > a0 + 100

    /** First start ≥ desired where the clip fits without overlapping others. */
    fun freeStart(clip: Clip, clips: List<Clip>, desired: Long): Long {
        var s = maxOf(0L, desired)
        var guard = 0
        while (guard++ < 10_000) {
            val o = clips.firstOrNull { it.id != clip.id && overlaps(s, s + clip.durationUs, it) } ?: break
            s = o.endUs
        }
        return s
    }

    fun splitAtPlayhead() {
        val t = snapToFrame(playheadUs)
        val under = allClips.filter { t > it.startUs + 100 && t < it.endUs - 100 }
        if (under.isEmpty()) { showStatus("Move the playhead over a clip to split it."); return }
        val selectedUnder = under.filter { it.id in selection }
        val targets = (selectedUnder.ifEmpty { under }).map { it.id }.toSet()
        val newSel = HashSet<String>()
        commit { old ->
            old.map { l ->
                l.copy(clips = l.clips.flatMap { c ->
                    if (c.id in targets) {
                        val b = c.copy(id = newId(), startUs = t, sourceStartUs = c.sourceStartUs + (t - c.startUs), durationUs = c.endUs - t)
                        newSel.add(b.id)
                        listOf(c.copy(durationUs = t - c.startUs), b)
                    } else listOf(c)
                })
            }
        }
        selection = newSel
        showStatus("Split ${targets.size} clip${if (targets.size == 1) "" else "s"} at ${timecode(t)}")
    }

    fun deleteSelected(ripple: Boolean) {
        if (selection.isEmpty()) return
        val ids = selection
        commit { old ->
            old.map { l ->
                val removed = l.clips.filter { it.id in ids }.sortedByDescending { it.startUs }
                var clips = l.clips.filter { it.id !in ids }
                if (ripple) for (r in removed) {
                    clips = clips.map { if (it.startUs >= r.endUs - 100) it.copy(startUs = it.startUs - r.durationUs) else it }
                }
                l.copy(clips = clips)
            }
        }
        selection = emptySet()
    }

    /** Moves clips to another layer and/or time. A target row == layers.size creates a new bottom layer. */
    fun moveClips(moves: List<Triple<String, Int, Long>>) {
        commit { old ->
            val ls = old.toMutableList()
            val moving = ArrayList<Triple<Clip, Int, Long>>()
            for ((id, row, start) in moves) {
                for (i in ls.indices) {
                    val c = ls[i].clips.firstOrNull { it.id == id } ?: continue
                    ls[i] = ls[i].copy(clips = ls[i].clips - c)
                    moving.add(Triple(c, row, start))
                }
            }
            if (moving.any { it.second >= ls.size }) ls.add(Layer(name = nextLayerName(ls)))
            for ((c, row, start) in moving.sortedBy { it.third }) {
                val li = row.coerceIn(0, ls.size - 1)
                val placed = c.copy(startUs = freeStart(c, ls[li].clips, start))
                ls[li] = ls[li].copy(clips = ls[li].clips + placed)
            }
            ls
        }
    }

    /** Live trim while dragging (no undo step; the timeline records one when the finger lifts). */
    fun trimLive(id: String, leftEdge: Boolean, toUs: Long) {
        val li = layerIndexOf(id).takeIf { it >= 0 } ?: return
        val layer = layers[li]
        val c = layer.clips.first { it.id == id }
        val m = media[c.mediaId] ?: return
        val others = layer.clips.filter { it.id != id }
        val trimmed = if (leftEdge) {
            val prevEnd = others.filter { it.endUs <= c.startUs + 100 }.maxOfOrNull { it.endUs } ?: 0L
            val lo = maxOf(prevEnd, c.startUs - c.sourceStartUs)
            val t = toUs.coerceIn(lo, c.endUs - frameUs)
            val d = t - c.startUs
            c.copy(startUs = t, sourceStartUs = c.sourceStartUs + d, durationUs = c.durationUs - d)
        } else {
            val nextStart = others.filter { it.startUs >= c.endUs - 100 }.minOfOrNull { it.startUs } ?: Long.MAX_VALUE
            val hi = minOf(nextStart, c.startUs + (m.durationUs - c.sourceStartUs))
            val t = toUs.coerceIn(c.startUs + frameUs, hi)
            c.copy(durationUs = t - c.startUs)
        }
        layers = layers.toMutableList().also { it[li] = layer.copy(clips = layer.clips.map { x -> if (x.id == id) trimmed else x }) }
        timelineChanged()
    }

    fun requestFit() { fitRequest++ }

    fun selectAll() { selection = allClips.map { it.id }.toSet() }

    // endregion
    // region Silence removal

    fun removeSilence(inLayer: String) {
        val l = layers.firstOrNull { it.id == inLayer } ?: return
        removeSilence(l.clips.map { it.id }.toSet())
    }

    fun removeSilenceFromSelectionOrAll() = removeSilence(selection.ifEmpty { allClips.map { it.id }.toSet() })

    fun removeSilence(clipIds: Set<String>) {
        val targets = allClips.filter { it.id in clipIds }
        if (targets.isEmpty()) return
        targets.mapNotNull { media[it.mediaId] }.firstOrNull { !it.audioAnalyzed }?.let {
            showStatus("Still analysing the audio of ${it.name} (${(it.analysisProgress * 100).toInt()}%)… try again in a moment.")
            return
        }
        if (targets.all { media[it.mediaId]?.audio == null }) {
            showStatus("The selected clip has no audio, so there is nothing to detect."); return
        }
        val s = settings
        val frame = frameUs
        var cuts = 0
        var savedUs = 0L
        val newSel = HashSet<String>()
        commit { old ->
            old.map { layer ->
                var shift = 0L
                val out = ArrayList<Clip>()
                for (orig in layer.clips.sortedBy { it.startUs }) {
                    val c = orig.copy(startUs = orig.startUs - shift)
                    val m = media[c.mediaId]
                    val env = m?.envelope
                    if (c.id !in clipIds || m == null || env == null || env.isEmpty()) { out.add(c); continue }
                    val keeps = SilenceDetector.keepRanges(env, m.envelopeRate, c.sourceStartUs, c.sourceEndUs, s, frame)
                    val kept = keeps.sumOf { it.second - it.first }
                    val removed = c.durationUs - kept
                    if (removed <= frame / 2) { out.add(c); newSel.add(c.id); continue }
                    var cursor = c.startUs
                    keeps.forEachIndexed { i, k ->
                        val p = c.copy(
                            id = if (i == 0) c.id else newId(),
                            sourceStartUs = k.first,
                            durationUs = k.second - k.first,
                            startUs = if (s.closeGaps) cursor else c.startUs + (k.first - c.sourceStartUs),
                        )
                        cursor += p.durationUs
                        out.add(p); newSel.add(p.id)
                    }
                    if (keeps.isEmpty()) cuts += 1 else {
                        cuts += keeps.size - 1
                        if (keeps.first().first > c.sourceStartUs + 1000) cuts++
                        if (keeps.last().second < c.sourceEndUs - 1000) cuts++
                    }
                    savedUs += removed
                    if (s.closeGaps) shift += removed
                }
                layer.copy(clips = out)
            }
        }
        selection = newSel
        if (savedUs > 0) showStatus(String.format("Removed %d silent part%s (%.1f s shorter). Undo to restore.", cuts, if (cuts == 1) "" else "s", savedUs / 1e6))
        else showStatus("No silence found at ${s.thresholdDb.toInt()} dB. Adjust it in Settings.")
    }

    // endregion
    // region Gaps

    fun gapAt(layerId: String, us: Long): Pair<Long, Long>? {
        val l = layers.firstOrNull { it.id == layerId } ?: return null
        if (l.clips.any { us > it.startUs && us < it.endUs }) return null
        val prevEnd = l.clips.filter { it.endUs <= us + 100 }.maxOfOrNull { it.endUs } ?: 0L
        val nextStart = l.clips.filter { it.startUs >= us - 100 }.minOfOrNull { it.startUs } ?: return null
        return if (nextStart - prevEnd > 1000) prevEnd to nextStart else null
    }

    fun closeGap(layerId: String, us: Long) {
        val g = gapAt(layerId, us) ?: return
        val shift = g.second - g.first
        commit { old ->
            old.map { l ->
                if (l.id != layerId) l
                else l.copy(clips = l.clips.map { if (it.startUs >= g.second - 100) it.copy(startUs = it.startUs - shift) else it })
            }
        }
        showStatus(String.format("Closed a %.2f s gap.", shift / 1e6))
    }

    fun hasGaps(layerId: String): Boolean {
        val l = layers.firstOrNull { it.id == layerId } ?: return false
        var t = 0L
        for (c in l.clips.sortedBy { it.startUs }) {
            if (c.startUs - t > 1000) return true
            t = c.endUs
        }
        return false
    }

    /** Pushes every clip on the layer together, starting at 0. */
    fun closeAllGaps(layerId: String) {
        val l = layers.firstOrNull { it.id == layerId } ?: return
        var t = 0L
        var count = 0
        var total = 0L
        for (c in l.clips.sortedBy { it.startUs }) {
            if (c.startUs - t > 1000) { count++; total += c.startUs - t }
            t = c.endUs
        }
        if (count == 0) { showStatus("“${l.name}” has no gaps."); return }
        commit { old ->
            old.map { layer ->
                if (layer.id != layerId) layer
                else {
                    var cursor = 0L
                    layer.copy(clips = layer.clips.sortedBy { it.startUs }.map { c -> c.copy(startUs = cursor).also { cursor += c.durationUs } })
                }
            }
        }
        showStatus(String.format("Closed %d gap%s in “%s” (%.2f s).", count, if (count == 1) "" else "s", l.name, total / 1e6))
    }

    fun closeGapsInSelectedLayer() {
        val l = activeLayer ?: run { showStatus("Tap a layer's name (or a clip on it) to select the layer first."); return }
        closeAllGaps(l.id)
    }

    // endregion
    // region Layers

    fun addLayer(index: Int = 0) = commit { old ->
        old.toMutableList().apply { add(index.coerceIn(0, size), Layer(name = nextLayerName(old))) }
    }

    fun deleteLayer(id: String) = commit { old -> old.filter { it.id != id } }
    fun toggleMute(id: String) = commit { old -> old.map { if (it.id == id) it.copy(muted = !it.muted) else it } }
    fun toggleHidden(id: String) = commit { old -> old.map { if (it.id == id) it.copy(hidden = !it.hidden) else it } }

    fun updateSettings(s: SilenceSettings) { settings = s; s.save(ctx) }

    // endregion
    // region Playback

    fun timelineChanged() {
        rebuildJob?.cancel()
        rebuildJob = viewModelScope.launch {
            delay(150)
            rebuildPlayer()
        }
    }

    private fun rebuildPlayer() {
        val comp = CompositionFactory.build(layers, media, projectInfo)
        if (comp == null) {
            player.stop()
            isPlaying = false
            return
        }
        player.setComposition(comp)
        player.prepare()
        player.seekTo(playheadUs / 1000)
        player.playWhenReady = isPlaying
    }

    fun togglePlay() {
        if (isPlaying) pause()
        else {
            if (durationUs <= 0) return
            if (playheadUs >= durationUs - frameUs) seek(0)
            isPlaying = true
            player.play()
            tickJob?.cancel()
            tickJob = viewModelScope.launch {
                while (isPlaying) {
                    playheadUs = player.currentPosition * 1000
                    delay(33)
                }
            }
        }
    }

    fun pause() {
        isPlaying = false
        player.pause()
        tickJob?.cancel()
    }

    fun seek(us: Long) {
        playheadUs = us.coerceIn(0L, maxOf(durationUs, 0L))
        player.seekTo(playheadUs / 1000)
    }

    fun step(frames: Int) {
        pause()
        seek(snapToFrame(playheadUs) + frames * frameUs)
    }

    // endregion
    // region Export

    fun startExport() {
        val project = projectInfo
        if (project?.video == null) { showStatus("Import a video before exporting."); return }
        val comp = CompositionFactory.build(layers, media, project) ?: run { showStatus("The timeline is empty."); return }
        pause()
        export = ExportState()
        val ex = Exporter(ctx)
        exporter = ex
        ex.start(
            comp, project,
            onProgress = { p -> if (export?.doneUri == null) export = ExportState(progress = p) },
            onDone = { uri, name -> export = ExportState(1f, uri, name) },
            onError = { msg -> export = ExportState(error = msg) },
        )
    }

    fun cancelExport() {
        exporter?.cancel()
        exporter = null
        export = null
    }

    fun dismissExport() { export = null }

    // endregion
}
