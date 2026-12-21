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
        ByteBuffer.allocateDirect(indices.size * 4).order(ByteOrder.nativeOrder())
            .asIntBuffer().apply { put(indices); position(0) }

    fun vertexPosition(i: Int): FloatArray {
        val off = i * 40
        return floatArrayOf(
            vertexData.getFloat(off),
            vertexData.getFloat(off + 4),
            vertexData.getFloat(off + 8)
        )
    }

    fun vertexNormal(i: Int): FloatArray {
        val off = i * 40 + 12
        return floatArrayOf(
            vertexData.getFloat(off),
            vertexData.getFloat(off + 4),
            vertexData.getFloat(off + 8)
        )
    }

    fun save(file: File) {
        val header = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN)
        header.put('H'.code.toByte()); header.put('M'.code.toByte())
        header.put('S'.code.toByte()); header.put('T'.code.toByte())
        header.putInt(1)
        header.putInt(vertexCount)
        header.putInt(indices.size)
        header.putInt(quality.sourcePoints)
        header.putInt(quality.usedPoints)
        header.putFloat(quality.vertexCoverage)
        header.putFloat(quality.avgTriangleQuality)
        header.put(if (quality.isSufficient) 1 else 0)
        header.put(ByteArray(3))
        header.flip()

        FileOutputStream(file).use { out ->
            out.write(header.array())
            val vbytes = ByteArray(vertexCount * 40)
            vertexData.duplicate().rewind().get(vbytes)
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
                    val version = hb.int
                    if (version != 1) return null
                    val vCount = hb.int
                    val iCount = hb.int
                    val sourcePoints = hb.int
                    val usedPoints = hb.int
                    val coverage = hb.float
                    val avgQuality = hb.float
                    val isSufficient = hb.get().toInt() != 0
                    hb.position(hb.position() + 3)

                    if (vCount <= 0 || iCount <= 0 || vCount > 5_000_000 || iCount > 15_000_000) return null
                    val expectedSize = 40L + vCount * 40L + iCount * 4L
                    if (file.length() != expectedSize) return null

                    val vBytes = ByteArray(vCount * 40)
                    DataInputStream(input).readFully(vBytes)
                    val vData = ByteBuffer.allocateDirect(vCount * 40).order(ByteOrder.nativeOrder())
                    vData.put(vBytes)
                    vData.flip()

                    val iBytes = ByteArray(iCount * 4)
                    DataInputStream(input).readFully(iBytes)
                    val indices = IntArray(iCount)
                    ByteBuffer.wrap(iBytes).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer().get(indices)

                    var sumX = 0.0; var sumY = 0.0; var sumZ = 0.0
                    for (i in 0 until vCount) {
                        val off = i * 40
                        sumX += vData.getFloat(off)
                        sumY += vData.getFloat(off + 4)
                        sumZ += vData.getFloat(off + 8)
                    }
                    val center = floatArrayOf(
                        (sumX / vCount).toFloat(),
                        (sumY / vCount).toFloat(),
                        (sumZ / vCount).toFloat()
                    )
                    val dists = FloatArray(vCount) { i ->
                        val off = i * 40
                        val dx = vData.getFloat(off) - center[0]
                        val dy = vData.getFloat(off + 4) - center[1]
                        val dz = vData.getFloat(off + 8) - center[2]
                        sqrt(dx * dx + dy * dy + dz * dz)
                    }
                    dists.sort()
                    val radius = dists[(vCount * 0.9f).toInt().coerceIn(0, vCount - 1)].coerceAtLeast(1e-3f)

                    MeshData(
                        vertexData = vData,
                        vertexCount = vCount,
                        indices = indices,
                        center = center,
                        radius = radius,
                        quality = MeshQuality(
                            sourcePoints = sourcePoints,
                            usedPoints = usedPoints,
                            triangleCount = iCount / 3,
                            vertexCoverage = coverage,
                            avgTriangleQuality = avgQuality,
                            isSufficient = isSufficient
                        )
                    )
                }
            } catch (e: Exception) {
                null
            }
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
