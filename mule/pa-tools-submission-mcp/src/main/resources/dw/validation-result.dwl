%dw 2.0
output application/json

/*
 * Consolidate the four deterministic checks into one verdict.
 * Errors are actionable instructions back to the agent, not prose.
 */
var structuralErrors = (vars.structural.issue default [])
    filter ((i) -> (i.severity default "") == "error" or (i.severity default "") == "fatal")
    map ((i) -> { check: "profile", detail: i.diagnostics default i.details.text })

var codeErrors = (vars.codeCheck.unresolved default [])
    map ((c) -> {
      check: "terminology",
      detail: "Code " ++ (c.code default "?") ++ " in system " ++ (c.system default "?")
           ++ " did not resolve. Replace with a code from the bound value set. "
           ++ "Do not invent a substitute."
    })

var cqlUnmet = (vars.cql.unmet default [])
    map ((u) -> { criterion: u.id, reason: u.reason, requiredEvidence: u.expects })

var groundingErrors = (vars.grounding.uncitedOrUnresolvable default [])
    map ((a) -> {
      check: "grounding",
      detail: "Assertion has no resolvable resource id and will be stripped: " ++ a
    })

var allErrors = structuralErrors ++ codeErrors ++ groundingErrors
---
{
  valid: sizeOf(allErrors) == 0 and sizeOf(cqlUnmet) == 0,
  caseId: vars.caseId,
  errors: allErrors,
  unmetCriteria: cqlUnmet,
  warnings: (vars.grounding.lowConfidenceAssertions default []) map ((l) -> {
    check: "confidence",
    detail: "Low-confidence assertion (" ++ (l.confidence as String) ++ "): " ++ l.assertion,
    action: "Escalate via request_human_review rather than submitting."
  }),
  groundingScore: vars.grounding.groundingScore,
  validatedAt: now(),

  guidance: if (sizeOf(cqlUnmet) > 0)
      "One or more criteria are unmet. Do NOT submit. Either gather the specific "
   ++ "evidence named in unmetCriteria[].requiredEvidence, or escalate with "
   ++ "request_human_review stating exactly what is missing."
    else if (sizeOf(allErrors) > 0)
      "Fix the listed errors and re-validate. Codes must come from the bound "
   ++ "value sets; do not substitute."
    else
      "Packet is valid. Obtain human approval via request_human_review, then submit_pa."
}
