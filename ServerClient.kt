package io.github.foadsf.parallax.server

import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okio.BufferedSink
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

data class ServerJob(
    val status: String,
    val stage: String,
    val progress: Float,
    val error: String,
    val glb: String,
    val obj: String,
    val ply: String,
    val meshed: String,
    val texture: String
)

class ServerClient(private val baseUrl: String) {

    private val client = OkHttpClient.Builder()
        .connectTimeout(20, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.MINUTES)
        .readTimeout(60, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .build()

    private val base = baseUrl.trimEnd('/')

    /**
     * ZIP اسکن را آپلود می‌کند. اگر isCancelled() مقدار true برگرداند،
     * upload با IOException لغو می‌شود.
     */
    fun upload(
        zip: File,
        isCancelled: () -> Boolean,
        onProgress: (Long, Long) -> Unit
    ): String {
        val body = MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart("file", zip.name, object : RequestBody() {
                override fun contentType() = "application/zip".toMediaType()
                override fun contentLength() = zip.length()
                override fun writeTo(sink: BufferedSink) {
                    val total = zip.length()
                    var sent = 0L
                    zip.inputStream().use { input ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            if (isCancelled()) throw IOException("upload cancelled")
                            val n = input.read(buf)
                            if (n == -1) break
                            sink.write(buf, 0, n)
                            sent += n
                            onProgress(sent, total)
                        }
                    }
                }
            })
            .build()
        val req = Request.Builder().url("$base/reconstruct").post(body).build()
        client.newCall(req).execute().use { r ->
            val text = r.body?.string().orEmpty()
            if (!r.isSuccessful) throw IllegalStateException("upload HTTP ${r.code}: $text")
            return JSONObject(text).getString("job_id")
        }
    }

    fun status(jobId: String): ServerJob {
        val req = Request.Builder().url("$base/status/$jobId").get().build()
        client.newCall(req).execute().use { r ->
            val text = r.body?.string().orEmpty()
            if (!r.isSuccessful) throw IllegalStateException("status HTTP ${r.code}: $text")
            val o = JSONObject(text)
            val res = o.optJSONObject("result") ?: JSONObject()
            val files = res.optJSONObject("files") ?: JSONObject()
            return ServerJob(
                status = o.optString("status"),
                stage = o.optString("stage"),
                progress = o.optDouble("progress", 0.0).toFloat(),
                error = o.optString("error"),
                glb = files.optString("model.glb"),
                obj = files.optString("mesh.obj"),
                ply = files.optString("dense.ply"),
                meshed = files.optString("meshed.ply"),
                texture = files.optString("texture.png")
            )
        }
    }

    fun cancel(jobId: String) {
        runCatching {
            val req = Request.Builder().url("$base/cancel/$jobId")
                .post("".toRequestBody()).build()
            client.newCall(req).execute().close()
        }
    }

    fun download(path: String, dest: File) {
        val req = Request.Builder().url("$base$path").get().build()
        client.newCall(req).execute().use { r ->
            if (!r.isSuccessful) throw IllegalStateException("download HTTP ${r.code}")
            dest.parentFile?.mkdirs()
            val tmp = File(dest.parentFile, dest.name + ".part")
            r.body!!.byteStream().use { input ->
                tmp.outputStream().use { out -> input.copyTo(out, 1 shl 16) }
            }
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
        }
    }
}
