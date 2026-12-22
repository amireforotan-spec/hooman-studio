// Parallax: JNI bridge for io.github.foadsf.parallax.NativeCore.
// SPDX-License-Identifier: GPL-3.0-or-later
#include <algorithm>
#include <android/bitmap.h>
#include <android/log.h>
#include <cstring>
#include <fstream>
#include <jni.h>
#include <opencv2/core/utility.hpp>
#include <opencv2/imgcodecs.hpp>
#include <sstream>
#include <string>
#include <unordered_map>

#include "core.hpp"
#include "internal.hpp"
#include "live.hpp"
#include "meshing.hpp"
#include "probe.hpp"

#define LOG_TAG "Parallax"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)

using namespace parallax;

namespace {

Tracker gTracker;

bool frameFrom(JNIEnv* env, jobject y, jobject u, jobject v, jint w, jint h, jint ys, jint uvs, jint uvp, YuvFrame& f) {
    f.y = static_cast<const uint8_t*>(env->GetDirectBufferAddress(y));
    f.u = static_cast<const uint8_t*>(env->GetDirectBufferAddress(u));
    f.v = static_cast<const uint8_t*>(env->GetDirectBufferAddress(v));
    f.width = w;
    f.height = h;
    f.yStride = ys;
    f.uvStride = uvs;
    f.uvPixelStride = uvp;
    return f.y && f.u && f.v && w > 0 && h > 0;
}

std::string str(JNIEnv* env, jstring s) {
    const char* c = env->GetStringUTFChars(s, nullptr);
    std::string out(c);
    env->ReleaseStringUTFChars(s, c);
    return out;
}

// ---------------------------------------------------------------------------
// PLY reader for dense.ply (binary LE, 27 bytes per vertex)
// ---------------------------------------------------------------------------
std::vector<DensePoint> readDensePly(const std::string& path) {
    std::vector<DensePoint> pts;
    std::ifstream f(path, std::ios::binary);
    if (!f) return pts;
    std::string line;
    int n = 0;
    while (std::getline(f, line)) {
        if (line.rfind("element vertex ", 0) == 0) {
            try { n = std::stoi(line.substr(15)); } catch (...) {}
        }
        if (line == "end_header") break;
    }
    if (n <= 0) return pts;
    pts.resize(n);
    for (int i = 0; i < n; ++i) {
        char buf[27];
        if (!f.read(buf, 27)) { pts.resize(i); break; }
        std::memcpy(&pts[i].X[0], buf, 12);
        std::memcpy(&pts[i].n[0], buf + 12, 12);
        pts[i].rgb = cv::Vec3b((uchar)buf[24], (uchar)buf[25], (uchar)buf[26]);
    }
    return pts;
}

// ---------------------------------------------------------------------------
// COLMAP text model parsers
// ---------------------------------------------------------------------------
struct ColmapCam {
    int width = 0, height = 0;
    double fx = 0, fy = 0, cx = 0, cy = 0;
    double k1 = 0, k2 = 0, p1 = 0, p2 = 0;
};

std::unordered_map<int, ColmapCam> parseColmapCameras(const std::string& dir) {
    std::unordered_map<int, ColmapCam> cams;
    std::ifstream f(dir + "/cameras.txt");
    if (!f) return cams;
    std::string line;
    while (std::getline(f, line)) {
        if (line.empty() || line[0] == '#') continue;
        std::istringstream ss(line);
        int id; std::string model; int w, h;
        if (!(ss >> id >> model >> w >> h)) continue;
        ColmapCam c;
        c.width = w; c.height = h;
        if (model == "OPENCV") {
            ss >> c.fx >> c.fy >> c.cx >> c.cy >> c.k1 >> c.k2 >> c.p1 >> c.p2;
            c.cx -= 0.5; c.cy -= 0.5;
        } else if (model == "SIMPLE_PINHOLE") {
            double f0, cx0, cy0;
            ss >> f0 >> cx0 >> cy0;
            c.fx = c.fy = f0;
            c.cx = cx0 - 0.5; c.cy = cy0 - 0.5;
        } else if (model == "PINHOLE") {
            ss >> c.fx >> c.fy >> c.cx >> c.cy;
            c.cx -= 0.5; c.cy -= 0.5;
        } else {
            continue;
        }
        cams[id] = c;
    }
    return cams;
}

struct ColmapImage {
    int id = 0;
    int camId = 0;
    cv::Matx33d R;
    cv::Vec3d t;
    std::string name;
};

std::vector<ColmapImage> parseColmapImages(const std::string& dir) {
    std::vector<ColmapImage> imgs;
    std::ifstream f(dir + "/images.txt");
    if (!f) return imgs;
    std::string line;
    bool expectPose = true;
    while (std::getline(f, line)) {
        if (line.empty() || line[0] == '#') continue;
        if (!expectPose) { expectPose = true; continue; }
        expectPose = false;
        std::istringstream ss(line);
        ColmapImage ci;
        double qw, qx, qy, qz, tx, ty, tz;
        int camId;
        if (!(ss >> ci.id >> qw >> qx >> qy >> qz >> tx >> ty >> tz >> camId)) continue;
        std::getline(ss, ci.name);
        while (!ci.name.empty() && (ci.name[0] == ' ' || ci.name[0] == '/'))
            ci.name.erase(0, 1);
        ci.camId = camId;
        ci.t = cv::Vec3d(tx, ty, tz);
        ci.R = cv::Matx33d(
            1 - 2*(qy*qy + qz*qz), 2*(qx*qy - qz*qw), 2*(qx*qz + qy*qw),
            2*(qx*qy + qz*qw), 1 - 2*(qx*qx + qz*qz), 2*(qy*qz - qx*qw),
            2*(qx*qz - qy*qw), 2*(qy*qz + qx*qw), 1 - 2*(qx*qx + qy*qy));
        imgs.push_back(ci);
    }
    return imgs;
}

// ---------------------------------------------------------------------------
// Mesh building from dense.ply + COLMAP sparse/0/
// ---------------------------------------------------------------------------
void buildMeshFromResult(JNIEnv* env, jobjectArray images, int ni,
                         const std::string& outDirStr,
                         const std::function<bool(const std::string&, float)>& fn) {
    const std::string densePly = outDirStr + "/dense.ply";
    std::vector<DensePoint> dense = readDensePly(densePly);
    if (dense.size() < 100) {
        LOGI("mesh: skipping (only %zu dense points)", dense.size());
        return;
    }

    LOGI("mesh: building from %zu dense points...", dense.size());
    Mesh mesh = buildMeshFromPoints(dense, 96, fn, 0.80f, 0.88f);
    if (mesh.triangles.empty()) {
        LOGI("mesh: no triangles produced");
        return;
    }
    LOGI("mesh: %zu vertices, %zu triangles", mesh.vertices.size(), mesh.triangles.size());

    // Build texturing cameras
    auto colmapCams = parseColmapCameras(outDirStr + "/sparse/0");
    auto colmapImgs = parseColmapImages(outDirStr + "/sparse/0");
    std::vector<TexturingCamera> texCams;
    texCams.reserve(colmapImgs.size());

    for (const auto& ci : colmapImgs) {
        auto it = colmapCams.find(ci.camId);
        if (it == colmapCams.end()) continue;
        const ColmapCam& cc = it->second;

        int jniIdx = ci.id - 1;
        if (jniIdx < 0 || jniIdx >= ni) continue;

        auto js = (jstring)env->GetObjectArrayElement(images, jniIdx);
        std::string path = str(env, js);
        env->DeleteLocalRef(js);

        cv::Mat img = cv::imread(path, cv::IMREAD_COLOR);
        if (img.empty()) continue;

        TexturingCamera tc;
        tc.R = ci.R;
        tc.t = ci.t;
        tc.centre = cv::Vec3d(-(ci.R.t() * ci.t));
        tc.K = cv::Matx33d(cc.fx, 0, cc.cx,
                           0, cc.fy, cc.cy,
                           0, 0, 1);
        tc.dist = cv::Vec4d(cc.k1, cc.k2, cc.p1, cc.p2);
        tc.image = img;
        texCams.push_back(std::move(tc));
    }
    LOGI("mesh: %zu texturing cameras loaded", texCams.size());

    if (!texCams.empty()) {
        colorMeshFromImages(mesh, texCams, fn, 0.88f, 0.97f);
    }

    const std::string meshPath = outDirStr + "/mesh.ply";
    if (writeMeshPly(meshPath, mesh)) {
        LOGI("mesh: wrote %s", meshPath.c_str());
    } else {
        LOGI("mesh: failed to write %s", meshPath.c_str());
    }
}

}  // namespace

extern "C" {

JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_buildInfo(JNIEnv* env, jobject) {
    const std::string info = "OpenCV " CV_VERSION ", " + std::to_string(cv::getNumberOfCPUs()) + " CPUs, " +
                             std::to_string(cv::getNumThreads()) + " threads";
    return env->NewStringUTF(info.c_str());
}

JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_cpuFeatures(JNIEnv* env, jobject) {
    return env->NewStringUTF(cpuFeatures().c_str());
}

JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_openclSummary(JNIEnv* env, jobject) {
    return env->NewStringUTF(openclSummary().c_str());
}
JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_vulkanSummary(JNIEnv* env, jobject) {
    return env->NewStringUTF(vulkanSummary().c_str());
}
JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_npuSummary(JNIEnv* env, jobject) {
    return env->NewStringUTF(npuSummary().c_str());
}

JNIEXPORT void JNICALL Java_io_github_foadsf_parallax_NativeCore_trackerReset(JNIEnv*, jobject) { gTracker.reset(); }

JNIEXPORT void JNICALL Java_io_github_foadsf_parallax_NativeCore_trackerMarkKeyframe(JNIEnv*, jobject) {
    gTracker.markKeyframe();
}

JNIEXPORT jint JNICALL Java_io_github_foadsf_parallax_NativeCore_trackFrame(
    JNIEnv* env, jobject, jobject y, jobject u, jobject v, jint w, jint h, jint ys, jint uvs, jint uvp, jobject preview,
    jint rotation, jboolean track, jfloatArray out, jfloatArray pts) {
    YuvFrame f;
    if (!frameFrom(env, y, u, v, w, h, ys, uvs, uvp, f)) return 0;
    if (preview) {
        AndroidBitmapInfo info;
        void* pixels = nullptr;
        if (AndroidBitmap_getInfo(env, preview, &info) == ANDROID_BITMAP_RESULT_SUCCESS &&
            info.format == ANDROID_BITMAP_FORMAT_RGBA_8888 &&
            AndroidBitmap_lockPixels(env, preview, &pixels) == ANDROID_BITMAP_RESULT_SUCCESS) {
            renderPreview(f, rotation, static_cast<uint8_t*>(pixels), int(info.width), int(info.height), int(info.stride));
            AndroidBitmap_unlockPixels(env, preview);
        }
    }
    if (!track) return 0;
    const TrackResult r = gTracker.process(f);
    const jfloat o[8] = {r.progress, r.sharpness, r.meanY, r.darkRatio, r.clipRatio, r.keyframe ? 1.f : 0.f,
                         float(r.tracked), r.sharp ? 1.f : 0.f};
    env->SetFloatArrayRegion(out, 0, std::min<jsize>(8, env->GetArrayLength(out)), o);
    const int cap = env->GetArrayLength(pts) / 4;
    const int n = std::min(cap, int(r.points.size()));
    std::vector<jfloat> buf(size_t(n) * 4);
    for (int i = 0; i < n; ++i) {
        buf[4 * i] = r.points[i].x; buf[4 * i + 1] = r.points[i].y;
        buf[4 * i + 2] = r.anchors[i].x; buf[4 * i + 3] = r.anchors[i].y;
    }
    if (n > 0) env->SetFloatArrayRegion(pts, 0, 4 * n, buf.data());
    return n;
}

JNIEXPORT jboolean JNICALL Java_io_github_foadsf_parallax_NativeCore_saveJpeg(JNIEnv* env, jobject, jobject y, jobject u,
                                                                              jobject v, jint w, jint h, jint ys, jint uvs,
                                                                              jint uvp, jstring path, jint quality) {
    YuvFrame f;
    if (!frameFrom(env, y, u, v, w, h, ys, uvs, uvp, f)) return JNI_FALSE;
    return saveJpeg(f, str(env, path), quality) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jstring JNICALL Java_io_github_foadsf_parallax_NativeCore_reconstruct(
    JNIEnv* env, jobject, jdoubleArray cameras, jintArray cameraFlags, jobjectArray images, jintArray imageCams,
    jintArray imageRig, jfloatArray imageUp, jdoubleArray imageMotion, jstring outDir, jstring imageRoot, jintArray options, jobject progress) {
    Options opt;
    {
        jint o[6] = {1, 0, 0, 0, 0, 0};
        env->GetIntArrayRegion(options, 0, std::min<jsize>(6, env->GetArrayLength(options)), o);
        opt.dense = o[0] != 0;
        opt.featureMaxSide = o[1];
        opt.maxFeatures = o[2];
        opt.denseMaxSide = o[3];
        opt.maxDenseImages = o[4];
        opt.markerSizeMm = o[5];
    }
    configureOptimalThreads();
    Reconstructor rec(opt);
    const int nc = env->GetArrayLength(cameraFlags);
    std::vector<jdouble> c(size_t(nc) * 15);
    std::vector<jint> flags(nc);
    env->GetDoubleArrayRegion(cameras, 0, jsize(c.size()), c.data());
    env->GetIntArrayRegion(cameraFlags, 0, nc, flags.data());
    for (int k = 0; k < nc; ++k) {
        const double* p = &c[size_t(k) * 15];
        CameraModel m;
        m.id = int(p[0]);
        m.width = int(p[1]);
        m.height = int(p[2]);
        m.fx = p[3]; m.fy = p[4]; m.cx = p[5]; m.cy = p[6];
        m.k1 = p[7]; m.k2 = p[8]; m.p1 = p[9]; m.p2 = p[10]; m.k3 = p[11];
        m.lensX = p[12]; m.lensY = p[13]; m.lensZ = p[14];
        m.calibrated = flags[k] & 1;
        m.hasLensPosition = flags[k] & 2;
        rec.addCamera(m);
    }
    const int ni = env->GetArrayLength(images);
    std::vector<jint> cams(ni), rig(ni);
    std::vector<jfloat> up(size_t(ni) * 3);
    env->GetIntArrayRegion(imageCams, 0, ni, cams.data());
    env->GetIntArrayRegion(imageRig, 0, ni, rig.data());
    env->GetFloatArrayRegion(imageUp, 0, ni * 3, up.data());
    const int mStride = ni > 0 ? int(env->GetArrayLength(imageMotion) / ni) : 6;
    std::vector<jdouble> motion(size_t(ni) * mStride);
    if (ni > 0) env->GetDoubleArrayRegion(imageMotion, 0, ni * mStride, motion.data());
    for (int i = 0; i < ni; ++i) {
        auto js = static_cast<jstring>(env->GetObjectArrayElement(images, i));
        ImageInput in;
        in.path = str(env, js);
        env->DeleteLocalRef(js);
        in.cameraId = cams[i];
        in.rigGroup = rig[i];
        in.upX = up[3 * i];
        in.upY = up[3 * i + 1];
        in.upZ = up[3 * i + 2];
        const double* mo = &motion[size_t(i) * mStride];
        in.time = mo[0];
        in.rollingShutterSkew = mo[1];
        in.gyroX = mo[2]; in.gyroY = mo[3]; in.gyroZ = mo[4];
        in.hasGyro = mo[5] > 0.5;
        if (mStride >= 11 && mo[10] > 0.5) {
            in.imuQw = mo[6]; in.imuQx = mo[7]; in.imuQy = mo[8]; in.imuQz = mo[9];
            in.hasImuQuat = true;
        }
        rec.addImage(in);
    }

    jclass cls = env->GetObjectClass(progress);
    jmethodID cb = env->GetMethodID(cls, "onProgress", "(Ljava/lang/String;F)Z");
    auto fn = [&](const std::string& stage, float frac) -> bool {
        jstring s = env->NewStringUTF(stage.c_str());
        const jboolean keep = env->CallBooleanMethod(progress, cb, s, frac);
        env->DeleteLocalRef(s);
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            return false;
        }
        return keep == JNI_TRUE;
    };

    LOGI("reconstructing %d images, %d cameras", ni, nc);
    const std::string outDirStr = str(env, outDir);
    const Result r = rec.run(outDirStr, str(env, imageRoot), fn);
    LOGI("done: ok=%d registered=%d dense=%d", r.ok, r.imagesRegistered, r.densePoints);

    // Poisson-lite mesh + texturing from dense.ply (no core.cpp changes needed)
    if (r.ok && opt.dense && r.densePoints >= 100) {
        auto meshProgress = [&](const std::string& s, float f) -> bool {
            return fn(s, 0.85f + 0.15f * f);
        };
        buildMeshFromResult(env, images, ni, outDirStr, meshProgress);
    }

    return env->NewStringUTF(resultToJson(r).c_str());
}

}  // extern "C"
