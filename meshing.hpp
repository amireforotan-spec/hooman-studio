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
using ProgressFn = std::function<bool(const char*, float)>;

struct Mesh {
    std::vector<cv::Vec3f> vertices;    // world coords
    std::vector<cv::Vec3f> normals;     // per-vertex (smooth, from geometry)
    std::vector<cv::Vec3b> colors;      // per-vertex (BGR from best camera)
    std::vector<cv::Vec3i> triangles;   // vertex indices
};

// Poisson-lite: SDF from oriented points + Surface Nets.
// gridResolution: 64, 96, or 128. Higher = more detail, more memory.
// Returns empty mesh if points < 100.
Mesh buildMeshFromPoints(const std::vector<DensePoint>& points,
                         int gridResolution = 96,
                         const ProgressFn& progress = {},
                         float p0 = 0.f, float p1 = 1.f);

// Color mesh from registered source images. Best camera per face,
// colors averaged to vertices. Reads images from disk.
void colorMeshFromImages(Mesh& mesh, const State& state,
                         const ProgressFn& progress = {},
                         float p0 = 0.f, float p1 = 1.f);

// Binary PLY with vertex colors + triangle faces.
// element vertex N: x y z nx ny nz red green blue (27 bytes each)
// element face M: list uchar int vertex_indices (13 bytes each)
bool writeMeshPly(const std::string& path, const Mesh& mesh);

}  // namespace parallax
