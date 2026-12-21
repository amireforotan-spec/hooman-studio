package io.github.foadsf.parallax.preview

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import io.github.foadsf.parallax.Glyph
import io.github.foadsf.parallax.GlyphIcon
import io.github.foadsf.parallax.Scan
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

private val TvCharcoal = Color(0xFF0B0D10)
private val TvCard = Color(0xFF15181D)
private val TvGold = Color(0xFFE6B85C)
private val TvGoldDim = Color(0xFF9E7F28)
private val TvText = Color(0xFFE8EAED)
private val TvWarn = Color(0xFFFFC857)

private sealed interface LoadState {
    data object Loading : LoadState
    data class Ready(val mesh: MeshData) : LoadState
    data class Error(val message: String) : LoadState
}

@Composable
fun TattooPreviewScreen(scan: Scan, onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val state = remember { MeshSceneState() }

    var loadState by remember { mutableStateOf<LoadState>(LoadState.Loading) }
    var surfaceView by remember { mutableStateOf<MeshSurfaceView?>(null) }
    var renderer by remember { mutableStateOf<MeshRenderer?>(null) }
    var selectedDecalId by remember { mutableStateOf<Int?>(null) }
    var nextId by remember { mutableStateOf(1) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    val denseKey = if (scan.dense.exists()) {
        "${scan.dense.lastModified()}_${scan.dense.length()}"
    } else "missing"

    LaunchedEffect(scan.dir, denseKey) {
        loadState = LoadState.Loading
        val result = withContext(Dispatchers.IO) {
            try {
                val report = scan.reportJson()
                    ?: return@withContext LoadState.Error(
                        "No reconstruction report for this scan. Run reconstruction first."
                    )
                if (!report.optBoolean("ok")) {
                    return@withContext LoadState.Error(
                        "Scan has not been reconstructed yet. Open it from Scans and run reconstruction first."
                    )
                }
                val densePoints = report.optInt("densePoints", 0)
                if (densePoints < 500) {
                    return@withContext LoadState.Error(
                        "Not enough dense points ($densePoints) to build a mesh. " +
                            "Rescan with more views and even lighting."
                    )
                }
                val denseFile = scan.dense
                if (!denseFile.exists()) {
                    return@withContext LoadState.Error(
                        "Dense point cloud file is missing. Reconstruction may have been cancelled."
                    )
                }

                val cache = File(scan.dir, "mesh.bin")
                if (cache.exists() && cache.length() > 40 &&
                    cache.lastModified() >= denseFile.lastModified()) {
                    val cached = MeshData.load(cache)
                    if (cached != null) return@withContext LoadState.Ready(cached)
                }

                val mesh = MeshBuilder.build(denseFile)
                    ?: return@withContext LoadState.Error(
                        "Mesh build failed: the point cloud is too sparse or too noisy for reliable triangulation. " +
                            "Try a slower scan with better lighting."
                    )
                runCatching { mesh.save(cache) }
                LoadState.Ready(mesh)
            } catch (e: Exception) {
                LoadState.Error("Mesh build failed: ${e.message ?: "unknown"}")
            }
        }
        loadState = result
        if (result is LoadState.Ready) {
            state.mesh = result.mesh
            state.camera.target = result.mesh.center.copyOf()
            state.camera.distance = result.mesh.radius * 3.2f
            state.camera.elevation = 10f
            if (!result.mesh.quality.isSufficient) {
                statusMessage = "Low mesh quality (coverage ${(result.mesh.quality.vertexCoverage * 100).toInt()}%). " +
                    "The model has gaps; tattoo placement will still work."
            } else {
                statusMessage = null
            }
        }
    }

    BackHandler { onBack() }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val bmp = withContext(Dispatchers.IO) { decodeBitmap(context, uri, 1024) }
            if (bmp == null) {
                Toast.makeText(context, "Cannot decode image", Toast.LENGTH_LONG).show()
                return@launch
            }
            val mesh = state.mesh ?: return@launch
            val anchor = findFrontFacingVertex(mesh, state.camera)
            val decal = TattooDecal(nextId++, uri)
            decal.bitmap = bmp
            decal.position = mesh.vertexPosition(anchor)
            decal.normal = mesh.vertexNormal(anchor)
            decal.size = mesh.radius * 0.4f
            decal.rebuildFrame(state.camera.upVector())
            state.decals.add(decal)
            selectedDecalId = decal.id
        }
    }

    Box(Modifier.fillMaxSize().background(TvCharcoal)) {
        when (val ls = loadState) {
            is LoadState.Ready -> {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx ->
                        val r = MeshRenderer(state)
                        val sv = MeshSurfaceView(ctx, state)
                        sv.attachRenderer(r)
                        sv.onTap = tap@ { ndcX, ndcY ->
                            val mesh = state.mesh ?: return@tap
                            val aspect = state.viewportWidth.toFloat() /
                                state.viewportHeight.toFloat().coerceAtLeast(1)
                            val vi = state.findNearestVertexToScreenTap(ndcX, ndcY, aspect)
                            if (vi < 0) {
                                Toast.makeText(context, "Tap on the model", Toast.LENGTH_SHORT).show()
                            } else {
                                val existing = state.decals.firstOrNull { it.id == selectedDecalId }
                                if (existing != null) {
                                    existing.position = mesh.vertexPosition(vi)
                                    existing.normal = mesh.vertexNormal(vi)
                                    existing.rebuildFrame(state.camera.upVector())
                                } else {
                                    Toast.makeText(context,
                                        "Add a tattoo first, then tap to place it",
                                        Toast.LENGTH_SHORT).show()
                                }
                            }
                        }
                        surfaceView = sv
                        renderer = r
                        sv
                    }
                )
            }
            is LoadState.Loading -> {
                Column(
                    Modifier.fillMaxSize().padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    CircularProgressIndicator(color = TvGold)
                    Spacer(Modifier.height(16.dp))
                    Text("Building 3-D mesh…", color = TvText, fontSize = 15.sp)
                    Text("This takes 10–30 seconds", color = TvText.copy(alpha = 0.6f), fontSize = 12.sp)
                }
            }
            is LoadState.Error -> {
                Column(
                    Modifier.fillMaxSize().padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Text("Cannot open preview", color = TvWarn, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    Text(ls.message, color = TvText, fontSize = 14.sp)
                    Spacer(Modifier.height(24.dp))
                    OutlinedButton(
                        onClick = onBack,
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)
                    ) { Text("Back") }
                }
            }
        }

        Row(
            Modifier.align(Alignment.TopStart).fillMaxWidth().padding(16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                Modifier.size(48.dp).background(TvCard, RoundedCornerShape(50))
                    .clickable { onBack() },
                contentAlignment = Alignment.Center
            ) { GlyphIcon(Glyph.Back, TvText) }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text("TATTOO STUDIO", color = TvGold, fontSize = 15.sp,
                    fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                val tris = (loadState as? LoadState.Ready)?.mesh?.quality?.triangleCount ?: 0
                Text("${scan.title} · $tris triangles",
                    color = TvText.copy(alpha = 0.55f), fontSize = 11.sp)
            }
        }

        if (loadState is LoadState.Ready) {
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(16.dp)) {
                statusMessage?.let { msg ->
                    Card(
                        Modifier.fillMaxWidth().padding(bottom = 8.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = CardDefaults.cardColors(containerColor = TvWarn.copy(alpha = 0.15f))
                    ) {
                        Text(msg, color = TvWarn, fontSize = 12.sp, modifier = Modifier.padding(12.dp))
                    }
                }

                val selected = state.decals.firstOrNull { it.id == selectedDecalId }
                if (selected != null) {
                    Card(
                        Modifier.fillMaxWidth().padding(bottom = 12.dp),
                        shape = RoundedCornerShape(16.dp),
                        colors = CardDefaults.cardColors(containerColor = TvCard)
                    ) {
                        Column(Modifier.padding(16.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("Decal ${selected.id}", color = TvGold,
                                    fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.weight(1f))
                                Text("Tap mesh to reposition",
                                    color = TvText.copy(alpha = 0.5f), fontSize = 10.sp)
                            }
                            Spacer(Modifier.height(8.dp))
                            SliderRow("Scale", selected.scaleMultiplier, 0.2f..2f) {
                                selected.scaleMultiplier = it
                            }
                            SliderRow("Rotation", selected.rotation, -3.14f..3.14f) {
                                selected.rotation = it
                            }
                            SliderRow("Opacity", selected.opacity, 0f..1f) {
                                selected.opacity = it
                            }
                        }
                    }
                }

                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Button(
                        onClick = { picker.launch("image/*") },
                        modifier = Modifier.weight(1f).height(52.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = TvGold,
                            contentColor = TvCharcoal
                        )
                    ) { Text("ADD TATTOO", fontWeight = FontWeight.Bold, fontSize = 13.sp) }

                    OutlinedButton(
                        onClick = {
                            val sv = surfaceView
                            val r = renderer
                            if (sv == null || r == null || !r.surfaceReady) {
                                Toast.makeText(context, "Preview not ready", Toast.LENGTH_SHORT).show()
                                return@OutlinedButton
                            }
                            sv.queueEvent {
                                val bmp: Bitmap? = try {
                                    r.renderToBitmap(2048, 2048)
                                } catch (e: Exception) {
                                    null
                                }
                                sv.post {
                                    if (bmp == null) {
                                        Toast.makeText(context, "Export failed", Toast.LENGTH_LONG).show()
                                        return@post
                                    }
                                    Thread {
                                        try {
                                            val out = File(
                                                context.getExternalFilesDir(null),
                                                "hooman_preview_${System.currentTimeMillis()}.png"
                                            )
                                            FileOutputStream(out).use {
                                                bmp.compress(Bitmap.CompressFormat.PNG, 100, it)
                                            }
                                            bmp.recycle()
                                            sv.post {
                                                Toast.makeText(context,
                                                    "Saved: ${out.absolutePath}",
                                                    Toast.LENGTH_LONG).show()
                                            }
                                        } catch (e: Exception) {
                                            bmp.recycle()
                                            sv.post {
                                                Toast.makeText(context,
                                                    "Save failed: ${e.message}",
                                                    Toast.LENGTH_LONG).show()
                                            }
                                        }
                                    }.start()
                                }
                            }
                        },
                        modifier = Modifier.weight(1f).height(52.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)
                    ) { Text("EXPORT", fontWeight = FontWeight.Bold, fontSize = 13.sp) }
                }
            }
        }
    }
}

@Composable
private fun SliderRow(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    onChange: (Float) -> Unit
) {
    Column(Modifier.padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, color = TvText.copy(alpha = 0.7f), fontSize = 12.sp, modifier = Modifier.width(64.dp))
            Slider(
                value = value,
                onValueChange = onChange,
                valueRange = range,
                modifier = Modifier.weight(1f),
                colors = SliderDefaults.colors(
                    thumbColor = TvGold,
                    activeTrackColor = TvGold,
                    inactiveTrackColor = TvGoldDim.copy(alpha = 0.3f)
                )
            )
        }
    }
}

private fun decodeBitmap(context: Context, uri: Uri, maxDim: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    context.contentResolver.openInputStream(uri)?.use {
        BitmapFactory.decodeStream(it, null, bounds)
    }
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (bounds.outWidth / sample > maxDim || bounds.outHeight / sample > maxDim) sample *= 2
    val opts = BitmapFactory.Options().apply {
        inSampleSize = sample
        inPreferredConfig = Bitmap.Config.ARGB_8888
    }
    return context.contentResolver.openInputStream(uri)?.use {
        BitmapFactory.decodeStream(it, null, opts)
    }
}

private fun findFrontFacingVertex(mesh: MeshData, camera: MeshCamera): Int {
    val eye = camera.eye()
    var dirX = mesh.center[0] - eye[0]
    var dirY = mesh.center[1] - eye[1]
    var dirZ = mesh.center[2] - eye[2]
    val len = kotlin.math.sqrt(dirX * dirX + dirY * dirY + dirZ * dirZ).coerceAtLeast(1e-6f)
    dirX /= len; dirY /= len; dirZ /= len
    var best = 0
    var bestScore = -Float.MAX_VALUE
    for (i in 0 until mesh.vertexCount) {
        val p = mesh.vertexPosition(i)
        val n = mesh.vertexNormal(i)
        val vx = p[0] - eye[0]; val vy = p[1] - eye[1]; val vz = p[2] - eye[2]
        val vlen = kotlin.math.sqrt(vx * vx + vy * vy + vz * vz).coerceAtLeast(1e-6f)
        val facing = -(n[0] * vx + n[1] * vy + n[2] * vz) / vlen
        val proj = (vx * dirX + vy * dirY + vz * dirZ) / vlen
        val score = facing * 0.7f + proj * 0.3f
        if (facing > 0.5f && score > bestScore) {
            bestScore = score; best = i
        }
    }
    return best
}
