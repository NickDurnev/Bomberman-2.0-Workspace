#!/usr/bin/env bash
# Check that both copies of the movement step are the same, apart from import lines.
#
# Run from anywhere: ./scripts/check-shared-sim.sh   (no arguments)
# Exit 0: the two files match.
# Exit 1: they differ (the diff is printed).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
backend="${SHARED_SIM_BACKEND:-$root/Bomberman-2.0-Backend/src/sim/step.ts}"
frontend="${SHARED_SIM_FRONTEND:-$root/Bomberman-2.0/src/game/sim/step.ts}"

if diff <(grep -v '^import' "$backend") <(grep -v '^import' "$frontend"); then
  echo "OK: shared sim files match"
else
  echo "FAIL: the shared sim files differ (see the diff above)" >&2
  exit 1
fi
