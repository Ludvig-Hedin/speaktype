#!/bin/bash
# Builds the website photos: a WebP for each source photo in site-assets/photos,
# and a tiny blurred preview (inline data URL) for every photo the page shows.
# The previews go into site/index.html between the previews:start/end markers.
# Re-run after adding or changing a photo.
set -euo pipefail
cd "$(dirname "$0")/.."
SITE=site
SRC=site-assets/photos
css=":root{"
classes=""
preview() { # file name
  local data
  data=$(magick "$1" -resize 16x -strip -quality 60 jpg:- | base64 | tr -d '\n')
  css+="--ph-$2:url(data:image/jpeg;base64,$data);"
  classes+=".ph-$2{background-image:var(--ph-$2)}"
}
for f in "$SRC"/*.jpg; do
  name=$(basename "$f" .jpg)
  magick "$f" -resize '1536x1024^' -gravity center -extent 1536x1024 -strip -quality 78 "$SITE/$name.webp"
  preview "$f" "$name"
done
preview "$SITE/bg-hero.jpg" bg-hero
preview "$SITE/bg-end.jpg" bg-end
css+="}"
block="<style>${css}${classes}</style>"
BLOCK="$block" perl -0pi -e 's/(<!-- previews:start[^\n]*-->\n).*?(\n<!-- previews:end -->)/$1$ENV{BLOCK}$2/s' "$SITE/index.html"
ls -l "$SITE"/*.webp
