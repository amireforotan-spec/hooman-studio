package io.github.foadsf.parallax

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import androidx.annotation.OptIn
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

class ManualCaptureController(
    private val context: Context,
    private val lifecycleOwner: LifecycleOwner,
    private val surfaceProvider: Preview.SurfaceProvider
) {
    private var provider: ProcessCameraProvider? = null
    private var capture: ImageCapture? = null
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()

    private var scan: Scan? = null
    private var camera: ScanCamera? = null
    private var rotationDegrees = 90
    private val shots = mutableListOf<ScanImage>()
    private var jpegSize: Pair<Int, Int> = 1280 to 960

    private val lock = Any()
    @Volatile private var isFinishing = false
    @Volatile private var isClosed = false

    val photoCount: Int get() = synchronized(lock) { shots.size }

    suspend fun start(scan: Scan) {
        this.scan = scan
        val p = awaitProvider()
        provider = p

        val selector = CameraSelector.DEFAULT_BACK_CAMERA
        val preview = Preview.Builder().build().also {
            it.setSurfaceProvider(surfaceProvider)
        }
        val ic = ImageCapture.Builder()
            .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
            .setJpegQuality(95)
            .build()

        p.unbindAll()
        val cam = p.bindToLifecycle(lifecycleOwner, selector, preview, ic)
        capture = ic

        val res = ic.resolutionInfo?.resolution
        jpegSize = if (res != null) res.width to res.height else (1280 to 960)

        // دوربین واقعی انتخاب‌شده توسط CameraX را از Camera2 می‌گیریم
        camera = readCameraFor(cam.cameraInfo)
        runCatching { scan.write(listOf(camera!!), emptyList()) }
    }

    suspend fun captureOne(): Int {
        if (isFinishing || isClosed)
            throw IllegalStateException("اسکن در حال پایان است")
        val ic = capture ?: throw IllegalStateException("دوربین راه‌اندازی نشده")
        val s = scan ?: throw IllegalStateException("اسکن شروع نشده")
        val ts = System.currentTimeMillis()
        val file = File(s.imagesDir, "p_%05d.jpg".format(photoCount))
        val options = ImageCapture.OutputFileOptions.Builder(file).build()

        suspendCancellableCoroutine<Unit> { cont ->
            ic.takePicture(options, executor, object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(results: ImageCapture.OutputFileResults) {
                    synchronized(lock) {
                        shots += ScanImage(
                            file = file.name,
                            camera = 0,
                            rig = -1,
                            up = floatArrayOf(0f, 1f, 0f),
                            timestampNs = ts * 1_000_000L,
                            exposureNs = 0L,
                            iso = 0,
                            focusDiopters = 0f,
                            torch = false,
                            rsSkewNs = 0L,
                            gyro = null,
                            imuQuat = null,
                            baroAltitudeM = null
                        )
                        // ذخیرهٔ افزایشی: حتی اگر اپ کرش کند، scan.json
                        // با همهٔ عکس‌های ثبت‌شده هم‌خوان است
                        camera?.let { c ->
                            runCatching { s.write(listOf(c), shots.toList()) }
                        }
                    }
                    cont.resume(Unit)
                }

                override fun onError(e: ImageCaptureException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }
            })
        }
        return photoCount
    }

    /** پایان اسکن — ایمن در برابر ثبت عکس هم‌زمان. */
    fun finish(): Scan? {
        isFinishing = true
        return synchronized(lock) {
            val s = scan ?: return null
            if (shots.size < 3) return null
            val c = camera ?: return null
            s.write(listOf(c), shots.toList())
            isClosed = true
            s
        }
    }

    fun release() {
        isClosed = true
        provider?.unbindAll()
        provider = null
        capture = null
        executor.shutdown()
    }

    private suspend fun awaitProvider(): ProcessCameraProvider =
        suspendCancellableCoroutine { cont ->
            val future = ProcessCameraProvider.getInstance(context)
            future.addListener({
                try { cont.resume(future.get()) }
                catch (e: Exception) { cont.resumeWithException(e) }
            }, ContextCompat.getMainExecutor(context))
        }

    /**
     * Intrinsics را برای دوربینی می‌خوانیم که CameraX واقعاً انتخاب کرده،
     * نه یک دوربین فرضی «back».
     */
    @OptIn(ExperimentalCamera2Interop::class)
    private fun readCameraFor(cameraInfo: androidx.camera.core.CameraInfo): ScanCamera {
        val camId = Camera2CameraInfo.from(cameraInfo).cameraId
        val mgr = context.getSystemService(CameraManager::class.java)
        val ch = mgr.getCameraCharacteristics(camId)

        val focalMm = ch.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
            ?.firstOrNull() ?: 4.7f
        val physical = ch.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val sensorW = physical?.width?.takeIf { it > 0f } ?: 6.0f
        val sensorH = physical?.height?.takeIf { it > 0f } ?: 4.5f
        rotationDegrees = ch.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90

        val w0 = jpegSize.first
        val h0 = jpegSize.second
        val swap = rotationDegrees % 180 != 0
        val w = if (swap) h0 else w0
        val h = if (swap) w0 else h0
        val fx = focalMm / sensorW * w
        val fy = focalMm / sensorH * h

        val intr = Intrinsics(
            width = w, height = h,
            fx = fx.toDouble(), fy = fy.toDouble(),
            cx = w / 2.0, cy = h / 2.0,
            k1 = 0.0, k2 = 0.0, p1 = 0.0, p2 = 0.0, k3 = 0.0,
            calibrated = false
        )
        return ScanCamera(
            index = 0,
            label = "1x",
            cameraId = camId,
            physicalId = null,
            sensorOrientation = rotationDegrees,
            intr = intr,
            position = null
        )
    }
}
