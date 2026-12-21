#!/usr/bin/env bash
set -e

rm -rf upstream
git clone --depth 1 https://github.com/Foadsf/parallax.git upstream

cat > upstream/gradle/wrapper/gradle-wrapper.properties <<'EOF_WRAPPER'
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-8.10.2-bin.zip
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
EOF_WRAPPER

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

python3 - <<'EOF_PATCH_GRADLE'
import re
from pathlib import Path

p = Path("upstream/app/build.gradle.kts")
s = p.read_text(encoding="utf-8")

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

python3 - <<'EOF_MANIFEST'
from pathlib import Path
mp = Path("upstream/app/src/main/AndroidManifest.xml")
ms = mp.read_text(encoding="utf-8")
if "action.SEND" not in ms:
    marker = '<category android:name="android.intent.category.LAUNCHER" />'
    if marker in ms:
        idx = ms.find(marker)
        end = ms.find('</intent-filter>', idx)
        if end > 0:
            insert_at = end + len('</intent-filter>')
            new_filter = '\n            <intent-filter>\n                <action android:name="android.intent.action.SEND" />\n                <category android:name="android.intent.category.DEFAULT" />\n                <data android:mimeType="image/*" />\n            </intent-filter>'
            ms = ms[:insert_at] + new_filter + ms[insert_at:]
            mp.write_text(ms, encoding="utf-8")
print("patched AndroidManifest.xml")
EOF_MANIFEST

DST="upstream/app/src/main/java/io/github/foadsf/parallax/preview"
mkdir -p "$DST"
rm -f "$DST/MainActivity.kt" "$DST/MeshSurfaceView2.kt"

cat > "$DST/MeshData.kt" <<'EOF_MESHDATA'
package io.github.foadsf.parallax.preview

import java.io.DataInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.IntBuffer
import kotlin.math.sqrt

class MeshData(
    val vertexData: ByteBuffer,
    val vertexCount: Int,
    val indices: IntArray,
    val center: FloatArray,
    val radius: Float,
    val quality: MeshQuality
) {
    val triangleCount: Int get() = indices.size / 3
    fun indexBuffer(): IntBuffer =
        ByteBuffer.allocateDirect(indices.size * 4).order(ByteOrder.nativeOrder()).asIntBuffer().apply { put(indices); position(0) }
    fun vertexPosition(i: Int): FloatArray { val off = i * 40; return floatArrayOf(vertexData.getFloat(off), vertexData.getFloat(off + 4), vertexData.getFloat(off + 8)) }
    fun vertexNormal(i: Int): FloatArray { val off = i * 40 + 12; return floatArrayOf(vertexData.getFloat(off), vertexData.getFloat(off + 4), vertexData.getFloat(off + 8)) }

    fun save(file: File) {
        val header = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN)
        header.put('H'.code.toByte()); header.put('M'.code.toByte())
        header.put('S'.code.toByte()); header.put('T'.code.toByte())
        header.putInt(1); header.putInt(vertexCount); header.putInt(indices.size)
        header.putInt(quality.sourcePoints); header.putInt(quality.usedPoints)
        header.putFloat(quality.vertexCoverage); header.putFloat(quality.avgTriangleQuality)
        header.put(if (quality.isSufficient) 1 else 0); header.put(ByteArray(3))
        header.flip()
        FileOutputStream(file).use { out ->
            out.write(header.array())
            val vbytes = ByteArray(vertexCount * 40)
            val dup = vertexData.duplicate(); dup.rewind(); dup.get(vbytes)
            out.write(vbytes)
            val ibytes = ByteArray(indices.size * 4)
            ByteBuffer.wrap(ibytes).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer().put(indices)
            out.write(ibytes)
            out.fd.sync()
        }
    }

    companion object {
        fun load(file: File): MeshData? {
            if (!file.exists() || file.length() < 40) return null
            return try {
                FileInputStream(file).use { input ->
                    val headBytes = ByteArray(40)
                    DataInputStream(input).readFully(headBytes)
                    val hb = ByteBuffer.wrap(headBytes).order(ByteOrder.LITTLE_ENDIAN)
                    val magic = ByteArray(4).also { hb.get(it) }
                    if (String(magic) != "HMST") return null
                    if (hb.int != 1) return null
                    val vCount = hb.int; val iCount = hb.int
                    val sourcePoints = hb.int; val usedPoints = hb.int
                    val coverage = hb.float; val avgQuality = hb.float
                    val isSufficient = hb.get().toInt() != 0
                    hb.position(hb.position() + 3)
                    if (vCount <= 0 || iCount <= 0 || vCount > 5_000_000 || iCount > 15_000_000) return null
                    if (file.length() != 40L + vCount * 40L + iCount * 4L) return null
                    val vBytes = ByteArray(vCount * 40); DataInputStream(input).readFully(vBytes)
                    val vData = ByteBuffer.allocateDirect(vCount * 40).order(ByteOrder.nativeOrder())
                    vData.put(vBytes); vData.flip()
                    val iBytes = ByteArray(iCount * 4); DataInputStream(input).readFully(iBytes)
                    val indices = IntArray(iCount)
                    ByteBuffer.wrap(iBytes).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer().get(indices)
                    var sumX = 0.0; var sumY = 0.0; var sumZ = 0.0
                    for (i in 0 until vCount) { val off = i * 40; sumX += vData.getFloat(off); sumY += vData.getFloat(off + 4); sumZ += vData.getFloat(off + 8) }
                    val center = floatArrayOf((sumX / vCount).toFloat(), (sumY / vCount).toFloat(), (sumZ / vCount).toFloat())
                    val dists = FloatArray(vCount) { i -> val off = i * 40; val dx = vData.getFloat(off) - center[0]; val dy = vData.getFloat(off + 4) - center[1]; val dz = vData.getFloat(off + 8) - center[2]; sqrt(dx * dx + dy * dy + dz * dz) }
                    dists.sort()
                    val radius = dists[(vCount * 0.9f).toInt().coerceIn(0, vCount - 1)].coerceAtLeast(1e-3f)
                    MeshData(vData, vCount, indices, center, radius, MeshQuality(sourcePoints, usedPoints, iCount / 3, coverage, avgQuality, isSufficient))
                }
            } catch (e: Throwable) { null }
        }
    }
}

data class MeshQuality(
    val sourcePoints: Int,
    val usedPoints: Int,
    val triangleCount: Int,
    val vertexCoverage: Float,
    val avgTriangleQuality: Float,
    val isSufficient: Boolean
)
EOF_MESHDATA

cat > "$DST/MeshBuilder.kt" <<'EOF_MESHBUILDER'
package io.github.foadsf.parallax.preview

import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.sqrt

object MeshBuilder {
    private const val K_NEIGHBORS = 10
    private const val MAX_EDGE_FACTOR = 3.0f
    private const val MIN_NORMAL_DOT = 0.5f
    private const val MIN_TRIANGLE_QUALITY = 0.05f
    private const val MIN_POINTS = 50
    private const val MAX_POINTS = 200_000
    private const val MAX_RAW = 2_000_000

    private class Pc(val positions: FloatArray, val normals: FloatArray, val colors: ByteArray) {
        val count: Int get() = positions.size / 3
    }

    fun build(plyFile: File): MeshData? = try { buildInternal(plyFile) } catch (t: Throwable) { null }

    private fun buildInternal(plyFile: File): MeshData? {
        if (!plyFile.exists() || plyFile.length() < 100) return null
        val pc = readPly(plyFile) ?: return null
        if (pc.count < MIN_POINTS) return null
        val medianNN = computeMedianNearestNeighbor(pc).coerceAtLeast(1e-4f)
        val maxEdge = medianNN * MAX_EDGE_FACTOR
        val maxEdge2 = maxEdge * maxEdge
        val grid = SpatialGrid(pc.positions, cellSize = medianNN * 1.5f)
        val triangles = HashSet<Long>(pc.count * 4)
        val usedVertices = BooleanArray(pc.count)
        val kIdx = IntArray(K_NEIGHBORS)
        val kDist = FloatArray(K_NEIGHBORS)
        for (i in 0 until pc.count) {
            val px = pc.positions[i * 3]; val py = pc.positions[i * 3 + 1]; val pz = pc.positions[i * 3 + 2]
            val nx = pc.normals[i * 3]; val ny = pc.normals[i * 3 + 1]; val nz = pc.normals[i * 3 + 2]
            val filled = selectKNearest(pc, grid, i, px, py, pz, maxEdge2, kIdx, kDist)
            for (a in 0 until filled) {
                val n1 = kIdx[a]
                if (!normalSimilar(pc, i, n1)) continue
                for (b in a + 1 until filled) {
                    val n2 = kIdx[b]
                    if (!normalSimilar(pc, i, n2)) continue
                    val key = tryTriangle(pc, i, n1, n2, maxEdge2, nx, ny, nz) ?: continue
                    if (triangles.add(key)) { usedVertices[i] = true; usedVertices[n1] = true; usedVertices[n2] = true }
                }
            }
        }
        if (triangles.size < 20) return null
        var qualitySum = 0.0; var qualityCount = 0
        for (packed in triangles) {
            val a = ((packed shr 40) and 0xFFFFF).toInt()
            val b = ((packed shr 20) and 0xFFFFF).toInt()
            val c = (packed and 0xFFFFF).toInt()
            qualitySum += triangleQuality(pc, a, b, c); qualityCount++
        }
        val avgQuality = if (qualityCount > 0) (qualitySum / qualityCount).toFloat() else 0f
        val usedCount = usedVertices.count { it }
        val coverage = usedCount.toFloat() / pc.count
        val sufficient = coverage >= 0.30f && avgQuality >= MIN_TRIANGLE_QUALITY && triangles.size >= 50
        val vData = ByteBuffer.allocateDirect(pc.count * 40).order(ByteOrder.nativeOrder())
        for (i in 0 until pc.count) {
            vData.putFloat(pc.positions[i * 3]); vData.putFloat(pc.positions[i * 3 + 1]); vData.putFloat(pc.positions[i * 3 + 2])
            vData.putFloat(pc.normals[i * 3]); vData.putFloat(pc.normals[i * 3 + 1]); vData.putFloat(pc.normals[i * 3 + 2])
            vData.putFloat((pc.colors[i * 3].toInt() and 0xFF) / 255f)
            vData.putFloat((pc.colors[i * 3 + 1].toInt() and 0xFF) / 255f)
            vData.putFloat((pc.colors[i * 3 + 2].toInt() and 0xFF) / 255f)
            vData.putFloat(0f)
        }
        vData.flip()
        val indices = IntArray(triangles.size * 3); var idx = 0
        for (packed in triangles) {
            indices[idx++] = ((packed shr 40) and 0xFFFFF).toInt()
            indices[idx++] = ((packed shr 20) and 0xFFFFF).toInt()
            indices[idx++] = (packed and 0xFFFFF).toInt()
        }
        val center = floatArrayOf(0f, 0f, 0f)
        for (i in 0 until pc.count) { center[0] += pc.positions[i * 3]; center[1] += pc.positions[i * 3 + 1]; center[2] += pc.positions[i * 3 + 2] }
        center[0] /= pc.count; center[1] /= pc.count; center[2] /= pc.count
        val dists = FloatArray(pc.count) { i ->
            val dx = pc.positions[i * 3] - center[0]; val dy = pc.positions[i * 3 + 1] - center[1]; val dz = pc.positions[i * 3 + 2] - center[2]
            sqrt(dx * dx + dy * dy + dz * dz)
        }
        dists.sort()
        val radius = dists[(pc.count * 0.9f).toInt().coerceIn(0, pc.count - 1)].coerceAtLeast(1e-3f)
        return MeshData(vData, pc.count, indices, center, radius,
            MeshQuality(pc.count, usedCount, triangles.size, coverage, avgQuality, sufficient))
    }

    private fun normalSimilar(pc: Pc, a: Int, b: Int): Boolean {
        val d = pc.normals[a * 3] * pc.normals[b * 3] + pc.normals[a * 3 + 1] * pc.normals[b * 3 + 1] + pc.normals[a * 3 + 2] * pc.normals[b * 3 + 2]
        return d >= MIN_NORMAL_DOT
    }

    private fun selectKNearest(pc: Pc, grid: SpatialGrid, self: Int, px: Float, py: Float, pz: Float, maxEdge2: Float, kIdx: IntArray, kDist: FloatArray): Int {
        val candidates = grid.queryNeighbors(px, py, pz, radius = sqrt(maxEdge2))
        var filled = 0
        for (cand in candidates) {
            if (cand == self) continue
            val dx = pc.positions[cand * 3] - px; val dy = pc.positions[cand * 3 + 1] - py; val dz = pc.positions[cand * 3 + 2] - pz
            val d2 = dx * dx + dy * dy + dz * dz
            if (d2 > maxEdge2) continue
            if (filled < K_NEIGHBORS) {
                kIdx[filled] = cand; kDist[filled] = d2; filled++
                var pos = filled - 1
                while (pos > 0 && kDist[pos] < kDist[pos - 1]) {
                    val td = kDist[pos]; kDist[pos] = kDist[pos - 1]; kDist[pos - 1] = td
                    val ti = kIdx[pos]; kIdx[pos] = kIdx[pos - 1]; kIdx[pos - 1] = ti
                    pos--
                }
            } else if (d2 < kDist[K_NEIGHBORS - 1]) {
                kIdx[K_NEIGHBORS - 1] = cand; kDist[K_NEIGHBORS - 1] = d2
                var pos = K_NEIGHBORS - 1
                while (pos > 0 && kDist[pos] < kDist[pos - 1]) {
                    val td = kDist[pos]; kDist[pos] = kDist[pos - 1]; kDist[pos - 1] = td
                    val ti = kIdx[pos]; kIdx[pos] = kIdx[pos - 1]; kIdx[pos - 1] = ti
                    pos--
                }
            }
        }
        return filled
    }

    private fun tryTriangle(pc: Pc, a: Int, b: Int, c: Int, maxEdge2: Float, nx: Float, ny: Float, nz: Float): Long? {
        val ax = pc.positions[a * 3]; val ay = pc.positions[a * 3 + 1]; val az = pc.positions[a * 3 + 2]
        val bx = pc.positions[b * 3]; val by = pc.positions[b * 3 + 1]; val bz = pc.positions[b * 3 + 2]
        val cx = pc.positions[c * 3]; val cy = pc.positions[c * 3 + 1]; val cz = pc.positions[c * 3 + 2]
        val abx = bx - ax; val aby = by - ay; val abz = bz - az
        val acx = cx - ax; val acy = cy - ay; val acz = cz - az
        val ab2 = abx * abx + aby * aby + abz * abzw
        val ac2 = acx * acx + acy * acy + acz * acz
        if (ab2 > maxEdge2 || ac2 > maxEdge2 || ab2 < 1e-12f || ac2 < 1e-12f) return null
        val bcx = cx - bx; val bcy = cy - by; val bcz = cz - bz
        val bc2 = bcx * bcx + bcy * bcy + bcz * bcz
        if (bc2 > maxEdge2 || bc2 < 1e-12f) return null
        val tx = aby * acz - abz * acy; val ty = abz * acx - abx * acz; val tz = abx * acy - aby * acx
        val tlen = sqrt(tx * tx + ty * ty + tz * tz)
        if (tlen < 1e-12f) return null
        val tnx = tx / tlen; val tny = ty / tlen; val tnz = tz / tlen
        val dot = abs(tnx * nx + tny * ny + tnz * nz)
        if (dot < MIN_NORMAL_DOT) return null
        val q = (4.0 * sqrt(3.0) * (tlen * 0.5)) / (ab2 + ac2 + bc2)
        if (q < MIN_TRIANGLE_QUALITY) return null
        var x = a; var y = b; var z = c
        if (x > y) { val t = x; x = y; y = t }
        if (y > z) { val t = y; y = z; z = t }
        if (x > y) { val t = x; x = y; y = t }
        return (x.toLong() shl 40) or (y.toLong() shl 20) or z.toLong()
    }

    private fun triangleQuality(pc: Pc, a: Int, b: Int, c: Int): Double {
        val ax = pc.positions[a * 3]; val ay = pc.positions[a * 3 + 1]; val az = pc.positions[a * 3 + 2]
        val bx = pc.positions[b * 3]; val by = pc.positions[b * 3 + 1]; val bz = pc.positions[b * 3 + 2]
        val cx = pc.positions[c * 3]; val cy = pc.positions[c * 3 + 1]; val cz = pc.positions[c * 3 + 2]
        val abx = bx - ax; val aby = by - ay; val abz = bz - az
        val acx = cx - ax; val acy = cy - ay; val acz = cz - az
        val bcx = cx - bx; val bcy = cy - by; val bcz = cz - bz
        val ab = (abx * abx + aby * aby + abz * abz).toDouble()
        val ac = (acx * acx + acy * acy + acz * acz).toDouble()
        val bc = (bcx * bcx + bcy * bcy + bcz * bcz).toDouble()
        val crx = aby * acz - abz * acy; val cry = abz * acx - abx * acz; val crz = abx * acy - aby * acx
        val area = 0.5 * sqrt(crx * crx + cry * cry + crz * crz)
        return (4.0 * sqrt(3.0) * area) / (ab + ac + bc + 1e-9)
    }

    private fun computeMedianNearestNeighbor(pc: Pc): Float {
        val bboxMin = floatArrayOf(Float.MAX_VALUE, Float.MAX_VALUE, Float.MAX_VALUE)
        val bboxMax = floatArrayOf(-Float.MAX_VALUE, -Float.MAX_VALUE, -Float.MAX_VALUE)
        for (i in 0 until pc.count) {
            val x = pc.positions[i * 3]; val y = pc.positions[i * 3 + 1]; val z = pc.positions[i * 3 + 2]
            if (x < bboxMin[0]) bboxMin[0] = x; if (x > bboxMax[0]) bboxMax[0] = x
            if (y < bboxMin[1]) bboxMin[1] = y; if (y > bboxMax[1]) bboxMax[1] = y
            if (z < bboxMin[2]) bboxMin[2] = z; if (z > bboxMax[2]) bboxMax[2] = z
        }
        val dx = bboxMax[0] - bboxMin[0]; val dy = bboxMax[1] - bboxMin[1]; val dz = bboxMax[2] - bboxMin[2]
        val diag = sqrt(dx * dx + dy * dy + dz * dz)
        val rough = (diag / Math.cbrt(pc.count.toDouble())).toFloat().coerceAtLeast(1e-4f)
        val grid = SpatialGrid(pc.positions, cellSize = rough * 2f)
        val sample = minOf(200, pc.count)
        val stride = maxOf(1, pc.count / sample)
        val dists = FloatArray(sample)
        var si = 0; var i = 0
        while (i < pc.count && si < sample) {
            val x = pc.positions[i * 3]; val y = pc.positions[i * 3 + 1]; val z = pc.positions[i * 3 + 2]
            val nb = grid.queryNeighbors(x, y, z, radius = rough * 4f)
            var best = Float.MAX_VALUE
            for (j in nb) {
                if (j == i) continue
                val ddx = pc.positions[j * 3] - x; val ddy = pc.positions[j * 3 + 1] - y; val ddz = pc.positions[j * 3 + 2] - z
                val d = ddx * ddx + ddy * ddy + ddz * ddz
                if (d < best) best = d
            }
            dists[si++] = if (best < Float.MAX_VALUE) sqrt(best) else rough
            i += stride
        }
        val sorted = dists.copyOf(si).sortedArray()
        return sorted[sorted.size / 2]
    }

    private fun readPly(file: File): Pc? {
        try {
            DataInputStream(BufferedInputStream(file.inputStream(), 1 shl 16)).use { input ->
                var n = 0; var headerLen = 0
                while (true) {
                    val line = StringBuilder()
                    while (true) {
                        val c = input.read()
                        if (c < 0 || c == '\n'.code) break
                        line.append(c.toChar())
                    }
                    headerLen += line.length + 1
                    val s = line.toString().trim()
                    if (s.startsWith("element vertex")) n = s.substring(15).trim().toIntOrNull() ?: 0
                    if (s == "end_header") break
                    if (headerLen > 8192) return null
                }
                if (n < MIN_POINTS) return null
                if (n > MAX_RAW) return null
                val stride = if (n > MAX_POINTS) ceil(n.toDouble() / MAX_POINTS).toInt() else 1
                val sampled = (n + stride - 1) / stride
                val raw = ByteArray(n * 27); input.readFully(raw)
                val bb = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN)
                val positions = FloatArray(sampled * 3); val normals = FloatArray(sampled * 3); val colors = ByteArray(sampled * 3)
                var outIdx = 0; var i = 0
                while (i < n && outIdx < sampled) {
                    val off = i * 27
                    positions[outIdx * 3] = bb.getFloat(off); positions[outIdx * 3 + 1] = bb.getFloat(off + 4); positions[outIdx * 3 + 2] = bb.getFloat(off + 8)
                    normals[outIdx * 3] = bb.getFloat(off + 12); normals[outIdx * 3 + 1] = bb.getFloat(off + 16); normals[outIdx * 3 + 2] = bb.getFloat(off + 20)
                    colors[outIdx * 3] = raw[off + 24]; colors[outIdx * 3 + 1] = raw[off + 25]; colors[outIdx * 3 + 2] = raw[off + 26]
                    outIdx++; i += stride
                }
                return Pc(positions, normals, colors)
            }
        } catch (t: Throwable) { return null }
    }

    private class SpatialGrid(positions: FloatArray, private val cellSize: Float) {
        private val map = HashMap<Long, IntList>()
        private val count = positions.size / 3
        init {
            for (i in 0 until count) {
                val key = key(floor(positions[i * 3] / cellSize).toInt(), floor(positions[i * 3 + 1] / cellSize).toInt(), floor(positions[i * 3 + 2] / cellSize).toInt())
                map.getOrPut(key) { IntList() }.add(i)
            }
        }
        private fun key(ix: Int, iy: Int, iz: Int): Long =
            ((ix.toLong() and 0x1FFFFF) shl 42) or ((iy.toLong() and 0x1FFFFF) shl 21) or (iz.toLong() and 0x1FFFFF)
        fun queryNeighbors(x: Float, y: Float, z: Float, radius: Float): IntArray {
            val cx = floor(x / cellSize).toInt(); val cy = floor(y / cellSize).toInt(); val cz = floor(z / cellSize).toInt()
            val range = ceil(radius / cellSize).toInt().coerceIn(1, 4)
            val result = IntList()
            for (dx in -range..range) for (dy in -range..range) for (dz in -range..range) {
                val list = map[key(cx + dx, cy + dy, cz + dz)] ?: continue
                for (k in 0 until list.size) result.add(list[k])
            }
            return result.toArray()
        }
    }

    private class IntList {
        private var data = IntArray(16); var size = 0; private set
        fun add(v: Int) { if (size == data.size) data = data.copyOf(data.size * 2); data[size++] = v }
        operator fun get(i: Int) = data[i]
        fun toArray(): IntArray = data.copyOf(size)
    }
}
EOF_MESHBUILDER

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
        var tx = upHint[0] - d * n[0]; var ty = upHint[1] - d * n[1]; var tz = upHint[2] - d * n[2]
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
        bitangent = floatArrayOf(n[1] * uz - n[2] * uy, n[2] * ux - n[0] * uz, n[0] * uy - n[1] * ux)
    }
}
EOF_DECAL

cat > "$DST/MeshCamera.kt" <<'EOF_MESHCAMERA'
package io.github.foadsf.parallax.preview

import android.opengl.Matrix

class MeshCamera {
    @Volatile var target = floatArrayOf(0f, 0f, 0f)
    @Volatile var distance = 1.0f
    @Volatile var azimuth = 0f
    @Volatile var elevation = 0f
    var fov = 45f; var near = 0.01f; var far = 50f
    private val view = FloatArray(16); private val proj = FloatArray(16); private val vp = FloatArray(16)

    fun eye(): FloatArray {
        val az = Math.toRadians(azimuth.toDouble()).toFloat()
        val el = Math.toRadians(elevation.toDouble()).toFloat()
        val ce = kotlin.math.cos(el.toDouble()).toFloat(); val se = kotlin.math.sin(el.toDouble()).toFloat()
        val ca = kotlin.math.cos(az.toDouble()).toFloat(); val sa = kotlin.math.sin(az.toDouble()).toFloat()
        val t = target
        return floatArrayOf(t[0] + distance * ce * sa, t[1] + distance * se, t[2] + distance * ce * ca)
    }

    fun getViewProjection(aspect: Float): FloatArray {
        val e = eye(); val t = target
        Matrix.setLookAtM(view, 0, e[0], e[1], e[2], t[0], t[1], t[2], 0f, 1f, 0f)
        Matrix.perspectiveM(proj, 0, fov, aspect, near, far)
        Matrix.multiplyMM(vp, 0, proj, 0, view, 0)
        return vp
    }

    fun upVector(): FloatArray {
        val e = eye(); val t = target
        val fx = t[0] - e[0]; val fy = t[1] - e[1]; val fz = t[2] - e[2]
        val fl = kotlin.math.sqrt(fx * fx + fy * fy + fz * fz).coerceAtLeast(1e-9f)
        val nfx = fx / fl; val nfy = fy / fl; val nfz = fz / fl
        val rx = nfy * 0f - nfz * 0f; val ry = nfz * 0f - nfx * 1f; val rz = nfx * 0f - nfy * 0f
        val rl = kotlin.math.sqrt(rx * rx + ry * ry + rz * rz).coerceAtLeast(1e-6f)
        val nrx = rx / rl; val nry = ry / rl; val nrz = rz / rl
        val ux = nry * nfz - nrz * nfy; val uy = nrz * nfx - nrx * nfz; val uz = nrx * nfy - nry * nfx
        val ul = kotlin.math.sqrt(ux * ux + uy * uy + uz * uz).coerceAtLeast(1e-6f)
        return floatArrayOf(ux / ul, uy / ul, uz / ul)
    }
}
EOF_MESHCAMERA

cat > "$DST/MeshSceneState.kt" <<'EOF_SCENESTATE'
package io.github.foadsf.parallax.preview

import java.util.concurrent.CopyOnWriteArrayList

class MeshSceneState {
    @Volatile var mesh: MeshData? = null
    val camera = MeshCamera()
    val decals: CopyOnWriteArrayList<TattooDecal> = CopyOnWriteArrayList()
    @Volatile var viewportWidth = 1
    @Volatile var viewportHeight = 1

    fun findNearestVertexToScreenTap(ndcX: Float, ndcY: Float, aspect: Float): Int {
        val m = mesh ?: return -1
        val vp = camera.getViewProjection(aspect)
        val inv = FloatArray(16)
        android.opengl.Matrix.invertM(inv, 0, vp, 0)
        val nearW = mulMat4Vec4(inv, floatArrayOf(ndcX, ndcY, -1f, 1f))
        val farW = mulMat4Vec4(inv, floatArrayOf(ndcX, ndcY, 1f, 1f))
        if (kotlin.math.abs(nearW[3]) < 1e-9f || kotlin.math.abs(farW[3]) < 1e-9f) return -1
        val ox = nearW[0] / nearW[3]; val oy = nearW[1] / nearW[3]; val oz = nearW[2] / nearW[3]
        var dx = farW[0] / farW[3] - ox; var dy = farW[1] / farW[3] - oy; var dz = farW[2] / farW[3] - oz
        val dl = kotlin.math.sqrt(dx * dx + dy * dy + dz * dz)
        if (dl < 1e-9f) return -1
        dx /= dl; dy /= dl; dz /= dl
        var bestIdx = -1; var bestD2 = Float.MAX_VALUE
        val vd = m.vertexData; val count = m.vertexCount
        for (i in 0 until count) {
            val off = i * 40
            val vx = vd.getFloat(off) - ox; val vy = vd.getFloat(off + 4) - oy; val vz = vd.getFloat(off + 8) - oz
            val proj = vx * dx + vy * dy + vz * dz
            if (proj < 0.01f) continue
            val px = vx - proj * dx; val py = vy - proj * dy; val pz = vz - proj * dz
            val d2 = px * px + py * py + pz * pz
            if (d2 < bestD2) { bestD2 = d2; bestIdx = i }
        }
        if (bestIdx < 0) return -1
        val tolerance = m.radius * 0.05f
        return if (kotlin.math.sqrt(bestD2) <= tolerance) bestIdx else -1
    }

    private fun mulMat4Vec4(m: FloatArray, v: FloatArray): FloatArray {
        val out = FloatArray(4)
        for (row in 0..3) out[row] = m[row] * v[0] + m[4 + row] * v[1] + m[8 + row] * v[2] + m[12 + row] * v[3]
        return out
    }
}
EOF_SCENESTATE

cat > "$DST/MeshSurfaceView.kt" <<'EOF_SURFACEVIEW'
package io.github.foadsf.parallax.preview

import android.annotation.SuppressLint
import android.content.Context
import android.opengl.GLSurfaceView
import android.view.MotionEvent
import kotlin.math.hypot

@SuppressLint("ViewConstructor")
class MeshSurfaceView(context: Context, private val state: MeshSceneState) : GLSurfaceView(context) {
    var onTap: ((Float, Float) -> Unit)? = null
    private var rendererAttached = false
    private var lastX = 0f; private var lastY = 0f; private var lastDist = 0f
    private var downX = 0f; private var downY = 0f; private var downTime = 0L
    private var mode = 0

    init {
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 8, 24, 0)
        renderMode = RENDERMODE_CONTINUOUSLY
        preserveEGLContextOnPause = true
    }

    fun attachRenderer(renderer: MeshRenderer) {
        if (rendererAttached) return
        rendererAttached = true
        setRenderer(renderer)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { lastX = event.x; lastY = event.y; downX = event.x; downY = event.y; downTime = event.eventTime; mode = 1 }
            MotionEvent.ACTION_POINTER_DOWN -> { if (event.pointerCount >= 2) { lastDist = dist(event); mode = 2 } }
            MotionEvent.ACTION_MOVE -> {
                if (mode == 1 && event.pointerCount == 1) {
                    val dx = event.x - lastX; val dy = event.y - lastY
                    state.camera.azimuth -= dx * 0.3f
                    state.camera.elevation = (state.camera.elevation + dy * 0.3f).coerceIn(-85f, 85f)
                    lastX = event.x; lastY = event.y
                } else if (mode == 2 && event.pointerCount >= 2) {
                    val d = dist(event)
                    if (lastDist > 0f && d > 0f) state.camera.distance = (state.camera.distance * (lastDist / d)).coerceIn(0.05f, 50f)
                    lastDist = d
                }
            }
            MotionEvent.ACTION_UP -> {
                val dt = event.eventTime - downTime
                val moved = hypot(event.x - downX, event.y - downY)
                if (mode == 1 && dt < 250 && moved < 20f) {
                    val w = width.coerceAtLeast(1); val h = height.coerceAtLeast(1)
                    onTap?.invoke((event.x / w) * 2f - 1f, 1f - (event.y / h) * 2f)
                }
                mode = 0
            }
            MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_UP -> mode = 0
        }
        return true
    }

    private fun dist(e: MotionEvent): Float {
        val dx = e.getX(0) - e.getX(1); val dy = e.getY(0) - e.getY(1)
        return hypot(dx, dy)
    }
}
EOF_SURFACEVIEW

cat > "$DST/MeshRenderer.kt" <<'EOF_MESHRENDERER'
package io.github.foadsf.parallax.preview

import android.graphics.Bitmap
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.opengl.GLUtils
import android.opengl.Matrix
import java.nio.ByteBuffer
import java.nio.ByteOrder
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

class MeshRenderer(private val state: MeshSceneState) : GLSurfaceView.Renderer {
    @Volatile var surfaceReady: Boolean = false; private set
    private var meshProgram = 0; private var decalProgram = 0
    private var uMVP = 0; private var uModel = 0; private var uNormal = 0
    private var uLight = 0; private var uCam = 0
    private var uDMVP = 0; private var uDModel = 0; private var uDNormal = 0; private var uDLight = 0
    private var uDTex = 0; private var uDPos = 0; private var uDNormalV = 0
    private var uDTangent = 0; private var uDBitangent = 0
    private var uDSize = 0; private var uDRot = 0; private var uDOpacity = 0
    private var vbo = 0; private var ibo = 0; private var indexCount = 0
    private var meshUploaded = false

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        GLES30.glClearColor(0.043f, 0.051f, 0.063f, 1f)
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)
        GLES30.glDisable(GLES30.GL_CULL_FACE)
        meshProgram = compile(MESH_VS, MESH_FS)
        decalProgram = compile(DECAL_VS, DECAL_FS)
        uMVP = GLES30.glGetUniformLocation(meshProgram, "uMVP")
        uModel = GLES30.glGetUniformLocation(meshProgram, "uModel")
        uNormal = GLES30.glGetUniformLocation(meshProgram, "uNormalMatrix")
        uLight = GLES30.glGetUniformLocation(meshProgram, "uLightDir")
        uCam = GLES30.glGetUniformLocation(meshProgram, "uCameraPos")
        uDMVP = GLES30.glGetUniformLocation(decalProgram, "uMVP")
        uDModel = GLES30.glGetUniformLocation(decalProgram, "uModel")
        uDNormal = GLES30.glGetUniformLocation(decalProgram, "uNormalMatrix")
        uDLight = GLES30.glGetUniformLocation(decalProgram, "uLightDir")
        uDTex = GLES30.glGetUniformLocation(decalProgram, "uTattoo")
        uDPos = GLES30.glGetUniformLocation(decalProgram, "uDecalPos")
        uDNormalV = GLES30.glGetUniformLocation(decalProgram, "uDecalNormal")
        uDTangent = GLES30.glGetUniformLocation(decalProgram, "uDecalTangent")
        uDBitangent = GLES30.glGetUniformLocation(decalProgram, "uDecalBitangent")
        uDSize = GLES30.glGetUniformLocation(decalProgram, "uDecalSize")
        uDRot = GLES30.glGetUniformLocation(decalProgram, "uDecalRotation")
        uDOpacity = GLES30.glGetUniformLocation(decalProgram, "uDecalOpacity")
        state.decals.forEach { it.glTextureId = 0 }
        meshUploaded = false
        surfaceReady = true
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        GLES30.glViewport(0, 0, width, height)
        state.viewportWidth = width; state.viewportHeight = height
    }

    override fun onDrawFrame(gl: GL10?) {
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
        val mesh = state.mesh ?: return
        if (!meshUploaded) uploadMesh(mesh)
        val aspect = state.viewportWidth.toFloat() / state.viewportHeight.toFloat().coerceAtLeast(1f)
        val vp = state.camera.getViewProjection(aspect)
        val model = FloatArray(16).also { Matrix.setIdentityM(it, 0) }
        val mvp = FloatArray(16).also { Matrix.multiplyMM(it, 0, vp, 0, model, 0) }
        val nrm = FloatArray(16).also { Matrix.invertM(it, 0, model, 0); Matrix.transposeM(it, 0, it, 0) }
        val eye = state.camera.eye()
        val lightDir = floatArrayOf(0.4f, 0.9f, 0.5f)
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glUseProgram(meshProgram)
        GLES30.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
        GLES30.glUniformMatrix4fv(uModel, 1, false, model, 0)
        GLES30.glUniformMatrix4fv(uNormal, 1, false, nrm, 0)
        GLES30.glUniform3f(uLight, lightDir[0], lightDir[1], lightDir[2])
        GLES30.glUniform3f(uCam, eye[0], eye[1], eye[2])
        bindMesh()
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, indexCount, GLES30.GL_UNSIGNED_INT, 0)
        for (decal in state.decals) {
            if (!decal.visible || decal.opacity <= 0.01f) continue
            drawDecal(decal, mvp, model, nrm, lightDir)
        }
    }

    private fun drawDecal(decal: TattooDecal, mvp: FloatArray, model: FloatArray, nrm: FloatArray, lightDir: FloatArray) {
        if (decal.glTextureId == 0) {
            val bmp = decal.bitmap ?: return
            decal.glTextureId = uploadTexture(bmp)
        }
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)
        GLES30.glDepthFunc(GLES30.GL_LEQUAL)
        GLES30.glDepthMask(false)
        GLES30.glEnable(GLES30.GL_POLYGON_OFFSET_FILL)
        GLES30.glPolygonOffset(-1.5f, -1.5f)
        GLES30.glUseProgram(decalProgram)
        GLES30.glUniformMatrix4fv(uDMVP, 1, false, mvp, 0)
        GLES30.glUniformMatrix4fv(uDModel, 1, false, model, 0)
        GLES30.glUniformMatrix4fv(uDNormal, 1, false, nrm, 0)
        GLES30.glUniform3f(uDLight, lightDir[0], lightDir[1], lightDir[2])
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, decal.glTextureId)
        GLES30.glUniform1i(uDTex, 0)
        GLES30.glUniform3f(uDPos, decal.position[0], decal.position[1], decal.position[2])
        GLES30.glUniform3f(uDNormalV, decal.normal[0], decal.normal[1], decal.normal[2])
        GLES30.glUniform3f(uDTangent, decal.tangent[0], decal.tangent[1], decal.tangent[2])
        GLES30.glUniform3f(uDBitangent, decal.bitangent[0], decal.bitangent[1], decal.bitangent[2])
        GLES30.glUniform1f(uDSize, decal.size * decal.scaleMultiplier)
        GLES30.glUniform1f(uDRot, decal.rotation)
        GLES30.glUniform1f(uDOpacity, decal.opacity)
        bindMesh()
        GLES30.glDrawElements(GLES30.GL_TRIANGLES, indexCount, GLES30.GL_UNSIGNED_INT, 0)
        GLES30.glDisable(GLES30.GL_POLYGON_OFFSET_FILL)
        GLES30.glDepthMask(true)
        GLES30.glDepthFunc(GLES30.GL_LESS)
        GLES30.glDisable(GLES30.GL_BLEND)
    }

    private fun uploadTexture(bitmap: Bitmap): Int {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, ids[0])
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
        return ids[0]
    }

    private fun uploadMesh(mesh: MeshData) {
        val bufs = IntArray(2)
        GLES30.glGenBuffers(2, bufs, 0)
        vbo = bufs[0]; ibo = bufs[1]
        mesh.vertexData.rewind()
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, mesh.vertexCount * 40, mesh.vertexData, GLES30.GL_STATIC_DRAW)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, mesh.indices.size * 4, mesh.indexBuffer(), GLES30.GL_STATIC_DRAW)
        indexCount = mesh.indices.size
        meshUploaded = true
    }

    private fun bindMesh() {
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
        GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES30.glEnableVertexAttribArray(0); GLES30.glVertexAttribPointer(0, 3, GLES30.GL_FLOAT, false, 40, 0)
        GLES30.glEnableVertexAttribArray(1); GLES30.glVertexAttribPointer(1, 3, GLES30.GL_FLOAT, false, 40, 12)
        GLES30.glEnableVertexAttribArray(2); GLES30.glVertexAttribPointer(2, 3, GLES30.GL_FLOAT, false, 40, 24)
    }

    fun renderToBitmap(outW: Int, outH: Int, transparent: Boolean = false): Bitmap {
        val fb = IntArray(1); val tex = IntArray(1)
        GLES30.glGenFramebuffers(1, fb, 0)
        GLES30.glGenTextures(1, tex, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, tex[0])
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA, outW, outH, 0, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, null)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, fb[0])
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, tex[0], 0)
        val st = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        if (st != GLES30.GL_FRAMEBUFFER_COMPLETE) {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glDeleteFramebuffers(1, fb, 0); GLES30.glDeleteTextures(1, tex, 0)
            throw RuntimeException("FBO incomplete: 0x${st.toString(16)}")
        }
        val oldClear = FloatArray(4)
        GLES30.glGetFloatv(GLES30.GL_COLOR_CLEAR_VALUE, oldClear, 0)
        if (transparent) GLES30.glClearColor(0f, 0f, 0f, 0f)
        val oldW = state.viewportWidth; val oldH = state.viewportHeight
        onSurfaceChanged(null, outW, outH)
        onDrawFrame(null)
        GLES30.glFinish()
        GLES30.glClearColor(oldClear[0], oldClear[1], oldClear[2], oldClear[3])
        val buf = ByteBuffer.allocateDirect(outW * outH * 4).order(ByteOrder.nativeOrder())
        GLES30.glReadPixels(0, 0, outW, outH, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buf)
        buf.rewind()
        val pixels = IntArray(outW * outH)
        val bufInts = buf.order(ByteOrder.nativeOrder()).asIntBuffer()
        val row = IntArray(outW)
        for (y in 0 until outH) {
            val srcRow = outH - 1 - y
            bufInts.position(srcRow * outW); bufInts.get(row)
            val base = y * outW
            for (x in 0 until outW) {
                val rgba = row[x]
                val r = rgba and 0xFF; val g = (rgba shr 8) and 0xFF; val b = (rgba shr 16) and 0xFF; val a = (rgba shr 24) and 0xFF
                pixels[base + x] = (a shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        val out = Bitmap.createBitmap(pixels, outW, outH, Bitmap.Config.ARGB_8888)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glDeleteFramebuffers(1, fb, 0); GLES30.glDeleteTextures(1, tex, 0)
        onSurfaceChanged(null, oldW, oldH)
        return out
    }

    private fun compile(vs: String, fs: String): Int {
        val v = compileShader(GLES30.GL_VERTEX_SHADER, vs)
        val f = compileShader(GLES30.GL_FRAGMENT_SHADER, fs)
        val prog = GLES30.glCreateProgram()
        GLES30.glAttachShader(prog, v); GLES30.glAttachShader(prog, f)
        GLES30.glLinkProgram(prog)
        val st = IntArray(1)
        GLES30.glGetProgramiv(prog, GLES30.GL_LINK_STATUS, st, 0)
        if (st[0] == 0) {
            val log = GLES30.glGetProgramInfoLog(prog) ?: "(no log)"
            GLES30.glDeleteProgram(prog); GLES30.glDeleteShader(v); GLES30.glDeleteShader(f)
            throw RuntimeException("Program link failed: $log")
        }
        GLES30.glDeleteShader(v); GLES30.glDeleteShader(f)
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val s = GLES30.glCreateShader(type)
        GLES30.glShaderSource(s, src); GLES30.glCompileShader(s)
        val st = IntArray(1)
        GLES30.glGetShaderiv(s, GLES30.GL_COMPILE_STATUS, st, 0)
        if (st[0] == 0) {
            val log = GLES30.glGetShaderInfoLog(s) ?: "(no log)"
            GLES30.glDeleteShader(s)
            throw RuntimeException("Shader compile failed: $log")
        }
        return s
    }

    companion object {
        private const val MESH_VS = """#version 300 es
            layout(location=0) in vec3 aPos;
            layout(location=1) in vec3 aNormal;
            layout(location=2) in vec3 aColor;
            uniform mat4 uMVP;
            uniform mat4 uModel;
            uniform mat4 uNormalMatrix;
            out vec3 vWorldPos; out vec3 vNormal; out vec3 vColor;
            void main() {
                vWorldPos = (uModel * vec4(aPos, 1.0)).xyz;
                vNormal = normalize((uNormalMatrix * vec4(aNormal, 0.0)).xyz);
                vColor = aColor;
                gl_Position = uMVP * vec4(aPos, 1.0);
            }"""
        private const val MESH_FS = """#version 300 es
            precision highp float;
            in vec3 vWorldPos; in vec3 vNormal; in vec3 vColor;
            uniform vec3 uLightDir; uniform vec3 uCameraPos;
            out vec4 fragColor;
            void main() {
                vec3 N = normalize(vNormal); vec3 L = normalize(uLightDir);
                float diff = abs(dot(N, L));
                vec3 V = normalize(uCameraPos - vWorldPos);
                vec3 H = normalize(L + V);
                float spec = pow(abs(dot(N, H)), 32.0);
                vec3 color = vColor * (0.35 + 0.65 * diff) + vec3(0.06) * spec;
                fragColor = vec4(color, 1.0);
            }"""
        private const val DECAL_VS = """#version 300 es
            layout(location=0) in vec3 aPos;
            layout(location=1) in vec3 aNormal;
            layout(location=2) in vec3 aColor;
            uniform mat4 uMVP;
            uniform mat4 uModel;
            uniform mat4 uNormalMatrix;
            out vec3 vWorldPos; out vec3 vNormal;
            void main() {
                vWorldPos = (uModel * vec4(aPos, 1.0)).xyz;
                vNormal = normalize((uNormalMatrix * vec4(aNormal, 0.0)).xyz);
                gl_Position = uMVP * vec4(aPos, 1.0);
            }"""
        private const val DECAL_FS = """#version 300 es
            precision highp float;
            in vec3 vWorldPos; in vec3 vNormal;
            uniform vec3 uLightDir;
            uniform sampler2D uTattoo;
            uniform vec3 uDecalPos; uniform vec3 uDecalNormal;
            uniform vec3 uDecalTangent; uniform vec3 uDecalBitangent;
            uniform float uDecalSize; uniform float uDecalRotation; uniform float uDecalOpacity;
            out vec4 fragColor;
            void main() {
                vec3 d = vWorldPos - uDecalPos;
                float sideDist = abs(dot(d, uDecalNormal));
                if (sideDist > uDecalSize * 0.6) discard;
                vec2 local = vec2(dot(d, uDecalTangent), dot(d, uDecalBitangent));
                float c = cos(uDecalRotation); float s = sin(uDecalRotation);
                vec2 rot = vec2(c * local.x - s * local.y, s * local.x + c * local.y);
                vec2 uv = rot / (2.0 * uDecalSize) + 0.5;
                if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) discard;
                vec4 t = texture(uTattoo, uv);
                if (t.a < 0.02) discard;
                vec3 N = normalize(vNormal); vec3 L = normalize(uLightDir);
                float diff = abs(dot(N, L));
                vec3 lit = t.rgb * (0.45 + 0.55 * diff);
                fragColor = vec4(lit, t.a * uDecalOpacity);
            }"""
    }
}
EOF_MESHRENDERER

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
    val id: Int, val source: String, val name: String, val style: String,
    val position: FloatArray, val normal: FloatArray,
    val size: Float, val rotation: Float, val scaleMultiplier: Float, val opacity: Float, val visible: Boolean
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
                o.put("id", d.id); o.put("source", src); o.put("name", d.sourceName); o.put("style", d.style)
                o.put("px", d.position[0].toDouble()); o.put("py", d.position[1].toDouble()); o.put("pz", d.position[2].toDouble())
                o.put("nx", d.normal[0].toDouble()); o.put("ny", d.normal[1].toDouble()); o.put("nz", d.normal[2].toDouble())
                o.put("size", d.size.toDouble()); o.put("rot", d.rotation.toDouble())
                o.put("scale", d.scaleMultiplier.toDouble()); o.put("opacity", d.opacity.toDouble()); o.put("visible", d.visible)
                arr.put(o)
            }
            val root = JSONObject(); root.put("version", VERSION); root.put("decals", arr)
            File(scanDir, FILE_NAME).writeText(root.toString())
        } catch (_: Throwable) {}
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
                out.add(SavedDecal(
                    o.getInt("id"), srcFile.absolutePath, o.optString("name", ""), o.optString("style", ""),
                    floatArrayOf(o.getDouble("px").toFloat(), o.getDouble("py").toFloat(), o.getDouble("pz").toFloat()),
                    floatArrayOf(o.getDouble("nx").toFloat(), o.getDouble("ny").toFloat(), o.getDouble("nz").toFloat()),
                    o.getDouble("size").toFloat(), o.getDouble("rot").toFloat(), o.getDouble("scale").toFloat(),
                    o.getDouble("opacity").toFloat(), o.optBoolean("visible", true)
                ))
            }
            out
        } catch (_: Throwable) { emptyList() }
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
        val w = source.width; val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)
        for (i in pixels.indices) {
            val p = pixels[i]
            val r = (p shr 16) and 0xFF; val g = (p shr 8) and 0xFF; val b = p and 0xFF
            val lum = (0.299 * r + 0.587 * g + 0.114 * b).toInt()
            pixels[i] = if (lum < threshold) Color.BLACK else Color.WHITE
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        return out
    }

    fun removeWhiteBackground(source: Bitmap, tolerance: Int = 30): Bitmap {
        val w = source.width; val h = source.height
        val pixels = IntArray(w * h)
        source.getPixels(pixels, 0, w, 0, 0, w, h)
        val cutoff = 255 - tolerance
        for (i in pixels.indices) {
            val p = pixels[i]
            val r = (p shr 16) and 0xFF; val g = (p shr 8) and 0xFF; val b = p and 0xFF
            if (r > cutoff && g > cutoff && b > cutoff) pixels[i] = p and 0x00FFFFFF
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        return out
    }

    fun exportA4(context: Context, design: Bitmap, name: String): File {
        val page = Bitmap.createBitmap(A4_W, A4_H, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(page); canvas.drawColor(Color.WHITE)
        val availW = A4_W - 2 * MARGIN_PX; val availH = A4_H - 2 * MARGIN_PX
        val scale = minOf(availW.toFloat() / design.width, availH.toFloat() / design.height)
        val tw = (design.width * scale).toInt().coerceAtLeast(1); val th = (design.height * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(design, tw, th, true)
        canvas.drawBitmap(scaled, ((A4_W - tw) / 2).toFloat(), ((A4_H - th) / 2).toFloat(),
            Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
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

cat > "$DST/PhotoTattooPreviewScreen.kt" <<'EOF_PHOTO'
package io.github.foadsf.parallax.preview

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.net.Uri
import android.view.View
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

private val PCharcoal = Color(0xFF0B0D10)
private val PCard = Color(0xFF15181D)
private val PGold = Color(0xFFE6B85C)
private val PText = Color(0xFFE8EAED)

private class PhotoPreviewView(ctx: Context) : View(ctx) {
    var base: Bitmap? = null
    var tattoo: Bitmap? = null
    var tattooX = 0.5f
    var tattooY = 0.5f
    var tattooScale = 0.3f
    var tattooRot = 0f
    var tattooOpacity = 0.85f

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val b = base ?: return
        val viewRatio = width.toFloat() / height
        val bmpRatio = b.width.toFloat() / b.height
        val dw: Float; val dh: Float
        if (viewRatio > bmpRatio) { dh = height.toFloat(); dw = height * bmpRatio }
        else { dw = width.toFloat(); dh = width / bmpRatio }
        val ox = (width - dw) / 2f
        val oy = (height - dh) / 2f
        canvas.drawBitmap(b, null, android.graphics.RectF(ox, oy, ox + dw, oy + dh), null)
        tattoo?.let { t ->
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            paint.alpha = (tattooOpacity * 255).toInt()
            val cx = ox + dw * tattooX
            val cy = oy + dh * tattooY
            val scaleBase = dw / b.width
            val tScale = tattooScale * b.width / t.width
            val m = Matrix()
            m.postTranslate(-t.width / 2f, -t.height / 2f)
            m.postScale(tScale * scaleBase, tScale * scaleBase)
            m.postRotate(Math.toDegrees(tattooRot.toDouble()).toFloat())
            m.postTranslate(cx, cy)
            canvas.drawBitmap(t, m, paint)
        }
    }
}

@Composable
fun PhotoTattooPreviewScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var basePhoto by remember { mutableStateOf<Bitmap?>(null) }
    var tattoo by remember { mutableStateOf<Bitmap?>(null) }
    var tattooX by remember { mutableStateOf(0.5f) }
    var tattooY by remember { mutableStateOf(0.5f) }
    var tattooScale by remember { mutableStateOf(0.3f) }
    var tattooRot by remember { mutableStateOf(0f) }
    var tattooOpacity by remember { mutableStateOf(0.85f) }
    var viewRef by remember { mutableStateOf<PhotoPreviewView?>(null) }

    BackHandler { onBack() }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val bmp = withContext(Dispatchers.IO) { decodeBitmapPhoto(context, uri, 2048) }
            if (bmp != null) { basePhoto = bmp; viewRef?.base = bmp; viewRef?.invalidate() }
            else Toast.makeText(context, "Cannot decode photo", Toast.LENGTH_LONG).show()
        }
    }
    val tattooPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val bmp = withContext(Dispatchers.IO) { decodeBitmapPhoto(context, uri, 1024) }
            if (bmp != null) { tattoo = bmp; viewRef?.tattoo = bmp; viewRef?.invalidate() }
            else Toast.makeText(context, "Cannot decode tattoo", Toast.LENGTH_LONG).show()
        }
    }

    Box(Modifier.fillMaxSize().background(PCharcoal)) {
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(48.dp).background(PCard, RoundedCornerShape(50)).clickable { onBack() }, contentAlignment = Alignment.Center) {
                    GlyphIcon(Glyph.Back, PText)
                }
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text("2D PHOTO", color = PGold, fontSize = 15.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                    Text("Photo + tattoo overlay · works in any light", color = PText.copy(alpha = 0.55f), fontSize = 11.sp)
                }
            }

            Box(Modifier.fillMaxWidth().weight(1f).padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                AndroidView(
                    modifier = Modifier.fillMaxSize(),
                    factory = { ctx -> PhotoPreviewView(ctx).also { v -> viewRef = v } },
                    update = { v -> v.invalidate() }
                )
                if (basePhoto == null) {
                    Text("Pick a photo to start", color = PText.copy(alpha = 0.5f), fontSize = 14.sp)
                }
            }

            Column(Modifier.fillMaxWidth().background(PCard).padding(16.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { photoPicker.launch("image/*") },
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = PGold, contentColor = PCharcoal)
                    ) { Text("PHOTO", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                    Button(
                        onClick = { tattooPicker.launch("image/*") },
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF9E7F28), contentColor = PText)
                    ) { Text("TATTOO", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                    OutlinedButton(
                        onClick = {
                            val b = basePhoto; val t = tattoo
                            if (b == null || t == null) {
                                Toast.makeText(context, "Need photo + tattoo", Toast.LENGTH_SHORT).show()
                                return@OutlinedButton
                            }
                            scope.launch {
                                val outFile = withContext(Dispatchers.IO) {
                                    val combined = combinePhotoTattoo(b, t, tattooX, tattooY, tattooScale, tattooRot, tattooOpacity)
                                    val f = File(context.getExternalFilesDir(null), "photo_tattoo_${System.currentTimeMillis()}.png")
                                    FileOutputStream(f).use { combined.compress(Bitmap.CompressFormat.PNG, 100, it) }
                                    combined.recycle()
                                    f
                                }
                                Toast.makeText(context, "Saved: ${outFile.absolutePath}", Toast.LENGTH_LONG).show()
                            }
                        },
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(10.dp),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = PGold)
                    ) { Text("EXPORT", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                }
                if (tattoo != null) {
                    Spacer(Modifier.height(12.dp))
                    SliderRow2("X", tattooX, 0f..1f) { tattooX = it; viewRef?.tattooX = it; viewRef?.invalidate() }
                    SliderRow2("Y", tattooY, 0f..1f) { tattooY = it; viewRef?.tattooY = it; viewRef?.invalidate() }
                    SliderRow2("Size", tattooScale, 0.05f..1f) { tattooScale = it; viewRef?.tattooScale = it; viewRef?.invalidate() }
                    SliderRow2("Rot", tattooRot, -3.14f..3.14f) { tattooRot = it; viewRef?.tattooRot = it; viewRef?.invalidate() }
                    SliderRow2("Alpha", tattooOpacity, 0.2f..1f) { tattooOpacity = it; viewRef?.tattooOpacity = it; viewRef?.invalidate() }
                }
            }
        }
    }
}

@Composable
private fun SliderRow2(label: String, value: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = PText.copy(alpha = 0.7f), fontSize = 11.sp, modifier = Modifier.width(48.dp))
        Slider(
            value = value, onValueChange = onChange, valueRange = range,
            modifier = Modifier.weight(1f),
            colors = SliderDefaults.colors(thumbColor = PGold, activeTrackColor = PGold, inactiveTrackColor = Color(0xFF9E7F28).copy(alpha = 0.3f))
        )
    }
}

private fun combinePhotoTattoo(base: Bitmap, tattoo: Bitmap, x: Float, y: Float, scale: Float, rot: Float, opacity: Float): Bitmap {
    val result = Bitmap.createBitmap(base.width, base.height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(result)
    canvas.drawBitmap(base, 0f, 0f, null)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    paint.alpha = (opacity * 255).toInt()
    val cx = base.width * x
    val cy = base.height * y
    val tScale = scale * base.width / tattoo.width
    val m = Matrix()
    m.postTranslate(-tattoo.width / 2f, -tattoo.height / 2f)
    m.postScale(tScale, tScale)
    m.postRotate(Math.toDegrees(rot.toDouble()).toFloat())
    m.postTranslate(cx, cy)
    canvas.drawBitmap(tattoo, m, paint)
    return result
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
EOF_PHOTO

cat > "$DST/TattooPreviewScreen.kt" <<'EOF_TATTOOSCREEN'
package io.github.foadsf.parallax.preview

import android.content.Context
import android.content.Intent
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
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
    var showLibrary by remember { mutableStateOf(false) }
    var showExportMenu by remember { mutableStateOf(false) }

    val denseKey = try { if (scan.dense.exists()) "${scan.dense.lastModified()}_${scan.dense.length()}" else "missing" } catch (_: Throwable) { "missing" }

    fun saveNow() { runCatching { ProjectStorage.save(scan.dir, state.decals.toList()) } }

    LaunchedEffect(scan.dir, denseKey) {
        loadState = LoadState.Loading
        val result = try {
            withContext(Dispatchers.IO) {
                try {
                    val report = scan.reportJson() ?: return@withContext LoadState.Error("No reconstruction report for this scan. Run reconstruction first.")
                    if (!report.optBoolean("ok")) return@withContext LoadState.Error("Scan has not been reconstructed yet. Open it from Scans and run reconstruction first.")
                    val densePoints = report.optInt("densePoints", 0)
                    if (densePoints < 100) return@withContext LoadState.Error("Not enough dense points ($densePoints) to build a mesh. Rescan with more views and even lighting.")
                    val denseFile = scan.dense
                    if (!denseFile.exists()) return@withContext LoadState.Error("Dense point cloud file is missing. Reconstruction may have been cancelled.")
                    val cache = File(scan.dir, "mesh.bin")
                    if (cache.exists() && cache.length() > 40 && cache.lastModified() >= denseFile.lastModified()) {
                        val cached = MeshData.load(cache)
                        if (cached != null) return@withContext LoadState.Ready(cached)
                    }
                    val mesh = MeshBuilder.build(denseFile)
                        ?: return@withContext LoadState.Error("Mesh build failed: the point cloud is too sparse or too noisy for reliable triangulation. Try a slower scan with better lighting.")
                    runCatching { mesh.save(cache) }
                    LoadState.Ready(mesh)
                } catch (t: Throwable) { LoadState.Error("Mesh build failed: ${t.message ?: "unknown"}") }
            }
        } catch (t: Throwable) { LoadState.Error("Unexpected error: ${t.message ?: "unknown"}") }
        loadState = result
        if (result is LoadState.Ready) {
            try {
                state.mesh = result.mesh
                state.camera.target = result.mesh.center.copyOf()
                state.camera.distance = result.mesh.radius * 3.2f
                state.camera.elevation = 10f
                if (!result.mesh.quality.isSufficient) {
                    statusMessage = "Low mesh quality (coverage ${(result.mesh.quality.vertexCoverage * 100).toInt()}%). The model has gaps; tattoo placement will still work."
                } else { statusMessage = null }

                val saved = withContext(Dispatchers.IO) { ProjectStorage.load(scan.dir) }
                if (saved.isNotEmpty()) {
                    var maxId = 0
                    for (s in saved) {
                        val bmp = withContext(Dispatchers.IO) { decodeFile(File(s.source), 1024) }
                        if (bmp == null) continue
                        val decal = TattooDecal(s.id, sourcePath = s.source, sourceName = s.name, style = s.style)
                        decal.bitmap = bmp; decal.position = s.position; decal.normal = s.normal; decal.size = s.size
                        decal.rotation = s.rotation; decal.scaleMultiplier = s.scaleMultiplier; decal.opacity = s.opacity; decal.visible = s.visible
                        decal.rebuildFrame(state.camera.upVector())
                        state.decals.add(decal)
                        if (s.id > maxId) maxId = s.id
                    }
                    if (maxId >= nextId) nextId = maxId + 1
                }
            } catch (t: Throwable) { statusMessage = "Loaded with warnings: ${t.message}" }
        }
    }

    BackHandler { saveNow(); onBack() }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri: Uri? ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val (bmp, destPath) = withContext(Dispatchers.IO) {
                val b = decodeBitmap(context, uri, 1024)
                if (b == null) return@withContext Pair<Bitmap?, String?>(null, null)
                val dest = File(DesignLibrary.designsDir(context), "imported_${System.currentTimeMillis()}.png")
                runCatching { context.contentResolver.openInputStream(uri)?.use { inp -> dest.outputStream().use { out -> inp.copyTo(out) } } }
                Pair(b, if (dest.exists()) dest.absolutePath else null)
            }
            if (bmp == null) { Toast.makeText(context, "Cannot decode image", Toast.LENGTH_LONG).show(); return@launch }
            val mesh = state.mesh ?: return@launch
            val anchor = findFrontFacingVertex(mesh, state.camera)
            val newId = nextId++
            val decal = TattooDecal(newId, sourcePath = destPath, sourceName = "Imported $newId")
            decal.bitmap = bmp; decal.position = mesh.vertexPosition(anchor); decal.normal = mesh.vertexNormal(anchor)
            decal.size = mesh.radius * 0.4f
            decal.rebuildFrame(state.camera.upVector())
            state.decals.add(decal)
            selectedDecalId = decal.id
            saveNow()
        }
    }

    fun applyDesignFromLibrary(entry: DesignEntry) {
        scope.launch {
            val bmp = withContext(Dispatchers.IO) { decodeFile(entry.file, 1024) }
            if (bmp == null) { Toast.makeText(context, "Cannot decode ${entry.file.name}", Toast.LENGTH_LONG).show(); return@launch }
            val mesh = state.mesh ?: return@launch
            val anchor = findFrontFacingVertex(mesh, state.camera)
            val decal = TattooDecal(nextId++, sourcePath = entry.file.absolutePath, sourceName = entry.title, style = entry.style)
            decal.bitmap = bmp; decal.position = mesh.vertexPosition(anchor); decal.normal = mesh.vertexNormal(anchor)
            decal.size = mesh.radius * 0.4f
            decal.rebuildFrame(state.camera.upVector())
            state.decals.add(decal)
            selectedDecalId = decal.id
            saveNow()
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
                            val aspect = state.viewportWidth.toFloat() / state.viewportHeight.toFloat().coerceAtLeast(1f)
                            val vi = state.findNearestVertexToScreenTap(ndcX, ndcY, aspect)
                            if (vi < 0) Toast.makeText(context, "Tap on the model", Toast.LENGTH_SHORT).show()
                            else {
                                val existing = state.decals.firstOrNull { it.id == selectedDecalId }
                                if (existing != null) {
                                    existing.position = mesh.vertexPosition(vi); existing.normal = mesh.vertexNormal(vi)
                                    existing.rebuildFrame(state.camera.upVector()); saveNow()
                                } else Toast.makeText(context, "Add a tattoo first, then tap to place it", Toast.LENGTH_SHORT).show()
                            }
                        }
                        surfaceView = sv; renderer = r; sv
                    }
                )
            }
            is LoadState.Loading -> {
                Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    CircularProgressIndicator(color = TvGold)
                    Spacer(Modifier.height(16.dp))
                    Text("Building 3-D mesh…", color = TvText, fontSize = 15.sp)
                    Text("This takes 10–30 seconds", color = TvText.copy(alpha = 0.6f), fontSize = 12.sp)
                }
            }
            is LoadState.Error -> {
                Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Text("Cannot open preview", color = TvWarn, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.height(12.dp))
                    Text(ls.message, color = TvText, fontSize = 14.sp)
                    Spacer(Modifier.height(24.dp))
                    OutlinedButton(onClick = onBack, shape = RoundedCornerShape(12.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("Back") }
                }
            }
        }

        Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(48.dp).background(TvCard, RoundedCornerShape(50)).clickable { saveNow(); onBack() }, contentAlignment = Alignment.Center) {
                GlyphIcon(Glyph.Back, TvText)
            }
            Spacer(Modifier.width(12.dp))
            Column(Modifier.weight(1f)) {
                Text("TATTOO STUDIO", color = TvGold, fontSize = 15.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                val tris = (loadState as? LoadState.Ready)?.mesh?.quality?.triangleCount ?: 0
                Text("${scan.title} · $tris tris · ${state.decals.size} decals", color = TvText.copy(alpha = 0.55f), fontSize = 11.sp)
            }
            Box(
                Modifier.size(44.dp).background(TvCard, RoundedCornerShape(50)).clickable {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse("https://www.pinterest.com/search/pins/?q=tattoo"))
                    try { context.startActivity(intent) } catch (e: Throwable) {
                        Toast.makeText(context, "No browser found", Toast.LENGTH_SHORT).show()
                    }
                },
                contentAlignment = Alignment.Center
            ) { Text("P", color = Color(0xFFE60023), fontSize = 22.sp, fontWeight = FontWeight.Bold) }
            Spacer(Modifier.width(8.dp))
            Box(Modifier.size(44.dp).background(TvCard, RoundedCornerShape(50)).clickable {
                val mesh = state.mesh ?: return@clickable
                state.camera.target = mesh.center.copyOf()
                state.camera.distance = mesh.radius * 3.2f
                state.camera.elevation = 10f; state.camera.azimuth = 0f
            }, contentAlignment = Alignment.Center) { GlyphIcon(Glyph.Recenter, TvText, 20.dp) }
        }

        if (loadState is LoadState.Ready) {
            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(16.dp)) {
                statusMessage?.let { msg ->
                    Card(Modifier.fillMaxWidth().padding(bottom = 8.dp), shape = RoundedCornerShape(12.dp), colors = CardDefaults.cardColors(containerColor = TvWarn.copy(alpha = 0.15f))) {
                        Text(msg, color = TvWarn, fontSize = 12.sp, modifier = Modifier.padding(12.dp))
                    }
                }
                val selected = state.decals.firstOrNull { it.id == selectedDecalId }
                if (selected != null) {
                    Card(Modifier.fillMaxWidth().padding(bottom = 12.dp), shape = RoundedCornerShape(16.dp), colors = CardDefaults.cardColors(containerColor = TvCard)) {
                        Column(Modifier.padding(16.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("Decal ${selected.id}" + (if (selected.sourceName.isNotEmpty()) " · ${selected.sourceName}" else ""), color = TvGold, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text("Tap mesh to reposition", color = TvText.copy(alpha = 0.5f), fontSize = 10.sp)
                            }
                            Spacer(Modifier.height(8.dp))
                            SliderRow("Scale", selected.scaleMultiplier, 0.2f..2f) { selected.scaleMultiplier = it; saveNow() }
                            SliderRow("Rotation", selected.rotation, -3.14f..3.14f) { selected.rotation = it; saveNow() }
                            SliderRow("Opacity", selected.opacity, 0f..1f) { selected.opacity = it; saveNow() }
                            Spacer(Modifier.height(4.dp))
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                OutlinedButton(onClick = {
                                    val bmp = selected.bitmap
                                    if (bmp == null) { Toast.makeText(context, "No image", Toast.LENGTH_SHORT).show(); return@OutlinedButton }
                                    scope.launch {
                                        val file = withContext(Dispatchers.IO) {
                                            val stencil = StencilExporter.toStencil(bmp)
                                            val f = StencilExporter.exportA4(context, stencil, selected.sourceName.ifEmpty { "decal_${selected.id}" })
                                            stencil.recycle(); f
                                        }
                                        Toast.makeText(context, "Stencil saved: ${file.absolutePath}", Toast.LENGTH_LONG).show()
                                    }
                                }, shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("STENCIL A4", fontSize = 11.sp, fontWeight = FontWeight.SemiBold) }
                                OutlinedButton(onClick = {
                                    val bmp = selected.bitmap
                                    if (bmp == null) { Toast.makeText(context, "No image", Toast.LENGTH_SHORT).show(); return@OutlinedButton }
                                    scope.launch {
                                        val newBmp = withContext(Dispatchers.IO) { StencilExporter.removeWhiteBackground(bmp) }
                                        selected.bitmap = newBmp; selected.glTextureId = 0
                                        if (selected.sourcePath != null) withContext(Dispatchers.IO) {
                                            runCatching { FileOutputStream(selected.sourcePath!!).use { newBmp.compress(Bitmap.CompressFormat.PNG, 100, it) } }
                                        }
                                        Toast.makeText(context, "Background removed", Toast.LENGTH_SHORT).show()
                                    }
                                }, shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("REMOVE BG", fontSize = 11.sp, fontWeight = FontWeight.SemiBold) }
                                OutlinedButton(onClick = { state.decals.remove(selected); selectedDecalId = null; saveNow() }, shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = Color(0xFFFF6B6B))) { Text("DELETE", fontSize = 11.sp, fontWeight = FontWeight.SemiBold) }
                            }
                        }
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = { picker.launch("image/*") }, modifier = Modifier.weight(1f).height(52.dp), shape = RoundedCornerShape(12.dp), colors = ButtonDefaults.buttonColors(containerColor = TvGold, contentColor = TvCharcoal)) { Text("ADD", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                    Button(onClick = { showLibrary = true }, modifier = Modifier.weight(1f).height(52.dp), shape = RoundedCornerShape(12.dp), colors = ButtonDefaults.buttonColors(containerColor = TvGoldDim, contentColor = TvText)) { Text("LIBRARY", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                    OutlinedButton(onClick = { showExportMenu = true }, modifier = Modifier.weight(1f).height(52.dp), shape = RoundedCornerShape(12.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("EXPORT", fontWeight = FontWeight.Bold, fontSize = 12.sp) }
                }
            }
        }
    }

    if (showLibrary) {
        LibraryDialog(context = context, onDismiss = { showLibrary = false }, onPick = { entry -> showLibrary = false; applyDesignFromLibrary(entry) })
    }
    if (showExportMenu) {
        AlertDialog(
            onDismissRequest = { showExportMenu = false },
            title = { Text("Export", color = TvText) },
            text = {
                Column {
                    Text("Choose export type:", color = TvText, fontSize = 13.sp)
                    Spacer(Modifier.height(12.dp))
                    OutlinedButton(onClick = { showExportMenu = false; doExport(context, surfaceView, renderer, transparent = false) }, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("Full render (opaque)") }
                    Spacer(Modifier.height(8.dp))
                    OutlinedButton(onClick = { showExportMenu = false; doExport(context, surfaceView, renderer, transparent = true) }, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(10.dp), colors = ButtonDefaults.outlinedButtonColors(contentColor = TvGold)) { Text("Transparent background (PNG)") }
                }
            },
            confirmButton = { TextButton({ showExportMenu = false }) { Text("Cancel", color = TvText) } },
            containerColor = TvCard
        )
    }
}

@Composable
private fun LibraryDialog(context: Context, onDismiss: () -> Unit, onPick: (DesignEntry) -> Unit) {
    var query by remember { mutableStateOf("") }
    var entries by remember { mutableStateOf<List<DesignEntry>>(emptyList()) }
    LaunchedEffect(query) { entries = withContext(Dispatchers.IO) { DesignLibrary.search(context, query) } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Design Library", color = TvText) },
        text = {
            Column {
                OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true, modifier = Modifier.fillMaxWidth(), label = { Text("Search by name or style", fontSize = 12.sp) })
                Spacer(Modifier.height(12.dp))
                if (entries.isEmpty()) {
                    Text("No designs yet. Tap ADD to import from gallery, or share an image from Pinterest to Hooman Studio.", color = TvText.copy(alpha = 0.6f), fontSize = 12.sp)
                } else {
                    LazyColumn(Modifier.heightIn(max = 300.dp)) {
                        items(entries, key = { it.file.absolutePath }) { entry ->
                            Column(Modifier.fillMaxWidth().clickable { onPick(entry) }.padding(vertical = 10.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(entry.title, color = TvText, fontSize = 14.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                                    if (entry.style.isNotEmpty()) Text(entry.style, color = TvGold, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                                }
                                Text("${entry.file.name} · ${entry.sizeBytes / 1024} KB", color = TvText.copy(alpha = 0.5f), fontSize = 10.sp)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Close", color = TvText) } },
        containerColor = TvCard
    )
}

@Composable
private fun SliderRow(label: String, value: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Column(Modifier.padding(vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, color = TvText.copy(alpha = 0.7f), fontSize = 12.sp, modifier = Modifier.width(64.dp))
            Slider(value = value, onValueChange = onChange, valueRange = range, modifier = Modifier.weight(1f), colors = SliderDefaults.colors(thumbColor = TvGold, activeTrackColor = TvGold, inactiveTrackColor = TvGoldDim.copy(alpha = 0.3f)))
        }
    }
}

private fun doExport(context: Context, surfaceRef: MeshSurfaceView?, rendererRef: MeshRenderer?, transparent: Boolean) {
    val sv = surfaceRef; val r = rendererRef
    if (sv == null || r == null || !r.surfaceReady) { Toast.makeText(context, "Preview not ready", Toast.LENGTH_SHORT).show(); return }
    sv.queueEvent {
        val bmp: Bitmap? = try { r.renderToBitmap(2048, 2048, transparent) } catch (e: Throwable) { null }
        sv.post {
            if (bmp == null) { Toast.makeText(context, "Export failed", Toast.LENGTH_LONG).show(); return@post }
            Thread {
                try {
                    val suffix = if (transparent) "transparent" else "render"
                    val out = File(context.getExternalFilesDir(null), "hooman_${suffix}_${System.currentTimeMillis()}.png")
                    FileOutputStream(out).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                    bmp.recycle()
                    sv.post { Toast.makeText(context, "Saved: ${out.absolutePath}", Toast.LENGTH_LONG).show() }
                } catch (e: Throwable) {
                    bmp.recycle()
                    sv.post { Toast.makeText(context, "Save failed: ${e.message}", Toast.LENGTH_LONG).show() }
                }
            }.start()
        }
    }
}

private fun decodeBitmap(context: Context, uri: Uri, maxDim: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (bounds.outWidth / sample > maxDim || bounds.outHeight / sample > maxDim) sample *= 2
    val opts = BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 }
    return context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
}

private fun decodeFile(file: File, maxDim: Int): Bitmap? {
    if (!file.exists()) return null
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (bounds.outWidth / sample > maxDim || bounds.outHeight / sample > maxDim) sample *= 2
    val opts = BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 }
    return BitmapFactory.decodeFile(file.path, opts)
}

private fun findFrontFacingVertex(mesh: MeshData, camera: MeshCamera): Int {
    val eye = camera.eye()
    var dirX = mesh.center[0] - eye[0]; var dirY = mesh.center[1] - eye[1]; var dirZ = mesh.center[2] - eye[2]
    val len = kotlin.math.sqrt(dirX * dirX + dirY * dirY + dirZ * dirZ).coerceAtLeast(1e-6f)
    dirX /= len; dirY /= len; dirZ /= len
    var best = 0; var bestScore = -Float.MAX_VALUE
    for (i in 0 until mesh.vertexCount) {
        val p = mesh.vertexPosition(i); val n = mesh.vertexNormal(i)
        val vx = p[0] - eye[0]; val vy = p[1] - eye[1]; val vz = p[2] - eye[2]
        val vlen = kotlin.math.sqrt(vx * vx + vy * vy + vz * vz).coerceAtLeast(1e-6f)
        val facing = -(n[0] * vx + n[1] * vy + n[2] * vz) / vlen
        val proj = (vx * dirX + vy * dirY + vz * dirZ) / vlen
        val score = facing * 0.7f + proj * 0.3f
        if (facing > 0.5f && score > bestScore) { bestScore = score; best = i }
    }
    return best
}
EOF_TATTOOSCREEN

python3 - <<'EOF_PATCH_MAIN'
import re
from pathlib import Path

p = Path("upstream/app/src/main/java/io/github/foadsf/parallax/MainActivity.kt")
s = p.read_text(encoding="utf-8")

if "import io.github.foadsf.parallax.preview.TattooPreviewScreen" not in s:
    s = s.replace("import java.util.Locale\n",
        "import java.util.Locale\nimport io.github.foadsf.parallax.preview.TattooPreviewScreen\nimport io.github.foadsf.parallax.preview.PhotoTattooPreviewScreen\nimport io.github.foadsf.parallax.preview.DesignLibrary\n", 1)

if "import androidx.compose.material3.Button\n" not in s:
    s = s.replace("import androidx.compose.material3.AlertDialog\n",
        "import androidx.compose.material3.AlertDialog\nimport androidx.compose.material3.Button\nimport androidx.compose.material3.ButtonDefaults\n", 1)

s = re.sub(r"private sealed interface Screen \{.*?\n\}",
"""private sealed interface Screen {
    data object Home : Screen
    data object Capture : Screen
    data object Scans : Screen
    data class Processing(val scan: Scan) : Screen
    data class Viewer(val scan: Scan) : Screen
    data object Device : Screen
    data class TattooPreview(val scan: Scan) : Screen
    data object Photo2D : Screen
}""", s, count=1, flags=re.DOTALL)

s = s.replace("private var screen by mutableStateOf<Screen>(Screen.Capture)",
    "private var screen by mutableStateOf<Screen>(Screen.Home)")
s = s.replace("private val Accent = Color(0xFF5EEAD4)", "private val Accent = Color(0xFFE6B85C)")
s = s.replace("        if (!hasCamera) permission.launch(Manifest.permission.CAMERA)\n", "")
s = s.replace("        hasCamera = ok\n        if (ok) openCamera()", "        hasCamera = ok\n        if (ok) go(Screen.Capture)")

if "handleSharedImage" not in s:
    share_method = '''
    private fun handleSharedImage(uri: android.net.Uri?) {
        if (uri == null) return
        lifecycleScope.launch {
            try {
                val mime = contentResolver.getType(uri) ?: "image/png"
                val ext = when {
                    mime.contains("jpeg") || mime.contains("jpg") -> "jpg"
                    mime.contains("webp") -> "webp"
                    else -> "png"
                }
                val dir = DesignLibrary.designsDir(this@MainActivity)
                val dest = File(dir, "pinterest_${System.currentTimeMillis()}.${ext}")
                withContext(Dispatchers.IO) {
                    contentResolver.openInputStream(uri)?.use { inp ->
                        dest.outputStream().use { out -> inp.copyTo(out) }
                    }
                }
                Toast.makeText(this@MainActivity, "Design imported: ${dest.name}", Toast.LENGTH_LONG).show()
            } catch (e: Exception) {
                Toast.makeText(this@MainActivity, "Import failed: ${e.message}", Toast.LENGTH_LONG).show()
            }
        }
    }
'''
    s = s.replace("    override fun onResume() {", share_method + "\n    override fun onResume() {", 1)

if "startIntent" not in s:
    s = s.replace("        super.onCreate(savedInstanceState)",
        '''        super.onCreate(savedInstanceState)
        val startIntent = intent
        if (startIntent != null && startIntent.action == "android.intent.action.SEND" && startIntent.type?.startsWith("image/") == true) {
            @Suppress("DEPRECATION")
            val sharedUri = startIntent.getParcelableExtra<android.net.Uri>("android.intent.extra.STREAM")
            handleSharedImage(sharedUri)
        }''', 1)

if "onNewIntent" not in s:
    s = s.replace("    override fun onResume() {",
        '''    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action == "android.intent.action.SEND" && intent.type?.startsWith("image/") == true) {
            @Suppress("DEPRECATION")
            val sharedUri = intent.getParcelableExtra<android.net.Uri>("android.intent.extra.STREAM")
            handleSharedImage(sharedUri)
        }
    }

    override fun onResume() {''', 1)

s = s.replace("Screen.Capture -> CaptureScreen()",
    "Screen.Home -> HomeScreen()\n                        Screen.Capture -> CaptureScreen()", 1)
s = s.replace("Screen.Device -> DeviceScreen()",
    "Screen.Device -> DeviceScreen()\n                        is Screen.TattooPreview -> TattooPreviewScreen(s.scan) { go(Screen.Viewer(s.scan)) }\n                        Screen.Photo2D -> PhotoTattooPreviewScreen { go(Screen.Home) }", 1)

s = s.replace("    @Composable\n    private fun CaptureScreen() {\n",
    "    @Composable\n    private fun CaptureScreen() {\n        BackHandler { go(Screen.Home) }\n", 1)
s = s.replace("        BackHandler { go(Screen.Capture) }",
    "        BackHandler { go(Screen.Home) }", 1)
s = s.replace("RoundButton(onClick = { go(Screen.Capture) }) { GlyphIcon(Glyph.Back, Ink) }",
    "RoundButton(onClick = { go(Screen.Home) }) { GlyphIcon(Glyph.Back, Ink) }", 1)

if "Glyph.Cube" not in s:
    s = re.sub(
        r"(Text\(summary\(report, dense\), color = Muted, fontSize = 12\.sp\)\s*\})",
        r"\1\n                Spacer(Modifier.width(8.dp))\n                RoundButton(onClick = { go(Screen.TattooPreview(scan)) }) {\n                    GlyphIcon(Glyph.Cube, Accent)\n                }",
        s, count=1)

home_code = r'''
    @Composable
    private fun HomeScreen() {
        val ctx = this@MainActivity
        val gold = Color(0xFFE6B85C)
        Box(Modifier.fillMaxSize().background(Bg).padding(24.dp)) {
            Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.SpaceBetween) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(top = 36.dp)) {
                    Text("HOOMAN STUDIO", color = gold, fontSize = 26.sp, fontWeight = FontWeight.Bold, letterSpacing = 4.sp)
                    Spacer(Modifier.height(6.dp))
                    Text("3D TATTOO STUDIO", color = Muted, fontSize = 12.sp, letterSpacing = 2.sp, fontWeight = FontWeight.Medium)
                }
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.weight(1f), verticalArrangement = Arrangement.Center) {
                    Box(Modifier.size(140.dp).clip(CircleShape).background(Panel).border(1.dp, Line, CircleShape), contentAlignment = Alignment.Center) {
                        GlyphIcon(Glyph.Cube, gold, 72.dp)
                    }
                    Spacer(Modifier.height(28.dp))
                    Text("Scan any body part", color = Ink, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                    Spacer(Modifier.height(6.dp))
                    Text("Photogrammetry 3D capture · on-device", color = Muted, fontSize = 12.sp, textAlign = TextAlign.Center)
                    Spacer(Modifier.height(32.dp))
                    Button(
                        onClick = {
                            if (!hasCamera) permission.launch(Manifest.permission.CAMERA) else go(Screen.Capture)
                        },
                        modifier = Modifier.fillMaxWidth().height(60.dp),
                        shape = RoundedCornerShape(16.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = gold, contentColor = Bg)
                    ) {
                        GlyphIcon(Glyph.Frustum, Bg, 22.dp)
                        Spacer(Modifier.width(10.dp))
                        Text("START SCAN", fontWeight = FontWeight.Bold, fontSize = 16.sp, letterSpacing = 1.sp)
                    }
                }
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        HomeActionTile("SCANS", Glyph.Stack, Modifier.weight(1f)) { go(Screen.Scans) }
                        HomeActionTile("TATTOO STUDIO", Glyph.Cube, Modifier.weight(1f)) {
                            val list = ScanStore.list(ctx)
                            val latest = list.firstOrNull { it.reportJson()?.optBoolean("ok") == true }
                            if (latest != null) go(Screen.TattooPreview(latest))
                            else {
                                Toast.makeText(ctx, "First scan and reconstruct a model", Toast.LENGTH_LONG).show()
                                go(Screen.Scans)
                            }
                        }
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        HomeActionTile("2D PHOTO", Glyph.Points, Modifier.weight(1f), accent = true) { go(Screen.Photo2D) }
                        HomeActionTile("THIS PHONE", Glyph.Info, Modifier.weight(1f)) { go(Screen.Device) }
                    }
                    Spacer(Modifier.height(8.dp))
                }
            }
        }
    }

    @Composable
    private fun HomeActionTile(label: String, glyph: Glyph, modifier: Modifier = Modifier, accent: Boolean = false, onClick: () -> Unit) {
        val gold = Color(0xFFE6B85C)
        Row(
            modifier.clip(RoundedCornerShape(14.dp)).background(Panel).border(1.dp, Line, RoundedCornerShape(14.dp)).clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center
        ) {
            GlyphIcon(glyph, if (accent) gold else Ink, 20.dp)
            Spacer(Modifier.width(8.dp))
            Text(label, color = if (accent) gold else Ink, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        }
    }
'''
s = s.replace("    @Composable\n    private fun CaptureScreen() {",
    home_code + "\n    @Composable\n    private fun CaptureScreen() {", 1)

p.write_text(s, encoding="utf-8")
print("patched MainActivity.kt")
EOF_PATCH_MAIN

if [ -f "$GITHUB_WORKSPACE/app/src/main/java/io/github/foadsf/parallax/preview/PhotoTattooPreviewScreen.kt" ]; then
  cp "$GITHUB_WORKSPACE/app/src/main/java/io/github/foadsf/parallax/preview/PhotoTattooPreviewScreen.kt" "$DST/PhotoTattooPreviewScreen.kt"
  echo "Using user's PhotoTattooPreviewScreen.kt"
else
  echo "WARNING: PhotoTattooPreviewScreen.kt not found in your repo — using OLD 2D photo version"
fi

python3 - <<'PY'
from pathlib import Path

base = Path("upstream/app/src/main/java/io/github/foadsf/parallax")
p = base / "CaptureController.kt"
s = p.read_text()

s = s.replace(
    "private var scanning = false",
    "private var scanning = false\n    private var manualPhotoMode = false\n    private var photoRequested = false",
    1
)

s = s.replace(
    "/** Starts a new scan. */",
    """fun setManualPhotoMode(enabled: Boolean) = handler?.post {
        manualPhotoMode = enabled
        photoRequested = false
    }

    fun capturePhoto() = handler?.post {
        if (scanning && manualPhotoMode) photoRequested = true
    }

    /** Starts a new scan. */""",
    1
)

s = s.replace(
    "keyframes = 0\n        NativeCore.trackerReset()",
    "keyframes = 0\n        photoRequested = false\n        NativeCore.trackerReset()",
    1
)

s = s.replace(
    """if (focused && out[5] > 0.5f && steady && now - lastKeyframeMs > 350) {
                    saveKeyframe(img)
                    lastKeyframeMs = now
                }""",
    """val requested = !manualPhotoMode || photoRequested
                if (requested && focused && out[5] > 0.5f &&
                    steady && now - lastKeyframeMs > 350) {
                    saveKeyframe(img)
                    lastKeyframeMs = now
                    if (manualPhotoMode) photoRequested = false
                }""",
    1
)

p.write_text(s)

p = base / "MainActivity.kt"
s = p.read_text()

s = s.replace(
    "private var torch by mutableStateOf(TorchMode.AUTO)",
    "private var torch by mutableStateOf(TorchMode.AUTO)\n    private var manualPhotos by mutableStateOf(true)",
    1
)

s = s.replace(
    "// Top bar: lens modes and torch.",
    """// Top bar: lens modes and torch.
            """,
    1
)

s = s.replace(
    "Spacer(Modifier.width(12.dp))\n                RoundButton(onClick = {",
    """Spacer(Modifier.width(8.dp))
                Chip(if (manualPhotos) "PHOTO" else "AUTO",
                    selected = manualPhotos, enabled = !live.scanning) {
                    manualPhotos = !manualPhotos
                    controller?.setManualPhotoMode(manualPhotos)
                }
                Spacer(Modifier.width(8.dp))
                RoundButton(onClick = {""",
    1
)

old = """RoundButton(onClick = { if (!live.scanning) go(Screen.Scans) }) { GlyphIcon(Glyph.Stack, Ink) }
                Shutter(live.scanning, live.progress) {
                    val c = controller ?: return@Shutter
                    if (!live.scanning) c.startScan()
                    else c.stopScan { scan ->
                        if (scan == null) Toast.makeText(this@MainActivity, "Too few keyframes; move further around the object", Toast.LENGTH_LONG).show()
                        else process(scan)
                    }
                }
                Spacer(Modifier.size(52.dp))"""

new = """RoundButton(onClick = {
                    val c = controller
                    if (live.scanning && manualPhotos) {
                        c?.stopScan { scan ->
                            if (scan == null) Toast.makeText(this@MainActivity,
                                "Take at least 3 photos", Toast.LENGTH_LONG).show()
                            else process(scan)
                        }
                    } else if (!live.scanning) go(Screen.Scans)
                }) {
                    GlyphIcon(if (live.scanning && manualPhotos) Glyph.Check else Glyph.Stack, Ink)
                }
                Shutter(live.scanning, live.progress) {
                    val c = controller ?: return@Shutter
                    if (!live.scanning) {
                        c.setManualPhotoMode(manualPhotos)
                        c.startScan()
                    } else if (manualPhotos) {
                        c.capturePhoto()
                    } else {
                        c.stopScan { scan ->
                            if (scan == null) Toast.makeText(this@MainActivity,
                                "Too few keyframes; move further around the object",
                                Toast.LENGTH_LONG).show()
                            else process(scan)
                        }
                    }
                }
                Spacer(Modifier.size(52.dp))"""

if old not in s:
    raise SystemExit("ERROR: CaptureScreen block not found; no UI patch applied")

s = s.replace(old, new, 1)
p.write_text(s)

print("PHOTO/AUTO patch applied")
PY
cd upstream
chmod +x gradlew
./gradlew :app:assembleDebug --stacktrace --no-daemon

