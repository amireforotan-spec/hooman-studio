#!/usr/bin/env bash
set -e

rm -rf upstream
git clone --depth 1 https://github.com/Foadsf/parallax.git upstream

# 1) Fix Gradle wrapper version
cat > upstream/gradle/wrapper/gradle-wrapper.properties <<'EOF_WRAPPER'
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-8.10.2-bin.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
EOF_WRAPPER

# 2) Fix dependency versions to real published versions
cat > upstream/gradle/libs.versions.toml <<'EOF_VERSIONS'
[versions]
agp = "8.7.3"
kotlin = "2.0.21"
composeBom = "2024.10.01"
activityCompose = "1.9.3"
coreKtx = "1.13.1"
opencv = "4.10.0"

[libraries]
androidx-core-ktx = { module = "androidx.core:core-ktx", version.ref = "coreKtx" }
androidx-activity-compose = { module = "androidx.activity:activity-compose", version.ref = "activityCompose" }
compose-bom = { module = "androidx.compose:compose-bom", version.ref = "composeBom" }
compose-ui = { module = "androidx.compose.ui:ui" }
compose-foundation = { module = "androidx.compose.foundation:foundation" }
compose-material3 = { module = "androidx.compose.material3:material3" }
opencv = { module = "org.opencv:opencv", version.ref = "opencv" }

[plugins]
android-application = { id = "com.android.application", version.ref = "agp" }
kotlin-android = { id = "org.jetbrains.kotlin.android", version.ref = "kotlin" }
kotlin-compose = { id = "org.jetbrains.kotlin.plugin.compose", version.ref = "kotlin" }
EOF_VERSIONS

# 3) Patch upstream/app/build.gradle.kts for AGP 8 + Kotlin 2.0
python3 - <<'EOF_PATCH_GRADLE'
import re
from pathlib import Path

p = Path("upstream/app/build.gradle.kts")
s = p.read_text(encoding="utf-8")

# Remove AGP 9 compileSdk { ... } block -> compileSdk = 35
lines = s.splitlines()
out = []
skip = 0
for line in lines:
    if "compileSdk {" in line:
        out.append("    compileSdk = 35")
        skip = line.count("{") - line.count("}")
        continue
    if skip > 0:
        skip += line.count("{") - line.count("}")
        continue
    out.append(line)
s = "\n".join(out)

s = re.sub(r"compileSdk\s*=\s*\d+", "compileSdk = 35", s)
s = re.sub(r'buildToolsVersion\s*=\s*"[^"]+"', 'buildToolsVersion = "35.0.0"', s)
s = re.sub(r'ndkVersion\s*=\s*"[^"]+"', 'ndkVersion = "27.0.12077973"', s)
s = re.sub(r'version\s*=\s*"4\.1\.2"', 'version = "3.22.1"', s)

if "alias(libs.plugins.kotlin.android)" not in s:
    s = s.replace(
        "alias(libs.plugins.android.application)",
        "alias(libs.plugins.android.application)\n    alias(libs.plugins.kotlin.android)",
        1
    )

if "kotlinOptions" not in s:
    s = s.replace(
        "buildFeatures {",
        'kotlinOptions { jvmTarget = "17" }\n    buildFeatures {',
        1
    )

p.write_text(s, encoding="utf-8")
print("patched app/build.gradle.kts")
EOF_PATCH_GRADLE

# 4) Copy preview files from user repo
SRC="$GITHUB_WORKSPACE/app/src/main/java/io/github/foadsf/parallax/preview"
DST="upstream/app/src/main/java/io/github/foadsf/parallax/preview"
mkdir -p "$DST"

if [ -d "$SRC" ]; then
  cp -v "$SRC"/*.kt "$DST"/ || true
fi

rm -f "$DST/MainActivity.kt" "$DST/MeshSurfaceView2.kt"

# 5) Ensure helper files exist and are up to date
cat > "$DST/DesignLibrary.kt" <<'EOF_DESIGN'
package io.github.foadsf.parallax.preview

import android.content.Context
import java.io.File

data class DesignEntry(val file: File, val title: String, val style: String, val sizeBytes: Long)

object DesignLibrary {
    private val IMAGE_EXTS = setOf("png", "jpg", "jpeg", "webp")

    fun designsDir(context: Context): File {
        val dir = File(context.getExternalFilesDir(null), "designs")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    fun list(context: Context): List<DesignEntry> {
        val dir = designsDir(context)
        return dir.listFiles()
            ?.filter { it.isFile && it.extension.lowercase() in IMAGE_EXTS }
            ?.map { toEntry(it) }
            ?.sortedByDescending { it.file.lastModified() }
            ?: emptyList()
    }

    fun search(context: Context, query: String): List<DesignEntry> {
        val all = list(context)
        if (query.isBlank()) return all
        val q = query.lowercase()
        return all.filter { it.title.lowercase().contains(q) || it.style.lowercase().contains(q) }
    }

    fun styles(context: Context): List<String> =
        list(context).map { it.style }.filter { it.isNotEmpty() }.distinct().sorted()

    fun delete(file: File): Boolean = runCatching { file.delete() }.getOrDefault(false)

    private fun toEntry(f: File): DesignEntry {
        val stem = f.nameWithoutExtension
        val m = Regex("^\\[([^\\]]+)\\]\\s*(.+)$").find(stem)
        val style = m?.groupValues?.get(1)?.trim() ?: ""
        val title = (m?.groupValues?.get(2)?.trim() ?: stem).ifBlank { stem }
        return DesignEntry(f, title, style, f.length())
    }
}
EOF_DESIGN

cat > "$DST/ProjectStorage.kt" <<'EOF_STORAGE'
package io.github.foadsf.parallax.preview

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class SavedDecal(
    val id: Int,
    val source: String,
    val name: String,
    val style: String,
    val position: FloatArray,
    val normal: FloatArray,
    val size: Float,
    val rotation: Float,
    val scaleMultiplier: Float,
    val opacity: Float,
    val visible: Boolean
)

object ProjectStorage {
    private const val FILE_NAME = "tattoos.json"
    private const val VERSION = 1

    fun save(scanDir: File, decals: List<TattooDecal>) {
        try {
            val arr = JSONArray()
            for (d in decals) {
                val src = d.sourcePath ?: continue
                val o = JSONObject()
                o.put("id", d.id)
                o.put("source", src)
                o.put("name", d.sourceName)
                o.put("style", d.style)
                o.put("px", d.position[0].toDouble())
                o.put("py", d.position[1].toDouble())
                o.put("pz", d.position[2].toDouble())
                o.put("nx", d.normal[0].toDouble())
                o.put("ny", d.normal[1].toDouble())
                o.put("nz", d.normal[2].toDouble())
                o.put("size", d.size.toDouble())
                o.put("rot", d.rotation.toDouble())
                o.put("scale", d.scaleMultiplier.toDouble())
                o.put("opacity", d.opacity.toDouble())
                o.put("visible", d.visible)
                arr.put(o)
            }
            val root = JSONObject()
            root.put("version", VERSION)
            root.put("decals", arr)
            File(scanDir, FILE_NAME).writeText(root.toString())
        } catch (_: Exception) {
        }
    }

    fun load(scanDir: File): List<SavedDecal> {
        val f = File(scanDir, FILE_NAME)
        if (!f.exists()) return emptyList()
        return try {
            val root = JSONObject(f.readText())
            if (root.optInt("version", 0) != VERSION) return emptyList()
            val arr = root.optJSONArray("decals") ?: return emptyList()
            val out = mutableListOf<SavedDecal>()
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                val srcFile = File(o.getString("source"))
                if (!srcFile.exists()) continue
                out.add(
                    SavedDecal(
                        id = o.getInt("id"),
                        source = srcFile.absolutePath,
                        name = o.optString("name", ""),
                        style = o.optString("style", ""),
                        position = floatArrayOf(
                            o.getDouble("px").toFloat(),
                            o.getDouble("py").toFloat(),
                            o.getDouble("pz").toFloat()
                        ),
                        normal = floatArrayOf(
                            o.getDouble("nx").toFloat(),
                            o.getDouble("ny").toFloat(),
                            o.getDouble("nz").toFloat()
                        ),
                        size = o.getDouble("size").toFloat(),
                        rotation = o.getDouble("rot").toFloat(),
                        scaleMultiplier = o.getDouble("scale").toFloat(),
                        opacity = o.getDouble("opacity").toFloat(),
                        visible = o.optBoolean("visible", true)
                    )
                )
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }
}
EOF_STORAGE

cat > "$DST/StencilExporter.kt" <<'EOF_STENCIL'
package io.github.foadsf.parallax.preview

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import java.io.File
import java.io.FileOutputStream

object StencilExporter {
    private const val A4_W = 2480
    private const val A4_H = 3508
    private const val MARGIN_PX = 200

    fun toStencil(source: Bitmap, threshold: Int = 160): Bitmap {
        val w = source.width
        val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)
        for (i in pixels.indices) {
            val p = pixels[i]
            val r = (p shr 16) and 0xFF
            val g = (p shr 8) and 0xFF
            val b = p and 0xFF
            val lum = (0.299 * r + 0.587 * g + 0.114 * b).toInt()
            pixels[i] = if (lum < threshold) Color.BLACK else Color.WHITE
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        return out
    }

    fun removeWhiteBackground(source: Bitmap, tolerance: Int = 30): Bitmap {
        val w = source.width
        val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)
        val cutoff = 255 - tolerance
        for (i in pixels.indices) {
            val p = pixels[i]
            val r = (p shr 16) and 0xFF
            val g = (p shr 8) and 0xFF
            val b = p and 0xFF
            if (r > cutoff && g > cutoff && b > cutoff) {
                pixels[i] = p and 0x00FFFFFF
            }
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        return out
    }

    fun exportA4(context: Context, design: Bitmap, name: String): File {
        val page = Bitmap.createBitmap(A4_W, A4_H, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(page)
        canvas.drawColor(Color.WHITE)

        val availW = A4_W - 2 * MARGIN_PX
        val availH = A4_H - 2 * MARGIN_PX
        val scale = minOf(availW.toFloat() / design.width, availH.toFloat() / design.height)
        val targetW = (design.width * scale).toInt().coerceAtLeast(1)
        val targetH = (design.height * scale).toInt().coerceAtLeast(1)

        val scaled = Bitmap.createScaledBitmap(design, targetW, targetH, true)
        canvas.drawBitmap(
            scaled,
            ((A4_W - targetW) / 2).toFloat(),
            ((A4_H - targetH) / 2).toFloat(),
            Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        )
        if (scaled !== design) scaled.recycle()

        val dir = File(context.getExternalFilesDir(null), "stencils").apply { mkdirs() }
        val safe = name.replace(Regex("[^A-Za-z0-9_-]"), "_").ifEmpty { "stencil" }
        val out = File(dir, "${safe}_${System.currentTimeMillis()}.png")
        FileOutputStream(out).use { page.compress(Bitmap.CompressFormat.PNG, 100, it) }
        page.recycle()
        return out
    }
}
EOF_STENCIL

cat > "$DST/TattooDecal.kt" <<'EOF_DECAL'
package io.github.foadsf.parallax.preview

import android.graphics.Bitmap
import android.net.Uri

class TattooDecal(
    val id: Int,
    val uri: Uri? = null,
    val sourcePath: String? = null,
    val sourceName: String = "",
    val style: String = ""
) {
    @Volatile var bitmap: Bitmap? = null
    @Volatile var glTextureId: Int = 0
    @Volatile var position: FloatArray = floatArrayOf(0f, 0f, 0f)
    @Volatile var normal: FloatArray = floatArrayOf(0f, 0f, 1f)
    @Volatile var tangent: FloatArray = floatArrayOf(1f, 0f, 0f)
    @Volatile var bitangent: FloatArray = floatArrayOf(0f, 1f, 0f)
    @Volatile var size: Float = 0.05f
    @Volatile var rotation: Float = 0f
    @Volatile var scaleMultiplier: Float = 1f
    @Volatile var opacity: Float = 1f
    @Volatile var visible: Boolean = true

    fun rebuildFrame(upHint: FloatArray) {
        val n = normal
        val d = upHint[0] * n[0] + upHint[1] * n[1] + upHint[2] * n[2]
        var tx = upHint[0] - d * n[0]
        var ty = upHint[1] - d * n[1]
        var tz = upHint[2] - d * n[2]
        var tlen = kotlin.math.sqrt(tx * tx + ty * ty + tz * tz)
        if (tlen < 1e-4f) {
            tx = 1f - n[0] * n[0]; ty = -n[0] * n[1]; tz = -n[0] * n[2]
            tlen = kotlin.math.sqrt(tx * tx + ty * ty + tz * tz)
            if (tlen < 1e-4f) {
                tx = -n[1] * n[0]; ty = 1f - n[1] * n[1]; tz = -n[1] * n[2]
                tlen = kotlin.math.sqrt(tx * tx + ty * ty + tz * tz).coerceAtLeast(1e-6f)
            }
        }
        val ux = tx / tlen; val uy = ty / tlen; val uz = tz / tlen
        tangent = floatArrayOf(ux, uy, uz)
        bitangent = floatArrayOf(
            n[1] * uz - n[2] * uy,
            n[2] * ux - n[0] * uz,
            n[0] * uy - n[1] * ux
        )
    }
}
EOF_DECAL

# 6) Patch MeshRenderer renderToBitmap signature to accept transparent flag
python3 - <<'EOF_PATCH_RENDERER'
from pathlib import Path

p = Path("upstream/app/src/main/java/io/github/foadsf/parallax/preview/MeshRenderer.kt")
if p.exists():
    s = p.read_text(encoding="utf-8")
    if "fun renderToBitmap(outW: Int, outH: Int): Bitmap" in s:
        s = s.replace(
            "fun renderToBitmap(outW: Int, outH: Int): Bitmap",
            "fun renderToBitmap(outW: Int, outH: Int, transparent: Boolean = false): Bitmap"
        )
        p.write_text(s, encoding="utf-8")
print("patched MeshRenderer.kt")
EOF_PATCH_RENDERER

# 7) Patch upstream MainActivity.kt to add TattooPreview entry
python3 - <<'EOF_PATCH_MAIN'
import re
from pathlib import Path

p = Path("upstream/app/src/main/java/io/github/foadsf/parallax/MainActivity.kt")
s = p.read_text(encoding="utf-8")

imp = "import io.github.foadsf.parallax.preview.TattooPreviewScreen\n"
if imp not in s:
    s = s.replace("import java.util.Locale\n", "import java.util.Locale\n" + imp, 1)

if "data class TattooPreview" not in s:
    s = s.replace(
        "    data object Device : Screen\n}",
        "    data object Device : Screen\n    data class TattooPreview(val scan: Scan) : Screen\n}",
        1
    )

if "is Screen.TattooPreview" not in s:
    s = re.sub(
        r"(Screen\.Device\s*->\s*DeviceScreen\(\))",
        r"\1\n                        is Screen.TattooPreview -> TattooPreviewScreen(s.scan) { go(Screen.Viewer(s.scan)) }",
        s,
        count=1
    )

if "Glyph.Cube" not in s:
    pattern = r"(Text\(summary\(report, dense\), color = Muted, fontSize = 12\.sp\)\s*\})"
    replacement = r"\1\n                RoundButton(onClick = { go(Screen.TattooPreview(scan)) }) { GlyphIcon(Glyph.Cube, Accent) }"
    s = re.sub(pattern, replacement, s, count=1)

p.write_text(s, encoding="utf-8")
print("patched MainActivity.kt")
EOF_PATCH_MAIN

# 8) Build
cd upstream

python3 - <<'EOF_FIX'
from pathlib import Path

# 1) MeshData.kt: do not chain .get() after .rewind() (rewind returns Buffer on Android)
p = Path("app/src/main/java/io/github/foadsf/parallax/preview/MeshData.kt")
s = p.read_text()
s = s.replace(
    "vertexData.duplicate().rewind().get(vbytes)",
    "val dup = vertexData.duplicate(); dup.rewind(); dup.get(vbytes)"
)
p.write_text(s)

# 2) MeshRenderer.kt: coerceAtLeast expects Float, not Int
p = Path("app/src/main/java/io/github/foadsf/parallax/preview/MeshRenderer.kt")
s = p.read_text().replace(".coerceAtLeast(1)", ".coerceAtLeast(1f)")
p.write_text(s)

# 3) TattooPreviewScreen.kt: same fix
p = Path("app/src/main/java/io/github/foadsf/parallax/preview/TattooPreviewScreen.kt")
s = p.read_text().replace(".coerceAtLeast(1)", ".coerceAtLeast(1f)")
p.write_text(s)

print("fixed 3 Kotlin errors")
EOF_FIX

chmod +x gradlew
./gradlew :app:assembleDebug --stacktrace --no-daemon
