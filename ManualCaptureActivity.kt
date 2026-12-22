package io.github.foadsf.parallax

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.foadsf.parallax.server.ServerConfig
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.io.File

/**
 * صفحهٔ کپچر دستی.
 *   - پیش‌نمایش زندهٔ دوربین
 *   - دکمهٔ شاتر: هر بار لمس = دقیقاً یک عکس
 *   - دکمهٔ پایان اسکن مستقل از شاتر
 *   - تعداد عکس‌ها نامحدود
 * این Activity از داخل MainActivity باز می‌شود (نه LAUNCHER).
 */
class ManualCaptureActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                ManualScanScreen(onDone = { finish() })
            }
        }
    }
}

@Composable
private fun ManualScanScreen(onDone: () -> Unit) {
    val ctx = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()

    var granted by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED
        )
    }
    val ask = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted = it }

    LaunchedEffect(Unit) { if (!granted) ask.launch(Manifest.permission.CAMERA) }

    var controller by remember { mutableStateOf<ManualCaptureController?>(null) }
    var previewView by remember { mutableStateOf<PreviewView?>(null) }
    var count by remember { mutableStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var serverUrl by remember { mutableStateOf(ServerConfig.get(ctx)) }

    LaunchedEffect(granted, previewView) {
        val pv = previewView ?: return@LaunchedEffect
        if (!granted) return@LaunchedEffect
        val scan = ScanStore.create(ctx)
        val c = ManualCaptureController(ctx, owner, pv.surfaceProvider)
        runCatching { c.start(scan) }
            .onSuccess { controller = c; message = "آماده" }
            .onFailure { message = "خطای دوربین: ${it.message}" }
    }

    DisposableEffect(Unit) { onDispose { controller?.release() } }

    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(12.dp)) {
        AndroidView(
            factory = { PreviewView(it).also { pv -> previewView = pv } },
            modifier = Modifier.fillMaxWidth().weight(1f)
        )
        Spacer(Modifier.height(8.dp))
        Text("عکس‌ها: $count  ·  $message",
            style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(8.dp))
        OutlinedTextField(
            value = serverUrl,
            onValueChange = { serverUrl = it },
            label = { Text("آدرس سرور (http://IP:8000)") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(8.dp))
        Button(
            onClick = {
                val c = controller ?: return@Button
                if (busy) return@Button
                busy = true
                scope.launch {
                    runCatching { c.captureOne() }
                        .onSuccess { count = it; message = "یک عکس ذخیره شد" }
                        .onFailure { message = "خطای ثبت: ${it.message}" }
                    busy = false
                }
            },
            enabled = controller != null && !busy,
            modifier = Modifier.fillMaxWidth().height(56.dp)
        ) { Text(if (busy) "در حال ذخیره…" else "شاتر — یک عکس") }

        Spacer(Modifier.height(8.dp))
        OutlinedButton(
            onClick = {
                val c = controller ?: return@OutlinedButton
                ServerConfig.set(ctx, serverUrl)
                val scan = c.finish()
                if (scan == null) {
                    message = "حداقل ۳ عکس لازم است"
                } else {
                    runCatching {
                        File(scan.dir, "server.json").writeText(
                            JSONObject().put("baseUrl", serverUrl.trim()).toString()
                        )
                    }
                    c.release()
                    controller = null
                    ctx.startActivity(
                        Intent(ctx, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    )
                    onDone()
                }
            },
            enabled = count >= 3,
            modifier = Modifier.fillMaxWidth()
        ) { Text("پایان اسکن (مستقل)") }
    }
}
