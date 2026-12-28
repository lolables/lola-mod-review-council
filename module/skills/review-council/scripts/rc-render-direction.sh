#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
source "$(dirname "$0")/rc-lib.sh"
rc_trap_errors
RC_JQ_DIR="$(cd "$(dirname "$0")/jq" && pwd)"

# rc-render-direction.sh <session_dir> --format terminal|report
# Prints direction/brief.json: `terminal` is the block shown last in a run,
# `report` the report.md section. Prints nothing when no brief was asked for. The
# positive case is printed before any concern, whatever order the agent used.

session_dir="${1:-}"
format="${3:-}"
if [[ "${2:-}" != "--format" || ("$format" != "terminal" && "$format" != "report") ]]; then
	echo "Usage: rc-render-direction.sh <session_dir> --format terminal|report" >&2
	exit 1
fi
brief="$session_dir/direction/brief.json"
if [[ ! -f "$brief" ]]; then
	setting=$(rc_parse_kv "$session_dir/session.txt" "Direction")
	[[ "$setting" == "brief" ]] || exit 0
	# Asked for, and nothing was recorded: a script failed or a step was skipped.
	brief=$(mktemp)
	trap 'rm -f "$brief"' EXIT
	echo '{"assessment": "incomplete", "reason": "the direction check did not finish"}' >"$brief"
fi

if [[ "$format" == "terminal" ]]; then
	jq -r -L "$RC_JQ_DIR" 'include "direction-render"; direction_terminal' "$brief"
else
	jq -r -L "$RC_JQ_DIR" 'include "md-neutralise"; include "direction-render"; direction_report(rc_md_title; rc_md_code)' "$brief"
fi
