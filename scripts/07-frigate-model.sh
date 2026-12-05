#!/usr/bin/env bash
# Export the YOLOv9 ONNX detection model for Frigate (procedure from Frigate v0.18.3 docs,
# docs/data/object_detectors_models.yaml). Runs entirely inside Docker; no sudo needed if you're in the docker group.
#
#   ./scripts/07-frigate-model.sh                         # yolov9-s, 320 px -> /srv/frigate/config/model_cache/yolo.onnx
#   MODEL_SIZE=t OUT=/some/dir ./scripts/07-frigate-model.sh
# Model sizes: t s m c e. If you change IMG_SIZE, also change model.width/height in k8s/apps/frigate/config/config.yml.
set -euo pipefail
MODEL_SIZE="${MODEL_SIZE:-s}"
IMG_SIZE="${IMG_SIZE:-320}"
OUT="${OUT:-/srv/frigate/config/model_cache}"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

cd "$BUILD_DIR"
docker build . --build-arg MODEL_SIZE="$MODEL_SIZE" --build-arg IMG_SIZE="$IMG_SIZE" --output . -f- <<'EOF'
FROM python:3.11 AS build
RUN apt-get update && apt-get install --no-install-recommends -y cmake libgl1 && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.10.4 /uv /bin/
WORKDIR /yolov9
ADD https://github.com/WongKinYiu/yolov9.git .
RUN uv pip install --system -r requirements.txt
RUN uv pip install --system onnx==1.18.0 onnxruntime onnx-simplifier==0.4.* onnxscript
ARG MODEL_SIZE
ARG IMG_SIZE
ADD https://github.com/WongKinYiu/yolov9/releases/download/v0.1/yolov9-${MODEL_SIZE}-converted.pt yolov9-${MODEL_SIZE}.pt
RUN sed -i "s/ckpt = torch.load(attempt_download(w), map_location='cpu')/ckpt = torch.load(attempt_download(w), map_location='cpu', weights_only=False)/g" models/experimental.py
RUN python3 export.py --weights ./yolov9-${MODEL_SIZE}.pt --imgsz ${IMG_SIZE} --simplify --include onnx
FROM scratch
ARG MODEL_SIZE
ARG IMG_SIZE
COPY --from=build /yolov9/yolov9-${MODEL_SIZE}.onnx /yolov9-${MODEL_SIZE}-${IMG_SIZE}.onnx
EOF

mkdir -p "$OUT"
install -m 644 "yolov9-${MODEL_SIZE}-${IMG_SIZE}.onnx" "$OUT/yolov9-${MODEL_SIZE}-${IMG_SIZE}.onnx"
ln -sfn "yolov9-${MODEL_SIZE}-${IMG_SIZE}.onnx" "$OUT/yolo.onnx"   # config.yml points at yolo.onnx
ls -l "$OUT"
