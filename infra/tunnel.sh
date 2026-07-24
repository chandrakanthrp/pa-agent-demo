#!/usr/bin/env bash
# Open SSM port forwards so everything on your laptop still believes it is
# talking to localhost.
#
#   ./infra/tunnel.sh i-0abc123def456
#
# WHY THIS RATHER THAN REWRITING URLS
# -----------------------------------
# The Da Vinci RIs generate self-referencing absolute URLs — test-ehr's
# SERVER_ADDRESS, CRD's SMART launch URLs, PAS's references inside
# ClaimResponse. If those are baked as localhost and you hit the box by its
# public DNS name, half the chain breaks silently: CDS Hook cards come back
# with launch URLs pointing at YOUR machine's localhost and DTR never opens.
#
# You can chase down every URL and rewrite it. Don't. Tunnel instead and let
# every component keep believing it is on localhost — the repo config then
# works unchanged on EC2 and on a laptop.
set -euo pipefail

INSTANCE=${1:?usage: tunnel.sh <instance-id> [aws-profile]}
PROFILE=${2:-default}
REGION=${AWS_REGION:-us-east-1}

# port:label
PORTS=(
  "8080:test-ehr"
  "8090:crd"
  "9015:prior-auth (PAS)"
  "9090:prior-auth-client"
  "8180:keycloak"
  "3005:dtr"
  "3100:langfuse"
  "8161:artemis console"
  "8081:mcp discovery"
  "8082:mcp evidence"
  "8083:mcp submission"
  "8084:mcp workflow"
)

pids=()
cleanup() {
  echo
  echo "closing tunnels..."
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo "Opening ${#PORTS[@]} tunnels to $INSTANCE ($REGION)"
for entry in "${PORTS[@]}"; do
  port="${entry%%:*}"; label="${entry#*:}"
  aws ssm start-session \
    --target "$INSTANCE" \
    --region "$REGION" \
    --profile "$PROFILE" \
    --document-name AWS-StartPortForwardingSession \
    --parameters "{\"portNumber\":[\"$port\"],\"localPortNumber\":[\"$port\"]}" \
    >/dev/null 2>&1 &
  pids+=($!)
  printf '  %-6s %s\n' "$port" "$label"
done

sleep 4
echo
echo "Ready. Try:  curl -s localhost:8080/test-ehr/r4/metadata | head -c 200"
echo "Ctrl-C to close all tunnels."
wait
