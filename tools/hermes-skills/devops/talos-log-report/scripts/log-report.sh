#!/usr/bin/env bash
# Daily log report of talos-kvm from VictoriaLogs (errors/warnings by namespace vs the day before,
# top error patterns, new patterns, noisy pods), at most ~40 lines, redacted. Read-only.
# Usage: log-report.sh [hours]   (default 24; on Monday the comparison window is Friday)
# Exit: 0 nothing unusual, 1 something to look at, 2 VictoriaLogs unreachable.
set -uo pipefail
# System python on purpose: inside Hermes, `python3` on PATH is Hermes' own venv.
PY=/usr/bin/python3; [ -x "$PY" ] || PY=python3
exec "$PY" -I "$(dirname "$(readlink -f "$0")")/log_report.py" "$@"
