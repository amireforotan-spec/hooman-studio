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
    private const val MIN_POINTS = 500
    private const val MAX_POINTS = 200_000
    private const val MAX_RAW = 2_000_000

    private class Pc(
        val positions: FloatArray,
        val normals: FloatArray,
        val colors: ByteArray
    ) {
        val count: Int get() = positions.size / 3
    }

    fun build(plyFile: File): MeshData? {
        if (!plyFile.exists() || plyFile.length() < 1000) return null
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
            val px = pc.positions[i * 3]
            val py = pc.positions[i * 3 + 1]
            val pz = pc.positions[i * 3 + 2]
            val nx = pc.normals[i * 3]
            val ny = pc.normals[i * 3 + 1]
            val nz = pc.normals[i * 3 + 2]

            val filled = selectKNearest(pc, grid, i, px, py, pz, maxEdge2, kIdx, kDist)

            for (a in 0 until filled) {
                val n1 = kIdx[a]
                if (!normalSimilar(pc, i, n1)) continue
                for (b in a + 1 until filled) {
                    val n2 = kIdx[b]
                    if (!normalSimilar(pc, i, n2)) continue
                    val key = tryTriangle(pc, i, n1, n2, maxEdge2, nx, ny, nz) ?: continue
                    if (triangles.add(key)) {
                        usedVertices[i] = true
                        usedVertices[n1] = true
                        usedVertices[n2] = true
                    }
                }
            }
        }

        if (triangles.size < 50) return null

        var qualitySum = 0.0
        var qualityCount = 0
        for (packed in triangles) {
            val a = ((packed shr 40) and 0xFFFFF).toInt()
            val b = ((packed shr 20) and 0xFFFFF).toInt()
            val c = (packed and 0xFFFFF).toInt()
            qualitySum += triangleQuality(pc, a, b, c)
            qualityCount++
        }
        val avgQuality = if (qualityCount > 0) (qualitySum / qualityCount).toFloat() else 0f
        val usedCount = usedVertices.count { it }
        val coverage = usedCount.toFloat() / pc.count
        val sufficient = coverage >= 0.30f && avgQuality >= MIN_TRIANGLE_QUALITY && triangles.size >= 100

        val vData = ByteBuffer.allocateDirect(pc.count * 40).order(ByteOrder.nativeOrder())
        for (i in 0 until pc.count) {
            vData.putFloat(pc.positions[i * 3])
            vData.putFloat(pc.positions[i * 3 + 1])
            vData.putFloat(pc.positions[i * 3 + 2])
            vData.putFloat(pc.normals[i * 3])
            vData.putFloat(pc.normals[i * 3 + 1])
            vData.putFloat(pc.normals[i * 3 + 2])
            vData.putFloat((pc.colors[i * 3].toInt() and 0xFF) / 255f)
            vData.putFloat((pc.colors[i * 3 + 1].toInt() and 0xFF) / 255f)
            vData.putFloat((pc.colors[i * 3 + 2].toInt() and 0xFF) / 255f)
            vData.putFloat(0f)
        }
        vData.flip()

        val indices = IntArray(triangles.size * 3)
        var idx = 0
        for (packed in triangles) {
            indices[idx++] = ((packed shr 40) and 0xFFFFF).toInt()
            indices[idx++] = ((packed shr 20) and 0xFFFFF).toInt()
            indices[idx++] = (packed and 0xFFFFF).toInt()
        }

        val center = floatArrayOf(0f, 0f, 0f)
        for (i in 0 until pc.count) {
            center[0] += pc.positions[i * 3]
            center[1] += pc.positions[i * 3 + 1]
            center[2] += pc.positions[i * 3 + 2]
        }
        center[0] /= pc.count; center[1] /= pc.count; center[2] /= pc.count
        val dists = FloatArray(pc.count) { i ->
            val dx = pc.positions[i * 3] - center[0]
            val dy = pc.positions[i * 3 + 1] - center[1]
            val dz = pc.positions[i * 3 + 2] - center[2]
            sqrt(dx * dx + dy * dy + dz * dz)
        }
        dists.sort()
        val radius = dists[(pc.count * 0.9f).toInt().coerceIn(0, pc.count - 1)].coerceAtLeast(1e-3f)

        return MeshData(
            vertexData = vData,
            vertexCount = pc.count,
            indices = indices,
            center = center,
            radius = radius,
            quality = MeshQuality(
                sourcePoints = pc.count,
                usedPoints = usedCount,
                triangleCount = triangles.size,
                vertexCoverage = coverage,
                avgTriangleQuality = avgQuality,
                isSufficient = sufficient
            )
        )
    }

    private fun normalSimilar(pc: Pc, a: Int, b: Int): Boolean {
        val d = pc.normals[a * 3] * pc.normals[b * 3] +
                pc.normals[a * 3 + 1] * pc.normals[b * 3 + 1] +
                pc.normals[a * 3 + 2] * pc.normals[b * 3 + 2]
        return d >= MIN_NORMAL_DOT
    }

    private fun selectKNearest(
        pc: Pc, grid: SpatialGrid, self: Int,
        px: Float, py: Float, pz: Float, maxEdge2: Float,
        kIdx: IntArray, kDist: FloatArray
    ): Int {
        val candidates = grid.queryNeighbors(px, py, pz, radius = sqrt(maxEdge2))
        var filled = 0
        for (cand in candidates) {
            if (cand == self) continue
            val dx = pc.positions[cand * 3] - px
            val dy = pc.positions[cand * 3 + 1] - py
            val dz = pc.positions[cand * 3 + 2] - pz
            val d2 = dx * dx + dy * dy + dz * dz
            if (d2 > maxEdge2) continue

            if (filled < K_NEIGHBORS) {
                kIdx[filled] = cand
                kDist[filled] = d2
                filled++
                var pos = filled - 1
                while (pos > 0 && kDist[pos] < kDist[pos - 1]) {
                    val td = kDist[pos]; kDist[pos] = kDist[pos - 1]; kDist[pos - 1] = td
                    val ti = kIdx[pos]; kIdx[pos] = kIdx[pos - 1]; kIdx[pos - 1] = ti
                    pos--
                }
            } else if (d2 < kDist[K_NEIGHBORS - 1]) {
                kIdx[K_NEIGHBORS - 1] = cand
                kDist[K_NEIGHBORS - 1] = d2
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

    private fun tryTriangle(
        pc: Pc, a: Int, b: Int, c: Int, maxEdge2: Float,
        nx: Float, ny: Float, nz: Float
    ): Long? {
        val ax = pc.positions[a * 3]; val ay = pc.positions[a * 3 + 1]; val az = pc.positions[a * 3 + 2]
        val bx = pc.positions[b * 3]; val by = pc.positions[b * 3 + 1]; val bz = pc.positions[b * 3 + 2]
        val cx = pc.positions[c * 3]; val cy = pc.positions[c * 3 + 1]; val cz = pc.positions[c * 3 + 2]

        val abx = bx - ax; val aby = by - ay; val abz = bz - az
        val acx = cx - ax; val acy = cy - ay; val acz = cz - az
        val ab2 = abx * abx + aby * aby + abz * abz
        val ac2 = acx * acx + acy * acy + acz * acz
        if (ab2 > maxEdge2 || ac2 > maxEdge2 || ab2 < 1e-12f || ac2 < 1e-12f) return null

        val bcx = cx - bx; val bcy = cy - by; val bcz = cz - bz
        val bc2 = bcx * bcx + bcy * bcy + bcz * bcz
        if (bc2 > maxEdge2 || bc2 < 1e-12f) return null

        val tx = aby * acz - abz * acy
        val ty = abz * acx - abx * acz
        val tz = abx * acy - aby * acx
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
        val crx = aby * acz - abz * acy
        val cry = abz * acx - abx * acz
        val crz = abx * acy - aby * acx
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
        var si = 0
        var i = 0
        while (i < pc.count && si < sample) {
            val x = pc.positions[i * 3]; val y = pc.positions[i * 3 + 1]; val z = pc.positions[i * 3 + 2]
            val nb = grid.queryNeighbors(x, y, z, radius = rough * 4f)
            var best = Float.MAX_VALUE
            for (j in nb) {
                if (j == i) continue
                val ddx = pc.positions[j * 3] - x
                val ddy = pc.positions[j * 3 + 1] - y
                val ddz = pc.positions[j * 3 + 2] - z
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
        DataInputStream(BufferedInputStream(file.inputStream(), 1 shl 16)).use { input ->
            var n = 0
            var headerLen = 0
            while (true) {
                val line = StringBuilder()
                while (true) {
                    val c = input.read()
                    if (c < 0 || c == '\n'.code) break
                    line.append(c.toChar())
                }
                headerLen += line.length + 1
                val s = line.toString().trim()
                if (s.startsWith("element vertex")) {
                    n = s.substring(15).trim().toIntOrNull() ?: 0
                }
                if (s == "end_header") break
                if (headerLen > 8192) return null
            }
            if (n < MIN_POINTS) return null
            if (n > MAX_RAW) return null

            val stride = if (n > MAX_POINTS) ceil(n.toDouble() / MAX_POINTS).toInt() else 1
            val sampled = (n + stride - 1) / stride

            val raw = ByteArray(n * 27)
            input.readFully(raw)

            val bb = ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN)
            val positions = FloatArray(sampled * 3)
            val normals = FloatArray(sampled * 3)
            val colors = ByteArray(sampled * 3)

            var outIdx = 0
            var i = 0
            while (i < n && outIdx < sampled) {
                val off = i * 27
                positions[outIdx * 3]     = bb.getFloat(off)
                positions[outIdx * 3 + 1] = bb.getFloat(off + 4)
                positions[outIdx * 3 + 2] = bb.getFloat(off + 8)
                normals[outIdx * 3]       = bb.getFloat(off + 12)
                normals[outIdx * 3 + 1]   = bb.getFloat(off + 16)
                normals[outIdx * 3 + 2]   = bb.getFloat(off + 20)
                colors[outIdx * 3]        = raw[off + 24]
                colors[outIdx * 3 + 1]    = raw[off + 25]
                colors[outIdx * 3 + 2]    = raw[off + 26]
                outIdx++
                i += stride
            }
            return Pc(positions, normals, colors)
        }
    }

    private class SpatialGrid(positions: FloatArray, private val cellSize: Float) {
        private val map = HashMap<Long, IntList>()
        private val count = positions.size / 3

        init {
            for (i in 0 until count) {
                val key = key(
                    floor(positions[i * 3] / cellSize).toInt(),
                    floor(positions[i * 3 + 1] / cellSize).toInt(),
                    floor(positions[i * 3 + 2] / cellSize).toInt()
                )
                map.getOrPut(key) { IntList() }.add(i)
            }
        }

        private fun key(ix: Int, iy: Int, iz: Int): Long =
            ((ix.toLong() and 0x1FFFFF) shl 42) or
            ((iy.toLong() and 0x1FFFFF) shl 21) or
            (iz.toLong() and 0x1FFFFF)

        fun queryNeighbors(x: Float, y: Float, z: Float, radius: Float): IntArray {
            val cx = floor(x / cellSize).toInt()
            val cy = floor(y / cellSize).toInt()
            val cz = floor(z / cellSize).toInt()
            val range = ceil(radius / cellSize).toInt()
            val result = IntList()
            for (dx in -range..range) for (dy in -range..range) for (dz in -range..range) {
                val list = map[key(cx + dx, cy + dy, cz + dz)] ?: continue
                for (k in 0 until list.size) result.add(list[k])
            }
            return result.toArray()
        }
    }

    private class IntList {
        private var data = IntArray(16)
        var size = 0
            private set
        fun add(v: Int) {
            if (size == data.size) data = data.copyOf(data.size * 2)
            data[size++] = v
        }
        operator fun get(i: Int) = data[i]
        fun toArray(): IntArray = data.copyOf(size)
    }
}
