#!/bin/sh
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
thumbme_bin="$repo_dir/dot_local/private_bin/executable_thumbme.mjs"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM

if command -v magick >/dev/null 2>&1; then
    identify_cmd() { magick identify "$@"; }
    im_cmd() { magick "$@"; }
else
    identify_cmd() { identify "$@"; }
    im_cmd() { convert "$@"; }
fi

video_dir="$tmp_dir/videos"
out_dir="$tmp_dir/out"
mkdir -p "$video_dir"

sample_video="$video_dir/clip_50%_test.mp4"
ffmpeg -y -hide_banner -loglevel error \
    -f lavfi -i "testsrc2=size=640x360:rate=25:duration=30,drawbox=x=0:y=0:w=iw:h=ih:color=black@1:t=fill:enable='between(t,9.0,11.0)'" \
    -f lavfi -i "sine=frequency=440:duration=30" \
    -g 25 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -b:a 96k "$sample_video"

# 1. Default ThumbnailMe.ini-equivalent output next to input video as <stem>.jpg
node "$thumbme_bin" "$sample_video"

default_out="$video_dir/clip_50%_test.jpg"
[ -f "$default_out" ] || { printf 'Expected default output: %s\n' "$default_out" >&2; exit 1; }

id_out=$(identify_cmd -format '%m %w %Q' "$default_out")
if [ "$id_out" != "JPEG 1920 80" ]; then
    printf 'Unexpected default output properties: %s\n' "$id_out" >&2
    exit 1
fi

# 2. Verify --skip-existing leaves existing file untouched
before_mtime=$(stat -c '%Y.%N' "$default_out")
sleep 0.1
node "$thumbme_bin" --skip-existing "$sample_video"
after_mtime=$(stat -c '%Y.%N' "$default_out")
if [ "$before_mtime" != "$after_mtime" ]; then
    printf '%s\n' '--skip-existing overwrote an existing output file.' >&2
    exit 1
fi

# 3. Verify blank_skip=0.80 skips solid black frame at t=10s (2x1 grid -> step=10s -> shot 1 at t=10s)
blank_skipped="$tmp_dir/blank_skipped.png"
blank_kept="$tmp_dir/blank_kept.png"
node "$thumbme_bin" --columns 2 --rows 1 --width 640 --gap 0 --format png --no-info --no-timestamp -b 0.80 -o "$blank_skipped" "$sample_video"
node "$thumbme_bin" --columns 2 --rows 1 --width 640 --gap 0 --format png --no-info --no-timestamp -b 2.0 -o "$blank_kept" "$sample_video"

kept_mean=$(im_cmd "$blank_kept" -crop 320x180+0+0 +repage -colorspace Gray -format '%[fx:mean]' info:)
skipped_mean=$(im_cmd "$blank_skipped" -crop 320x180+0+0 +repage -colorspace Gray -format '%[fx:mean]' info:)
node -e '
const kept = Number(process.argv[1]);
const skipped = Number(process.argv[2]);
if (!(kept <= 0.05)) { console.error("Expected black tile with -b 2.0, got mean=" + kept); process.exit(1); }
if (!(skipped >= 0.20)) { console.error("Expected blank_skip=0.80 to skip black tile, got mean=" + skipped); process.exit(1); }
' "$kept_mean" "$skipped_mean"

# 4. Directory input + --out-dir + --suffix + --title
node "$thumbme_bin" --columns 2 --rows 2 --width 800 --out-dir "$out_dir" --suffix "_s" --title "Custom Title" "$video_dir"
dir_out="$out_dir/clip_50%_test_s.jpg"
[ -f "$dir_out" ] || { printf 'Expected directory mode output: %s\n' "$dir_out" >&2; exit 1; }
dir_id=$(identify_cmd -format '%m %w' "$dir_out")
if [ "$dir_id" != "JPEG 800" ]; then
    printf 'Unexpected directory mode output properties: %s\n' "$dir_id" >&2
    exit 1
fi

printf '%s\n' 'thumbme POSIX tests passed.'
