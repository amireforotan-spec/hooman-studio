// Parallax: Poisson-lite mesh + texture from dense points.
// SPDX-License-Identifier: GPL-3.0-or-later
#include "meshing.hpp"
#include "internal.hpp"

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>

namespace parallax {
namespace {

struct Grid {
    int nx, ny, nz;
    float h;
    cv::Vec3f origin;
    std::vector<float> phi;

    inline size_t idx(int i, int j, int k) const {
        return (size_t(i) * (ny + 1) + j) * (nz + 1) + k;
    }
    inline float& at(int i, int j, int k) { return phi[idx(i, j, k)]; }
    inline const float& at(int i, int j, int k) const { return phi[idx(i, j, k)]; }
    inline cv::Vec3f pointAt(int i, int j, int k) const {
        return origin + cv::Vec3f(i * h, j * h, k * h);
    }
};

void splatToGrid(const std::vector<DensePoint>& points, Grid& g) {
    const int Px = g.nx + 1, Py = g.ny + 1, Pz = g.nz + 1;
    std::vector<float> wsum(g.phi.size(), 0.f);
    const float sigma = 1.0f;
    const float inv2s2 = 0.5f / (sigma * sigma);

    for (const auto& p : points) {
        int gx = int(std::floor((p.X[0] - g.origin[0]) / g.h));
        int gy = int(std::floor((p.X[1] - g.origin[1]) / g.h));
        int gz = int(std::floor((p.X[2] - g.origin[2]) / g.h));

        for (int dz = -1; dz <= 1; ++dz)
        for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx) {
            int i = gx + dx, j = gy + dy, k = gz + dz;
            if (i < 0 || i >= Px || j < 0 || j >= Py || k < 0 || k >= Pz) continue;

            cv::Vec3f v = g.pointAt(i, j, k);
            cv::Vec3f d = v - p.X;
            float dist2 = d[0]*d[0] + d[1]*d[1] + d[2]*d[2];
            float w = std::exp(-dist2 / (2.f * g.h * g.h) * inv2s2 * 2.f);
            float dist = std::sqrt(dist2);
            if (dist < 1e-8f) continue;
            float value = (d[0]*p.n[0] + d[1]*p.n[1] + d[2]*p.n[2]) / dist;

            size_t id = g.idx(i, j, k);
            g.phi[id] += w * value;
            wsum[id]  += w;
        }
    }
    for (size_t id = 0; id < g.phi.size(); ++id) {
        if (wsum[id] > 1e-8f) g.phi[id] /= wsum[id];
        else g.phi[id] = 0.f;
    }
}

void surfaceNets(const Grid& g, Mesh& mesh) {
    const int nx = g.nx, ny = g.ny, nz = g.nz;
    std::vector<int> cellVert(size_t(nx) * ny * nz, -1);
    static const int EDGES[12][2] = {
        {0,1},{2,3},{4,5},{6,7},
        {0,2},{1,3},{4,6},{5,7},
        {0,4},{1,5},{2,6},{3,7}
    };
    auto cornerOffset = [](int c, int& di, int& dj, int& dk) {
        di = c & 1; dj = (c >> 1) & 1; dk = (c >> 2) & 1;
    };

    for (int i = 0; i < nx; ++i)
    for (int j = 0; j < ny; ++j)
    for (int k = 0; k < nz; ++k) {
        float corners[8];
        for (int c = 0; c < 8; ++c) {
            int di, dj, dk;
            cornerOffset(c, di, dj, dk);
            corners[c] = g.at(i + di, j + dj, k + dk);
        }
        bool anyPos = false, anyNeg = false;
        for (int c = 0; c < 8; ++c) {
            if (corners[c] > 0.f) anyPos = true;
            if (corners[c] < 0.f) anyNeg = true;
        }
        if (!anyPos || !anyNeg) continue;

        cv::Vec3f acc(0.f, 0.f, 0.f);
        int cnt = 0;
        for (int e = 0; e < 12; ++e) {
            int ca = EDGES[e][0], cb = EDGES[e][1];
            float pa = corners[ca], pb = corners[cb];
            if ((pa > 0.f) == (pb > 0.f)) continue;
            float denom = pa - pb;
            if (std::abs(denom) < 1e-9f) continue;
            float t = pa / denom;
            if (!std::isfinite(t)) continue;

            int dai, daj, dak, dbi, dbj, dbk;
            cornerOffset(ca, dai, daj, dak);
            cornerOffset(cb, dbi, dbj, dbk);
            cv::Vec3f A = g.pointAt(i + dai, j + daj, k + dak);
            cv::Vec3f B = g.pointAt(i + dbi, j + dbj, k + dbk);
            acc += A + t * (B - A);
            ++cnt;
        }
        if (cnt == 0) continue;

        cv::Vec3f vpos = acc * (1.f / cnt);
        int vi = int(mesh.vertices.size());
        mesh.vertices.push_back(vpos);
        mesh.normals.push_back(cv::Vec3f(0.f, 0.f, 1.f));
        mesh.colors.push_back(cv::Vec3b(128, 128, 128));
        cellVert[(size_t(i) * ny + j) * nz + k] = vi;
    }

    auto emitQuad = [&](int v0, int v1, int v2, int v3) {
        if (v0 < 0 || v1 < 0 || v2 < 0 || v3 < 0) return;
        mesh.triangles.push_back(cv::Vec3i(v0, v1, v2));
        mesh.triangles.push_back(cv::Vec3i(v0, v2, v3));
    };

    for (int i = 0; i < nx; ++i)
    for (int j = 1; j < ny; ++j)
    for (int k = 1; k < nz; ++k) {
        if ((g.at(i, j, k) > 0.f) == (g.at(i + 1, j, k) > 0.f)) continue;
        emitQuad(cellVert[(size_t(i) * ny + (j - 1)) * nz + (k - 1)],
                 cellVert[(size_t(i) * ny + j)       * nz + (k - 1)],
                 cellVert[(size_t(i) * ny + j)       * nz + k],
                 cellVert[(size_t(i) * ny + (j - 1)) * nz + k]);
    }

    for (int i = 1; i < nx; ++i)
    for (int j = 0; j < ny; ++j)
    for (int k = 1; k < nz; ++k) {
        if ((g.at(i, j, k) > 0.f) == (g.at(i, j + 1, k) > 0.f)) continue;
        emitQuad(cellVert[(size_t(i - 1) * ny + j) * nz + (k - 1)],
                 cellVert[(size_t(i - 1) * ny + j) * nz + k],
                 cellVert[(size_t(i)     * ny + j) * nz + k],
                 cellVert[(size_t(i)     * ny + j) * nz + (k - 1)]);
    }

    for (int i = 1; i < nx; ++i)
    for (int j = 1; j < ny; ++j)
    for (int k = 0; k < nz; ++k) {
        if ((g.at(i, j, k) > 0.f) == (g.at(i, j, k + 1) > 0.f)) continue;
        emitQuad(cellVert[(size_t(i - 1) * ny + (j - 1)) * nz + k],
                 cellVert[(size_t(i)     * ny + (j - 1)) * nz + k],
                 cellVert[(size_t(i)     * ny + j)       * nz + k],
                 cellVert[(size_t(i - 1) * ny + j)       * nz + k]);
    }
}

void compactMesh(Mesh& mesh, const std::vector<DensePoint>& points) {
    if (mesh.triangles.empty()) return;
    cv::Vec3d faceSum(0, 0, 0), pointSum(0, 0, 0);
    for (const auto& t : mesh.triangles) {
        const cv::Vec3f& A = mesh.vertices[t[0]];
        const cv::Vec3f& B = mesh.vertices[t[1]];
        const cv::Vec3f& C = mesh.vertices[t[2]];
        faceSum += cv::Vec3d(B - A).cross(cv::Vec3d(C - A));
    }
    for (const auto& p : points) pointSum += cv::Vec3d(p.n[0], p.n[1], p.n[2]);
    if (faceSum.dot(pointSum) < 0.0) {
        for (auto& t : mesh.triangles) std::swap(t[1], t[2]);
    }

    std::vector<int> remap(mesh.vertices.size(), -1);
    std::vector<cv::Vec3f> verts, norms;
    std::vector<cv::Vec3b> cols;
    verts.reserve(mesh.vertices.size());
    norms.reserve(mesh.normals.size());
    cols.reserve(mesh.colors.size());

    for (auto& t : mesh.triangles) {
        for (int q = 0; q < 3; ++q) {
            int old = t[q];
            if (remap[old] < 0) {
                remap[old] = int(verts.size());
                verts.push_back(mesh.vertices[old]);
                norms.push_back(mesh.normals[old]);
                cols.push_back(mesh.colors[old]);
            }
            t[q] = remap[old];
        }
    }
    mesh.vertices = std::move(verts);
    mesh.normals  = std::move(norms);
    mesh.colors   = std::move(cols);
}

void computeSmoothNormals(Mesh& mesh) {
    std::vector<cv::Vec3f> acc(mesh.vertices.size(), cv::Vec3f(0.f, 0.f, 0.f));
    for (const auto& t : mesh.triangles) {
        const cv::Vec3f& A = mesh.vertices[t[0]];
        const cv::Vec3f& B = mesh.vertices[t[1]];
        const cv::Vec3f& C = mesh.vertices[t[2]];
        cv::Vec3f n = (B - A).cross(C - A);
        float len = cv::norm(n);
        if (len > 1e-12f) n /= len;
        acc[t[0]] += n;
        acc[t[1]] += n;
        acc[t[2]] += n;
    }
    for (size_t i = 0; i < acc.size(); ++i) {
        float len = cv::norm(acc[i]);
        mesh.normals[i] = (len > 1e-12f) ? (acc[i] / len) : cv::Vec3f(0.f, 0.f, 1.f);
    }
}

bool project(const TexturingCamera& c, const cv::Vec3d& X, cv::Point2d& px) {
    cv::Vec3d pc = c.R * X + c.t;
    if (pc[2] <= 1e-6) return false;
    double x = pc[0] / pc[2], y = pc[1] / pc[2];
    double r2 = x*x + y*y;
    double radial = 1.0 + c.dist[0]*r2 + c.dist[1]*r2*r2;
    double dx = 2.0*c.dist[2]*x*y + c.dist[3]*(r2 + 2.0*x*x);
    double dy = 2.0*c.dist[3]*x*y + c.dist[2]*(r2 + 2.0*y*y);
    double xd = x * radial + dx;
    double yd = y * radial + dy;
    px.x = c.K(0,0) * xd + c.K(0,2);
    px.y = c.K(1,1) * yd + c.K(1,2);
    return true;
}

inline cv::Vec3b sample(const cv::Mat& img, double u, double v) {
    int x = int(std::floor(u + 0.5));
    int y = int(std::floor(v + 0.5));
    if (x < 0 || y < 0 || x >= img.cols || y >= img.rows) return cv::Vec3b(0, 0, 0);
    return img.at<cv::Vec3b>(y, x);
}

}  // namespace

Mesh buildMeshFromPoints(const std::vector<DensePoint>& points,
                         int gridResolution,
                         const ProgressFn& progress,
                         float p0, float p1) {
    Mesh mesh;
    if (points.size() < 100) return mesh;
    if (progress && !progress("Mesh: bounds", p0)) return mesh;

    cv::Vec3f minp(1e30f, 1e30f, 1e30f), maxp(-1e30f, -1e30f, -1e30f);
    for (const auto& p : points) {
        minp[0] = std::min(minp[0], p.X[0]);
        minp[1] = std::min(minp[1], p.X[1]);
        minp[2] = std::min(minp[2], p.X[2]);
        maxp[0] = std::max(maxp[0], p.X[0]);
        maxp[1] = std::max(maxp[1], p.X[1]);
        maxp[2] = std::max(maxp[2], p.X[2]);
    }
    cv::Vec3f range = maxp - minp;
    float maxExtent = std::max({range[0], range[1], range[2]});
    if (maxExtent <= 0.f) return mesh;

    float pad = maxExtent * 0.05f;
    for (int i = 0; i < 3; ++i) { minp[i] -= pad; maxp[i] += pad; }
    range = maxp - minp;
    maxExtent += 2.f * pad;

    int N = std::max(32, std::min(gridResolution, 160));
    float h = maxExtent / float(N);
    Grid g;
    g.h = h;
    g.nx = std::max(1, int(std::ceil(range[0] / h)));
    g.ny = std::max(1, int(std::ceil(range[1] / h)));
    g.nz = std::max(1, int(std::ceil(range[2] / h)));
    g.origin = minp;
    g.phi.assign(size_t(g.nx + 1) * (g.ny + 1) * (g.nz + 1), 0.f);

    if (progress && !progress("Mesh: splatting", p0 + 0.1f * (p1 - p0))) return mesh;
    splatToGrid(points, g);

    if (progress && !progress("Mesh: extracting surface", p0 + 0.4f * (p1 - p0))) return mesh;
    surfaceNets(g, mesh);
    if (mesh.triangles.empty()) return mesh;

    if (progress && !progress("Mesh: cleanup", p0 + 0.7f * (p1 - p0))) return mesh;
    compactMesh(mesh, points);
    computeSmoothNormals(mesh);

    if (progress) progress("Mesh: done", p1);
    return mesh;
}

void colorMeshFromImages(Mesh& mesh,
                         const std::vector<TexturingCamera>& cams,
                         const ProgressFn& progress,
                         float p0, float p1) {
    if (mesh.triangles.empty() || cams.empty()) return;

    std::vector<cv::Vec3d> colAcc(mesh.vertices.size(), cv::Vec3d(0, 0, 0));
    std::vector<int>       colCnt(mesh.vertices.size(), 0);

    const size_t T = mesh.triangles.size();
    for (size_t ti = 0; ti < T; ++ti) {
        if (progress && (ti & 0xFF) == 0) {
            float f = p0 + (p1 - p0) * (float(ti) / float(T));
            if (!progress("Texturing", f)) return;
        }
        const cv::Vec3i& t = mesh.triangles[ti];
        const cv::Vec3f& A = mesh.vertices[t[0]];
        const cv::Vec3f& B = mesh.vertices[t[1]];
        const cv::Vec3f& C = mesh.vertices[t[2]];
        cv::Vec3f centroid = (A + B + C) * (1.f / 3.f);
        cv::Vec3f fn = (B - A).cross(C - A);
        float fnlen = cv::norm(fn);
        if (fnlen < 1e-12f) continue;
        fn /= fnlen;

        int bestCam = -1;
        float bestScore = 0.f;
        for (size_t ci = 0; ci < cams.size(); ++ci) {
            cv::Vec3d toCam = cams[ci].centre - cv::Vec3d(centroid);
            double d = cv::norm(toCam);
            if (d < 1e-6) continue;
            float cosang = float(toCam.dot(cv::Vec3d(fn))) / float(d);
            if (cosang <= 0.1f) continue;
            cv::Point2d pA, pB, pC;
            if (!project(cams[ci], cv::Vec3d(A), pA)) continue;
            if (!project(cams[ci], cv::Vec3d(B), pB)) continue;
            if (!project(cams[ci], cv::Vec3d(C), pC)) continue;
            const int W = cams[ci].image.cols, H = cams[ci].image.rows;
            if (pA.x < 0 || pA.x >= W || pA.y < 0 || pA.y >= H) continue;
            if (pB.x < 0 || pB.x >= W || pB.y < 0 || pB.y >= H) continue;
            if (pC.x < 0 || pC.x >= W || pC.y < 0 || pC.y >= H) continue;
            if (cosang > bestScore) { bestScore = cosang; bestCam = int(ci); }
        }
        if (bestCam < 0) continue;

        cv::Point2d pA, pB, pC;
        project(cams[bestCam], cv::Vec3d(A), pA);
        project(cams[bestCam], cv::Vec3d(B), pB);
        project(cams[bestCam], cv::Vec3d(C), pC);
        const cv::Mat& img = cams[bestCam].image;
        cv::Vec3b cA = sample(img, pA.x, pA.y);
        cv::Vec3b cB = sample(img, pB.x, pB.y);
        cv::Vec3b cC = sample(img, pC.x, pC.y);

        colAcc[t[0]] += cv::Vec3d(cA[0], cA[1], cA[2]); colCnt[t[0]]++;
        colAcc[t[1]] += cv::Vec3d(cB[0], cB[1], cB[2]); colCnt[t[1]]++;
        colAcc[t[2]] += cv::Vec3d(cC[0], cC[1], cC[2]); colCnt[t[2]]++;
    }

    for (size_t vi = 0; vi < mesh.vertices.size(); ++vi) {
        if (colCnt[vi] > 0) {
            const cv::Vec3d& a = colAcc[vi];
            mesh.colors[vi] = cv::Vec3b(
                cv::saturate_cast<uchar>(a[0] / colCnt[vi]),
                cv::saturate_cast<uchar>(a[1] / colCnt[vi]),
                cv::saturate_cast<uchar>(a[2] / colCnt[vi]));
        }
    }
}

bool writeMeshPly(const std::string& path, const Mesh& mesh) {
    std::ofstream f(path, std::ios::binary);
    if (!f) return false;

    f << "ply\n"
      << "format binary_little_endian 1.0\n"
      << "comment Parallax Poisson-lite mesh\n"
      << "element vertex " << mesh.vertices.size() << "\n"
      << "property float x\n"
      << "property float y\n"
      << "property float z\n"
      << "property float nx\n"
      << "property float ny\n"
      << "property float nz\n"
      << "property uchar red\n"
      << "property uchar green\n"
      << "property uchar blue\n"
      << "element face " << mesh.triangles.size() << "\n"
      << "property list uchar int vertex_indices\n"
      << "end_header\n";

    std::vector<char> buf(mesh.vertices.size() * 27);
    char* w = buf.data();
    for (size_t i = 0; i < mesh.vertices.size(); ++i) {
        std::memcpy(w, &mesh.vertices[i][0], 12);
        std::memcpy(w + 12, &mesh.normals[i][0], 12);
        w[24] = char(mesh.colors[i][0]);
        w[25] = char(mesh.colors[i][1]);
        w[26] = char(mesh.colors[i][2]);
        w += 27;
    }
    f.write(buf.data(), std::streamsize(buf.size()));

    std::vector<char> fbuf(mesh.triangles.size() * 13);
    w = fbuf.data();
    for (const auto& t : mesh.triangles) {
        *w++ = char(3);
        std::memcpy(w, &t[0], 4); w += 4;
        std::memcpy(w, &t[1], 4); w += 4;
        std::memcpy(w, &t[2], 4); w += 4;
    }
    f.write(fbuf.data(), std::streamsize(fbuf.size()));
    return bool(f);
}

}  // namespace parallax
