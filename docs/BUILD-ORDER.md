# What's built, what's yours

Two of the four apps are complete and are the two that carry the architecture:
**evidence** (the fan-out and the guarded unstructured-text tool) and
**submission** (the async saga, idempotency and the human gate). The other two
are deliberately left as work, because they're the easy ones and copying the
patterns is how the patterns stick.

## Implemented

| App | Tools | Notes |
|---|---|---|
| `pa-tools-evidence-mcp` | `gather_evidence`, `get_claims_history`, `extract_from_document` | Scatter-Gather fan-out, token caching, fail-closed redaction, untrusted-text fencing |
| `pa-tools-submission-mcp` | `validate_packet`, `submit_pa`, `poll_pa_status` | Three-gate submission, JMS saga, PAS callback listener, reconciliation poller |

## Still to build

| App | Tools | Copy from |
|---|---|---|
| `pa-tools-discovery-mcp` :8081 | `resolve_coverage`, `check_pa_required`, `get_payer_requirements` | `evidence-tools.xml` — same listener shape, simpler flows. All three are single upstream calls plus a trim, so consider **MCP Bridge** at the gateway instead of a Mule app. |
| `pa-tools-workflow-mcp` :8084 | `request_human_review`, `record_decision` | `submission-tools.xml` — these write, so they belong with the write credential and the same gate discipline |

`request_human_review` is the one to get right. It must:

- write `APPROVAL-{caseId}` to the same `caseStore` that `submit_pa` reads
- generate an `approvalRef` matching `^APPR-[0-9A-Z]{8,20}$`
- **block** — return only when a human has actually acted, or time out
- record who approved, when, and what they saw

`submit_pa` already refuses without a matching record, so a stubbed
`request_human_review` that auto-approves will silently defeat the most
important control in the build. If you stub it for early testing, make it
auto-*reject*, not auto-approve.

## DataWeave still needed

Referenced by the flows, not yet written:

- `dw/criteria-to-plan.dwl` — criteria → FHIR search params (deterministic map, not model output)
- `dw/smart-assertion.dwl` — SMART backend-services JWT client assertion
- `dw/pas-bundle.dwl` — packet → PAS Bundle, **entry order enforced**: Claim, QuestionnaireResponse, requested resource, then supporting resources
- `dw/pas-to-278.dwl` — FHIR → X12 278 (stub it; narrate it)
- `dw/claimresponse-to-state.dwl` — ClaimResponse → case state

`pas-bundle.dwl` is the one that will bite you. The PAS RI is strict about
entry ordering and will reject a correctly-populated bundle assembled in the
wrong sequence.

## Supporting services referenced but not in compose

`docintel` (:8086), `fhirValidator` (:8087), `cqlEngine` (:8088),
`partnerManager` (:8089). Each is a thin wrapper: Docling/Tesseract, the
official HL7 validator JAR, the CQF translator, and a 278 stub respectively.
Add them to compose as you need them — the Mule config already points at the
ports.

## Order of work

1. `criteria-to-plan.dwl` + `smart-assertion.dwl` — unblocks evidence end to end
2. `discovery` app or Bridge config — unblocks the front of the flow
3. `pas-bundle.dwl` + validator service — unblocks validation
4. `workflow` app with a **rejecting** stub — proves the gate holds
5. Everything else

You can demo the GAP scenario after step 3. That's the one that best shows the
difference between an agent and a rules engine, and it needs no submission at
all.
