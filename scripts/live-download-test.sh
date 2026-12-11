#!/usr/bin/env bash
# Fetches a real transcode's first segments out of order, forcing two server restarts, assembles them, then checks
# the assembled file against a plain concatenation: timestamps, decoding, duration, seeking.
# usage: scripts/live-download-test.sh [item id] [parts]
# IMBUE_SERVER/IMBUE_USER/IMBUE_PASSWORD override the demo server; IMBUE_OUT keeps the files, and reuses segments already there.
set -euo pipefail
if [ -n "${IMBUE_OUT:-}" ]; then out=$IMBUE_OUT; mkdir -p "$out"; else out=$(mktemp -d); trap 'rm -rf "$out"' EXIT; fi
IMBUE_SERVER=${IMBUE_SERVER:-https://demo.jellyfin.org/stable} IMBUE_USER=${IMBUE_USER:-demo} IMBUE_PASSWORD=${IMBUE_PASSWORD:-} \
  IMBUE_ITEM=${1:-} IMBUE_PARTS=${2:-7} IMBUE_OUT=$out \
  swift test --package-path "$(dirname "$0")/../ImbueKit" --filter LiveServerDownloadTests

for f in raw assembled; do
  echo "== $f: duration, decode-time overlaps or gaps per stream"
  ffprobe -v error -show_entries format=duration:stream=codec_name,duration -of compact "$out/$f.mp4"
  for stream in v a; do
    ffprobe -v error -select_streams $stream -show_entries packet=dts_time,duration_time -of csv=p=0 "$out/$f.mp4" |
      awk -F, -v s=$stream 'NR > 1 && ($1 < last + step - 0.0005 || $1 > last + 1.5 * step) { print s, "overlap/gap at", $1, "after", last, "+", step }
        { last = $1; step = $2 } END { print s, NR, "packets, last at", last }'
  done
  ffmpeg -v error -i "$out/$f.mp4" -f null - && echo "decodes cleanly"
done
for at in 100 200 290; do
  printf "seek to %s: lands on the keyframe at " $at
  ffprobe -v error -read_intervals "$at%+#1" -select_streams v -show_entries packet=pts_time -of csv=p=0 "$out/assembled.mp4"
done
