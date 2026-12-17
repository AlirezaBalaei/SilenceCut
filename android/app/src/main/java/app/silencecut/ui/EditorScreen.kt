package app.silencecut.ui

import android.app.Activity
import android.content.Intent
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.AddToPhotos
import androidx.compose.material.icons.filled.ContentCut
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.FitScreen
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.Upload
import androidx.compose.material.icons.filled.VerticalAlignCenter
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.silencecut.EditorViewModel
import app.silencecut.SilenceSettings

@Composable
fun EditorScreen(vm: EditorViewModel) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        vm.importUris(uris)
    }
    val import = { picker.launch(arrayOf("video/*", "audio/*")) }
    var showSettings by remember { mutableStateOf(false) }

    // Keep the screen on while exporting.
    val activity = LocalContext.current as? Activity
    val exporting = vm.export != null
    DisposableEffect(exporting) {
        if (exporting) activity?.window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        onDispose { activity?.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
    }

    BoxWithConstraints(
        Modifier
            .fillMaxSize()
            .background(Color(0xFF141416))
            .safeDrawingPadding()
    ) {
        val landscape = maxWidth > maxHeight
        if (landscape) {
            Row(Modifier.fillMaxSize()) {
                Column(Modifier.weight(0.42f).fillMaxHeight()) {
                    TopBar(vm, onSettings = { showSettings = true })
                    Preview(vm, import, Modifier.weight(1f))
                    Transport(vm)
                }
                Column(Modifier.weight(0.58f).fillMaxHeight()) {
                    Toolbar(vm, import)
                    StatusLine(vm)
                    Timeline(vm, import, Modifier.weight(1f).fillMaxWidth())
                }
            }
        } else {
            Column(Modifier.fillMaxSize()) {
                TopBar(vm, onSettings = { showSettings = true })
                Preview(vm, import, Modifier.weight(0.38f))
                Transport(vm)
                Toolbar(vm, import)
                StatusLine(vm)
                Timeline(vm, import, Modifier.weight(0.62f).fillMaxWidth())
            }
        }
    }

    if (showSettings) SettingsDialog(vm) { showSettings = false }
    vm.export?.let { ExportDialog(vm) }
}

@Composable
private fun TopBar(vm: EditorViewModel, onSettings: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            vm.projectInfo?.name ?: "SilenceCut", color = Color.White, fontSize = 16.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
        )
        IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, "Settings", tint = Color.White) }
        Button(onClick = { vm.startExport() }, enabled = vm.allClips.isNotEmpty()) {
            Icon(Icons.Filled.Upload, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text("Export")
        }
    }
}

@Composable
private fun Preview(vm: EditorViewModel, onImport: () -> Unit, modifier: Modifier) {
    val v = vm.projectInfo?.video
    val aspect = if (v != null) v.displayWidth.toFloat() / v.displayHeight else 16f / 9f
    Box(modifier.fillMaxWidth().background(Color.Black), contentAlignment = Alignment.Center) {
        AndroidView(
            factory = { ctx -> SurfaceView(ctx).also { vm.attachSurface(it) } },
            modifier = Modifier.aspectRatio(aspect, matchHeightConstraintsFirst = aspect < 1f),
        )
        if (vm.allClips.isEmpty()) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(Icons.Filled.Movie, null, tint = Color.Gray, modifier = Modifier.size(44.dp))
                Spacer(Modifier.height(10.dp))
                Button(onClick = onImport) { Text("Import Video") }
            }
        }
    }
}

@Composable
private fun Transport(vm: EditorViewModel) {
    Row(
        Modifier.fillMaxWidth().background(Color(0xFF1F1F22)).padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(onClick = { vm.step(-1) }) { Icon(Icons.Filled.SkipPrevious, "Previous frame", tint = Color.White) }
        IconButton(onClick = { vm.togglePlay() }) {
            Icon(if (vm.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow, "Play", tint = Color.White, modifier = Modifier.size(30.dp))
        }
        IconButton(onClick = { vm.step(1) }) { Icon(Icons.Filled.SkipNext, "Next frame", tint = Color.White) }
        Text(
            "${vm.timecode(vm.playheadUs)} / ${vm.timecode(vm.durationUs)}",
            color = Color.White, fontFamily = FontFamily.Monospace, fontSize = 12.sp,
        )
    }
}

@Composable
private fun StatusLine(vm: EditorViewModel) {
    if (vm.status.isNotEmpty()) {
        Text(
            vm.status, color = Color(0xFFBBBBBB), fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().background(Color(0xFF1A1A1C)).padding(horizontal = 12.dp, vertical = 4.dp),
        )
    }
}

@Composable
private fun Toolbar(vm: EditorViewModel, onImport: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().background(Color(0xFF1A1A1C)).horizontalScroll(rememberScrollState()).padding(horizontal = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Tool(Icons.Filled.AddToPhotos, "Import", onClick = onImport)
        Tool(Icons.Filled.ContentCut, "Split", enabled = vm.allClips.isNotEmpty()) { vm.splitAtPlayhead() }
        Tool(Icons.Filled.GraphicEq, "Silence", enabled = vm.allClips.isNotEmpty()) { vm.removeSilenceFromSelectionOrAll() }
        Tool(Icons.Filled.VerticalAlignCenter, "Close gaps", enabled = vm.activeLayer != null) { vm.closeGapsInSelectedLayer() }
        Tool(Icons.Filled.Delete, "Delete", enabled = vm.selection.isNotEmpty()) { vm.deleteSelected(false) }
        Tool(Icons.AutoMirrored.Filled.Undo, "Undo", enabled = vm.canUndo) { vm.undo() }
        Tool(Icons.AutoMirrored.Filled.Redo, "Redo", enabled = vm.canRedo) { vm.redo() }
        Tool(Icons.Filled.Layers, "Layer") { vm.addLayer(0) }
        Tool(Icons.Filled.FitScreen, "Fit", enabled = vm.allClips.isNotEmpty()) { vm.requestFit() }
    }
}

@Composable
private fun Tool(icon: ImageVector, label: String, enabled: Boolean = true, onClick: () -> Unit) {
    TextButton(onClick = onClick, enabled = enabled, modifier = Modifier.widthIn(min = 56.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(icon, label, tint = if (enabled) Color.White else Color.DarkGray)
            Text(label, fontSize = 10.sp, color = if (enabled) Color.LightGray else Color.DarkGray, maxLines = 1)
        }
    }
}

@Composable
private fun SettingsDialog(vm: EditorViewModel, onClose: () -> Unit) {
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
      androidx.compose.runtime.CompositionLocalProvider(
          androidx.compose.material3.LocalContentColor provides MaterialTheme.colorScheme.onSurface
      ) {
        Column(
            Modifier
                .fillMaxWidth(0.94f)
                .background(MaterialTheme.colorScheme.surface, MaterialTheme.shapes.large)
                .verticalScroll(rememberScrollState())
                .padding(20.dp)
        ) {
            val s = vm.settings
            Text("Settings", style = MaterialTheme.typography.titleLarge)
            Spacer(Modifier.height(12.dp))
            Section("Silence detection")
            SliderRow("Silence threshold", "%.0f dB".format(s.thresholdDb), s.thresholdDb, -70f..-10f, 59) {
                vm.updateSettings(s.copy(thresholdDb = it))
            }
            Hint("Audio quieter than this counts as silence. The waveform turns grey below it. Raise it (e.g. −30 dB) for noisy recordings.")
            SliderRow("Minimum silence length", "%.2f s".format(s.minSilenceSec), s.minSilenceSec, 0.1f..3f, 57) {
                vm.updateSettings(s.copy(minSilenceSec = it))
            }
            Hint("Pauses shorter than this are kept.")
            Section("Margins")
            SliderRow("Margin before speech", "%.2f s".format(s.marginBeforeSec), s.marginBeforeSec, 0f..1f, 99) {
                vm.updateSettings(s.copy(marginBeforeSec = it))
            }
            SliderRow("Margin after speech", "%.2f s".format(s.marginAfterSec), s.marginAfterSec, 0f..1f, 99) {
                vm.updateSettings(s.copy(marginAfterSec = it))
            }
            Hint("How much of the silence is kept next to every non-silent part, so cuts don't clip words.")
            Spacer(Modifier.height(8.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Close the gaps after removing silence", Modifier.weight(1f))
                Switch(checked = s.closeGaps, onCheckedChange = { vm.updateSettings(s.copy(closeGaps = it)) })
            }
            Hint("When on, the remaining parts are pushed together and later clips on the same layer move left.")
            vm.projectInfo?.let {
                Section("Export format")
                Hint("Exports match ${it.name}: ${it.formatSummary}. Saved to Movies/SilenceCut.")
            }
            Spacer(Modifier.height(12.dp))
            Row {
                TextButton(onClick = { vm.updateSettings(SilenceSettings()) }) { Text("Restore Defaults") }
                Spacer(Modifier.weight(1f))
                Button(onClick = onClose) { Text("Done") }
            }
        }
      }
    }
}

@Composable
private fun ColumnScope.Section(title: String) {
    Spacer(Modifier.height(10.dp))
    Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
    HorizontalDivider(Modifier.padding(vertical = 4.dp))
}

@Composable
private fun Hint(s: String) = Text(s, fontSize = 12.sp, color = Color.Gray, modifier = Modifier.padding(bottom = 6.dp))

@Composable
private fun SliderRow(title: String, value: String, v: Float, range: ClosedFloatingPointRange<Float>, steps: Int, onChange: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        Text(value, fontFamily = FontFamily.Monospace)
    }
    Slider(value = v, onValueChange = onChange, valueRange = range, steps = steps)
}

@Composable
private fun ExportDialog(vm: EditorViewModel) {
    val e = vm.export ?: return
    val ctx = LocalContext.current
    when {
        e.error != null -> AlertDialog(
            onDismissRequest = { vm.dismissExport() },
            title = { Text("Export failed") },
            text = { Text(e.error) },
            confirmButton = { TextButton(onClick = { vm.dismissExport() }) { Text("Close") } },
        )
        e.doneUri != null -> AlertDialog(
            onDismissRequest = { vm.dismissExport() },
            title = { Text("Export finished") },
            text = { Text("Saved to Movies/SilenceCut as “${e.doneName}”.") },
            confirmButton = { TextButton(onClick = { vm.dismissExport() }) { Text("Done") } },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        ctx.startActivity(Intent.createChooser(
                            Intent(Intent.ACTION_SEND).setType("video/*").putExtra(Intent.EXTRA_STREAM, e.doneUri)
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "Share video"))
                    }) { Text("Share") }
                    TextButton(onClick = {
                        ctx.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(e.doneUri, "video/*")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                    }) { Text("Play") }
                }
            },
        )
        else -> AlertDialog(
            onDismissRequest = {},
            title = { Text("Exporting…") },
            text = {
                Column {
                    vm.projectInfo?.let { Text(it.formatSummary, fontSize = 12.sp, color = Color.Gray) }
                    Spacer(Modifier.height(12.dp))
                    LinearProgressIndicator(progress = { e.progress }, modifier = Modifier.fillMaxWidth())
                    Spacer(Modifier.height(6.dp))
                    Text("${(e.progress * 100).toInt()}%  ·  keep the app open")
                }
            },
            confirmButton = { TextButton(onClick = { vm.cancelExport() }) { Text("Cancel") } },
        )
    }
}
