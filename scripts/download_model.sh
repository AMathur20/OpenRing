#!/usr/bin/env bash
# ==============================================================================
# OpenRing - On-Device Qwen3 GGUF Model Downloader (Phase 6B Edge AI)
# ==============================================================================
# Downloads a pinned, SHA-256-verified Apache 2.0 Qwen3 quantized GGUF model
# for local-first, zero-telemetry on-device Metal GPU inference via llama.cpp.
#
# Usage:
#   ./scripts/download_model.sh              # Default: Qwen3-4B-Q4_K_M (~2.50 GB, 8 GB+ RAM)
#   ./scripts/download_model.sh --standard   # Qwen3-4B-Q4_K_M (~2.50 GB, 8 GB+ RAM)
#   ./scripts/download_model.sh --compact    # Qwen3-1.7B-Q4_K_M (~1.11 GB, 4-6 GB RAM)
# ==============================================================================

set -euo pipefail

TIER="standard"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --compact)
            TIER="compact"
            shift
            ;;
        --standard)
            TIER="standard"
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--compact | --standard]"
            echo "  --compact   Download Qwen3-1.7B-Q4_K_M.gguf (~1.11 GB, recommended for 4-6 GB RAM)"
            echo "  --standard  Download Qwen3-4B-Q4_K_M.gguf (~2.50 GB, recommended for 8 GB+ RAM, default)"
            exit 0
            ;;
        *)
            echo "❌ Unknown option: $1 (expected --compact or --standard)"
            exit 1
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TARGET_DIR="${ROOT_DIR}/Models"

if [[ "${TIER}" == "compact" ]]; then
    MODEL_NAME="Qwen3-1.7B-Q4_K_M.gguf"
    MODEL_LABEL="Qwen3 1.7B (Compact, ~1.11 GB, Apache 2.0)"
    MODEL_URL="https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf"
    EXPECTED_SIZE=1107409472
    EXPECTED_SHA256="b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897"
else
    MODEL_NAME="Qwen3-4B-Q4_K_M.gguf"
    MODEL_LABEL="Qwen3 4B (Standard, ~2.50 GB, Apache 2.0)"
    MODEL_URL="https://huggingface.co/unsloth/Qwen3-4B-GGUF/resolve/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf"
    EXPECTED_SIZE=2497281312
    EXPECTED_SHA256="f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a"
fi

TARGET_FILE="${TARGET_DIR}/${MODEL_NAME}"

verify_sha256() {
    local file="$1"
    local expected="$2"
    local actual=""
    if command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "${file}" | awk '{print tolower($1)}')"
    elif command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "${file}" | awk '{print tolower($1)}')"
    else
        echo "❌ Error: Neither shasum nor sha256sum found for SHA-256 verification."
        return 1
    fi
    if [[ "${actual}" != "${expected}" ]]; then
        echo "❌ SHA-256 mismatch!"
        echo "   Expected: ${expected}"
        echo "   Actual:   ${actual}"
        return 1
    fi
    return 0
}

echo "=========================================================="
echo "  OpenRing Edge AI: ${MODEL_LABEL}"
echo "=========================================================="

mkdir -p "${TARGET_DIR}"

if [[ -f "${TARGET_FILE}" ]]; then
    FILE_SIZE=$(stat -f%z "${TARGET_FILE}" 2>/dev/null || stat -c%s "${TARGET_FILE}" 2>/dev/null || echo "0")
    if [[ "${FILE_SIZE}" -eq "${EXPECTED_SIZE}" ]]; then
        echo "Verifying existing model SHA-256..."
        if verify_sha256 "${TARGET_FILE}" "${EXPECTED_SHA256}"; then
            echo "✅ Model already exists and passed SHA-256 verification: ${TARGET_FILE}"
            echo "   Size: $((FILE_SIZE / 1024 / 1024)) MB"
            exit 0
        else
            echo "⚠️ Existing file failed SHA-256 check. Removing and re-downloading..."
            rm -f "${TARGET_FILE}"
        fi
    else
        echo "⚠️ Incomplete model file detected (${FILE_SIZE} / ${EXPECTED_SIZE} bytes). Resuming download..."
    fi
fi

echo "Downloading ${MODEL_NAME}..."
echo "URL:    ${MODEL_URL}"
echo "Target: ${TARGET_FILE}"
echo ""

if command -v curl >/dev/null 2>&1; then
    curl -fL -C - --progress-bar "${MODEL_URL}" -o "${TARGET_FILE}"
elif command -v wget >/dev/null 2>&1; then
    wget -c "${MODEL_URL}" -O "${TARGET_FILE}"
else
    echo "❌ Error: Neither curl nor wget was found on your system."
    exit 1
fi

echo ""
echo "Verifying file size and SHA-256 checksum..."
FILE_SIZE=$(stat -f%z "${TARGET_FILE}" 2>/dev/null || stat -c%s "${TARGET_FILE}" 2>/dev/null || echo "0")
if [[ "${FILE_SIZE}" -ne "${EXPECTED_SIZE}" ]]; then
    echo "❌ Size mismatch (got ${FILE_SIZE} bytes, expected ${EXPECTED_SIZE} bytes). Removing corrupt file."
    rm -f "${TARGET_FILE}"
    exit 1
fi

if ! verify_sha256 "${TARGET_FILE}" "${EXPECTED_SHA256}"; then
    echo "❌ Removing unverified file: ${TARGET_FILE}"
    rm -f "${TARGET_FILE}"
    exit 1
fi

echo "=========================================================="
echo "✅ Download & SHA-256 verification complete!"
echo "   File:   ${TARGET_FILE}"
echo "   Size:   $((FILE_SIZE / 1024 / 1024)) MB"
echo "   SHA256: ${EXPECTED_SHA256}"
echo "   Ready for local-first Metal GPU inference in OpenRing."
echo "=========================================================="
