package io.github.foadsf.parallax.preview

import android.annotation.SuppressLint
import android.content.Context
import android.opengl.GLSurfaceView
import android.view.MotionEvent
import kotlin.math.hypot

@SuppressLint("ViewConstructor")
class MeshSurfaceView(
    context: Context,
    private val state: MeshSceneState
) : GLSurfaceView(context) {

    var onTap: ((Float, Float) -> Unit)? = null

    private var rendererAttached = false
    private var lastX = 0f
    private var lastY = 0f
    private var lastDist = 0f
    private var downX = 0f
    private var downY = 0f
    private var downTime = 0L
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
            MotionEvent.ACTION_DOWN -> {
                lastX = event.x; lastY = event.y
                downX = event.x; downY = event.y
                downTime = event.eventTime
                mode = 1
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                if (event.pointerCount >= 2) {
                    lastDist = dist(event); mode = 2
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (mode == 1 && event.pointerCount == 1) {
                    val dx = event.x - lastX
                    val dy = event.y - lastY
                    state.camera.azimuth -= dx * 0.3f
                    state.camera.elevation = (state.camera.elevation + dy * 0.3f).coerceIn(-85f, 85f)
                    lastX = event.x; lastY = event.y
                } else if (mode == 2 && event.pointerCount >= 2) {
                    val d = dist(event)
                    if (lastDist > 0f && d > 0f) {
                        state.camera.distance = (state.camera.distance * (lastDist / d))
                            .coerceIn(0.05f, 50f)
                    }
                    lastDist = d
                }
            }
            MotionEvent.ACTION_UP -> {
                val dt = event.eventTime - downTime
                val moved = hypot(event.x - downX, event.y - downY)
                if (mode == 1 && dt < 250 && moved < 20f) {
                    val w = width.coerceAtLeast(1)
                    val h = height.coerceAtLeast(1)
                    val ndcX = (event.x / w) * 2f - 1f
                    val ndcY = 1f - (event.y / h) * 2f
                    onTap?.invoke(ndcX, ndcY)
                }
                mode = 0
            }
            MotionEvent.ACTION_CANCEL, MotionEvent.ACTION_POINTER_UP -> mode = 0
        }
        return true
    }

    private fun dist(e: MotionEvent): Float {
        val dx = e.getX(0) - e.getX(1)
        val dy = e.getY(0) - e.getY(1)
        return hypot(dx, dy)
    }
}
