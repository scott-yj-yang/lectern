#!/usr/bin/env bash
# README screenshots: crop the app's window captures (results/app/, written by
# `Lectern --demo --snapshot DIR`) to their content, round the corners and add a soft shadow.
# Window captures can't draw the sidebar or the toolbar's selected tab, so those are cropped off
# (the Read page has no sidebar: only the toolbar goes).
#   scripts/readme-images.sh            -> docs/images/*.png
set -euo pipefail
cd "$(dirname "$0")/.."
src=results/app
out=docs/images
mkdir -p "$out"

# frame IN OUT CROP WIDTH: crop (w:h:x:y, or "none"), scale to WIDTH, round corners, add a shadow.
frame() {
  local in=$1 dst=$2 crop=$3 width=$4 r=18
  local pre="format=rgba"
  [[ $crop != none ]] && pre="crop=$crop,$pre"
  local round="geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='if(gt(abs(W/2-X),W/2-$r)*gt(abs(H/2-Y),H/2-$r),if(lte(hypot($r-(W/2-abs(W/2-X)),$r-(H/2-abs(H/2-Y))),$r),255,0),255)'"
  ffmpeg -v error -y -i "$in" -filter_complex "
    [0]$pre,scale=$width:-1:flags=lanczos,format=rgba,$round,split[img][s];
    [s]geq=r=0:g=0:b=0:a='0.28*alpha(X,Y)',pad=iw+96:ih+96:48:58:color=0x00000000,boxblur=18:2[shadow];
    [shadow][img]overlay=48:40" -frames:v 1 "$dst"
}

frame $src/studio-home-light.png         $out/home.png    2055:1375:425:105 1600
frame $src/studio-rendering-light.png    $out/rendering.png 2055:1995:425:105 1600
frame $src/studio-library-light.png      $out/library.png 2055:2110:425:105 1600
frame $src/studio-tune-playing-light.png $out/tune.png    2055:1375:425:105 1600
frame $src/studio-read-light.png         $out/read.png    2480:1375:0:105 1600
frame $src/studio-read-pages-light.png   $out/read-pages.png 2480:1375:0:105 1600
frame $src/studio-render-light.png       $out/render.png  2055:1375:425:105 1600
frame $src/voices-candidates-light.png  $out/voices.png  2055:1375:425:105 1600
frame $src/takes-library-light.png       $out/takes.png   none 420
frame $src/panel-light.png               $out/panel.png   none 420
frame $src/panel-dark.png                $out/panel-dark.png none 420
frame $src/read-aa-light.png             $out/aa.png      680:1998:32:32 420   # the popover without the room around it
echo "wrote $(ls $out | wc -l | tr -d ' ') images to $out"
