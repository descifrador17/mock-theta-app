#!/usr/bin/env bash
# Walks the iOS SDK's flow against a running Mock THETA: info → (session) → state → storage →
# HDR option → capture → download → live view → delete → (close). Usage: scripts/smoke.sh [base-url]
set -uo pipefail
BASE="${1:-http://127.0.0.1:8765}"
X="$BASE/osc/commands/execute"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }
post() { local url=$1 body=$2; shift 2; curl -sS --max-time 20 -X POST -H 'Content-Type: application/json' -d "$body" "$@" "$url"; }

info=$(curl -sS --max-time 10 "$BASE/osc/info") || fail "no camera at $BASE"
model=$(jq -r .model <<<"$info")
sid=""
if jq -e '.apiLevel | index(1)' <<<"$info" >/dev/null; then
  sid=$(post "$X" '{"name":"camera.startSession","parameters":{}}' | jq -r '.results.sessionId // empty')
  [ -n "$sid" ] || fail "startSession"
fi
S=${sid:+\"sessionId\":\"$sid\"}   # session parameter (empty for API 2.1)
C=${sid:+,}                         # comma after it when present

post "$BASE/osc/state" '{}' | jq -e '.state.batteryLevel' >/dev/null || fail "state"
post "$X" "{\"name\":\"camera.getOptions\",\"parameters\":{$S$C\"optionNames\":[\"remainingPictures\"]}}" \
  | jq -e '.results.options.remainingPictures' >/dev/null || fail "getOptions remainingPictures"
post "$X" "{\"name\":\"camera.setOptions\",\"parameters\":{$S$C\"options\":{\"_filter\":\"hdr\"}}}" \
  | jq -e '.state == "done"' >/dev/null || fail "setOptions"

take=$(post "$X" "{\"name\":\"camera.takePicture\",\"parameters\":{$S}}")
id=$(jq -r '.id // empty' <<<"$take")
[ -n "$id" ] || fail "takePicture: $(jq -r '.error.message // .' <<<"$take")"
st=""
for _ in $(seq 1 40); do
  st=$(post "$BASE/osc/commands/status" "{\"id\":\"$id\"}")
  [ "$(jq -r .state <<<"$st")" = done ] && break
  sleep 0.5
done
[ "$(jq -r .state <<<"$st")" = done ] || fail "capture never finished: $st"
uri=$(jq -r '.results.fileUri // empty' <<<"$st")
url=$(jq -r '.results.fileUrl // empty' <<<"$st")

if [ -n "$url" ]; then
  curl -sS --max-time 20 "$url" -o "$TMP/img.jpg" || fail "download $url"
else
  post "$X" "{\"name\":\"camera.getImage\",\"parameters\":{\"fileUri\":\"$uri\"}}" > "$TMP/img.jpg" || fail "getImage"
fi
[ "$(head -c 2 "$TMP/img.jpg" | xxd -p)" = ffd8 ] || fail "download is not a JPEG"

live=camera.getLivePreview; [ -n "$sid" ] && live=camera._getLivePreview
post "$X" "{\"name\":\"$live\",\"parameters\":{$S}}" --max-time 2 -o "$TMP/live" 2>/dev/null
frames=$(grep -a -o -- '---osclivepreview---' "$TMP/live" | wc -l | tr -d ' ')
[ "$frames" -ge 2 ] || fail "live view sent $frames frames"

if [ -n "$url" ]; then
  post "$X" "{\"name\":\"camera.delete\",\"parameters\":{\"fileUrls\":[\"$url\"]}}" | jq -e '.state == "done"' >/dev/null || fail "delete"
else
  post "$X" "{\"name\":\"camera.delete\",\"parameters\":{\"fileUri\":\"$uri\"}}" | jq -e '.state == "done"' >/dev/null || fail "delete"
  post "$X" "{\"name\":\"camera.closeSession\",\"parameters\":{$S}}" | jq -e '.state == "done"' >/dev/null || fail "closeSession"
fi
echo "SMOKE OK $model ($frames live frames, $(wc -c < "$TMP/img.jpg" | tr -d ' ') byte image)"
