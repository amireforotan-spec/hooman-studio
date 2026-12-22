# syntax=docker/dockerfile:1
ARG UBUNTU_VERSION=24.04
ARG CUDA_VERSION=12.9.0
ARG COLMAP_VERSION=4.2.1

FROM nvidia/cuda:${CUDA_VERSION}-devel-ubuntu${UBUNTU_VERSION} AS builder
ARG COLMAP_VERSION
ARG CUDA_ARCHITECTURES="75;80;86;89"
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      git cmake ninja-build build-essential \
      libboost-program-options-dev libboost-graph-dev libboost-system-dev \
      libeigen3-dev libfreeimage-dev libmetis-dev libgoogle-glog-dev \
      libgtest-dev libgmock-dev libsqlite3-dev libglew-dev \
      libcgal-dev libceres-dev libcurl4-openssl-dev libssl-dev \
      libmkl-full-dev \
 && rm -rf /var/lib/apt/lists/*
RUN git clone https://github.com/colmap/colmap.git /colmap \
 && cd /colmap \
 && git checkout ${COLMAP_VERSION} \
 && mkdir build && cd build \
 && cmake .. -GNinja \
      -DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCHITECTURES} \
      -DCMAKE_INSTALL_PREFIX=/colmap-install \
      -DGUI_ENABLED=OFF -DCGAL_ENABLED=OFF -DTESTS_ENABLED=OFF \
      -DBLA_VENDOR=Intel10_64lp \
 && ninja install

FROM nvidia/cuda:${CUDA_VERSION}-runtime-ubuntu${UBUNTU_VERSION}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      libboost-program-options1.83.0 libc6 libomp5 libopengl0 libmetis5 \
      libceres4t64 libfreeimage3 libgcc-s1 libgl1 libglew2.2 \
      libgoogle-glog0v6t64 libcurl4 libssl3t64 \
      libmkl-locale libmkl-intel-lp64 libmkl-intel-thread libmkl-core \
      python3 python3-venv nodejs npm ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=builder /colmap-install/ /usr/local/
RUN npm install -g obj2gltf@3.2.0
WORKDIR /app
COPY requirements.txt .
RUN python3 -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir -r requirements.txt
COPY . .
ENV HOOMAN_WORK=/data/jobs \
    HOOMAN_MAX_UPLOAD_MB=2048 \
    HOOMAN_TIMEOUT_S=10800 \
    QT_QPA_PLATFORM=offscreen
EXPOSE 8000
CMD ["/opt/venv/bin/uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
