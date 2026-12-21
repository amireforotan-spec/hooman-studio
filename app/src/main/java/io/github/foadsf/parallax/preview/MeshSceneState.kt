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
        val ox = nearW[0] / nearW[3]
        val oy = nearW[1] / nearW[3]
        val oz = nearW[2] / nearW[3]
        var dx = farW[0] / farW[3] - ox
        var dy = farW[1] / farW[3] - oy
        var dz = farW[2] / farW[3] - oz
        val dl = kotlin.math.sqrt(dx * dx + dy * dy + dz * dz)
        if (dl < 1e-9f) return -1
        dx /= dl; dy /= dl; dz /= dl

        var bestIdx = -1
        var bestD2 = Float.MAX_VALUE
        val vd = m.vertexData
        val count = m.vertexCount
        for (i in 0 until count) {
            val off = i * 40
            val vx = vd.getFloat(off) - ox
            val vy = vd.getFloat(off + 4) - oy
            val vz = vd.getFloat(off + 8) - oz
            val proj = vx * dx + vy * dy + vz * dz
            if (proj < 0.01f) continue
            val px = vx - proj * dx
            val py = vy - proj * dy
            val pz = vz - proj * dz
            val d2 = px * px + py * py + pz * pz
            if (d2 < bestD2) { bestD2 = d2; bestIdx = i }
        }
        if (bestIdx < 0) return -1
        val tolerance = m.radius * 0.05f
        return if (kotlin.math.sqrt(bestD2) <= tolerance) bestIdx else -1
    }

    private fun mulMat4Vec4(m: FloatArray, v: FloatArray): FloatArray {
        val out = FloatArray(4)
        for (row in 0..3) {
            out[row] = m[row] * v[0] + m[4 + row] * v[1] + m[8 + row] * v[2] + m[12 + row] * v[3]
        }
        return out
    }
}
