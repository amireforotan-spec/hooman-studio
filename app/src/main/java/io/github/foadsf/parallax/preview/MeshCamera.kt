package io.github.foadsf.parallax.preview

import android.opengl.Matrix

class MeshCamera {
    @Volatile var target = floatArrayOf(0f, 0f, 0f)
    @Volatile var distance = 1.0f
    @Volatile var azimuth = 0f
    @Volatile var elevation = 0f
    var fov = 45f
    var near = 0.01f
    var far = 50f

    private val view = FloatArray(16)
    private val proj = FloatArray(16)
    private val vp = FloatArray(16)

    fun eye(): FloatArray {
        val az = Math.toRadians(azimuth.toDouble()).toFloat()
        val el = Math.toRadians(elevation.toDouble()).toFloat()
        val ce = kotlin.math.cos(el.toDouble()).toFloat()
        val se = kotlin.math.sin(el.toDouble()).toFloat()
        val ca = kotlin.math.cos(az.toDouble()).toFloat()
        val sa = kotlin.math.sin(az.toDouble()).toFloat()
        val t = target
        return floatArrayOf(
            t[0] + distance * ce * sa,
            t[1] + distance * se,
            t[2] + distance * ce * ca
        )
    }

    fun getViewProjection(aspect: Float): FloatArray {
        val e = eye()
        val t = target
        Matrix.setLookAtM(view, 0, e[0], e[1], e[2], t[0], t[1], t[2], 0f, 1f, 0f)
        Matrix.perspectiveM(proj, 0, fov, aspect, near, far)
        Matrix.multiplyMM(vp, 0, proj, 0, view, 0)
        return vp
    }

    fun upVector(): FloatArray {
        val e = eye()
        val t = target
        val fx = t[0] - e[0]; val fy = t[1] - e[1]; val fz = t[2] - e[2]
        val fl = kotlin.math.sqrt(fx * fx + fy * fy + fz * fz).coerceAtLeast(1e-9f)
        val nfx = fx / fl; val nfy = fy / fl; val nfz = fz / fl
        val rx = nfy * 0f - nfz * 0f
        val ry = nfz * 0f - nfx * 1f
        val rz = nfx * 0f - nfy * 0f
        val rl = kotlin.math.sqrt(rx * rx + ry * ry + rz * rz).coerceAtLeast(1e-6f)
        val nrx = rx / rl; val nry = ry / rl; val nrz = rz / rl
        val ux = nry * nfz - nrz * nfy
        val uy = nrz * nfx - nrx * nfz
        val uz = nrx * nfy - nry * nfx
        val ul = kotlin.math.sqrt(ux * ux + uy * uy + uz * uz).coerceAtLeast(1e-6f)
        return floatArrayOf(ux / ul, uy / ul, uz / ul)
    }
}
