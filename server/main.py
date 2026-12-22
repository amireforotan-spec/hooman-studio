"""Hooman Studio reconstruction server: COLMAP 4.x -> GLB. No synthetic data."""
from __future__ import annotations

import asyncio
import json
import os
import shutil
import signal
import struct
import subprocess
import threading
import time
import uuid
import zipfile
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath

from fastapi import FastAPI, File, HTTPException, UploadFile
from fastapi.responses import FileResponse

from ply_textured_to_obj import convert as ply_to_obj

WORK = Path(os.environ.get("HOOMAN_WORK", "/data/jobs"))
WORK.mkdir(parents=True, exist_ok=True)
MAX_UPLOAD = int(os.environ.get("HOOMAN_MAX_UPLOAD_MB", "2048")) * 1024 * 1024
MAX_FILES = 400
MAX_TOTAL_UNCOMPRESSED = 4 * 1024 * 1024 * 1024
MAX_FILE = 40 * 1024 * 1024
RUN_TIMEOUT = int(os.environ.get("HOOMAN_TIMEOUT_S", "10800"))
RETENTION_S = int(os.environ.get("HOOMAN_RETENTION_S", "86400"))
ALLOWED_DOWNLOADS = {
    "model.glb", "mesh.obj", "model.mtl", "texture.png",
    "dense.ply", "meshed.ply", "job.log",
}
IMAGE_EXT = {".jpg", ".jpeg", ".png"}

app = FastAPI(title="Hooman Studio reconstruction server", version="3.0")
_LOCK = threading.Lock()

@dataclass
class Job:
    id: str
    dir: Path
    status: str = "queued"
    stage: str = ""
    progress: float = 0.0
    error: str = ""
    result: dict = field(default_factory=dict)
    created: float = field(default_factory=time.time)
    proc: subprocess.Popen | None = None
    cancel: threading.Event = field(default_factory=threading.Event)

JOBS: dict[str, Job] = {}

def _purge_old() -> None:
    now = time.time()
    for jid, job in list(JOBS.items()):
        if job.status in ("done", "failed", "cancelled") and now - job.created > RETENTION_S:
            with _LOCK:
                JOBS.pop(jid, None)
            shutil.rmtree(job.dir, ignore_errors=True)

def _has_gpu() -> bool:
    try:
        return subprocess.run(["nvidia-smi", "-L"], capture_output=True, timeout=10).returncode == 0
    except Exception:
        return False

def _safe_extract(zip_path: Path, dest: Path) -> int:
    dest.mkdir(parents=True, exist_ok=True)
    count, total = 0, 0
    with zipfile.ZipFile(zip_path) as zf:
        infos = zf.infolist()
        if len(infos) > MAX_FILES:
            raise ValueError(f"zip has {len(infos)} entries (max {MAX_FILES})")
        for info in infos:
            if info.is_dir():
                continue
            name = info.filename.replace("\\", "/")
            parts = PurePosixPath(name).parts
            if name.startswith("/") or ".." in parts or len(parts) > 3:
                raise ValueError("unsafe path in zip")
            ext = os.path.splitext(name)[1].lower()
            if ext not in IMAGE_EXT:
                continue
            if info.file_size > MAX_FILE:
                raise ValueError("image too large in zip")
            target = dest / f"{count:05d}{ext}"
            written = 0
            with zf.open(info) as src, open(target, "wb") as out:
                while True:
                    chunk = src.read(1 << 20)
                    if not chunk:
                        break
                    written += len(chunk)
                    total += len(chunk)
                    if written > MAX_FILE or total > MAX_TOTAL_UNCOMPRESSED:
                        raise ValueError("zip exceeds size limits")
                    out.write(chunk)
            count += 1
    if count < 3:
        raise ValueError("need at least 3 photos")
    return count

def _glb_info(path: Path) -> dict:
    with open(path, "rb") as f:
        magic, version, length = struct.unpack("<4sII", f.read(12))
        if magic != b"glTF" or version != 2:
            raise ValueError("not a glTF 2 binary")
        if length != path.stat().st_size:
            raise ValueError("GLB length mismatch")
        clen, ctype = struct.unpack("<II", f.read(8))
        if ctype != 0x4E4F534A:
            raise ValueError("first chunk is not JSON")
        doc = json.loads(f.read(clen))
    prim = doc["meshes"][0]["primitives"][0]
    pos = doc["accessors"][prim["attributes"]["POSITION"]]
    idx = doc["accessors"][prim["indices"]] if "indices" in prim else None
    return {"vertices": pos["count"], "triangles": (idx["count"] // 3) if idx else 0,
            "materials": len(doc.get("materials", [])),
            "images": len(doc.get("images", []))}

class Pipeline:
    def __init__(self, job: Job, images: Path, dense: Path, sparse: Path, db: Path):
        self.job, self.images, self.dense, self.sparse, self.db = job, images, dense, sparse, db
        self.log = open(job.dir / "job.log", "ab", buffering=0)

    def stage(self, name: str, progress: float) -> None:
        with _LOCK:
            self.job.stage = name
            self.job.progress = progress

    def run(self, args: list[str], stage: str, progress: float, timeout: int = RUN_TIMEOUT) -> None:
        if self.job.cancel.is_set():
            raise RuntimeError("cancelled")
        self.stage(stage, progress)
        self.log.write(f"\n$ colmap {' '.join(args)}\n".encode())
        proc = subprocess.Popen(["colmap", *args], stdout=self.log,
                                stderr=subprocess.STDOUT, start_new_session=True)
        with _LOCK:
            self.job.proc = proc
        try:
            rc = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self._kill()
            raise RuntimeError(f"timeout in {stage}")
        finally:
            with _LOCK:
                self.job.proc = None
        if self.job.cancel.is_set():
            raise RuntimeError("cancelled")
        if rc != 0:
            raise RuntimeError(f"colmap {stage} failed (exit {rc}); see job.log")

    def _kill(self) -> None:
        proc = self.job.proc
        if proc and proc.poll() is None:
            try:
                os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
                proc.wait(timeout=15)
            except Exception:
                try:
                    os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
                except Exception:
                    pass

def _reconstruct(job: Job, images: Path) -> dict:
    dense, sparse = job.dir / "dense", job.dir / "sparse"
    dense.mkdir(exist_ok=True)
    sparse.mkdir(exist_ok=True)
    db = job.dir / "database.db"
    p = Pipeline(job, images, dense, sparse, db)
    n = len(list(images.glob("*")))

    p.run(["feature_extractor", "--database_path", str(db), "--image_path", str(images),
           "--ImageReader.single_camera", "1", "--ImageReader.camera_model", "OPENCV",
           "--SiftExtraction.use_gpu", "1"], "feature extraction", 0.03)
    if n <= 120:
        p.run(["exhaustive_matcher", "--database_path", str(db),
               "--SiftMatching.use_gpu", "1"], "exhaustive matching", 0.08)
    else:
        p.run(["sequential_matcher", "--database_path", str(db),
               "--SiftMatching.use_gpu", "1",
               "--SequentialMatching.loop_detection", "1"],
              "sequential matching", 0.08)
    p.run(["mapper", "--database_path", str(db), "--image_path", str(images),
           "--output_path", str(sparse)], "incremental mapping", 0.18)

    if not (sparse / "0" / "cameras.bin").is_file():
        raise RuntimeError("SfM produced no model (not enough overlap or texture)")

    p.run(["image_undistorter", "--image_path", str(images),
           "--input_path", str(sparse / "0"), "--output_path", str(dense),
           "--output_type", "COLMAP", "--max_image_size", "2000"],
          "undistortion", 0.25)
    p.run(["patch_match_stereo", "--workspace_path", str(dense),
           "--workspace_format", "COLMAP",
           "--PatchMatchStereo.geom_consistency", "true"],
          "dense stereo (CUDA)", 0.45)
    p.run(["stereo_fusion", "--workspace_path", str(dense),
           "--workspace_format", "COLMAP", "--input_type", "geometric",
           "--output_path", str(dense / "fused.ply")], "stereo fusion", 0.60)

    p.run(["poisson_mesher", "--input_path", str(dense / "fused.ply"),
           "--output_path", str(dense / "meshed-poisson.ply")], "Poisson meshing", 0.70)
    p.run(["mesh_simplifier", "--input_path", str(dense / "meshed-poisson.ply"),
           "--output_path", str(dense / "meshed.ply"),
           "--MeshSimplification.target_face_ratio", "0.35"],
          "mesh simplification", 0.75)

    p.run(["mesh_texturer", "--workspace_path", str(dense),
           "--input_path", str(dense / "meshed.ply"),
           "--output_path", str(dense / "textured")], "multi-view texturing", 0.85)

    textured = dense / "textured"
    ply, tex = textured / "mesh.ply", textured / "texture.png"
    if not ply.is_file() or not tex.is_file():
        raise RuntimeError("mesh_texturer did not produce mesh.ply + texture.png")

    p.stage("GLB conversion", 0.93)
    obj = textured / "mesh.obj"
    stats = ply_to_obj(str(ply), str(obj))
    subprocess.run(["obj2gltf", "-i", "mesh.obj", "-o", "model.glb"],
                   cwd=textured, check=True, stdout=p.log, stderr=subprocess.STDOUT)
    glb = textured / "model.glb"
    info = _glb_info(glb)
    p.log.write(f"\nGLB {info} OBJ {stats}\n".encode())

    shutil.copyfile(glb, job.dir / "model.glb")
    shutil.copyfile(obj, job.dir / "mesh.obj")
    shutil.copyfile(textured / "mesh.mtl", job.dir / "model.mtl")
    shutil.copyfile(tex, job.dir / "texture.png")
    shutil.copyfile(dense / "fused.ply", job.dir / "dense.ply")
    shutil.copyfile(dense / "meshed.ply", job.dir / "meshed.ply")

    p.stage("done", 1.0)
    return {"glb": info, "obj": stats, "photos": n,
            "files": {k: f"/download/{job.id}/{k}" for k in
                      ("model.glb", "mesh.obj", "dense.ply", "meshed.ply", "texture.png")}}

def _worker(job: Job, images: Path) -> None:
    try:
        with _LOCK:
            job.status, job.stage, job.progress = "running", "starting", 0.01
        result = _reconstruct(job, images)
        with _LOCK:
            job.status, job.result = "done", result
    except Exception as exc:
        msg = str(exc)
        with _LOCK:
            job.status = "cancelled" if "cancelled" in msg.lower() else "failed"
            job.error = msg
    finally:
        job.proc = None

@app.get("/health")
def health():
    return {"ok": True, "gpu": _has_gpu(), "colmap": shutil.which("colmap") is not None,
            "obj2gltf": shutil.which("obj2gltf") is not None}

@app.post("/reconstruct")
async def reconstruct(file: UploadFile = File(...)):
    _purge_old()
    job_id = uuid.uuid4().hex
    job_dir = WORK / job_id
    job_dir.mkdir(parents=True)

    raw = job_dir / "input.zip"
    size = 0
    with open(raw, "wb") as out:
        while True:
            chunk = await file.read(1 << 20)
            if not chunk:
                break
            size += len(chunk)
            if size > MAX_UPLOAD:
                shutil.rmtree(job_dir, ignore_errors=True)
                raise HTTPException(413, "upload too large")
            out.write(chunk)
    if size < 1024:
        shutil.rmtree(job_dir, ignore_errors=True)
        raise HTTPException(400, "empty upload")

    images = job_dir / "images"
    try:
        n = _safe_extract(raw, images)
    except (ValueError, zipfile.BadZipFile) as exc:
        shutil.rmtree(job_dir, ignore_errors=True)
        raise HTTPException(400, str(exc)) from exc
    finally:
        raw.unlink(missing_ok=True)

    job = Job(id=job_id, dir=job_dir)
    with _LOCK:
        JOBS[job_id] = job
    asyncio.get_running_loop().create_task(asyncio.to_thread(_worker, job, images))
    return {"job_id": job_id, "photos": n}

@app.get("/status/{job_id}")
def status(job_id: str):
    job = JOBS.get(job_id)
    if not job:
        raise HTTPException(404, "unknown job")
    with _LOCK:
        return {"job_id": job_id, "status": job.status, "stage": job.stage,
                "progress": job.progress, "error": job.error, "result": job.result}

@app.post("/cancel/{job_id}")
def cancel(job_id: str):
    job = JOBS.get(job_id)
    if not job:
        raise HTTPException(404, "unknown job")
    job.cancel.set()
    proc = job.proc
    if proc and proc.poll() is None:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
        except Exception:
            pass
    return {"cancelled": True}

@app.get("/download/{job_id}/{name}")
def download(job_id: str, name: str):
    if name not in ALLOWED_DOWNLOADS:
        raise HTTPException(404, "not found")
    path = WORK / job_id / name
    if not path.is_file():
        raise HTTPException(404, "not ready")
    return FileResponse(path, filename=name)
