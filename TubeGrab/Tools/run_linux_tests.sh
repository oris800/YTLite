#!/usr/bin/env bash
# Builds the platform-independent core with a host Swift toolchain and checks the MP4 merger
# against ffmpeg-generated DASH-style inputs. Needs: swiftc, ffmpeg, ffprobe.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CORE="$HERE/../Sources/Core"
WORK="${WORK:-$(mktemp -d)}"
SWIFTC="${SWIFTC:-swiftc}"

echo "work dir: $WORK"
"$SWIFTC" -O -swift-version 5 \
  "$CORE/Models.swift" "$CORE/VideoIDParser.swift" "$CORE/PlayerResponseParser.swift" \
  "$CORE/FormatCatalog.swift" "$CORE/MP4FragmentMerger.swift" "$CORE/Transcripts.swift" \
  "$CORE/TranscriptFetcher.swift" "$CORE/YouTubeExtractor.swift" "$CORE/InnerTubeConfig.swift" \
  "$CORE/ChunkedDownloader.swift" "$CORE/AppLog.swift" "$HERE/LinuxTests/main.swift" \
  -o "$WORK/tgtest"

echo "---- unit tests + transcript files"
mkdir -p "$WORK/transcripts" && rm -f "$WORK/transcripts"/*
TG_OUT_DIR="$WORK/transcripts" "$WORK/tgtest"
SRT=$(ls "$WORK/transcripts"/*.srt)
# ffmpeg must accept the SRT and see every cue.
CUES=$(ffprobe -v error -show_entries packet=pts_time -of csv=p=0 "$SRT" | wc -l)
[[ "$CUES" == "5" ]] || { echo "FAIL: ffprobe sees $CUES SRT cues (want 5)"; exit 1; }
head -c 3 "$SRT" | od -An -tx1 | grep -q "ef bb bf" || { echo "FAIL: SRT has no UTF-8 BOM"; exit 1; }
echo "SRT validated by ffprobe ($CUES cues)"

run_case () {
  local name="$1" vcodec="$2" vext_args="$3"
  echo "---- case: $name"
  # Video-only and audio-only fragmented MP4 with a sidx, like YouTube's DASH files.
  ffmpeg -v error -y -f lavfi -i "testsrc2=size=1280x720:rate=30" -t 12 -an $vcodec \
    -movflags +frag_keyframe+empty_moov+default_base_moof+global_sidx $vext_args "$WORK/$name.video.mp4"
  ffmpeg -v error -y -f lavfi -i "sine=frequency=440:sample_rate=44100" -t 12 -vn -c:a aac -b:a 128k \
    -movflags +frag_keyframe+empty_moov+default_base_moof+global_sidx -frag_duration 2000000 "$WORK/$name.audio.m4a"
  "$WORK/tgtest" "$WORK/$name.video.mp4" "$WORK/$name.audio.m4a" "$WORK/$name.merged.mp4"
  ffprobe -v error -show_entries stream=index,codec_type,codec_name,duration -show_entries format=duration \
    -of compact "$WORK/$name.merged.mp4"
  local streams
  streams=$(ffprobe -v error -show_entries stream=codec_type -of csv=p=0 "$WORK/$name.merged.mp4" | sort | tr '\n' ' ')
  [[ "$streams" == "audio video " ]] || { echo "FAIL: streams=$streams"; exit 1; }
  # Full decode of both tracks must be clean.
  local errs
  errs=$(ffmpeg -v error -i "$WORK/$name.merged.mp4" -map 0 -f null - 2>&1 | wc -l)
  [[ "$errs" == "0" ]] || { echo "FAIL: decode errors"; ffmpeg -v error -i "$WORK/$name.merged.mp4" -map 0 -f null - 2>&1 | head; exit 1; }
  local frames
  frames=$(ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames -of csv=p=0 "$WORK/$name.merged.mp4")
  [[ "$frames" == "360" ]] || { echo "FAIL: video frames=$frames (want 360)"; exit 1; }
  echo "case $name OK (frames=$frames)"
}

run_case h264 "-c:v libx264 -preset ultrafast -g 60" "-frag_duration 2000000"
if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libsvtav1; then
  run_case av1 "-c:v libsvtav1 -preset 12 -g 60" "-frag_duration 2000000"
elif ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libaom-av1; then
  run_case av1 "-c:v libaom-av1 -cpu-used 8 -g 60 -b:v 500k" "-frag_duration 2000000"
else
  echo "(no AV1 encoder, skipping AV1 case)"
fi
echo "ALL MERGER CASES PASSED"

echo "---- downloader vs flaky server"
"$SWIFTC" -O -swift-version 5 "$CORE/AppLog.swift" "$CORE/ChunkedDownloader.swift" \
  "$HERE/DownloaderTest/main.swift" -o "$WORK/dltest"
head -c 41000000 /dev/urandom > "$WORK/src.bin"
python3 "$HERE/DownloaderTest/flaky_server.py" "$WORK/src.bin" &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null || true' EXIT
sleep 1
for i in 1 2 3; do
  "$WORK/dltest" 41000000 known "$WORK/out.bin" > "$WORK/dl.log" 2>&1
  cmp "$WORK/src.bin" "$WORK/out.bin"
  echo "known size run $i OK ($(grep -c retry "$WORK/dl.log" || true) retries)"
done
"$WORK/dltest" 41000000 unknown "$WORK/out2.bin" > "$WORK/dl.log" 2>&1
cmp "$WORK/src.bin" "$WORK/out2.bin"
echo "unknown size run OK"
echo "ALL DOWNLOADER CASES PASSED"
