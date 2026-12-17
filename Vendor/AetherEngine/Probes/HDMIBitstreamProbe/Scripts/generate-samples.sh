#!/usr/bin/env bash
set -euo pipefail

# Generates tiny, digital-silence elementary bitstreams for HDMIBitstreamProbe.
# Requires ffmpeg in PATH (e.g. `brew install ffmpeg`).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Sources/HDMIBitstreamProbeCore/Resources/Samples"
mkdir -p "$OUT"

echo "Generating digital-silence elementary streams in $OUT ..."

# 1. AC-3 (Dolby Digital) 5.1 @ 48 kHz, 384 kbps, 2s
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=48000:cl=5.1" -t 2 \
  -c:a ac3 -b:a 384k -f ac3 "$OUT/ac3_51_48k_silent.ac3"

# 2. DTS Core 5.1 @ 48 kHz, 768 kbps, 2s
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=48000:cl=5.1" -t 2 \
  -c:a dca -strict -2 -b:a 768k -f dts "$OUT/dts_51_48k_silent.dts"

# 3. E-AC-3 (Dolby Digital Plus) 5.1 @ 48 kHz, 448 kbps, 2s
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=48000:cl=5.1" -t 2 \
  -c:a eac3 -b:a 448k -f eac3 "$OUT/eac3_51_48k_silent.ec3"

# 4. E-AC-3 + JOC (Dolby Digital Plus / Atmos) extracted from AetherEngine's silent-atmos.mp4
SILENT_ATMOS="$ROOT/../../Sources/AetherEngine/Resources/silent-atmos.mp4"
if [[ -f "$SILENT_ATMOS" ]]; then
  cp "$SILENT_ATMOS" "$OUT/silent-atmos.mp4"
  ffmpeg -y -loglevel error -i "$SILENT_ATMOS" -c:a copy -f eac3 "$OUT/eac3_joc_atmos_silent.ec3"
fi

# 5. Dolby TrueHD 5.1 @ 48 kHz, 2s (core TrueHD without Atmos JOC/object substream)
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=48000:cl=5.1" -t 2 \
  -c:a truehd -strict -2 -f truehd "$OUT/truehd_51_48k_silent.thd"

echo "Done. Generated fixtures:"
ls -lh "$OUT"

cat <<'EOF'

Note on proprietary object-audio / HD extension fixtures:
FFmpeg's open-source encoders cannot synthesize Dolby TrueHD Atmos 16-ch substreams
or DTS-HD MA / DTS:X XLL/MDA extensions. To test real Blu-ray remux tracks on Apple TV,
extract 15-second elementary clips from your own discs and copy them into the app's
Documents/Samples/ container:

  # TrueHD Atmos (.thd):
  ffmpeg -i input_bluray.mkv -map 0:a:0 -t 15 -c:a copy -f truehd truehd_atmos.thd

  # DTS-HD MA (.dtshd):
  ffmpeg -i input_bluray.mkv -map 0:a:0 -t 15 -c:a copy -f dts dtshd_ma.dtshd

  # DTS:X (.dtshd):
  ffmpeg -i input_bluray.mkv -map 0:a:0 -t 15 -c:a copy -f dts dtsx.dtshd
EOF
