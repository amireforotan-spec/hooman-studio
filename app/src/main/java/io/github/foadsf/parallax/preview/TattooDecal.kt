package io.github.foadsf.parallax.preview

import android.graphics.Bitmap
import android.net.Uri

class TattooDecal(val id: Int, val uri: Uri) {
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
