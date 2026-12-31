#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT_DIR}"

for cmd in vhs nvim python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: required command not found: ${cmd}" >&2
    exit 1
  fi
done

mkdir -p assets

for tape in demo/send.tape demo/remote.tape demo/multi_terminal.tape; do
  echo "Generating from ${tape}..."
  vhs "${tape}"
done

tmp_dir=""
cleanup() {
  if [ -n "${tmp_dir}" ]; then
    rm -rf "${tmp_dir}"
  fi
}
trap cleanup EXIT

MAX_BYTES=$((1024 * 1024))
for gif in assets/demo-send.gif assets/demo-remote.gif assets/demo-multi-terminal.gif; do
  size="$(wc -c < "${gif}" | tr -d '[:space:]')"
  if [ "${size}" -gt "${MAX_BYTES}" ]; then
    if ! command -v ffmpeg >/dev/null 2>&1; then
      echo "Warning: ${gif} is ${size} bytes (> ${MAX_BYTES}) and ffmpeg is not installed" >&2
      continue
    fi
    if [ -z "${tmp_dir}" ]; then
      tmp_dir="$(mktemp -d)"
    fi
    echo "Optimizing ${gif} (${size} bytes > ${MAX_BYTES})..."
    tmp_palette="${tmp_dir}/palette.png"
    tmp_gif="${tmp_dir}/optimized.gif"
    ffmpeg -y -loglevel error -i "${gif}" \
      -vf "fps=12,scale=920:-1:flags=lanczos,palettegen=max_colors=128:stats_mode=diff" \
      "${tmp_palette}"
    ffmpeg -y -loglevel error -i "${gif}" -i "${tmp_palette}" \
      -lavfi "fps=12,scale=920:-1:flags=lanczos [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
      "${tmp_gif}"
    mv "${tmp_gif}" "${gif}"
  fi
done

ls -lh assets/demo-*.gif
