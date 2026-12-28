#!/usr/bin/env bash
# shellcheck disable=SC2310 # The quote matchers are predicates: their exit
# status is the answer, and running them in a condition is the contract.
set -euo pipefail
# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
source "$(dirname "$0")/rc-lib.sh"
# shellcheck source=module/skills/review-council/scripts/lib/evidence.sh
source "$(dirname "$0")/lib/evidence.sh"
# shellcheck source=module/skills/review-council/scripts/lib/direction.sh
source "$(dirname "$0")/lib/direction.sh"
rc_trap_errors
RC_JQ_DIR="$(cd "$(dirname "$0")/jq" && pwd)"

# rc-check-direction.sh <session_dir> [--final] [--garbled]
# Checks the direction agent's reply (direction/raw.md): its shape, its receipt
# and every quote. Writes direction/brief.json. `retry` means dispatch the agent
# once more; with --final an unusable reply becomes an `incomplete` brief.
# --garbled is the orchestrator's finding that the prose does not read as
# language, which no script can judge: the reply is refused for that reason.

session_dir=""
final=0
garbled=0
for arg in "$@"; do
	case "$arg" in
	--final) final=1 ;;
	--garbled) garbled=1 ;;
	-*)
		json_output "error" "Unknown option: $arg. The options are --final and --garbled."
		exit 1
		;;
	*) session_dir="$arg" ;;
	esac
done
index="$session_dir/direction/index.json"
if [[ -z "$session_dir" || ! -f "$index" ]]; then
	json_output "nothing_to_do" "No direction check was prepared for this session."
	exit 0
fi
if [[ -f "$session_dir/direction/brief.json" ]]; then
	json_output "nothing_to_do" "The direction brief already exists."
	exit 0
fi

reject() { # reason
	if [[ "$final" -eq 0 ]]; then
		# The agent is dispatched again with the same wrapper, so the prompt has to
		# say what was wrong. The reason is one of this script's own strings, never
		# text from the reply. The receipt stays the last line.
		RC_WHY="$1" awk '
			/^## Receipt$/ { print "## Your last reply was refused\n\nReason: " ENVIRON["RC_WHY"] ". Send the whole reply again with that corrected.\n" }
			{ print }' "$session_dir/direction/prompt.md" >"$session_dir/direction/prompt.tmp"
		mv "$session_dir/direction/prompt.tmp" "$session_dir/direction/prompt.md"
		json_output "retry" "$1"
	else
		rc_direction_empty "$session_dir" incomplete "$1"
		json_output "ok" "The direction brief is incomplete: $1." '{"assessment": "incomplete"}'
	fi
	exit 0
}

raw="$session_dir/direction/raw.md"
[[ -s "$raw" ]] || reject "the direction agent returned no reply"
[[ "$garbled" -eq 0 ]] || reject "part of the text could not be read as language"
reply=$(extract_block "$raw")
# A reply saved without its code fence is still the reply, when it is nothing
# but the JSON.
[[ -n "$reply" ]] || reply=$(<"$raw")
if [[ -z "$reply" ]] || ! jq -es 'length == 1' <<<"$reply" >/dev/null 2>&1; then
	reject "the reply does not hold exactly one readable JSON object"
fi
receipt=$(jq -r '.receipt' "$index")
fault=$(jq -r -L "$RC_JQ_DIR" --arg r "$receipt" 'include "direction"; direction_fault($r)' <<<"$reply")
[[ -z "$fault" ]] || reject "$fault"

review_root=$(rc_parse_kv "$session_dir/session.txt" "Review root")
review_root="${review_root:-.}"
prior=$(rc_parse_kv "$session_dir/session.txt" "Prior text")
mode=$(rc_parse_kv "$session_dir/session.txt" "Mode")
root_abs=$(cd "$review_root" && pwd -P)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# What the author wrote about the change, for a `change` quote with no path.
{
	pr_body "$session_dir"
	[[ ! -f "$session_dir/commits.txt" ]] || cat "$session_dir/commits.txt"
} >"$work/said"

found="[]"
quotes=$(jq -c -L "$RC_JQ_DIR" 'include "direction"; direction_quotes' <<<"$reply")
while IFS= read -r q; do
	[[ -n "$q" ]] || continue
	type=$(jq -r '.type' <<<"$q")
	path=$(jq -r '.path // ""' <<<"$q")
	path="${path#./}"
	quote=$(jq -r '.quote' <<<"$q")
	hit=0
	case "$type" in
	project)
		if rc_quote_is_prior "$session_dir" "$path" "$quote" "$prior" "$work"; then hit=1; fi
		;;
	change)
		if [[ -z "$path" ]]; then
			if rc_quote_in "$work/said" "$quote"; then hit=1; fi
		else
			rc_diff_side "$session_dir/diff.patch" "$path" new >"$work/side"
			rc_diff_side "$session_dir/diff.patch" "$path" old >>"$work/side"
			fpath=$(resolve "$path")
			if rc_quote_in "$work/side" "$quote"; then
				hit=1
			elif [[ "$mode" == spec* && -f "$fpath" ]] && grep -qxF -- "$path" "$session_dir/changeset.txt" &&
				path_in_root "$fpath" && rc_quote_in "$fpath" "$quote"; then
				hit=1
			fi
		fi
		;;
	issue)
		if [[ -f "$session_dir/linked-issues.txt" ]] && rc_quote_in "$session_dir/linked-issues.txt" "$quote"; then hit=1; fi
		;;
	*) ;;
	esac
	if [[ "$hit" -eq 1 ]]; then found=$(jq -c --argjson q "$q" '. + [$q | {slot, i}]' <<<"$found"); fi
done <<<"$quotes"

tree=$(rc_parse_kv "$session_dir/session.txt" "Review tree")
brief=$(jq -L "$RC_JQ_DIR" --argjson f "$found" --arg tree "$tree" --arg prior "$prior" \
	'include "direction"; direction_brief($f; $tree != "unavailable"; $prior != "diff")' <<<"$reply")
rc_direction_finish "$session_dir" "$brief"
summary=$(jq '{assessment, dropped_quotes, would_hold}' <<<"$brief")
json_output "ok" "Direction brief written." "$summary"
