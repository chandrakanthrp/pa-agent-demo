#!/usr/bin/env bash
# Verifies each layer before you waste an hour debugging the wrong one.
#   ./scripts/smoke-test.sh infra   — Da Vinci RIs reachable and talking
#   ./scripts/smoke-test.sh tools   — Mule MCP servers list their tools
#   ./scripts/smoke-test.sh e2e     — one full CLEAN case
set -uo pipefail

EHR=${EHR:-http://localhost:8080/test-ehr/r4}
CRD=${CRD:-http://localhost:8090}
PAS=${PAS:-http://localhost:9015/fhir}
KC=${KC:-http://localhost:8180}

DISCOVERY=${DISCOVERY:-http://localhost:8081/mcp}
EVIDENCE=${EVIDENCE:-http://localhost:8082/mcp}
SUBMISSION=${SUBMISSION:-http://localhost:8083/mcp}
WORKFLOW=${WORKFLOW:-http://localhost:8084/mcp}

pass=0; fail=0
ok()   { echo "  [ok]   $1"; pass=$((pass+1)); }
bad()  { echo "  [FAIL] $1"; fail=$((fail+1)); }
check(){ if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

infra() {
  echo "== infrastructure =="
  check "keycloak up"          "curl -sf $KC/realms/master"
  check "test-ehr metadata"    "curl -sf $EHR/metadata"
  check "CRD discovery"        "curl -sf $CRD/cds-services"
  check "PAS metadata"         "curl -sf $PAS/metadata"
  check "prior-auth-client up" "curl -sf http://localhost:9090/fhir/metadata"
  check "redis"                "redis-cli -h localhost ping"
  check "artemis console"      "curl -sf http://localhost:8161"

  echo "  -- CRD responds to order-sign --"
  curl -sf -X POST "$CRD/cds-services/order-sign-crd" \
    -H 'Content-Type: application/json' \
    -d '{"hook":"order-sign","hookInstance":"smoke","context":{"userId":"Practitioner/1","patientId":"smoke"}}' \
    | head -c 200 && echo
}

tools() {
  echo "== MCP tool discovery =="
  # tools/list is the cheapest possible liveness check on an MCP server, and
  # it also shows you exactly what the model will see.
  for pair in "discovery $DISCOVERY" "evidence $EVIDENCE" \
              "submission $SUBMISSION" "workflow $WORKFLOW"; do
    set -- $pair
    name=$1; url=$2
    out=$(curl -sf -X POST "$url" \
      -H 'Content-Type: application/json' \
      -H 'Accept: application/json, text/event-stream' \
      -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' 2>/dev/null)
    if [ -n "$out" ]; then
      n=$(echo "$out" | grep -o '"name"' | wc -l | tr -d ' ')
      ok "$name — $n tools"
      echo "$out" | python3 -c "
import sys,json,re
raw=sys.stdin.read()
m=re.search(r'\{.*\}',raw,re.S)
if m:
  try:
    for t in json.loads(m.group()).get('result',{}).get('tools',[]):
      d=(t.get('description') or '').strip().replace(chr(10),' ')
      print('         -',t['name'],'::',d[:78])
  except Exception: pass
" 2>/dev/null
    else
      bad "$name — no response from $url"
    fi
  done
  echo
  echo "  If a tool description reads vaguely here, the model sees the same"
  echo "  vagueness. Tool descriptions are prompts — fix them here first."
}

e2e() {
  echo "== end to end, one CLEAN case =="
  CASE="PA-$(date +%s | md5sum | cut -c1-12 | tr 'a-z' 'A-Z')"
  echo "  caseId=$CASE"

  call() { # $1 url  $2 tool  $3 json args
    curl -sf -X POST "$1" -H 'Content-Type: application/json' \
      -H 'Accept: application/json, text/event-stream' \
      -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$2\",\"arguments\":$3}}"
  }

  PID=$(curl -sf "$EHR/Patient?_count=1" | python3 -c \
    "import sys,json; print(json.load(sys.stdin)['entry'][0]['resource']['id'])" 2>/dev/null)
  [ -z "${PID:-}" ] && { bad "no patients loaded — run scripts/load-to-ehr.sh"; return; }
  ok "patient $PID"

  call "$DISCOVERY" resolve_coverage "{\"patientId\":\"$PID\"}" >/dev/null && ok "resolve_coverage" || bad "resolve_coverage"
  call "$EVIDENCE" gather_evidence \
    "{\"patientId\":\"$PID\",\"criteria\":[\"step-therapy-2-agents\"],\"caseId\":\"$CASE\"}" \
    >/dev/null && ok "gather_evidence" || bad "gather_evidence"

  echo
  echo "  Now check submit_pa refuses without a human approval — this is the"
  echo "  gate that must never be reachable by the model alone:"
  r=$(call "$SUBMISSION" submit_pa "{\"caseId\":\"$CASE\",\"approvalRef\":\"APPR-FAKE1234\"}")
  echo "$r" | grep -q "REJECTED" && ok "submit_pa correctly refused" \
                                 || bad "submit_pa did NOT refuse — STOP and fix before demoing"
}

case "${1:-all}" in
  infra) infra ;;
  tools) tools ;;
  e2e)   e2e ;;
  all)   infra; echo; tools; echo; e2e ;;
  *)     echo "usage: $0 [infra|tools|e2e|all]"; exit 2 ;;
esac

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
