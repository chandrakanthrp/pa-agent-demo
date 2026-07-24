#!/usr/bin/env bash
# Synthea -> FHIR R4 bundles. Do not hand-craft test patients; the demo's
# credibility rests on the agent finding evidence in a chart that looks real.
set -euo pipefail
N=${1:-60}
STATE=${2:-Massachusetts}

if [ ! -d synthea ]; then
  git clone --depth 1 https://github.com/synthetichealth/synthea.git
fi
cd synthea

./run_synthea -p "$N" \
  -s 42 \
  --exporter.fhir.export true \
  --exporter.fhir.transaction_bundle true \
  --exporter.hospital.fhir.export false \
  --exporter.practitioner.fhir.export false \
  --exporter.years_of_history 8 \
  -m rheumatoid_arthritis \
  "$STATE"

mkdir -p ../out/fhir
cp output/fhir/*.json ../out/fhir/
echo "Generated $(ls ../out/fhir | wc -l) bundles in out/fhir"
echo "Next: python3 data/craft-cases.py"
