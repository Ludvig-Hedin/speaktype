#!/usr/bin/env bash
# Deploy the Hum website (site/) to hum-mac.vercel.app and prove it is not empty.
# The Vercel project is NOT Git-connected (pushes used to deploy the repo root = 404).
# This is the only deploy route; it checks every file and retries once.
set -euo pipefail
cd "$(dirname "$0")/../site"
SCOPE="ludvighedin15-gmailcoms-projects"
FILES=(/ /og.png /bg-hero.jpg /bg-end.jpg /icon.png /inter.woff2 /robots.txt /sitemap.xml /app-icon.webp /step-hold.webp /step-say.webp /step-land.webp /rail-history.webp /rail-meeting.webp /rail-send.webp /rail-models.webp /rail-languages.webp /rail-cleanup.webp /dock.webp)

check() {
  local bad=0
  for p in "${FILES[@]}"; do
    code=$(curl -s -o /dev/null -w "%{http_code}" "https://hum-mac.vercel.app$p?v=$RANDOM")
    [ "$code" = "200" ] || { echo "  $p -> $code"; bad=1; }
  done
  return $bad
}

for attempt in 1 2; do
  vercel deploy --prod --yes --scope "$SCOPE" >/dev/null
  sleep 5
  if check; then echo "hum-mac.vercel.app is live (attempt $attempt)"; exit 0; fi
  echo "Deploy $attempt came out broken, retrying..."
done
echo "Site still broken after two deploys" >&2
exit 1
