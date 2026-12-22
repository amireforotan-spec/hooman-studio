// Parallax: Poisson-lite mesh + texture from dense points.
// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <opencv2/core.hpp>
#include <functional>
#include <string>
#include <vector>

namespace parallax {

struct DensePoint;
struct State;
using ProgressFn = std::function<bool(const std::string&, float)>;

struct Mesh {
    std::vector<cv::Vec3f> vertices;
    std::vector<cv::Vec3f> normals;
    std::vector<cv::Vec3b> colors;
    std::vector<cv::Vec3i> triangles;
};

// Simple camera for texturing: intrinsics + pose + loaded image.
struct TexturingCamera {
    cv::Matx33d R;    // world -> camera
    cv::Vec3d   t;
    cv::Vec3d   centre;
    cv::Matx33d K;
    cv::Vec4d   dist;
    cv::Mat     image;
};

Mesh buildMeshFromPoints(const std::vector<DensePoint>& points,
                         int gridResolution,
                         const ProgressFn& progress,
                         float p0, float p1);

void colorMeshFromImages(Mesh& mesh,
                         const std::vector<TexturingCamera>& cams,
                         const ProgressFn& progress,
                         float p0, float p1);

bool writeMeshPly(const std::string& path, const Mesh& mesh);

}  // namespace parallax
