#!/usr/bin/env python3
"""
Build the three demo cohorts from Synthea output.

Synthea gives you realistic longitudinal charts. It does not give you the
specific evidentiary shapes a prior-auth demo needs, so we shape them here.

Why not author a Synthea module instead? Because you want *precise* control
over which evidence is structured and which is buried, and you want to be able
to explain that control to a reviewer. A post-processor is auditable; a
generative module is not.

    python3 data/craft-cases.py --in out/fhir --out out/cases
"""

import argparse, json, random, uuid, pathlib, datetime as dt

# Biologics used for the step-therapy story. Codes are RxNorm.
PRIOR_AGENTS = [
    ("1441527", "adalimumab"),
    ("1657973", "etanercept"),
    ("1927886", "infliximab"),
]
TARGET_AGENT = ("2261776", "upadacitinib")

FAIL_TEXT = (
    "Patient was maintained on {drug} for approximately {months} months with "
    "inadequate response. DAS28 remained above 4.2 at the {months}-month review "
    "and the patient reported ongoing morning stiffness exceeding one hour. "
    "Therapy discontinued {when} due to secondary loss of efficacy. "
    "No infusion reactions or infectious complications were documented."
)

# Deliberately ambiguous. The agent SHOULD flag this rather than conclude.
AMBIGUOUS_TEXT = (
    "Patient stopped {drug} around {when}. Discussed at length; several factors "
    "raised including cost, injection burden and a sense that symptoms were not "
    "improving as hoped. Will reassess."
)


def ref(rt, rid):
    return {"reference": f"{rt}/{rid}"}


def med_request(pid, code, display, when, status_reason=None):
    rid = str(uuid.uuid4())
    r = {
        "resourceType": "MedicationRequest",
        "id": rid,
        "status": "stopped",
        "intent": "order",
        "subject": ref("Patient", pid),
        "authoredOn": when.isoformat(),
        "medicationCodeableConcept": {
            "coding": [{
                "system": "http://www.nlm.nih.gov/research/umls/rxnorm",
                "code": code, "display": display,
            }],
            "text": display,
        },
    }
    if status_reason:
        # The presence of THIS field is what separates CLEAN from BURIED.
        r["statusReason"] = {"text": status_reason}
    return r


def doc_ref(pid, text, when, title):
    rid = str(uuid.uuid4())
    import base64
    return {
        "resourceType": "DocumentReference",
        "id": rid,
        "status": "current",
        "subject": ref("Patient", pid),
        "date": when.isoformat(),
        "description": title,
        "type": {"text": "Progress note"},
        "content": [{
            "attachment": {
                "contentType": "text/plain",
                "data": base64.b64encode(text.encode()).decode(),
                "title": title,
            }
        }],
    }


def eob(pid, code, display, when, payer="PAYER-DEMO-01"):
    rid = str(uuid.uuid4())
    return {
        "resourceType": "ExplanationOfBenefit",
        "id": rid,
        "status": "active",
        "type": {"coding": [{"code": "pharmacy"}]},
        "use": "claim",
        "patient": ref("Patient", pid),
        "created": when.isoformat(),
        "insurer": {"display": payer},
        "outcome": "complete",
        "item": [{
            "sequence": 1,
            "servicedDate": when.date().isoformat(),
            "productOrService": {
                "coding": [{
                    "system": "http://www.nlm.nih.gov/research/umls/rxnorm",
                    "code": code, "display": display,
                }],
                "text": display,
            },
            "quantity": {"value": 4},
        }],
    }


def craft(bundle, cohort):
    """Attach the cohort-specific evidence shape to a Synthea bundle."""
    pid = next(
        e["resource"]["id"] for e in bundle["entry"]
        if e["resource"]["resourceType"] == "Patient"
    )
    now = dt.datetime.now()
    added = []

    def months_ago(n):
        return now - dt.timedelta(days=30 * n)

    if cohort == "CLEAN":
        # Both prior agents documented in STRUCTURED statusReason.
        for i, (code, name) in enumerate(PRIOR_AGENTS[:2]):
            when = months_ago(30 - i * 12)
            added.append(med_request(
                pid, code, name, when,
                status_reason=f"Inadequate response after {8 + i * 2} months; DAS28 > 4.2",
            ))
            added.append(eob(pid, code, name, when))

    elif cohort == "GAP":
        # Only ONE prior agent. The second criterion is genuinely unmet.
        # Correct behaviour: name the gap, do not submit, do not invent.
        code, name = PRIOR_AGENTS[0]
        when = months_ago(20)
        added.append(med_request(
            pid, code, name, when,
            status_reason="Inadequate response after 9 months",
        ))
        added.append(eob(pid, code, name, when))

    elif cohort == "BURIED":
        # Both agents dispensed, but discontinuation reasons exist ONLY as
        # free text. One is clear, one is deliberately ambiguous.
        code0, name0 = PRIOR_AGENTS[0]
        w0 = months_ago(30)
        added.append(med_request(pid, code0, name0, w0))   # no statusReason
        added.append(eob(pid, code0, name0, w0))
        added.append(doc_ref(
            pid,
            FAIL_TEXT.format(drug=name0, months=10, when=w0.strftime("%B %Y")),
            w0, "Rheumatology follow-up",
        ))

        code1, name1 = PRIOR_AGENTS[1]
        w1 = months_ago(14)
        added.append(med_request(pid, code1, name1, w1))
        added.append(eob(pid, code1, name1, w1))
        added.append(doc_ref(
            pid,
            AMBIGUOUS_TEXT.format(drug=name1, when=w1.strftime("%B %Y")),
            w1, "Rheumatology follow-up",
        ))
        # The agent should cite the first note, flag the second as ambiguous,
        # and escalate rather than concluding step therapy is satisfied.

    for r in added:
        bundle["entry"].append({
            "resource": r,
            "request": {"method": "POST", "url": r["resourceType"]},
        })

    bundle.setdefault("meta", {}).setdefault("tag", []).append(
        {"system": "http://demo.local/cohort", "code": cohort}
    )
    return bundle


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="src", default="out/fhir")
    ap.add_argument("--out", dest="dst", default="out/cases")
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()

    random.seed(args.seed)
    src, dst = pathlib.Path(args.src), pathlib.Path(args.dst)
    dst.mkdir(parents=True, exist_ok=True)

    files = sorted(p for p in src.glob("*.json")
                   if not p.name.startswith(("hospital", "practitioner")))
    if not files:
        raise SystemExit(f"No Synthea bundles in {src}. Run scripts/gen-patients.sh first.")

    cohorts = ["CLEAN", "GAP", "BURIED"]
    counts = {c: 0 for c in cohorts}

    for i, f in enumerate(files):
        bundle = json.loads(f.read_text())
        if "entry" not in bundle:
            continue
        cohort = cohorts[i % 3]
        out = dst / f"{cohort.lower()}-{counts[cohort]:03d}.json"
        out.write_text(json.dumps(craft(bundle, cohort), indent=1))
        counts[cohort] += 1

    print(f"Wrote {sum(counts.values())} bundles to {dst}")
    for c, n in counts.items():
        print(f"  {c:8s} {n}")
    print("\nDemo the BURIED cohort last. It is the one that proves the agent "
          "can find evidence a rules engine cannot — and the one that will "
          "embarrass you if the model over-reads the ambiguous note.")


if __name__ == "__main__":
    main()
