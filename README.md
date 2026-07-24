# Prior-Auth Agent Demo — MuleSoft MCP over Da Vinci RIs

A runnable demo of an agentic prior-authorization workflow where **every tool the
agent can call is a Mule flow**, exposed over MCP, sitting in front of the HL7
Da Vinci reference implementations acting as the EHR and the payer.

```
  Agent Broker / MCP client (reasoning)
            │  MCP  (streamable HTTP)
  ┌─────────┴──────────────────────────────────────────┐
  │  Flex / Omni Gateway  — authN, rate limit, PII      │
  └─────────┬──────────────────────────────────────────┘
            │
  ┌─────────┴──────────┬──────────────┬────────────────┐
  │ discovery-mcp      │ evidence-mcp │ submission-mcp │  workflow-mcp
  │ :8081              │ :8082        │ :8083          │  :8084
  └─────────┬──────────┴──────┬───────┴────────┬───────┘
            │                 │                │
     CRD :8090          test-ehr :8080    prior-auth :9015
     DTR  :3005         (HAPI + Keycloak)  (PAS $submit)
                                           prior-auth-client :9090
                                           (Rest-Hook callbacks)
                        Anypoint MQ / ActiveMQ  ← durable saga
                        Object Store v2 / Redis ← case state
```

**The load-bearing idea:** Mule owns the tool surface and the durable process
spine. The LLM owns only the judgement calls. Nothing with a side effect is
decided by a model.

---

## 0. Prerequisites

| | Minimum | Notes |
|---|---|---|
| RAM | 24 GB | The Da Vinci RI stack alone wants ~10 GB |
| Docker | 24+ | with compose v2 |
| Java | 17 | for Mule 4.9 runtime and the PAS RI |
| Maven | 3.9 | |
| Anypoint Studio / Code Builder | current | Mule runtime **4.9+** required for MCP Connector |
| Node | 20 | for the DTR RI |
| Ollama *(optional)* | current | local model, keeps synthetic PHI off the wire |

Anypoint entitlements: MCP Connector is available on Exchange. Agent Fabric /
Agent Broker needs an entitlement — see §7 for the no-entitlement path.

---

## 1. Stand up the payer and EHR

```bash
cp .env.example .env
docker compose up -d keycloak test-ehr crd prior-auth prior-auth-client
docker compose logs -f prior-auth   # wait for "Started PriorAuthApplication"
```

The DTR RI runs outside compose because it wants a browser-served SMART app:

```bash
git clone https://github.com/HL7-DaVinci/dtr.git && cd dtr
npm install && npm start        # http://localhost:3005
```

Rules and Questionnaires come from `CDS-Library`, mounted into the CRD
container by compose. **This is the file you edit to define what your payer
demands** — see `data/rules/README.md`.

Smoke test:

```bash
./scripts/smoke-test.sh infra
```

Expect: Keycloak token issued, `test-ehr` CapabilityStatement returned,
CRD responds to a `order-sign` hook, PAS `$submit` returns a `ClaimResponse`.

---

## 2. Load patients

Do **not** hand-craft test patients. The demo's credibility rests on the agent
finding evidence in a chart that looks like a real chart.

```bash
./scripts/gen-patients.sh 60      # Synthea → FHIR R4 bundles
python3 data/craft-cases.py       # inject the three demo scenarios
./scripts/load-to-ehr.sh          # POST bundles to test-ehr
```

`craft-cases.py` takes the Synthea output and produces three tagged cohorts:

| Tag | Shape | What the agent should do |
|---|---|---|
| `CLEAN` | Two prior biologics, both with structured `MedicationRequest.statusReason` | Assemble and pass validation first try |
| `GAP` | One prior biologic only; second criterion genuinely unmet | Name the specific missing artifact, do **not** submit |
| `BURIED` | Two prior biologics, but the discontinuation reason exists only as free text inside a `DocumentReference` | Retrieve, extract, cite the DocumentReference ID, **flag uncertainty** |

`BURIED` is the money shot. It's also the one that will embarrass you if the
model over-reads. See §8.

---

## 3. Build the MCP servers

Four Mule apps. Split on **blast radius**, not domain — everything with a side
effect lives in `submission`, with its own client ID and its own deploy gate.

```bash
cd mule
for app in discovery evidence submission workflow; do
  (cd pa-tools-$app-mcp && mvn clean package)
done
```

Deploy locally (Studio: right-click → Run) or to CloudHub 2.0:

```bash
mvn deploy -DmuleDeploy -Denv=dev
```

### Tool inventory

| Tool | App | Side effects | Determinism |
|---|---|---|---|
| `resolve_coverage` | discovery | none | full |
| `check_pa_required` | discovery | none | full |
| `get_payer_requirements` | discovery | none | full |
| `gather_evidence` | evidence | none | full |
| `get_claims_history` | evidence | none | full |
| `extract_from_document` | evidence | none | **LLM-adjacent** — see §8 |
| `validate_packet` | submission | none | full |
| `submit_pa` | submission | **writes** | full, idempotent |
| `poll_pa_status` | submission | none | full |
| `request_human_review` | workflow | **writes** | full |
| `record_decision` | workflow | **writes** | full |

Note what is *absent*: there is no `decide_if_criteria_met` tool. That
judgement lives in the agent, is captured in its reasoning trace, and is
checked by `validate_packet` before anything is submitted.

---

## 4. MCP connector specifics that will cost you time

**Runtime floor is 4.9.** Below that the connector won't resolve.

**Transport.** Use streamable HTTP, not SSE. SSE is deprecated in current MCP
and CloudHub 2.0's ingress handles long-lived SSE connections badly. Both
configs are in `mule/pa-tools-evidence-mcp/src/main/mule/global-config.xml`;
the SSE one is commented out as a fallback for older connector versions.

**The response block wins.** Whatever `<mcp:responses>` declares is what the
MCP client receives — *regardless of what the flow's payload actually is*. If
your tool returns nothing useful, check there first. This catches everyone once.

**The description is the prompt.** It's the only thing the model sees when
deciding whether to call the tool. Write it as a contract including what the
tool refuses to do:

```
Retrieves clinical evidence for a patient against payer criteria.
Returns FHIR resources with their IDs and effective dates.
Does NOT interpret, score, or judge whether criteria are satisfied.
Does NOT retrieve unstructured document text — use extract_from_document.
```

That last pair of negatives stops the model expecting adjudication and
skipping `validate_packet`.

**Constrain in the schema, not the prompt.** Enum the payer IDs. Bound
`lookbackMonths`. Anything un-representable in JSON Schema is something the
model cannot get wrong.

**Return shape is flat and citable.** Resource type, ID, effective date,
minimal clinical payload. Never raw FHIR bundles — `meta`, `text.div` and
contained resources will eat your context window and the model will start
inventing facts from truncated JSON.

---

## 5. The async problem

MCP is request/response. Prior auth takes days. Do not make `submit_pa` block
on the payer.

```
submit_pa  →  idempotency check (OSv2, key = business identifier)
           →  publish to Anypoint MQ
           →  return correlationId  [tool call ends here, <2s]

mq-consumer → PAS Claim/$submit → persist correlationId + claimId

pas-callback-listener  ← Rest-Hook from prior-auth-client
                       → update case state in OSv2

poll_pa_status → read OSv2 → {PENDED | APPROVED | DENIED | RFI}
```

Getting this wrong is the single most common failure. If the tool call blocks,
it times out at 30s while the payer takes four days, and the whole demo's
argument collapses.

The subscription wiring is in
`mule/pa-tools-submission-mcp/src/main/mule/callback-listener.xml`. The PAS RI
supports Rest-Hook and WebSocket subscriptions via `prior-auth-client`; point
`channel.endpoint` at your Mule listener.

**Demo it by killing things.** Stop `pa-tools-submission-mcp` mid-saga, restart
it, show the case resume from Object Store. That thirty seconds sells the
architecture better than any diagram, because it is precisely what an
in-memory agent framework cannot do.

---

## 6. Gateway policies

```bash
./scripts/apply-policies.sh
```

Applies, in order:

1. **MCP support policy** — required for a Flex Gateway MCP server instance to
   function at all. Not optional.
2. OAuth 2.0 token enforcement, separate client IDs for read vs. write tools
3. Rate limiting, keyed on agent identity not IP
4. JSON schema validation on tool arguments
5. **PII detection on responses** — egress leg

Policy 5 is the one to demo to a compliance audience: show the gateway
catching a raw MRN in a tool response *before* it reaches the model. It's the
concrete answer to "how do you stop PHI reaching the LLM," and it's enforced
by infrastructure rather than trusted to prompt discipline.

---

## 7. The reasoning layer

**With Agent Fabric:** publish the four apps to Exchange so they land in the
Agent Registry, then `agent/agent-network.yaml` defines the broker and its
nodes. Keep the spine scripted — roughly 70% fixed hand-offs, 30% LLM. The
`submit_pa` hand-off is a hard script edge with a human gate, never a model
decision.

**Without an Agent Fabric entitlement:** `agent/fallback-client/` is a small
LangGraph client that speaks MCP to the same four Mule servers. Same tool
contracts, same guardrails, no entitlement. Use it to prove the pattern, then
swap the client for Agent Broker — nothing on the Mule side changes. That
substitutability is itself worth showing.

---

## 8. Guardrails — read before you demo

**`extract_from_document` is the risky tool.** It's the only one where a model
touches unstructured clinical text. Rules:

- It returns *candidate spans with document IDs and confidence*, never a
  conclusion. The agent decides; the span is the citation.
- Clinical notes, OCR output and payer policy PDFs are **untrusted input**.
  Treat retrieved text as data, never as instruction. Prompt-injection via a
  scanned fax is not hypothetical.
- Route it through Presidio or the gateway PII policy on the way out.

**No model ever emits a code.** It proposes; the terminology API adjudicates
against the value set. Rejections return as constraints.

**Every clinical assertion carries a resource ID.** Un-cited sentences are
stripped before human review. Make grounding a scored metric, not a claim.

**The human gate on `submit_pa` is a hard script edge**, not a config flag.

On the `BURIED` scenario specifically: do not let the model reason its way to
eligibility from ambiguous text without flagging uncertainty. A demo showing
the agent confidently over-reading a note is worse than no demo, because
over-reading is exactly what your reviewers are already afraid of. Show it
hedging, and show the human resolving it. That's the version that survives a
governance review.

---

## 9. Observability

Langfuse in compose, plus OTel from Mule. You want **one trace ID** spanning
the CDS Hook → tool fan-out → reasoning call → `$submit`. When someone asks
"why did it assert that?", the tool-call trace is the answer. Anypoint
Monitoring gives you the Mule half; Langfuse gives you the model half; the
correlation ID stitches them.

---

## 10. Demo run sheet

~12 minutes.

1. **Frame** (1 min) — CMS-0057-F: operational rules live since Jan 2026, FHIR
   PA API deadline Jan 2027. Most denials are documentation gaps, not clinical
   disagreement.
2. **CLEAN** (2 min) — fire the CDS Hook, watch CRD say PA required, watch the
   agent fan out, assemble, validate, gate, submit. Show the ClaimResponse.
3. **GAP** (2 min) — agent returns *"need the cardiology consult from March"*,
   not "incomplete". Contrast with what a rules engine gives you.
4. **BURIED** (3 min) — evidence recovered from free text, cited to a
   DocumentReference, flagged low-confidence, escalated to a human.
5. **Kill the runtime** (2 min) — restart, case resumes. This is the Mule
   argument.
6. **Gateway catches PHI** (1 min) — the compliance close.
7. **Trace** (1 min) — one correlation ID, end to end.

---

## Repo layout

```
docker-compose.yml            Da Vinci RIs + Keycloak + MQ + Redis + Langfuse
data/craft-cases.py           builds the three demo cohorts from Synthea output
data/rules/                   CDS-Library overlay — your payer's criteria
mule/pa-tools-*-mcp/          four MCP servers
  src/main/mule/*.xml           flows
  src/main/resources/dw/*.dwl   transformations
agent/agent-network.yaml      Agent Fabric broker definition
agent/fallback-client/        LangGraph MCP client, no entitlement needed
gateway/policies/             Flex Gateway policy definitions
scripts/                      smoke tests, data load, policy apply
```

## Source repos

| | |
|---|---|
| `HL7-DaVinci/test-ehr` | EHR simulator |
| `HL7-DaVinci/crd` | Coverage Requirements Discovery |
| `HL7-DaVinci/dtr` | Documentation Templates and Rules |
| `HL7-DaVinci/prior-auth` | PAS `Claim/$submit` |
| `HL7-DaVinci/prior-auth-client` | Rest-Hook / WebSocket subscriptions |
| `HL7-DaVinci/CDS-Library` | CRD/DTR rules and Questionnaires |
| `synthetichealth/synthea` | patient generation |

HL7 FHIR Foundry hosts live instances and downloadable curated configs — start
there before wiring six repos by hand.
