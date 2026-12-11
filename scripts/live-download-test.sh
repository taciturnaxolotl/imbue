#!/usr/bin/env bash
# Runs the live transcode-resume test against the server in a credentials file, then checks the stitched file.
# usage: scripts/live-download-test.sh [credentials.json] [item id]
set -euo pipefail
creds=${1:-/tmp/imbue-prattle.json}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
IMBUE_SERVER=$(jq -r .server "$creds") IMBUE_USER=$(jq -r .username "$creds") IMBUE_PASSWORD=$(jq -r .password "$creds") \
  IMBUE_ITEM=${2:-} IMBUE_OUT=$out swift test --package-path "$(dirname "$0")/../ImbueKit" --filter LiveServerDownloadTests

echo "== stitched: duration, frames, timestamp gaps"
ffprobe -v error -show_entries format=duration:stream=codec_name,duration -of compact "$out/stitched.mp4"
for stream in v a; do
  ffprobe -v error -select_streams $stream -show_entries packet=pts_time,duration_time -of csv=p=0 "$out/stitched.mp4" |
    awk -F, -v s=$stream 'NR > 1 && ($1 < last || $1 - last > 2.5 * step) { print s, "gap/overlap at", $1, "after", last } { last = $1; step = $2 }
      END { print s, NR, "packets, last at", last }'
done
ffmpeg -v error -i "$out/stitched.mp4" -f null - && echo "decodes cleanly"
for at in 45 900 1800; do
  printf "seek to %s: lands on the keyframe at " $at
  ffprobe -v error -read_intervals "$at%+#1" -select_streams v -show_entries packet=pts_time -of csv=p=0 "$out/stitched.mp4"
done

echo "== stitched against the uninterrupted reference (SSIM per stitch, best at offset 0 means aligned)"
for offset in -0.0417 0 0.0417; do
  printf "offset %s: " $offset
  ffmpeg -hide_banner -i "$out/stitched.mp4" -itsoffset $offset -i "$out/reference.mp4" \
    -lavfi "[0:v]trim=20:120,setpts=PTS-STARTPTS[a];[1:v]trim=20:120,setpts=PTS-STARTPTS[b];[a][b]ssim" -f null - 2>&1 | grep -o "All:[0-9.]*" || echo
done

echo "== audio against the reference after each stitch (best lag in ms; 0 means in sync)"
for window in 30 44 86; do
  for f in stitched reference; do
    ffmpeg -v error -ss $window -t 4 -i "$out/$f.mp4" -map 0:a -ac 1 -ar 4000 -f s16le "$out/$f-$window.pcm"
  done
  python3 - "$out/stitched-$window.pcm" "$out/reference-$window.pcm" $window <<'PY'
import array, sys
a, b = (array.array('h', open(p, 'rb').read()) for p in sys.argv[1:3])
n = min(len(a), len(b)) - 200
score = lambda lag: sum(a[i] * b[i + lag] for i in range(100, n))
print(f"from {sys.argv[3]}s:", max(range(-100, 101), key=score) / 4, "ms")
PY
done
