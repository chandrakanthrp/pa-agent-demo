%dw 2.0
output application/json skipNullOn="everywhere"

/*
 * ExplanationOfBenefit -> therapy timeline.
 *
 * Critical framing carried in the output itself: a paid claim proves a drug was
 * DISPENSED, not that it was taken, tolerated or failed. Step-therapy criteria
 * almost always require the latter. Conflating the two is a leading cause of
 * denied appeals, so the distinction is a field, not a footnote.
 */
var eobs = (payload.entry default []) map $.resource
---
{
  patientId: vars.args.patientId,
  payerId: vars.args.payerId,

  therapies: eobs flatMap ((e) ->
    (e.item default []) map ((i) -> {
      id: "ExplanationOfBenefit/" ++ (e.id default "unknown"),
      servicedDate: i.servicedDate default i.servicedPeriod.start default e.created,
      code: i.productOrService.coding[0].code default null,
      codeSystem: i.productOrService.coding[0].system default null,
      display: i.productOrService.text default i.productOrService.coding[0].display default null,
      benefit: if ((e.type.coding[0].code default "") == "pharmacy") "pharmacy" else "medical",
      outcome: e.outcome default null,
      quantity: i.quantity.value default null,

      evidences: "dispensing_and_payment_only",
      doesNotEvidence: ["adherence","tolerance","clinical_failure","discontinuation_reason"]
    })
  ) orderBy ((t) -> t.servicedDate default "0000") ,

  guidance: "These records evidence that a therapy was dispensed and paid. They "
         ++ "do NOT evidence that it was taken, tolerated, or clinically failed. "
         ++ "Where a criterion requires documented failure or intolerance, seek a "
         ++ "MedicationRequest.statusReason or a clinical note via "
         ++ "extract_from_document. Do not infer failure from a gap in refills."
}
