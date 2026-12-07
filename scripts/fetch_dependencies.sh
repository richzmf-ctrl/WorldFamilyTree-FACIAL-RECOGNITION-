#!/usr/bin/env bash
# Fetches dlib (the engine behind ageitgey/face_recognition) and the two pretrained
# face_recognition models into Vendor/. Run once before `xcodegen generate`.
set -euo pipefail
cd "$(dirname "$0")/.."

DLIB_COMMIT="a7b38a1f12fda2e99f207d501ff9c8a5d040b90f"
MODELS_URL="https://raw.githubusercontent.com/ageitgey/face_recognition_models/master/face_recognition_models/models"

mkdir -p Vendor/models

if [ ! -f Vendor/dlib/dlib/dnn.h ]; then
  rm -rf Vendor/dlib
  git init -q Vendor/dlib
  git -C Vendor/dlib remote add origin https://github.com/davisking/dlib.git
  git -C Vendor/dlib fetch -q --depth 1 origin "$DLIB_COMMIT"
  git -C Vendor/dlib checkout -q FETCH_HEAD
fi

fetch_model() {
  local name="$1" sha="$2" path="Vendor/models/$1"
  if [ ! -f "$path" ] || ! echo "$sha  $path" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -sSfL --retry 4 -o "$path" "$MODELS_URL/$name"
  fi
  echo "$sha  $path" | shasum -a 256 -c -
}

fetch_model shape_predictor_5_face_landmarks.dat c4b1e9804792707d3a405c2c16a80a20269e6675021f64a41d30fffafbc41888
fetch_model dlib_face_recognition_resnet_model_v1.dat 55533b28a95800a551ba546ba62fe69625c7e95a7061c338adffead08719da30
echo "Dependencies ready."
