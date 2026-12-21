package io.github.foadsf.parallax.preview

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.view.MotionEvent
import android.view.View
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import io.github.foadsf.parallax.Glyph
import io.github.foadsf.parallax.GlyphIcon
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import kotlin.math.sqrt

private val PhotoCharcoal = Color(0xFF0B0D10)
private val PhotoCard = Color(0xFF15181D)
private val PhotoGold = Color(0xFFE6B85C)
private val PhotoGoldDim = Color(0xFF9E7F28)
private val PhotoText = Color(0xFFE8EAED)

enum class TattooBlend { Normal, Multiply, Screen, Overlay }

class Tattoo2D(
    val id: Int,
    var cutout: Bitmap,
    val sourcePath: String? = null,
    var centerX: Float = 0.5f,
    var centerY: Float = 0.5f,
    var sizeMm: Float = 80f,
    var rotation: Float = 0f,
    var opacity: Float = 0.85f,
    var flipH: Boolean = false,
    var flipV: Boolean = false,
    var warp: Float = 0f,
    var blend: TattooBlend = TattooBlend.Multiply
)

object TattooDrawer {
    fun draw(canvas: Canvas, t: Tattoo2D, photoRect: RectF, pixelsPerMm: Float) {
        val dstW = t.sizeMm * pixelsPerMm
        if (dstW <= 1f) return
        val dstH = dstW * t.cutout.height / t.cutout.width.coerceAtLeast(1)
        val cx = photoRect.left + photoRect.width() * t.centerX
        val cy = photoRect.top + photoRect.height() * t.centerY

        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        paint.alpha = (t.opacity.coerceIn(0f, 1f) * 255).toInt()
        paint.blendMode = when (t.blend) {
            TattooBlend.Normal -> BlendMode.SRC_OVER
            TattooBlend.Multiply -> BlendMode.MULTIPLY
            TattooBlend.Screen -> BlendMode.SCREEN
            TattooBlend.Overlay -> BlendMode.OVERLAY
        }

        if (t.warp == 0f) {
            val m = Matrix()
            m.postTranslate(-t.cutout.width / 2f, -t.cutout.height / 2f)
            val sx = dstW / t.cutout.width * (if (t.flipH) -1f else 1f)
            val sy = dstH / t.cutout.height * (if (t.flipV) -1f else 1f)
            m.postScale(sx, sy)
            m.postRotate(Math.toDegrees(t.rotation.toDouble()).toFloat())
            m.postTranslate(cx, cy)
            canvas.drawBitmap(t.cutout, m, paint)
        } else {
            val meshN = 16
            val verts = FloatArray((meshN + 1) * (meshN + 1) * 2)
            var vi = 0
            for (j in 0..meshN) {
                for (i in 0..meshN) {
                    val u = i.toFloat() / meshN
                    val v = j.toFloat() / meshN
                    val du = u - 0.5f
                    val dv = v - 0.5f
                    val r = sqrt(du * du + dv * dv)
                    val scale = 1f + t.warp * r * r * 2f
                    val u2 = 0.5f + du * scale
                    val v2 = 0.5f + dv * scale
                    verts[vi++] = u2 * dstW
                    verts[vi++] = v2 * dstH
                }
            }
            val m2 = Matrix()
            m2.postTranslate(-dstW / 2f, -dstH / 2f)
            m2.postScale(if (t.flipH) -1f else 1f, if (t.flipV) -1f else 1f)
            m2.postRotate(Math.toDegrees(t.rotation.toDouble()).toFloat())
            m2.postTranslate(cx, cy)
            m2.mapPoints(verts)
            canvas.drawBitmapMesh(t.cutout, meshN, meshN, verts, 0, null, 0, paint)
        }
    }
}

private class PhotoPreviewView(ctx: Context) : View(ctx) {
    var base: Bitmap? = null
    var tattoos: List<Tattoo2D> = emptyList()
    var photoWidthCm: Float = 25f
    var showBefore: Boolean = false
    var selectedId: Int? = null

    var photoRect = RectF()
    var pixelsPerMm: Float = 0f

    var onTattooSelected: ((Int) -> Unit)? = null
    var onTattooMoved: ((Int, Float, Float) -> Unit)? = null

    private var draggingId: Int? = null
    private var dragStartX = 0f
    private var dragStartY = 0f
    private var dragStartTattooX = 0f
    private var dragStartTattooY = 0f

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val b = base ?: return

        val viewRatio = width.toFloat() / height.coerceAtLeast(1)
        val bmpRatio = b.width.toFloat() / b.height.coerceAtLeast(1)
        val dw: Float
        val dh: Float
        if (viewRatio > bmpRatio) { dh = height.toFloat(); dw = height * bmpRatio }
        else { dw = width.toFloat(); dh = width / bmpRatio }
        val ox = (width - dw) / 2f
        val oy = (height - dh) / 2f
        photoRect.set(ox, oy, ox + dw, oy + dh)
        pixelsPerMm = dw / (photoWidthCm * 10f).coerceAtLeast(1f)

        canvas.drawBitmap(b, null, photoRect, null)

        if (showBefore) return
        for (t in tattoos) {
            TattooDrawer.draw(canvas, t, photoRect, pixelsPerMm)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val b = base ?: return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (pixelsPerMm <= 0f) return false
                for (i in tattoos.indices.reversed()) {
                    val t = tattoos[i]
                    val dstW = t.sizeMm * pixelsPerMm
                    if (dstW <= 1f) continue
                    val dstH = dstW * t.cutout.height / t.cutout.width.coerceAtLeast(1)
                    val cx = photoRect.left + photoRect.width() * t.centerX
                    val cy = photoRect.top + photoRect.height() * t.centerY
                    val radius = maxOf(dstW, dstH) / 2f
                    val dx = event.x - cx
                    val dy = event.y - cy
                    if (dx * dx + dy * dy <= radius * radius) {
                        draggingId = t.id
                        dragStartX = event.x
                        dragStartY = event.y
                        dragStartTattooX = t.centerX
                        dragStartTattooY = t.centerY
                        onTattooSelected?.invoke(t.id)
                        return true
                    }
                }
                return false
            }
            MotionEvent.ACTION_MOVE -> {
                val id = draggingId ?: return false
                val dx = event.x - dragStartX
                val dy = event.y - dragStartY
                val newX = (dragStartTattooX + dx / photoRect.width()).coerceIn(0f, 1f)
                val newY = (dragStartTattooY + dy / photoRect.height()).coerceIn(0f, 1f)
                onTattooMoved?.invoke(id, newX, newY)
                return true
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                draggingId = null
            }
        }
        return true
    }
}

@Composable
fun PhotoTattooPreviewScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var basePhoto by remember { mutableStateOf<Bitmap?>(null) }
    var tattoos by remember { mutableStateOf(listOf<Tattoo2D>()) }
    var selectedId by remember { mutableStateOf<Int?>(null) }
    var nextId by remember { mutableStateOf(1) }
    var photoWidthCm by remember { mutableStateOf(25f) }
    var bgTolerance by remember { mutableStateOf(70) }
    var showBefore by remember { mutableStateOf(false) }
    var viewRef by remember { mutableStateOf<PhotoPreviewView?>(null) }
    var version by remember { mutableStateOf(0) }

    BackHandler { onBack() }

    val forcedRefresh = version

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val bmp = withContext(Dispatchers.IO) { decodeBitmapPhoto(context, uri, 2048) }
            if (bmp != null) {
                basePhoto = bmp
                tattoos = emptyList()
                selectedId = null
                version++
            } else {
                Toast.makeText(context, "Cannot decode photo", Toast.LENGTH_LONG).show()
            }
        }
    }

    val tattooPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val newTattoo = withContext(Dispatchers.IO) {
                val raw = decodeBitmapPhoto(context, uri, 1024) ?: return@withContext null
                val cutout = removeBackgroundFloodFill(raw, bgTolerance)
                val dest = File(DesignLibrary.designsDir(context), "photo_tattoo_${System.currentTimeMillis()}.png")
                runCatching { FileOutputStream(dest).use { cutout.compress(Bitmap.CompressFormat.PNG, 100, it) } }
                Tattoo2D(nextId++, cutout, if (dest.exists()) dest.absolutePath else null)
            }
            if (newTattoo == null) {
                Toast.makeText(context, "Cannot decode tattoo", Toast.LENGTH_LONG).show()
            } else {
                tattoos = tattoos + newTattoo
                selectedId = newTattoo.id
                version++
            }
        }
    }

    Box(Modifier.fillMaxSize().background(PhotoCharcoal)) {
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(44.dp).background(PhotoCard, CircleShape).clickable { onBack() }, contentAlignment = Alignment.Center) {
                    GlyphIcon(Glyph.Back, PhotoText)
                }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text("2D PHOTO", color = PhotoGold, fontSize = 13.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.5.sp)
                    Text("${tattoos.size} tattoos · photo ${photoWidthCm.toInt()} cm", color = PhotoText.copy(alpha = 0.55f), fontSize = 10.sp)
                }
                Box(Modifier.size(40.dp).background(PhotoCard, CircleShape).clickable {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.pinterest.com/search/pins/?q=tattoo"))
                    try { context.startActivity(intent) } catch (e: Throwable) {
                        Toast.makeText(context, "No browser", Toast.LENGTH_SHORT).show()
                    }
                }, contentAlignment = Alignment.Center) {
                    Text("P", color = Color(0xFFE60023), fontSize = 20.sp, fontWeight = FontWeight.Bold)
                }
                Spacer(Modifier.width(6.dp))
                Box(Modifier.size(40.dp).background(if (showBefore) PhotoGold else PhotoCard, CircleShape).clickable { showBefore = !showBefore; version++ }, contentAlignment = Alignment.Center) {
                    Text("A/B", color = if (showBefore) PhotoCharcoal else PhotoText, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                }
            }

            Box(Modifier.fillMaxWidth().weight(1f).padding(8.dp), contentAlignment = Alignment.Center) {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx ->
                        PhotoPreviewView(ctx).also { v ->
                            viewRef = v
                            v.onTattooSelected = { id -> selectedId = id; version++ }
                            v.onTattooMoved = { id, x, y ->
                                val idx = tattoos.indexOfFirst { it.id == id }
                                if (idx >= 0) {
                                    val t = tattoos[idx]
                                    t.centerX = x
                                    t.centerY = y
                                    viewRef?.invalidate()
                                }
                            }
                        }
                    },
                    update = { v ->
                        v.base = basePhoto
                        v.tattoos = tattoos
                        v.photoWidthCm = photoWidthCm
                        v.showBefore = showBefore
                        v.selectedId = selectedId
                        v.invalidate()
                    }
                )
                if (basePhoto == null) {
                    Text("Tap PHOTO to pick an image", color = PhotoText.copy(alpha = 0.5f), fontSize = 14.sp)
                }
            }

            Column(Modifier.fillMaxWidth().background(PhotoCard).padding(12.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { photoPicker.launch("image/*") }, modifier = Modifier.weight(1f).height(46.dp), shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.buttonColors(containerColor = PhotoGold, contentColor = PhotoCharcoal)) {
                        Text("PHOTO", fontWeight = FontWeight.Bold, fontSize = 11.sp)
                    }
                    Button(onClick = { tattooPicker.launch("image/*") }, modifier = Modifier.weight(1f).height(46.dp), shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.buttonColors(containerColor = PhotoGoldDim, contentColor = PhotoText)) {
                        Text("TATTOO", fontWeight = FontWeight.Bold, fontSize = 11.sp)
                    }
                    OutlinedButton(onClick = {
                        val sv = viewRef
                        if (basePhoto == null || sv == null) {
                            Toast.makeText(context, "Need photo first", Toast.LENGTH_SHORT).show()
                            return@OutlinedButton
                        }
                        scope.launch {
                            val outFile = withContext(Dispatchers.IO) {
                                val combined = exportCombined(context, basePhoto!!, tattoos, photoWidthCm)
                                combined
                            }
                            Toast.makeText(context, "Saved: ${outFile.absolutePath}", Toast.LENGTH_LONG).show()
                        }
                    }, modifier = Modifier.weight(1f).height(46.dp), shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = PhotoGold)) {
                        Text("EXPORT", fontWeight = FontWeight.Bold, fontSize = 11.sp)
                    }
                }

                Spacer(Modifier.height(8.dp))

                CompactSlider("Photo width (cm)", photoWidthCm, 5f..60f) {
                    photoWidthCm = it
                    viewRef?.invalidate()
                    version++
                }
                CompactSlider("BG remove", bgTolerance.toFloat(), 20f..150f) {
                    bgTolerance = it.toInt()
                }

                val selected = tattoos.firstOrNull { it.id == selectedId }
                if (selected != null) {
                    Spacer(Modifier.height(8.dp))
                    CompactSlider("Size (mm)", selected.sizeMm, 10f..300f) {
                        selected.sizeMm = it
                        viewRef?.invalidate()
                        version++
                    }
                    CompactSlider("Rotation (°)", Math.toDegrees(selected.rotation.toDouble()).toFloat(), -180f..180f) {
                        selected.rotation = Math.toRadians(it.toDouble()).toFloat()
                        viewRef?.invalidate()
                        version++
                    }
                    CompactSlider("Opacity", selected.opacity, 0.1f..1f) {
                        selected.opacity = it
                        viewRef?.invalidate()
                        version++
                    }
                    CompactSlider("3D Wrap", selected.warp, -1f..1f) {
                        selected.warp = it
                        viewRef?.invalidate()
                        version++
                    }
                    Spacer(Modifier.height(6.dp))
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        ToggleChip("Flip H", selected.flipH) { selected.flipH = !selected.flipH; viewRef?.invalidate(); version++ }
                        ToggleChip("Flip V", selected.flipV) { selected.flipV = !selected.flipV; viewRef?.invalidate(); version++ }
                        ToggleChip("Delete", false, isDanger = true) {
                            tattoos = tattoos.filterNot { it.id == selected.id }
                            selectedId = null
                            viewRef?.invalidate()
                            version++
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Blend:", color = PhotoText.copy(alpha = 0.6f), fontSize = 10.sp)
                        for (b in TattooBlend.values()) {
                            ToggleChip(b.name, selected.blend == b) {
                                selected.blend = b
                                viewRef?.invalidate()
                                version++
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CompactSlider(label: String, value: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 2.dp)) {
        Text(label, color = PhotoText.copy(alpha = 0.7f), fontSize = 10.sp, modifier = Modifier.width(94.dp))
        Slider(
            value = value,
            onValueChange = onChange,
            valueRange = range,
            modifier = Modifier.weight(1f).height(36.dp),
            colors = SliderDefaults.colors(
                thumbColor = PhotoGold,
                activeTrackColor = PhotoGold,
                inactiveTrackColor = PhotoGoldDim.copy(alpha = 0.3f)
            )
        )
        Text(String.format("%.1f", value), color = PhotoText, fontSize = 10.sp, modifier = Modifier.width(42.dp))
    }
}

@Composable
private fun ToggleChip(label: String, active: Boolean, isDanger: Boolean = false, onClick: () -> Unit) {
    val bg = when {
        isDanger -> Color(0xFF3A1A1A)
        active -> PhotoGold
        else -> PhotoCharcoal
    }
    val fg = when {
        isDanger -> Color(0xFFFF6B6B)
        active -> PhotoCharcoal
        else -> PhotoText
    }
    Text(
        label,
        color = fg,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .clickable { onClick() }
            .padding(horizontal = 10.dp, vertical = 6.dp)
    )
}

private fun exportCombined(context: Context, base: Bitmap, tattoos: List<Tattoo2D>, photoWidthCm: Float): File {
    val result = Bitmap.createBitmap(base.width, base.height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(result)
    canvas.drawBitmap(base, 0f, 0f, null)
    val pixelsPerMm = base.width.toFloat() / (photoWidthCm * 10f).coerceAtLeast(1f)
    val photoRect = RectF(0f, 0f, base.width.toFloat(), base.height.toFloat())
    for (t in tattoos) {
        TattooDrawer.draw(canvas, t, photoRect, pixelsPerMm)
    }
    val out = File(context.getExternalFilesDir(null), "photo_tattoo_${System.currentTimeMillis()}.png")
    FileOutputStream(out).use { result.compress(Bitmap.CompressFormat.PNG, 100, it) }
    result.recycle()
    return out
}

private fun removeBackgroundFloodFill(source: Bitmap, tolerance: Int = 70): Bitmap {
    try {
        val w = source.width
        val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)

        var hasTransparency = false
        for (p in pixels) {
            if (((p shr 24) and 0xFF) < 255) { hasTransparency = true; break }
        }
        if (hasTransparency) {
            return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
        }

        val cornerIndices = intArrayOf(0, w - 1, (h - 1) * w, h * w - 1)
        var bgR = 0; var bgG = 0; var bgB = 0
        for (ci in cornerIndices) {
            val c = pixels[ci]
            bgR += (c shr 16) and 0xFF
            bgG += (c shr 8) and 0xFF
            bgB += c and 0xFF
        }
        bgR /= 4; bgG /= 4; bgB /= 4

        val tol2 = tolerance * tolerance * 3
        val visited = BooleanArray(w * h)
        val stack = ArrayDeque<Int>()

        for (x in 0 until w) {
            stack.addLast(x)
            stack.addLast((h - 1) * w + x)
        }
        for (y in 1 until h - 1) {
            stack.addLast(y * w)
            stack.addLast(y * w + w - 1)
        }

        while (stack.isNotEmpty()) {
            val idx = stack.removeLast()
            if (visited[idx]) continue
            visited[idx] = true

            val p = pixels[idx]
            val r = (p shr 16) and 0xFF
            val g = (p shr 8) and 0xFF
            val b = p and 0xFF

            val dr = bgR - r; val dg = bgG - g; val db = bgB - b
            val d2 = dr * dr + dg * dg + db * db
            if (d2 > tol2) continue

            pixels[idx] = 0

            val x = idx % w
            val y = idx / w
            if (x > 0 && !visited[idx - 1]) stack.addLast(idx - 1)
            if (x < w - 1 && !visited[idx + 1]) stack.addLast(idx + 1)
            if (y > 0 && !visited[idx - w]) stack.addLast(idx - w)
            if (y < h - 1 && !visited[idx + w]) stack.addLast(idx + w)
        }

        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        return out
    } catch (t: Throwable) {
        return source
    }
}

private fun decodeBitmapPhoto(context: Context, uri: Uri, maxDim: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (bounds.outWidth / sample > maxDim || bounds.outHeight / sample > maxDim) sample *= 2
    val opts = BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 }
    return context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
}
