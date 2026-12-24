#!/bin/sh
set -eu

# Depth Anything V2 Small (Core ML, Apache-2.0) を 3D 再生用に取得する。
# モデルがなくてもビルドは通り、再生時にモデル未導入のエラーになる。

BASE_URL="https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/cfef6f6f2a70783dedc0bfae40cecbc2052285d3/DepthAnythingV2SmallF16.mlpackage"
MANIFEST_SHA256="2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7"
MODEL_SHA256="44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"
WEIGHT_SHA256="fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)
MODEL_DIR="${ROOT_DIR}/PFile/Resources/DepthModel"
PACKAGE_DIR="${MODEL_DIR}/DepthAnythingV2SmallF16.mlpackage"
STAGING_DIR="${MODEL_DIR}/.staging"

if [ -d "${PACKAGE_DIR}" ]; then
  echo "Depth model already exists."
  exit 0
fi

rm -rf "${STAGING_DIR}"
mkdir -p "${STAGING_DIR}/Data/com.apple.CoreML/weights"

echo "Downloading depth model."
curl -fL "${BASE_URL}/Manifest.json" -o "${STAGING_DIR}/Manifest.json"
curl -fL "${BASE_URL}/Data/com.apple.CoreML/model.mlmodel" -o "${STAGING_DIR}/Data/com.apple.CoreML/model.mlmodel"
curl -fL "${BASE_URL}/Data/com.apple.CoreML/weights/weight.bin" -o "${STAGING_DIR}/Data/com.apple.CoreML/weights/weight.bin"

verify() {
  ACTUAL=$(shasum -a 256 "$1" | awk '{print $1}')
  if [ "${ACTUAL}" != "$2" ]; then
    echo "Depth model checksum mismatch: $1" >&2
    echo "expected: $2" >&2
    echo "actual:   ${ACTUAL}" >&2
    rm -rf "${STAGING_DIR}"
    exit 1
  fi
}

verify "${STAGING_DIR}/Manifest.json" "${MANIFEST_SHA256}"
verify "${STAGING_DIR}/Data/com.apple.CoreML/model.mlmodel" "${MODEL_SHA256}"
verify "${STAGING_DIR}/Data/com.apple.CoreML/weights/weight.bin" "${WEIGHT_SHA256}"

mv "${STAGING_DIR}" "${PACKAGE_DIR}"
echo "Prepared depth model."
