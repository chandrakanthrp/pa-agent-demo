%dw 2.0
output application/json skipNullOn="everywhere"

/*
 * Flatten Scatter-Gather output into a single citable evidence set.
 *
 * Rule: never hand raw FHIR to a model. meta, text.div, contained resources
 * and extension arrays will eat the context window, and a model reasoning over
 * truncated JSON starts inventing facts. Trim aggressively; keep the id.
 */

var routes = payload pluck ((v, k) -> v.payload)
var entries = flatten(routes map ((bundle) -> bundle.entry default [])) map $.resource

fun codeOf(r) =
  (r.code.coding[0].code default r.medicationCodeableConcept.coding[0].code
   default r.medicationReference.display default null)

fun displayOf(r) =
  (r.code.text default r.code.coding[0].display
   default r.medicationCodeableConcept.text
   default r.medicationCodeableConcept.coding[0].display
   default r.type.text default null)

fun systemOf(r) =
  (r.code.coding[0].system default r.medicationCodeableConcept.coding[0].system default null)

fun dateOf(r) =
  (r.onsetDateTime default r.effectiveDateTime default r.authoredOn
   default r.performedDateTime default r.issued default r.date default null)

fun valueOf(r) =
  if (r.valueQuantity != null)
    (r.valueQuantity.value as String default "") ++ " " ++ (r.valueQuantity.unit default "")
  else (r.valueString default r.valueCodeableConcept.text default null)

---
{
  patientId: vars.args.patientId,
  criteria: vars.args.criteria,
  lookbackMonths: vars.lookback,
  retrievedAt: now(),

  items: entries
    filter ((r) -> r.id != null)
    map ((r) -> {
      // The id IS the citation. Every downstream assertion must resolve here.
      id: r.resourceType ++ "/" ++ r.id,
      resourceType: r.resourceType,
      display: displayOf(r),
      code: codeOf(r),
      codeSystem: systemOf(r),
      date: dateOf(r),
      status: r.status default r.clinicalStatus.coding[0].code default null,
      value: valueOf(r),

      // MedicationRequest.statusReason is the structured discontinuation
      // reason. Its presence vs. absence is exactly what separates the CLEAN
      // scenario from the BURIED one.
      statusReason: r.statusReason.text default r.statusReason.coding[0].display default null,

      // DocumentReference metadata only. The text is NOT pulled here —
      // unstructured content goes through the guarded extract_from_document
      // tool so it can be fenced, scored and redacted.
      unstructured: if (r.resourceType == "DocumentReference") {
        contentType: r.content[0].attachment.contentType default null,
        title: r.description default r.type.text default null,
        requiresExtraction: true
      } else null
    })
    orderBy ((i) -> i.date default "0000")
    ,

  // Honest signal to the agent that the retrieval may be incomplete, so it
  // does not silently reason over a truncated set.
  truncated: sizeOf(entries) >= 600,
  guidance: "Resource ids in items[].id are the only valid citations. "
         ++ "Items with unstructured.requiresExtraction=true contain no text here; "
         ++ "call extract_from_document to read them."
}
