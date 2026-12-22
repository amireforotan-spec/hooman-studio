#!/usr/bin/env bash
# add-server-mode.sh — یکپارچه‌سازی حالت سرور + کپچر دستی با build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
UPSTREAM="$ROOT/upstream"
PKG="$UPSTREAM/app/src/main/java/io/github/foadsf/parallax"
PKG_SERVER="$PKG/server"
RES_XML="$UPSTREAM/app/src/main/res/xml"

[ -d "$UPSTREAM" ] || { echo "خطا: ابتدا build.sh را اجرا کنید." >&2; exit 1; }
mkdir -p "$PKG_SERVER" "$RES_XML"

# ---- فایل‌های موردنیاز باید کنار این اسکریپت باشند ----
for f in ServerConfig.kt ServerClient.kt Reconstruction.kt \
         ManualCaptureController.kt ManualCaptureActivity.kt \
         network_security_config.xml; do
  if [ ! -f "$ROOT/$f" ]; then
    echo "خطا: فایل $f کنار اسکریپت یافت نشد." >&2
    exit 1
  fi
done

cp "$ROOT/ServerConfig.kt"            "$PKG_SERVER/ServerConfig.kt"
cp "$ROOT/ServerClient.kt"            "$PKG_SERVER/ServerClient.kt"
cp "$ROOT/Reconstruction.kt"          "$PKG/Reconstruction.kt"
cp "$ROOT/ManualCaptureController.kt" "$PKG/ManualCaptureController.kt"
cp "$ROOT/ManualCaptureActivity.kt"   "$PKG/ManualCaptureActivity.kt"
cp "$ROOT/MainActivity.kt" "$PKG/MainActivity.kt"
cp "$ROOT/network_security_config.xml" "$RES_XML/network_security_config.xml"

# ---- پچ app/build.gradle.kts ----
python3 - "$UPSTREAM" <<'PY'
import sys
from pathlib import Path
proj = Path(sys.argv[1])
gradle = proj / "app" / "build.gradle.kts"
s = gradle.read_text(encoding="utf-8")
if "camera-core:1.4.1" not in s:
    s += """

// --- Hooman server mode (add-server-mode.sh) ---
dependencies {
    implementation("androidx.camera:camera-core:1.4.1")
    implementation("androidx.camera:camera-camera2:1.4.1")
    implementation("androidx.camera:camera-lifecycle:1.4.1")
    implementation("androidx.camera:camera-view:1.4.1")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}
"""
    gradle.write_text(s, encoding="utf-8")
    print("  ✓ app/build.gradle.kts")
else:
    print("  ℹ وابستگی‌ها از قبل موجودند")
PY

# ---- پچ AndroidManifest.xml ----
python3 - "$UPSTREAM" <<'PY'
import re, sys
from pathlib import Path
proj = Path(sys.argv[1])
manifest = proj / "app" / "src" / "main" / "AndroidManifest.xml"
m = manifest.read_text(encoding="utf-8")

if "android.permission.INTERNET" not in m:
    m = re.sub(r"(<manifest\b[^>]*>)",
               r'\1\n    <uses-permission android:name="android.permission.INTERNET" />',
               m, count=1)

if "networkSecurityConfig" not in m:
    m = re.sub(r"<application\b",
               '<application\n        android:networkSecurityConfig="@xml/network_security_config"',
               m, count=1)

if 'android:name=".ManualCaptureActivity"' not in m:
    activity = """
        <activity
            android:name=".ManualCaptureActivity"
            android:exported="false"
            android:label="Manual Capture" />
"""
    m = m.replace("</application>", activity + "    </application>", 1)

manifest.write_text(m, encoding="utf-8")
print("  ✓ AndroidManifest.xml")
PY

echo "✅ حالت سرور اضافه شد."
