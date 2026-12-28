#!/usr/bin/env bash
# lib/direction.sh — what the direction-brief scripts share: writing the brief
# and matching a quote against text that existed before the change. Sourced
# after rc-lib.sh and lib/evidence.sh, never run.
#
# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034,SC2310,SC2312 # review_root and root_abs are
# the caller's globals, as lib/evidence.sh requires, and RC_DIRECTION_AGENT is
# read by the caller. The matchers are predicates: their exit status is the
# answer, a failed scan is "not found", and conditions are where they are used.

readonly RC_DIRECTION_AGENT="review-council-direction"

# Write <brief-json> as the session's brief, record it in tracking.md and, when
# the batch driver named a file, copy it there. The copy is best effort: the
# driver counts a missing record as incomplete.
rc_direction_finish() { # session_dir brief_json
	local session="$1" brief title tracking="$1/tracking.md" tmp
	title=""
	[[ ! -f "$session/pr-metadata.txt" ]] || title=$(rc_parse_kv "$session/pr-metadata.txt" "title")
	brief=$(jq --arg title "$title" '. + {title: $title}' <<<"$2")
	mkdir -p "$session/direction"
	printf '%s\n' "$brief" >"$session/direction/brief.json.tmp"
	mv "$session/direction/brief.json.tmp" "$session/direction/brief.json"
	if [[ -f "$tracking" ]]; then
		tmp="${tracking}.tmp"
		awk '
			/^## Phase: Direction$/ { skip = 1; next }
			skip && /^## / { skip = 0 }
			!skip { print }' "$tracking" >"$tmp"
		jq -r '"## Phase: Direction", "",
			"- Assessment: \(.assessment)",
			"- Reason: \(.reason // "none")",
			"- Concerns: \(.concerns | length)",
			"- Grounded questions: \([.questions[] | select(.source != null)] | length)",
			"- Ungrounded questions: \([.questions[] | select(.source == null)] | length)",
			"- Dropped (quote not found): \(.dropped_quotes)",
			"- Dropped (over the limit): \(.dropped_limit)",
			"- Would hold: \(if .would_hold then "yes" else "no" end)", ""' <<<"$brief" >>"$tmp"
		mv "$tmp" "$tracking"
	fi
	if [[ -n "${REVIEW_COUNCIL_DIRECTION_RECORD:-}" ]]; then
		cp "$session/direction/brief.json" "$REVIEW_COUNCIL_DIRECTION_RECORD" ||
			echo "rc-direction: could not write the batch record $REVIEW_COUNCIL_DIRECTION_RECORD" >&2
	fi
}

# A brief that carries no opinion: <assessment> is incomplete or not_applicable.
rc_direction_empty() { # session_dir assessment reason
	local brief
	brief=$(jq -n --arg a "$2" --arg r "$3" '{assessment: $a, reason: $r, purpose: null,
		case_for: "", concerns: [], questions: [], dropped_points: 0, dropped_quotes: 0, dropped_limit: 0, would_hold: false}')
	rc_direction_finish "$1" "$brief"
}

# True when <file> holds <quote>. A quote of fewer than 15 non-space characters
# must be a whole line, or a stray letter would match every file.
rc_quote_in() { # file quote
	local bare="${2//[[:space:]]/}" hits
	if ((${#bare} >= 15)); then
		hits=$(evidence_lines "$1" "$2") || return 1
		[[ -n "$hits" ]]
	else
		[[ -n "$bare" ]] && RC_Q="$2" awk '
			function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
			BEGIN { q = trim(ENVIRON["RC_Q"]) }
			trim($0) == q { found = 1; exit }
			END { exit !found }' "$1"
	fi
}

# Lines of <path> in <diff>, without their marker: `old` prints unchanged and
# removed lines, `new` prints added ones. Headers are skipped by position, so a
# removed line that starts with `--` is still content.
rc_diff_side() { # diff path old|new
	rc_diff_sections "$1" "$2" | LC_ALL=C awk -v side="$3" '
		/^diff --git / { body = 0; next }
		/^@@ / { body = 1; next }
		!body { next }
		side == "old" && /^[ -]/ { print substr($0, 2) }
		side == "new" && /^\+/ { print substr($0, 2) }'
}

# The file <path> as commit <rev> of the current repository holds it. Fails for
# a symlink, a directory or an absent path.
rc_prior_blob() { # rev path
	local entry mode oid
	entry=$(git --literal-pathspecs ls-tree "$1" -- "$2" 2>/dev/null) || return 1
	[[ -n "$entry" && "$entry" != *$'\n'* ]] || return 1
	mode="${entry%% *}"
	[[ "$mode" == 100644 || "$mode" == 100755 ]] || return 1
	oid="${entry#* * }"
	GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1 git cat-file blob "${oid%%$'\t'*}" 2>/dev/null
}

# True when <quote> is text <path> held before the change. A change must not be
# judged by its own edits, so anything not known to be old is refused. <prior>
# is session.txt's `Prior text:` (see lib/prepare-emit.sh).
rc_quote_is_prior() { # session path quote prior work
	local session="$1" path="$2" quote="$3" prior="$4" work="$5"
	local diff="$1/diff.patch" changed="$1/changed-paths.txt" shape sections hunks dir base added=1
	case "/$path/" in
	*/../* | */./* | *//*) return 1 ;;
	*) ;;
	esac
	if [[ "$prior" =~ ^[0-9a-f]{40,64}$ ]]; then
		# A spec under review is the proposal, even when it is already committed.
		if [[ "$(rc_parse_kv "$session/session.txt" "Mode")" == spec* ]] &&
			grep -qxF -- "$path" "$session/changeset.txt" && [[ ! -s "$diff" ]]; then
			return 1
		fi
		rc_prior_blob "$prior" "$path" >"$work/prior" || return 1
		rc_quote_in "$work/prior" "$quote"
		return
	fi
	rc_diff_side "$diff" "$path" old >"$work/old"
	rc_diff_side "$diff" "$path" new >"$work/new"
	rc_quote_in "$work/new" "$quote" || added=0
	# The path goes through the environment: `awk -v` would decode backslashes.
	shape=$(rc_diff_index "$diff" | RC_P="$path" awk -F'\t' '
		$2 == ENVIRON["RC_P"] { n[$1]++ } END { print n["F"] + 0, n["H"] + 0 }')
	sections="${shape% *}"
	hunks="${shape#* }"
	# With two diffs joined, the second's unchanged lines can be text the first
	# added.
	if rc_quote_in "$work/old" "$quote" && { ((sections < 2)) || ((added == 0)); }; then
		return 0
	fi
	[[ "$prior" == "checkout" ]] && ((added == 0)) || return 1
	# Git leaves the spaces in `a/x b/y b/x b/y` unquoted, so a changed file with
	# ` b/` in its path can be listed under another name and look unchanged.
	[[ "$path" != *" b/"* ]] || return 1
	# Changed, but the diff shows no lines of it (binary, `-diff`, a path filter,
	# a new spec): nothing says which of its text is old. Case-folded, because on
	# a case-insensitive filesystem `readme.md` opens the edited README.md.
	[[ -f "$changed" ]] || changed="$session/changeset.txt"
	if ((hunks == 0)) &&
		tr '[:upper:]' '[:lower:]' <"$changed" | grep -qxF -- "$(tr '[:upper:]' '[:lower:]' <<<"$path")"; then
		return 1
	fi
	# The physical path must be the cited one: a symlink could alias a file the
	# change added under a name the changed paths do not list.
	[[ -f "$root_abs/$path" && ! -L "$root_abs/$path" ]] || return 1
	dir=$(cd "$(dirname -- "$root_abs/$path")" 2>/dev/null && pwd -P) || return 1
	base=$(basename -- "$path")
	[[ "${dir%/}/$base" == "${root_abs%/}/$path" ]] || return 1
	rc_quote_in "$root_abs/$path" "$quote"
}
