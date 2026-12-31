#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT_DIR}"

mkdir -p assets

for tape in demo/send.tape demo/remote.tape demo/multi_terminal.tape; do
  echo "Generating from ${tape}..."
  vhs "${tape}"
done

MAX_BYTES=$((1024 * 1024))
for gif in assets/demo-send.gif assets/demo-remote.gif assets/demo-multi-terminal.gif; do
  size=$(stat -c%s "${gif}")
  if [ "${size}" -gt "${MAX_BYTES}" ]; then
    echo "Optimizing ${gif} (${size} bytes > ${MAX_BYTES})..."
    tmp_palette="/tmp/demo-palette.png"
    tmp_gif="/tmp/demo-optimized.gif"
    ffmpeg -y -i "${gif}" \
      -vf "fps=12,scale=920:-1:flags=lanczos,palettegen=max_colors=128:stats_mode=diff" \
      "${tmp_palette}" >/dev/null 2>&1
    ffmpeg -y -i "${gif}" -i "${tmp_palette}" \
      -lavfi "fps=12,scale=920:-1:flags=lanczos [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
      "${tmp_gif}" >/dev/null 2>&1
    mv "${tmp_gif}" "${gif}"
    rm -f "${tmp_palette}"
  fi
done

ls -lh assets/demo-*.gif
