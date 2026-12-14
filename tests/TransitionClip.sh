#!/bin/bash
# Generate the offline 60 fps clip used by PanelCheck --monitor-ratio.
set -euo pipefail
output="${1:?Pass a new MP4 path under test-results or .build}"
filters=()
for ((bit=0;bit<10;bit++)); do
    filters+=("drawbox=x=$((260+76*bit)):y=246:w=68:h=56:c=black:t=fill:enable='bitand(n,$((1<<bit)))'")
done
if [[ " $* " == *" --edges "* ]]; then
    # Track the picture itself independently of the panel's rounded edges.
    filters+=('drawbox=x=0:y=352:w=1280:h=16:c=0xf221d9:t=fill')
fi
if [[ "${2:-}" == --4k ]]; then
    filters+=("scale=3840:2160:flags=neighbor")
fi
IFS=,
ffmpeg -hide_banner -loglevel error -n -f lavfi -i 'color=color=0x26e7b9:size=1280x720:rate=60:duration=16' \
    -vf "${filters[*]}" -c:v libx264 -preset ultrafast -pix_fmt yuv420p -an "$output"
