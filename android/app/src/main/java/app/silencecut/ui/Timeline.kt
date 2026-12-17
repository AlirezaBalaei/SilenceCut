package app.silencecut.ui

import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.core.exponentialDecay
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.silencecut.Clip
import app.silencecut.EditorViewModel
import app.silencecut.Layer
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private sealed class Drag {
    data object None : Drag()
    data object Pan : Drag()
    data object Scrub : Drag()
    data class Move(val anchor: String, val start: Offset, val items: List<Pair<Clip, Int>>) : Drag()
    data class Trim(val id: String, val left: Boolean, val snapshot: List<Layer>) : Drag()
}

private sealed class MenuTarget(val at: Offset) {
    class ClipMenu(at: Offset, val clip: Clip) : MenuTarget(at)
    class LayerMenu(at: Offset, val row: Int) : MenuTarget(at)
    class Empty(at: Offset, val row: Int, val timeUs: Long) : MenuTarget(at)
    class General(at: Offset) : MenuTarget(at)
}

private val Bg = Color(0xFF1C1C1E)
private val RowA = Color(0xFF252527)
private val RowB = Color(0xFF212123)
private val HeaderBg = Color(0xFF2A2A2D)
private val VideoBg = Color(0xFF334D80)
private val AudioBg = Color(0xFF0F2119)
private val Loud = Color(0xFF4CD982)
private val Quiet = Color(0xFF737373)
private val Accent = Color(0xFF0A84FF)
private val Yellow = Color(0xFFFFD60A)
private val Red = Color(0xFFFF453A)
private val Orange = Color(0xFFFF9F0A)

@Composable
fun Timeline(vm: EditorViewModel, onImport: () -> Unit, modifier: Modifier = Modifier) {
    val density = LocalDensity.current
    val rulerH = with(density) { 28.dp.toPx() }
    val headerW = with(density) { 72.dp.toPx() }
    val rowH = with(density) { 104.dp.toPx() }
    val audioH = with(density) { 38.dp.toPx() }
    val handleW = with(density) { 22.dp.toPx() }
    val snapPx = with(density) { 12.dp.toPx() }

    var scrollX by remember { mutableFloatStateOf(0f) }
    var scrollY by remember { mutableFloatStateOf(0f) }
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    var drag by remember { mutableStateOf<Drag>(Drag.None) }
    var moveDtUs by remember { mutableLongStateOf(0L) }
    var moveDRow by remember { mutableIntStateOf(0) }
    var snapUs by remember { mutableStateOf<Long?>(null) }
    var menu by remember { mutableStateOf<MenuTarget?>(null) }
    var gapHighlight by remember { mutableStateOf<Triple<Int, Long, Long>?>(null) }
    val scope = rememberCoroutineScope()
    val measurer = rememberTextMeasurer()
    val eye = rememberVectorPainter(Icons.Filled.Visibility)
    val eyeOff = rememberVectorPainter(Icons.Filled.VisibilityOff)
    val speaker = rememberVectorPainter(Icons.AutoMirrored.Filled.VolumeUp)
    val speakerOff = rememberVectorPainter(Icons.AutoMirrored.Filled.VolumeOff)

    fun xOf(us: Long) = headerW + us / 1e6f * vm.pxPerSec - scrollX
    fun timeOf(x: Float) = maxOf(0L, ((x - headerW + scrollX) / vm.pxPerSec * 1e6).roundToLong())
    fun rowY(i: Int) = rulerH + i * rowH - scrollY
    fun rowAt(y: Float) = floor((y - rulerH + scrollY) / rowH).toInt()
    fun clipRect(c: Clip, row: Int) =
        Rect(xOf(c.startUs), rowY(row) + 4f, xOf(c.startUs) + maxOf(3f, c.durationUs / 1e6f * vm.pxPerSec), rowY(row) + rowH - 4f)

    fun clampScroll() {
        val contentW = headerW + (vm.durationUs / 1e6f + 30f) * vm.pxPerSec
        scrollX = scrollX.coerceIn(0f, maxOf(0f, contentW - viewSize.width))
        val contentH = rulerH + (vm.layers.size + 1) * rowH
        scrollY = scrollY.coerceIn(0f, maxOf(0f, contentH - viewSize.height))
    }

    fun zoomAt(factor: Float, anchorX: Float) {
        val t = timeOf(anchorX)
        vm.pxPerSec = (vm.pxPerSec * factor).coerceIn(0.2f, 1500f)
        scrollX = headerW + t / 1e6f * vm.pxPerSec - anchorX
        clampScroll()
    }

    fun hitClip(p: Offset): Pair<Int, Clip>? {
        val r = rowAt(p.y)
        if (r !in vm.layers.indices) return null
        val c = vm.layers[r].clips.firstOrNull { clipRect(it, r).contains(p) } ?: return null
        return r to c
    }

    fun iconRects(row: Int): Pair<Rect, Rect> {
        val y = rowY(row) + rowH - with(density) { 36.dp.toPx() }
        val s = with(density) { 30.dp.toPx() }
        val x0 = with(density) { 4.dp.toPx() }
        return Rect(x0, y, x0 + s, y + s) to Rect(x0 + s + 4f, y, x0 + 2 * s + 4f, y + s)
    }

    fun snap(us: Long, excluding: Set<String>): Long? {
        val limit = (snapPx / vm.pxPerSec * 1e6).toLong()
        val cands = ArrayList<Long>().apply {
            add(0L); add(vm.playheadUs)
            vm.allClips.filter { it.id !in excluding }.forEach { add(it.startUs); add(it.endUs) }
        }
        return cands.filter { abs(it - us) < limit }.minByOrNull { abs(it - us) }
    }

    // Fit the whole edit on screen when asked.
    LaunchedEffect(vm.fitRequest, viewSize) {
        if (viewSize.width > 0 && vm.durationUs > 0 && vm.fitRequest > 0) {
            vm.pxPerSec = ((viewSize.width - headerW - 24f) / (vm.durationUs / 1e6f)).coerceIn(0.2f, 1500f)
            scrollX = 0f
        }
    }
    // Keep the playhead in view while playing.
    if (vm.isPlaying) {
        val px = xOf(vm.playheadUs)
        if (px > viewSize.width - 24 || px < headerW) SideEffect { scrollX += px - headerW - 40f; clampScroll() }
    }

    fun onTap(p: Offset) {
        if (p.y < rulerH) { vm.pause(); vm.seek(timeOf(maxOf(p.x, headerW))); return }
        val r = rowAt(p.y)
        if (p.x < headerW) {
            if (r !in vm.layers.indices) return
            val layer = vm.layers[r]
            val (eyeR, spkR) = iconRects(r)
            when {
                eyeR.contains(p) -> vm.toggleHidden(layer.id)
                spkR.contains(p) -> vm.toggleMute(layer.id)
                else -> { vm.selectedLayerId = layer.id; vm.selection = layer.clips.map { it.id }.toSet() }
            }
            return
        }
        val hit = hitClip(p)
        if (hit != null) {
            vm.selectedLayerId = vm.layers[hit.first].id
            vm.selection = setOf(hit.second.id)
            return
        }
        vm.selection = emptySet()
        vm.selectedLayerId = if (r in vm.layers.indices) vm.layers[r].id else null
        vm.pause()
        vm.seek(timeOf(p.x))
    }

    fun onLongPress(p: Offset) {
        val r = rowAt(p.y)
        menu = when {
            p.y < rulerH || r !in vm.layers.indices -> MenuTarget.General(p)
            p.x < headerW -> { vm.selectedLayerId = vm.layers[r].id; MenuTarget.LayerMenu(p, r) }
            else -> {
                val hit = hitClip(p)
                if (hit != null) {
                    if (hit.second.id !in vm.selection) vm.selection = setOf(hit.second.id)
                    vm.selectedLayerId = vm.layers[hit.first].id
                    MenuTarget.ClipMenu(p, hit.second)
                } else {
                    vm.selectedLayerId = vm.layers[r].id
                    val t = timeOf(p.x)
                    vm.gapAt(vm.layers[r].id, t)?.let { gapHighlight = Triple(r, it.first, it.second) }
                    MenuTarget.Empty(p, r, t)
                }
            }
        }
    }

    fun beginDrag(p: Offset): Drag {
        if (p.y < rulerH) { vm.pause(); return Drag.Scrub }
        if (p.x < headerW) return Drag.Pan
        val hit = hitClip(p) ?: return Drag.Pan
        val (row, c) = hit
        if (c.id !in vm.selection) return Drag.Pan
        val r = clipRect(c, row)
        val zone = minOf(handleW, r.width / 3)
        if (p.x - r.left <= zone) return Drag.Trim(c.id, true, vm.layers)
        if (r.right - p.x <= zone) return Drag.Trim(c.id, false, vm.layers)
        val items = vm.layers.flatMapIndexed { i, l -> l.clips.filter { it.id in vm.selection }.map { it to i } }
        moveDtUs = 0; moveDRow = 0
        return Drag.Move(c.id, p, items)
    }

    fun onDrag(d: Drag, p: Offset, delta: Offset) {
        when (d) {
            Drag.Pan -> { scrollX -= delta.x; scrollY -= delta.y; clampScroll() }
            Drag.Scrub -> vm.seek(timeOf(maxOf(p.x, headerW)))
            is Drag.Trim -> {
                var t = vm.snapToFrame(timeOf(p.x))
                val s = snap(t, setOf(d.id))
                snapUs = s
                if (s != null) t = s
                vm.trimLive(d.id, d.left, t)
            }
            is Drag.Move -> {
                // Scroll when the finger nears an edge.
                if (p.x > viewSize.width - 40) { scrollX += 12f; clampScroll() }
                if (p.x < headerW + 30) { scrollX -= 12f; clampScroll() }
                val dx = p.x - d.start.x
                val dy = p.y - d.start.y
                val minStart = d.items.minOf { it.first.startUs }
                var dt = maxOf((dx / vm.pxPerSec * 1e6).toLong(), -minStart)
                val a = d.items.first { it.first.id == d.anchor }.first
                val excl = d.items.map { it.first.id }.toSet()
                val s1 = snap(a.startUs + dt, excl)
                val s2 = snap(a.endUs + dt, excl)
                snapUs = null
                when {
                    s1 != null -> { dt = s1 - a.startUs; snapUs = s1 }
                    s2 != null -> { dt = s2 - a.endUs; snapUs = s2 }
                    else -> dt = vm.snapToFrame(a.startUs + dt) - a.startUs
                }
                moveDtUs = maxOf(dt, -minStart)
                val minRow = d.items.minOf { it.second }
                val maxRow = d.items.maxOf { it.second }
                moveDRow = (dy / rowH).roundToInt().coerceIn(-minRow, vm.layers.size - maxRow)
            }
            Drag.None -> {}
        }
    }

    fun endDrag(d: Drag, velocity: Offset) {
        when (d) {
            is Drag.Move -> if (moveDtUs != 0L || moveDRow != 0) {
                vm.moveClips(d.items.map { (c, row) -> Triple(c.id, row + moveDRow, c.startUs + moveDtUs) })
            }
            is Drag.Trim -> if (d.snapshot != vm.layers) vm.pushUndo(d.snapshot)
            Drag.Pan -> scope.launch {
                var last = 0f
                AnimationState(0f, -velocity.x).animateDecay(exponentialDecay()) {
                    scrollX += value - last; last = value; clampScroll()
                }
            }
            else -> {}
        }
        snapUs = null
        drag = Drag.None
    }

    Box(modifier.onSizeChanged { viewSize = it }) {
        Canvas(
            Modifier
                .matchParentSize()
                .pointerInput(Unit) {
                    val slop = viewConfiguration.touchSlop
                    val longPress = viewConfiguration.longPressTimeoutMillis
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        val p0 = down.position
                        val outcome = withTimeoutOrNull(longPress) {
                            while (true) {
                                val ev = awaitPointerEvent()
                                if (ev.changes.count { it.pressed } > 1) return@withTimeoutOrNull 2
                                val ch = ev.changes.firstOrNull { it.id == down.id } ?: return@withTimeoutOrNull 0
                                if (!ch.pressed) return@withTimeoutOrNull 0
                                if ((ch.position - p0).getDistance() > slop) return@withTimeoutOrNull 1
                            }
                            @Suppress("UNREACHABLE_CODE") 0
                        }
                        when (outcome) {
                            null -> {
                                onLongPress(p0)
                                do {
                                    val ev = awaitPointerEvent()
                                    ev.changes.forEach { it.consume() }
                                } while (ev.changes.any { it.pressed })
                            }
                            0 -> onTap(p0)
                            1 -> {
                                val d = beginDrag(p0)
                                drag = d
                                val tracker = VelocityTracker()
                                var prev = p0
                                while (true) {
                                    val ev = awaitPointerEvent()
                                    if (ev.changes.count { it.pressed } > 1) break
                                    val ch = ev.changes.firstOrNull { it.id == down.id } ?: break
                                    if (!ch.pressed) break
                                    tracker.addPosition(ch.uptimeMillis, ch.position)
                                    onDrag(d, ch.position, ch.position - prev)
                                    prev = ch.position
                                    ch.consume()
                                }
                                val v = tracker.calculateVelocity()
                                endDrag(d, if (d == Drag.Pan) Offset(v.x, v.y) else Offset.Zero)
                            }
                            else -> {
                                // Pinch: zoom around the fingers, two-finger pan scrolls.
                                while (true) {
                                    val ev = awaitPointerEvent()
                                    val pressed = ev.changes.count { it.pressed }
                                    if (pressed == 0) break
                                    if (pressed >= 2) {
                                        val z = ev.calculateZoom()
                                        val c = ev.calculateCentroid()
                                        val pan = ev.calculatePan()
                                        if (z != 1f) zoomAt(z, c.x)
                                        scrollX -= pan.x; scrollY -= pan.y; clampScroll()
                                    }
                                    ev.changes.forEach { it.consume() }
                                }
                            }
                        }
                    }
                }
        ) {
            drawRect(Bg)
            val layers = vm.layers
            val settings = vm.settings
            val sel = vm.selection
            val activeId = vm.activeLayer?.id
            val moving = (drag as? Drag.Move)?.items?.map { it.first.id }?.toSet()
                ?.takeIf { moveDtUs != 0L || moveDRow != 0 } ?: emptySet()

            layers.forEachIndexed { i, layer ->
                val top = rowY(i)
                if (top > size.height || top + rowH < 0) return@forEachIndexed
                drawRect(if (i % 2 == 0) RowA else RowB, Offset(0f, top), Size(size.width, rowH))
                drawRect(Color(0xFF333336), Offset(0f, top + rowH - 1), Size(size.width, 1f))
                for (c in layer.clips) {
                    val r = clipRect(c, i)
                    if (r.right < headerW || r.left > size.width) continue
                    drawClip(vm, c, r, layer, c.id in sel, if (c.id in moving) 0.3f else 1f, audioH, headerW, handleW, settings.thresholdDb, measurer)
                }
            }

            gapHighlight?.let { (row, a, b) ->
                val r = Rect(xOf(a), rowY(row) + 4, xOf(b), rowY(row) + rowH - 4)
                drawRoundRect(Accent.copy(alpha = 0.25f), r.topLeft, r.size, CornerRadius(10f))
                drawRoundRect(Accent, r.topLeft, r.size, CornerRadius(10f), style = Stroke(3f))
            }

            (drag as? Drag.Move)?.let { d ->
                if (moving.isEmpty()) return@let
                if (d.items.any { it.second + moveDRow >= layers.size }) {
                    drawRect(Accent.copy(alpha = 0.12f), Offset(headerW, rowY(layers.size)), Size(size.width, rowH))
                    text(measurer, "New layer", Offset(headerW + 16, rowY(layers.size) + 10), 12f, Color.LightGray)
                }
                for ((c, row) in d.items) {
                    val target = (row + moveDRow).coerceIn(0, layers.size)
                    val ghost = c.copy(startUs = c.startUs + moveDtUs)
                    drawClip(vm, ghost, clipRect(ghost, target), layers[row.coerceIn(0, layers.size - 1)], true, 0.85f,
                        audioH, headerW, handleW, settings.thresholdDb, measurer)
                }
            }

            snapUs?.let { drawRect(Yellow, Offset(xOf(it) - 1, rulerH), Size(2f, size.height)) }

            if (vm.allClips.isEmpty()) {
                text(measurer, "Tap Import, or long-press here", Offset(headerW + 20, rulerH + 40), 15f, Color.Gray)
            }

            // Playhead
            val px = xOf(vm.playheadUs)
            if (px >= headerW) drawRect(Red, Offset(px - 1.5f, 0f), Size(3f, size.height))

            // Layer headers
            drawRect(HeaderBg, Offset.Zero, Size(headerW, size.height))
            layers.forEachIndexed { i, layer ->
                val top = rowY(i)
                if (top > size.height || top + rowH < 0) return@forEachIndexed
                if (layer.id == activeId) {
                    drawRect(Accent.copy(alpha = 0.25f), Offset(0f, top), Size(headerW, rowH))
                    drawRect(Accent, Offset(0f, top), Size(6f, rowH))
                }
                drawRect(Color(0xFF3A3A3D), Offset(0f, top + rowH - 1), Size(headerW, 1f))
                text(measurer, layer.name, Offset(14f, top + 12f), 12f, Color.White, bold = true)
                text(measurer, "${layer.clips.size} clip${if (layer.clips.size == 1) "" else "s"}", Offset(14f, top + 50f), 10f, Color.Gray)
                val (eyeR, spkR) = iconRects(i)
                drawIcon(if (layer.hidden) eyeOff else eye, eyeR, if (layer.hidden) Orange else Color.White)
                drawIcon(if (layer.muted) speakerOff else speaker, spkR, if (layer.muted) Orange else Color.White)
            }
            drawRect(Color(0xFF48484A), Offset(headerW - 1, 0f), Size(1f, size.height))

            // Ruler
            drawRect(Color(0xFF303033), Offset(headerW, 0f), Size(size.width - headerW, rulerH))
            val steps = doubleArrayOf(0.04, 0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 300.0, 600.0, 1800.0, 3600.0)
            val major = steps.firstOrNull { it * vm.pxPerSec >= 140 } ?: 7200.0
            val minor = major / 5
            val t0 = timeOf(headerW) / 1e6
            val t1 = timeOf(size.width) / 1e6
            var k = floor(t0 / minor).toLong()
            while (k * minor <= t1 + minor) {
                val t = k * minor
                val x = xOf((t * 1e6).toLong())
                if (x >= headerW) {
                    val isMajor = k % 5 == 0L
                    val h = if (isMajor) 14f else 6f
                    drawRect(Color.Gray, Offset(x, rulerH - h), Size(2f, h))
                    if (isMajor) text(measurer, rulerLabel(t, major), Offset(x + 6, 6f), 10f, Color.LightGray, mono = true)
                }
                k++
            }
            if (px >= headerW) {
                val path = Path().apply {
                    moveTo(px - 14, 0f); lineTo(px + 14, 0f); lineTo(px + 14, rulerH - 16); lineTo(px, rulerH); lineTo(px - 14, rulerH - 16); close()
                }
                drawPath(path, Red)
            }
            drawRect(Color(0xFF303033), Offset.Zero, Size(headerW, rulerH))
            text(measurer, vm.timecode(vm.playheadUs), Offset(8f, 8f), 9f, Color.White, mono = true)
        }

        // Long-press menu, anchored at the finger.
        menu?.let { m ->
            val (xDp, yDp) = with(density) { m.at.x.toDp() to m.at.y.toDp() }
            Box(Modifier.offset(xDp, yDp).size(1.dp)) {
                DropdownMenu(expanded = true, onDismissRequest = { menu = null; gapHighlight = null }) {
                    val close = { menu = null; gapHighlight = null }
                    @Composable
                    fun item(label: String, enabled: Boolean = true, action: () -> Unit) =
                        DropdownMenuItem(text = { Text(label) }, enabled = enabled, onClick = { close(); action() })
                    when (m) {
                        is MenuTarget.ClipMenu -> {
                            val n = vm.selection.size
                            val suffix = if (n > 1) " ($n clips)" else ""
                            val canSplit = vm.allClips.any { it.id in vm.selection && vm.playheadUs > it.startUs && vm.playheadUs < it.endUs }
                            item("Remove Silent Parts$suffix") { vm.removeSilence(vm.selection) }
                            HorizontalDivider()
                            item("Split at Playhead", canSplit) { vm.splitAtPlayhead() }
                            item("Delete$suffix") { vm.deleteSelected(false) }
                            item("Ripple Delete$suffix (close gap)") { vm.deleteSelected(true) }
                        }
                        is MenuTarget.LayerMenu -> {
                            val layer = vm.layers.getOrNull(m.row)
                            if (layer != null) {
                                item("Remove Silent Parts in “${layer.name}”", layer.clips.isNotEmpty()) { vm.removeSilence(layer.id) }
                                item("Close All Gaps in “${layer.name}”", vm.hasGaps(layer.id)) { vm.closeAllGaps(layer.id) }
                                HorizontalDivider()
                                item(if (layer.muted) "Unmute Audio" else "Mute Audio") { vm.toggleMute(layer.id) }
                                item(if (layer.hidden) "Show Video" else "Hide Video") { vm.toggleHidden(layer.id) }
                                HorizontalDivider()
                                item("Add Layer Above") { vm.addLayer(m.row) }
                                item("Add Layer Below") { vm.addLayer(m.row + 1) }
                                item("Delete Layer") { vm.deleteLayer(layer.id) }
                            }
                        }
                        is MenuTarget.Empty -> {
                            val layer = vm.layers.getOrNull(m.row)
                            if (layer != null) {
                                vm.gapAt(layer.id, m.timeUs)?.let { g ->
                                    item(String.format("Close Gap (move the rest left %.2f s)", (g.second - g.first) / 1e6)) {
                                        vm.closeGap(layer.id, m.timeUs)
                                    }
                                }
                                item("Close All Gaps in “${layer.name}”", vm.hasGaps(layer.id)) { vm.closeAllGaps(layer.id) }
                                HorizontalDivider()
                                item("Remove Silent Parts in “${layer.name}”", layer.clips.isNotEmpty()) { vm.removeSilence(layer.id) }
                                HorizontalDivider()
                            }
                            item("Import Video…") { onImport() }
                            item("Add Layer") { vm.addLayer(0) }
                        }
                        is MenuTarget.General -> {
                            item("Import Video…") { onImport() }
                            item("Add Layer") { vm.addLayer(0) }
                        }
                    }
                }
            }
        }
    }
}

private fun rulerLabel(t: Double, step: Double): String {
    val total = t.toLong()
    val h = total / 3600
    val m = (total / 60) % 60
    val s = total % 60
    var base = if (h > 0) String.format("%d:%02d:%02d", h, m, s) else String.format("%d:%02d", m, s)
    if (step < 1) base += String.format(".%02d", ((t - total) * 100).roundToInt())
    return base
}

private fun DrawScope.text(
    measurer: androidx.compose.ui.text.TextMeasurer, s: String, at: Offset, sizeSp: Float, color: Color,
    bold: Boolean = false, mono: Boolean = false,
) {
    val layout = measurer.measure(
        s,
        TextStyle(
            color = color, fontSize = sizeSp.sp,
            fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal,
            fontFamily = if (mono) FontFamily.Monospace else FontFamily.Default,
        ),
        maxLines = 1,
    )
    drawText(layout, topLeft = at)
}

private fun DrawScope.drawIcon(painter: androidx.compose.ui.graphics.vector.VectorPainter, r: Rect, tint: Color) {
    val s = r.width * 0.7f
    translate(r.center.x - s / 2, r.center.y - s / 2) {
        with(painter) { draw(Size(s, s), colorFilter = ColorFilter.tint(tint)) }
    }
}

private fun DrawScope.drawClip(
    vm: EditorViewModel, c: Clip, r: Rect, layer: Layer, selected: Boolean, alpha: Float,
    audioH: Float, headerW: Float, handleW: Float, thresholdDb: Float,
    measurer: androidx.compose.ui.text.TextMeasurer,
) {
    val m = vm.media[c.mediaId] ?: return
    val pps = vm.pxPerSec
    val round = RoundRect(r, CornerRadius(12f))
    val clipShape = Path().apply { addRoundRect(round) }
    val visL = maxOf(r.left, headerW)
    val visR = minOf(r.right, size.width)

    clipPath(clipShape) {
        clipRect(left = headerW, top = 0f, right = size.width, bottom = size.height) {
            val vRect = Rect(r.left, r.top, r.right, r.bottom - audioH)
            val aRect = Rect(r.left, vRect.bottom, r.right, r.bottom)
            drawRect(VideoBg, vRect.topLeft, vRect.size, alpha = alpha)

            // Picture strip
            val v = m.video
            if (v != null && m.thumbnails.isNotEmpty()) {
                val tw = maxOf(24f, vRect.height * v.displayWidth / v.displayHeight)
                var x = r.left + floor((visL - r.left) / tw) * tw
                while (x < visR) {
                    val srcUs = c.sourceStartUs + ((x - r.left + tw / 2) / pps * 1e6).toLong()
                    m.thumbnailAt(minOf(srcUs, c.sourceEndUs))?.let { img ->
                        drawImage(
                            img, IntOffset.Zero, IntSize(img.width, img.height),
                            IntOffset(x.roundToInt(), vRect.top.roundToInt()),
                            IntSize(tw.roundToInt() + 1, vRect.height.roundToInt()),
                            alpha = alpha * if (layer.hidden) 0.3f else 1f,
                        )
                    }
                    x += tw
                }
            } else if (v == null) {
                text(measurer, "♪ audio", Offset(visL + 10, vRect.center.y - 10), 11f, Color.White)
            }

            // Audio bar
            drawRect(AudioBg, aRect.topLeft, aRect.size, alpha = alpha)
            val env = m.envelope
            if (env != null && env.isNotEmpty()) {
                val step = 3f
                val maxH = aRect.height - 8
                val loud = Path()
                val quiet = Path()
                var x = aRect.left + floor((visL - aRect.left) / step) * step
                while (x < visR) {
                    val t0 = c.sourceStartUs + ((x - aRect.left) / pps * 1e6).toLong()
                    val t1 = t0 + (step / pps * 1e6).toLong()
                    val pk = m.peak(env, t0, t1)
                    val db = 20 * log10(maxOf(pk, 1e-6f))
                    val norm = ((db + 60) / 60).coerceIn(0f, 1f)
                    val h = maxOf(1.5f, norm * maxH)
                    (if (db >= thresholdDb) loud else quiet).addRect(Rect(x, aRect.center.y - h / 2, x + step - 1, aRect.center.y + h / 2))
                    x += step
                }
                drawPath(loud, Loud, alpha = alpha * if (layer.muted) 0.3f else 1f)
                drawPath(quiet, Quiet, alpha = alpha * if (layer.muted) 0.3f else 0.85f)
                val th = ((thresholdDb + 60) / 60).coerceIn(0f, 1f) * maxH / 2
                drawRect(Orange.copy(alpha = 0.4f), Offset(aRect.left, aRect.center.y - th), Size(aRect.width, 1f))
                drawRect(Orange.copy(alpha = 0.4f), Offset(aRect.left, aRect.center.y + th), Size(aRect.width, 1f))
            } else {
                val label = when {
                    m.audio == null -> "No audio"
                    m.audioAnalyzed -> "Silent"
                    else -> "Analysing audio… ${(m.analysisProgress * 100).toInt()}%"
                }
                text(measurer, label, Offset(visL + 10, aRect.top + 8), 10f, Color.Gray)
            }
            if (layer.muted) text(measurer, "Muted", Offset(visL + 10, aRect.top + 2), 9f, Orange)

            // Name tag
            if (r.width > 60) {
                val layout = measurer.measure(m.name, TextStyle(color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold), maxLines = 1)
                val tagX = visL + 6
                val w = minOf(layout.size.width + 12f, visR - tagX - 6)
                if (w > 20) {
                    drawRoundRect(Color.Black.copy(alpha = 0.55f), Offset(tagX, r.top + 6), Size(w, layout.size.height + 4f), CornerRadius(6f))
                    clipRect(tagX, r.top, tagX + w - 4, r.bottom) { drawText(layout, topLeft = Offset(tagX + 6, r.top + 8)) }
                }
            }
        }
    }

    clipRect(left = headerW, top = 0f, right = size.width, bottom = size.height) {
        drawRoundRect(
            if (selected) Yellow.copy(alpha = alpha) else Color(0xFF737373).copy(alpha = alpha),
            r.topLeft, r.size, CornerRadius(12f), style = Stroke(if (selected) 5f else 2f),
        )
        if (selected && r.width > handleW * 3) {
            // Trim handles
            drawRoundRect(Yellow, Offset(r.left, r.top), Size(handleW * 0.45f, r.height), CornerRadius(8f))
            drawRoundRect(Yellow, Offset(r.right - handleW * 0.45f, r.top), Size(handleW * 0.45f, r.height), CornerRadius(8f))
        }
    }
}
