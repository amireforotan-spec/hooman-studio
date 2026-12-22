"""COLMAP mesh_texturer -> OBJ + MTL (one vt per face corner)."""
from __future__ import annotations
import argparse, os, struct, sys

_SCALAR = {
    "char": ("b", 1), "int8": ("b", 1), "uchar": ("B", 1), "uint8": ("B", 1),
    "short": ("h", 2), "int16": ("h", 2), "ushort": ("H", 2), "uint16": ("H", 2),
    "int": ("i", 4), "int32": ("i", 4), "uint": ("I", 4), "uint32": ("I", 4),
    "float": ("f", 4), "float32": ("f", 4), "double": ("d", 8), "float64": ("d", 8),
}

def _norm(v):
    l = (v[0]*v[0] + v[1]*v[1] + v[2]*v[2]) ** 0.5 or 1.0
    return (v[0]/l, v[1]/l, v[2]/l)

def convert(ply_path: str, obj_path: str, flip_v: bool = False) -> dict:
    with open(ply_path, "rb") as f:
        raw_header = bytearray()
        while True:
            line = f.readline()
            if not line:
                raise ValueError("PLY: end_header not found")
            raw_header += line
            if line.strip() == b"end_header":
                break

        fmt, nv, nf = None, 0, 0
        element, vprops, has_texcoord, texture = None, [], False, "texture.png"
        for ln in raw_header.decode("ascii", "replace").splitlines():
            p = ln.split()
            if not p:
                continue
            if p[0] == "format":
                fmt = p[1]
            elif p[0] == "comment" and len(p) >= 3 and p[1] == "TextureFile":
                texture = p[2]
            elif p[0] == "element":
                element = p[1]
                if element == "vertex":
                    nv = int(p[2])
                elif element == "face":
                    nf = int(p[2])
            elif p[0] == "property" and element == "vertex":
                if p[1] == "list":
                    raise ValueError("list property on vertices")
                vprops.append((p[2], p[1]))
            elif p[0] == "property" and element == "face":
                if p[1] == "list" and p[4] == "texcoord":
                    has_texcoord = True

        if fmt != "binary_little_endian":
            raise ValueError(f"unsupported PLY format: {fmt}")

        vfmt = "<" + "".join(_SCALAR[t][0] for _, t in vprops)
        vsize = struct.calcsize(vfmt)
        vidx = {name: i for i, (name, _) in enumerate(vprops)}
        for need in ("x", "y", "z"):
            if need not in vidx:
                raise ValueError(f"vertex property {need} missing")

        verts = []
        for _ in range(nv):
            vals = struct.unpack(vfmt, f.read(vsize))
            verts.append((vals[vidx["x"]], vals[vidx["y"]], vals[vidx["z"]]))

        faces, uvs = [], []
        for _ in range(nf):
            (n,) = struct.unpack("<B", f.read(1))
            if n != 3:
                raise ValueError("only triangles supported")
            a, b, c = struct.unpack("<iii", f.read(12))
            faces.append((a, b, c))
            if has_texcoord:
                (nt,) = struct.unpack("<B", f.read(1))
                if nt != 6:
                    raise ValueError("expected 6 texcoords")
                uv = struct.unpack("<6f", f.read(24))
                uvs.append(uv)
            if not (0 <= a < nv and 0 <= b < nv and 0 <= c < nv):
                raise ValueError("face index out of range")

    base = os.path.splitext(os.path.basename(obj_path))[0]
    mtl_name = base + ".mtl"
    with open(obj_path, "w", encoding="ascii") as out:
        out.write("# ply_textured_to_obj.py\n")
        out.write(f"mtllib {mtl_name}\no {base}\n")
        for x, y, z in verts:
            out.write(f"v {x:.6f} {y:.6f} {z:.6f}\n")
        vt_count = 0
        if has_texcoord:
            for uv in uvs:
                for k in (0, 2, 4):
                    u, v = uv[k], uv[k+1]
                    if flip_v:
                        v = 1.0 - v
                    out.write(f"vt {u:.6f} {v:.6f}\n")
                vt_count += 3
        vn_count = 0
        for a, b, c in faces:
            p0, p1, p2 = verts[a], verts[b], verts[c]
            e1 = (p1[0]-p0[0], p1[1]-p0[1], p1[2]-p0[2])
            e2 = (p2[0]-p0[0], p2[1]-p0[1], p2[2]-p0[2])
            n = _norm((e1[1]*e2[2]-e1[2]*e2[1],
                       e1[2]*e2[0]-e1[0]*e2[2],
                       e1[0]*e2[1]-e1[1]*e2[0]))
            out.write(f"vn {n[0]:.6f} {n[1]:.6f} {n[2]:.6f}\n")
            vn_count += 1
        out.write("usemtl material_0\ns off\n")
        if has_texcoord:
            for i, (a, b, c) in enumerate(faces):
                t = i * 3 + 1
                out.write(f"f {a+1}/{t}/{i+1} {b+1}/{t+1}/{i+1} {c+1}/{t+2}/{i+1}\n")
        else:
            for i, (a, b, c) in enumerate(faces):
                out.write(f"f {a+1}//{i+1} {b+1}//{i+1} {c+1}//{i+1}\n")

    with open(os.path.join(os.path.dirname(obj_path) or ".", mtl_name), "w",
              encoding="ascii") as m:
        m.write("newmtl material_0\nKa 0.200 0.200 0.200\nKd 1.000 1.000 1.000\n"
                "Ks 0.000 0.000 0.000\nd 1.0\nillum 1\n")
        m.write(f"map_Kd {texture}\n")

    return {"vertices": nv, "faces": nf, "uvs": vt_count, "texture": texture}

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("ply")
    ap.add_argument("obj")
    ap.add_argument("--flip-v", action="store_true")
    a = ap.parse_args()
    print(convert(a.ply, a.obj, a.flip_v))
