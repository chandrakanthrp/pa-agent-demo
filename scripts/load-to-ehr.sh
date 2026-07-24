#!/usr/bin/env bash
# POST crafted bundles into test-ehr. Transaction bundles, so each is atomic.
set -euo pipefail
EHR=${EHR:-http://localhost:8080/test-ehr/r4}
SRC=${1:-out/cases}

n=0
for f in "$SRC"/*.json; do
  code=$(curl -s -o /tmp/load-out.json -w '%{http_code}' -X POST "$EHR" \
    -H 'Content-Type: application/fhir+json' --data-binary "@$f")
  if [ "$code" = "200" ] || [ "$code" = "201" ]; then
    n=$((n+1)); printf '.'
  else
    printf '\n  FAILED %s (HTTP %s)\n' "$(basename "$f")" "$code"
    head -c 300 /tmp/load-out.json; echo
  fi
done
printf '\nLoaded %d bundles\n' "$n"
