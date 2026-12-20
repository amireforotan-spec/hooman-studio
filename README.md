# Hooman Studio 3D (Android beta)

Hooman Studio 3D is a tattoo-workflow fork of the open-source Parallax Android photogrammetry scanner. It is branded for Hooman Studio and tuned with a forearm-scanning capture workflow. The reconstruction engine is still the upstream Structure-from-Motion + dense stereo point-cloud pipeline.

## Forearm capture workflow

1. Keep the customer's forearm supported and completely still. **Move the phone around the arm; do not ask the customer to rotate or move the arm during capture.**
2. Use even, diffuse lighting. Avoid glare, motion blur, reflective lotion, and very plain backgrounds.
3. Include visible skin texture and surrounding context in the frame. Capture one slow ring at arm level and another slightly above/below.
4. For a metric scale, print `docs/scale-marker-60mm.svg` at 100% (verify the 60 mm edge with a ruler) and include it near the arm in the scan. A marker lying flat beside a curved forearm gives an approximate scale reference, not a medical-grade measurement.
5. Capture enough views for coverage, then stop and let reconstruction finish. Inspect the result before using it as a design reference.

## What this build really produces

- Camera-guided multi-view capture on Android.
- Sparse Structure-from-Motion reconstruction and dense stereo fusion.
- A coloured 3D point cloud with normals, viewable by orbit / pinch / pan.
- PLY export and a ZIP containing the COLMAP project.

## Important limitations

- The current engine exports a **point cloud, not a watertight textured mesh**. It does not yet support accurate skin-surface tattoo decals, UV mapping, automatic arm segmentation, or a finished tattoo preview wrapped around the forearm.
- A moving hand/arm is a non-rigid subject and can break photogrammetry. The arm must remain still while the phone moves around it.
- A single RGB camera cannot see hidden surfaces. The result is only as complete as the captured viewpoints.
- The Nothing Phone (1) does not have LiDAR. Scale requires a supported simultaneous camera rig or the printed scale marker.
- This is a technical beta; validate scan quality on a test object before relying on it for client design decisions.

## Build

Requires Java 17+, Android SDK platform `android-37.0`, build-tools `37.0.0`, NDK `30.0.16248370`, and CMake `4.1.2`.

```bash
sdkmanager "platforms;android-37.0" "build-tools;37.0.0" "ndk;30.0.16248370" "cmake;4.1.2"
./gradlew assembleRelease
```

The APK output path is `app/build/outputs/apk/release/`. This environment may not include the Android SDK, so a successful source package is not itself a compiled APK.

## Upstream and licence

This project is derived from [Parallax by Foadsf](https://github.com/Foadsf/parallax). The upstream GPL-3.0 licence and copyright notices are retained in `LICENSE`. Keep the GPL-3.0 terms when redistributing modified builds.
