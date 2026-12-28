#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROTO_DIR="${PKG_DIR}/proto"
OUT_DIR="${PKG_DIR}/lib/src/generated"

if ! command -v protoc >/dev/null 2>&1; then
  echo "error: protoc not found in PATH" >&2
  exit 1
fi

if ! command -v protoc-gen-dart >/dev/null 2>&1; then
  PUB_CACHE_BIN="${PUB_CACHE:-${HOME}/.pub-cache}/bin"
  if [[ -x "${PUB_CACHE_BIN}/protoc-gen-dart" ]]; then
    export PATH="${PUB_CACHE_BIN}:${PATH}"
  else
    echo "error: protoc-gen-dart not found; run: dart pub global activate protoc_plugin" >&2
    exit 1
  fi
fi

TMP_DESC="$(mktemp "${TMPDIR:-/tmp}/baocode_v3_desc.XXXXXX")"
trap 'rm -f "${TMP_DESC}"' EXIT

echo "Validating Protocol v3 schemas with protoc --include_imports..."
protoc -I "${PROTO_DIR}" \
  --descriptor_set_out="${TMP_DESC}" \
  --include_imports \
  --error_format=gcc \
  "${PROTO_DIR}"/baocode/v3/*.proto

echo "Generating Dart protobuf bindings into lib/src/generated/..."
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

protoc -I "${PROTO_DIR}" \
  --dart_out="${OUT_DIR}" \
  "${PROTO_DIR}"/baocode/v3/*.proto

echo "Generated $(find "${OUT_DIR}" -name '*.dart' | wc -l | tr -d ' ') Dart files."
