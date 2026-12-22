package io.github.foadsf.parallax

import io.github.foadsf.parallax.server.ServerClient
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

object Reconstruction {

    class Cancelled : Exception("cancelled")

    private const val MAX_WAIT_MS = 3 * 60 * 60 * 1000L  // 3 ساعت

    fun run(
        scan: Scan,
        processing: Processing,
        markerSizeMm: Int,
        progress: (stage: String, fraction: Float) -> Boolean
    ): Result<JSONObject> = runCatching {
        @Suppress("UNUSED_VARIABLE")
        val unused = processing to markerSizeMm

        val cfg = File(scan.dir, "server.json")
        if (!cfg.isFile) {
            throw IllegalStateException(
                "server.json یافت نشد — این اسکن را با «Manual Capture» ثبت کنید")
        }
        val baseUrl = JSONObject(cfg.readText()).optString("baseUrl").trim().trimEnd('/')
        if (baseUrl.isEmpty()) throw IllegalStateException("server.json فاقد baseUrl است")

        val images = scan.imagesDir.listFiles { f ->
            f.isFile && f.name.endsWith(".jpg", ignoreCase = true)
        }?.sortedBy { it.name }.orEmpty()
        if (images.size < 3) {
            throw IllegalStateException(
                "حداقل ۳ عکس لازم است (فعلی: ${images.size})")
        }

        if (!progress("بسته‌بندی ${images.size} عکس", 0.02f)) throw Cancelled()

        val zip = File(scan.dir, "upload.zip")
        zipPhotos(images, zip)

        val client = ServerClient(baseUrl)
        try {
            // ---- آپلود با پشتیبانی لغو ----
            val cancelled = AtomicBoolean(false)
            val jobId: String = try {
                client.upload(
                    zip,
                    isCancelled = { cancelled.get() },
                    onProgress = { sent, total ->
                        val f = 0.02f + 0.28f * sent.toFloat() /
                                total.coerceAtLeast(1L)
                        if (!progress("آپلود", f)) cancelled.set(true)
                    }
                )
            } catch (e: IOException) {
                if (cancelled.get()) throw Cancelled()
                throw e
            }
            if (cancelled.get()) {
                client.cancel(jobId)
                throw Cancelled()
            }

            if (!progress("در صف سرور", 0.30f)) {
                client.cancel(jobId)
                throw Cancelled()
            }

            // ---- پیگیری وضعیت با timeout ----
            val startMs = System.currentTimeMillis()
            while (true) {
                if (System.currentTimeMillis() - startMs > MAX_WAIT_MS) {
                    client.cancel(jobId)
                    throw IllegalStateException(
                        "پردازش سرور بعد از ۳ ساعت به پایان نرسید")
                }
                Thread.sleep(3000)
                val st = client.status(jobId)
                when (st.status) {
                    "done" -> break
                    "failed" -> throw IllegalStateException(
                        st.error.ifEmpty { "پردازش سرور ناموفق بود" })
                    "cancelled" -> throw Cancelled()
                    else -> {
                        val f = 0.30f + 0.55f * st.progress.coerceIn(0f, 1f)
                        if (!progress(st.stage.ifEmpty { "در حال پردازش" }, f)) {
                            client.cancel(jobId)
                            throw Cancelled()
                        }
                    }
                }
            }

            // ---- دانلود خروجی‌ها ----
            progress("دانلود mesh واقعی از سرور", 0.86f)
            // meshed.ply (Poisson mesh با وجه) → scan.dense
            // این همان فایلی است که ویوئر موجود می‌خواند.
            val meshedTmp = File(scan.dir, "dense.ply.part")
            client.download("/download/$jobId/meshed.ply", meshedTmp)
            if (!isValidPly(meshedTmp)) {
                meshedTmp.delete()
                // fallback: ابر نقاط متراکم واقعی
                client.download("/download/$jobId/dense.ply", meshedTmp)
                if (!isValidPly(meshedTmp)) {
                    meshedTmp.delete()
                    throw IllegalStateException("dense.ply نامعتبر از سرور")
                }
            }
            if (!meshedTmp.renameTo(scan.dense)) {
                meshedTmp.copyTo(scan.dense, overwrite = true)
                meshedTmp.delete()
            }

            progress("دانلود GLB / OBJ / بافت", 0.94f)
            val glb = File(scan.dir, "model.glb")
            client.download("/download/$jobId/model.glb", glb)
            val magic = glb.inputStream().use { it.readNBytes(4) }
            if (magic.size != 4 || String(magic) != "glTF") {
                glb.delete()
                throw IllegalStateException("GLB نامعتبر از سرور")
            }
            client.download("/download/$jobId/mesh.obj", File(scan.dir, "mesh.obj"))
            client.download("/download/$jobId/texture.png", File(scan.dir, "texture.png"))
            // نسخهٔ ابر نقاطی برای مرجع
            runCatching {
                client.download("/download/$jobId/dense.ply",
                    File(scan.dir, "dense-points.ply"))
            }

            val report = JSONObject()
                .put("ok", true)
                .put("server", true)
                .put("scaleSource", "unscaled")
                .put("metresPerUnit", 0.0)
                .put("photos", images.size)
                .put("glb", "model.glb")
                .put("obj", "mesh.obj")
                .put("texture", "texture.png")
                .put("dense", "dense.ply")
            scan.report.writeText(report.toString(1))
            progress("پایان", 1f)
            report
        } finally {
            zip.delete()
        }
    }

    private fun isValidPly(f: File): Boolean {
        if (!f.isFile || f.length() < 1000) return false
        val h = f.inputStream().use { it.readNBytes(3) }
        return h.size == 3 && String(h) == "ply"
    }

    private fun zipPhotos(images: List<File>, zip: File) {
        ZipOutputStream(zip.outputStream().buffered()).use { zos ->
            images.forEachIndexed { i, f ->
                zos.putNextEntry(ZipEntry("images/%05d.jpg".format(i)))
                f.inputStream().use { it.copyTo(zos) }
                zos.closeEntry()
            }
            val meta = File(images.first().parentFile, "scan.json")
            if (meta.isFile) {
                zos.putNextEntry(ZipEntry("scan.json"))
                meta.inputStream().use { it.copyTo(zos) }
                zos.closeEntry()
            }
        }
    }
}
