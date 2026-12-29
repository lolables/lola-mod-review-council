#!/usr/bin/env bash
# Shared library for review-council scripts.
# Source this file; do not execute it directly.
#
# Provides:
#   - Bash 4+, jq, and GNU timeout prerequisite checks (exits gracefully if missing)
#   - _RC_HAVE_FILE — "yes"/"no": whether file(1) is available to classify content
#   - json_output()  — structured JSON output helper
#   - build_repo_flag() — constructs --repo flag for gh/glab CLI
#   - parse_remote() — splits a git remote into host / owner / repo
#   - parse_forge_remote() — the same, reading past the port of an ssh:// remote
#   - project_path_ok() — gates an owner/repo project path segment by segment
#   - rc_timeout() — runs a command under the resolved GNU timeout binary
#   - cap_from_env() — reads a size or count cap from the environment

# Guard: skip if already loaded
[[ -n "${_RC_LIB_LOADED:-}" ]] && return 0
_RC_LIB_LOADED=1

# The tag that identifies a council-authored PR comment. It is written by
# rc-render-comment.sh, matched by rc-post-comment-<forge>.sh to find the
# comment to update or supersede, and matched by prepare-context.sh to locate
# the previous verdict on a re-review. It lived as a separate literal in all
# three, and the copy that drifted was the one that mattered: the poster
# requires marker AND author, while preparation tested the marker alone.
#
# The marker is PUBLIC — it ships in every verdict this tool has ever posted,
# so anyone can put one in a comment, and GitHub's "Quote reply" does it by
# accident. Never treat a match on this alone as proof the council wrote it.
# shellcheck disable=SC2034 # read by the scripts that source this file:
# rc-render-comment.sh writes it, and both readers match it through
# RC_MARKER_OPEN below rather than reaching for the bare key.
RC_MARKER_KEY="review-council:marker"
# The settlement ledger's hidden line (#138, jq/ledger.jq), written directly
# above the marker in part 1 of a verdict and read back by the next run's
# preparation. One definition, as for the marker key.
# shellcheck disable=SC2034 # read by rc-render-comment.sh and prepare-context.sh.
RC_LEDGER_KEY="review-council:ledger"

# The agent name of the one script-authored verdict: rc-check-symlinks.sh files
# it from diff.patch, not a reviewer. Its findings are deterministic, so the
# pipeline keeps every LLM phase from revising them: rc-verify-evidence.sh
# admits only verdicts/<this>.json at the top level and marks its findings
# provenance.validator.result "SCRIPT" as it gathers them, before any merge;
# both merging reducers (jq/dedup-findings.jq, jq/consolidate-clusters.jq) pass
# a finding so marked through untouched; and rc-extract-verdict.sh refuses a
# <this>.raw.md anywhere under verdicts/ (RESERVED_AGENT), since a reviewer
# never writes it.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_SCRIPT_AGENT="rc-check-symlinks"

# The council verdict, as a jq program over findings.json. phases/report.md
# "Final Verdict Determination" states the rule; this is its only
# implementation. Severity decides it (severity.md: CRITICAL and HIGH block,
# MEDIUM and LOW do not), and only verified findings count. The model used to
# decide it and write verdict.txt by hand, and both renderers printed whatever
# that file said. rc-decide-verdict.sh now records it, and the renderers
# refuse a verdict.txt that disagrees (rc_verdict_refusal).
#
# A dispatched reviewer that returned nothing (`missing_verdicts`) caps the
# verdict at APPROVE WITH ADVISORIES: its silence is not a clean pass, and an
# APPROVE over a hole in the council reads as one (#57). It never blocks on
# its own, so a verdict already at REQUEST CHANGES is unaffected. A value that
# is not a list claims nothing, as in rc-verify-evidence.sh.
# shellcheck disable=SC2016 # a jq program; $s and $missing are jq's variables.
RC_COUNCIL_VERDICT_JQ='[(.verified // [])[] | .severity] as $s
	| ((.missing_verdicts // []) | if type == "array" then length else 0 end) as $missing
	| if any($s[]; . == "CRITICAL" or . == "HIGH") then "REQUEST CHANGES"
	  elif ($s | length) > 0 or $missing > 0 then "APPROVE WITH ADVISORIES"
	  else "APPROVE" end'

# Why verdict.txt may not be rendered, or nothing. Three ways it can be wrong:
# it differs from the verdict findings.json decides; it is missing beside a
# findings.json; or it exists with no findings.json to decide it from, which
# can only be a hand-written verdict. With neither file there is nothing to
# check, and each renderer keeps its own handling of an empty review.
#
# Only the newline is stripped, not a carriage return: the comment renderer
# prints the line exactly as read, so a CRLF verdict.txt that passed here would
# post its verdict with a stray CR. rc-decide-verdict.sh never writes one.
rc_verdict_refusal() { # session_dir
	local sdir="$1" want have=""
	[[ -f "$sdir/verdict.txt" ]] && have=$(head -n1 "$sdir/verdict.txt" | tr -d '\n')
	if [[ ! -f "$sdir/verdicts/findings.json" ]]; then
		[[ -f "$sdir/verdict.txt" ]] || return 0
		printf '%s' "Not rendering: verdict.txt records '${have}', but there is no verdicts/findings.json to decide a verdict from. Nothing was reviewed, so no verdict is recorded; remove verdict.txt (rc-decide-verdict.sh does) and render again."
		return 0
	fi
	if ! want=$(jq -r "$RC_COUNCIL_VERDICT_JQ" "$sdir/verdicts/findings.json" 2>/dev/null) || [[ -z "$want" ]]; then
		printf '%s' "Not rendering: verdicts/findings.json could not be read, so the verdict cannot be checked."
		return 0
	fi
	[[ "$have" == "$want" ]] && return 0
	printf '%s' "Not rendering: verdict.txt records '${have:-nothing}', but the verified findings and missing verdicts decide '${want}'. Run rc-decide-verdict.sh ${sdir} to record it, then render again."
}

# SHA-256 of <file> as bare hex, or nothing. GNU coreutils ships sha256sum;
# macOS ships shasum instead. With neither, or an unreadable file, this prints
# nothing rather than invent a digest; callers treat empty as no digest.
rc_sha256() { # file
	local out=""
	if command -v sha256sum >/dev/null 2>&1; then
		out=$(sha256sum 2>/dev/null <"$1") || out=""
	elif command -v shasum >/dev/null 2>&1; then
		out=$(shasum -a 256 2>/dev/null <"$1") || out=""
	fi
	printf '%s' "${out%% *}"
}

# Why the verdict may not be rendered yet, or nothing.
#
# SKILL.md Step 4.5 requires Disposition on a re-review — pr-conversation.txt
# exists, and prepare-context.sh writes it only when there is a reply — at any
# effort but quick, unless the evidence check found nothing (no findings.json).
# The phase was an instruction and nothing more: live, a standard re-review
# skipped it without a word. The findings were kept, so the outcome was safe,
# but the replies it existed to answer were never weighed. Every render path
# (the comment, both posters, the report) asks this, so this is where the phase
# is enforced. A session with no recorded effort is held to the gate rather
# than excused from it.
#
# disposition.txt is the model's own account, so it is not enough on its own.
# The subagent edits findings.json after reading text the PR author wrote;
# rc-check-disposition.sh checks those edits and records the hash of the
# findings.json it accepted. A missing check, or a findings.json edited since,
# means the findings about to be rendered are not the ones that were checked.
#
# The quick-effort and no-conversation exemptions excuse a session that never
# ran Disposition. A snapshot (findings.pre-disposition.json) says it did run,
# whatever those say, so its check is required then too.
#
# Earlier settlements (#138) need Disposition too: prior-settlements.txt is the
# ledger the previous verdict carried, and only Disposition decides which of its
# deferrals still apply. Its output, verdicts/_meta/ledger.json, becomes the
# next verdict's ledger, so the check's record of it is required alongside the
# findings hash.
rc_disposition_gate() { # session_dir
	local sdir="$1" effort check have want snap needed=true ran=false
	[[ -f "$sdir/verdicts/findings.json" ]] || return 0
	snap="$sdir/verdicts/_meta/findings.pre-disposition.json"
	if [[ -e "$snap" || -L "$snap" ]]; then
		ran=true
	fi
	[[ -f "$sdir/pr-conversation.txt" || -f "$sdir/prior-settlements.txt" ]] || needed=false
	effort=$(rc_parse_kv "$sdir/session.txt" "Effort")
	[[ "$effort" == "quick" ]] && needed=false
	if ! $needed && ! $ran; then
		return 0
	fi
	if $needed && [[ ! -f "$sdir/verdicts/_meta/disposition.txt" ]]; then
		printf '%s' "Not rendering: this re-review has replies or earlier settlements to weigh (pr-conversation.txt, prior-settlements.txt) at effort '${effort:-unrecorded}', and the Disposition phase has not run. Run SKILL.md Step 4.5 (phases/disposition.md), which writes verdicts/_meta/disposition.txt, then render again."
		return 0
	fi
	check="$sdir/verdicts/_meta/disposition-check.json"
	have=$(jq -r 'if .status == "ok" then (.findings_sha256 // "" | tostring) else "" end' "$check" 2>/dev/null) || have=""
	if [[ -z "$have" ]]; then
		printf '%s' "Not rendering: Disposition ran, but its edits to findings.json were never checked: verdicts/_meta/disposition-check.json is missing or not ok. Run rc-check-disposition.sh ${sdir} (phases/disposition.md Step 4), then render again."
		return 0
	fi
	want=$(rc_sha256 "$sdir/verdicts/findings.json")
	if [[ -z "$want" ]]; then
		printf '%s' "Not rendering: neither sha256sum nor shasum is installed, so findings.json cannot be matched to the Disposition check. Install coreutils, then render again."
		return 0
	fi
	if [[ "$have" != "$want" ]]; then
		printf '%s' "Not rendering: verdicts/findings.json changed after rc-check-disposition.sh accepted it. Run rc-check-disposition.sh ${sdir} again, then render again."
		return 0
	fi
	have=$(jq -r 'if .status == "ok" then (.ledger_sha256 // "" | tostring) else "" end' "$check" 2>/dev/null) || have=""
	if [[ -z "$have" ]]; then
		printf '%s' "Not rendering: the Disposition check recorded no ledger hash. Run rc-check-disposition.sh ${sdir} again, then render again."
		return 0
	fi
	want=""
	[[ -f "$sdir/verdicts/_meta/ledger.json" ]] && want=$(rc_sha256 "$sdir/verdicts/_meta/ledger.json")
	[[ "$have" == "$want" ]] && return 0
	printf '%s' "Not rendering: verdicts/_meta/ledger.json changed after rc-check-disposition.sh wrote it. Run rc-check-disposition.sh ${sdir} again, then render again."
}

# The opening of a marker as rc-render-comment.sh emits it, which is always the
# first thing on a line of its own. Both readers match on THIS rather than on
# the key alone, and both anchor it to the start of a line: GitHub's "Quote
# reply" copies the marker in behind a `> ` prefix, so column 0 is what
# separates a verdict from a quote of one — the only test that works when there
# is no author to compare against. One definition for the same reason the key
# has one: the poster and preparation drifted apart once already.
# shellcheck disable=SC2034 # read by RC_MARKER_LINE_JQ below and by
# prepare-context.sh (the re-review anchor and exclusion).
RC_MARKER_OPEN="<!-- ${RC_MARKER_KEY} sha="

# A jq expression, evaluated against one comment object, yielding the LAST line
# of its `.body` that opens a marker at column 0, or "" when none does. Both
# post scripts select council comments through this and nothing else; why the
# last such line and never the body at large is at the top of the listing
# helpers in rc-post-comment-github.sh.
# shellcheck disable=SC2034 # read by rc-post-comment-github.sh and rc-post-comment-gitlab.sh.
RC_MARKER_LINE_JQ="((.body | split(\"\\n\") | map(select(startswith(\"${RC_MARKER_OPEN}\"))) | last) // \"\")"

# The one shape a `seen=` snapshot may take: UTC to the second, as GitHub and
# the GitLab adapter both normalise timestamps. prepare-context.sh writes and
# reads it, rc-render-comment.sh stamps it into the marker, where anything
# wider (a space, `-->`) would break every parser. Valid as bash ERE and jq.
# The first line of a retired verdict, the banner both posters write, as a jq
# (Oniguruma) pattern. Only that line retires a verdict: the string alone can
# be quoted anywhere in a live one, a finding's evidence included. The GitLab
# poster keeps its own copy (RC_GL_OBSOLETE_RE); test-rc-doc-guards.sh pins the
# two equal.
# shellcheck disable=SC2034 # read by prepare-context.sh and rc-post-comment-github.sh.
RC_OBSOLETE_LINE_RE='^> \*\*Obsolete\.\*\* .*<!-- review-council:obsolete -->[ \t]*$'

# shellcheck disable=SC2034 # read by prepare-context.sh and rc-render-comment.sh.
RC_SEEN_TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'

# Normalise a timestamp to UTC `YYYY-MM-DDTHH:MM:SSZ`, the shape GitHub returns.
# The GitLab adapter pipes every note timestamp through it; rc-render-comment.sh
# prints a session's start with it. prepare-context.sh opens the re-review
# window by comparing created_at values as STRINGS, so a self-managed instance
# stamping `-04:00` beside a `.645Z` would order notes by wall clock, not by
# time. Fractions are dropped, so a reply in the same second as a run's
# snapshot but posted after it is missed; prepare-context.sh accepts that
# rather than re-read the newest answered reply forever.
#
# Anything unparseable becomes "", GitHub's own fallback for a missing
# timestamp. That sorts before every real one, so such a note can never be
# mistaken for the newest verdict, nor land inside a window it was not shown to
# belong to; the cost is that it is left out of the replies. Keeping the raw
# string instead would compare by accident of spelling.
#
# shellcheck disable=SC2016,SC2034 # jq program, not shell expansion; read by lib/forge/gitlab.sh and rc-render-comment.sh.
RC_UTC_JQ='
  def utc:
    (try (
      capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T(?<t>[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?(?<z>Z|(?<s>[-+])(?<h>[0-9]{2}):?(?<m>[0-9]{2}))$")
      | ("\(.d)T\(.t)Z" | fromdateiso8601)
        - (if .z == "Z" then 0
           else (if .s == "+" then 1 else -1 end) * ((.h | tonumber) * 3600 + (.m | tonumber) * 60)
           end)
      | todateiso8601
    ) catch null) // "";
'

# Delegation batching budgets, as phases/delegate.md applies them: a batch
# closes when either would be breached. Bytes are primary, because context is
# what a delegation round actually spends — 128 KB is roughly 32k tokens of
# diff, and leaves room for the convention packs, the persona prompt and the
# files the reviewer must open. The file cap is secondary and covers what bytes
# cannot: a rename-only changeset is almost no diff and a great many files to
# read.
#
# Defined here because they have two readers in two processes —
# prepare-changes.sh resolves the project's override against them, and
# rc-plan-batches.sh falls back to them for a session prepared before the keys
# existed. A second copy is the drift the RC_PERSONAS guard exists to catch
# elsewhere in this module.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_DEFAULT_BATCH_BYTES=131072
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_DEFAULT_BATCH_FILES=50

# Context-check lines (#107): how many lines rc-assemble-prompts.sh offers each
# code reviewer to quote for `context_check`. A reviewer left with one lost line
# has nothing else to quote, so the key cannot go below the minimum. The byte
# bounds say what is quotable at all: below the floor a line is `}` or `fi`,
# which reviewers independently pick and collide on (#113); above the ceiling a
# whole wrapped paragraph is a poor thing to quote verbatim. Not configurable.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_DEFAULT_CONTEXT_CHECK_LINES=6
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_CHECK_LINES_MIN=2
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_LINE_MIN_BYTES=12
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_LINE_MAX_BYTES=200

# rc-build-context.sh inlines a changed file into its round's bundle only up to
# this size (#101). Beyond it the reviewer reads the file on demand, as before:
# a generated file or a lockfile would otherwise crowd every other file out of
# a bundle that is itself bounded by the batch byte budget. Not configurable;
# the per-bundle bound (Batch bytes) already is.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_FILE_BYTES=32768

# Why a round's context_check is waived, as rc-build-context.sh writes it in the
# bundle and rc-assemble-prompts.sh repeats it in the prompt. One copy, so the
# two files a reviewer reads never disagree.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_WAIVED_NO_DIFF="This round has no diff, so context_check is not required."
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_CONTEXT_WAIVED_INSIDE="No file in this round has a line outside the diff hunks, so context_check is not required."

# The jq test a usable dispatch index (<session_dir>/dispatch.json) passes:
# rc-extract-verdict.sh checks receipts against it, and rc-assemble-prompts.sh
# --keep-receipts reuses them from it. One copy, so an index one script trusts
# the other never refuses.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_DISPATCH_INDEX_OK='.dispatches | type == "array" and all(.[];
	type == "object" and (.raw | type == "string") and (.prompt | type == "string")
	and (.receipt | type == "string" and length == 21 and test("^rcpt-[0-9a-f]{16}$")))'

# A code span that no backtick in <text> can close: one backtick longer than the
# longest run in it. Padded with a space each side only where CommonMark needs
# it, when the text starts or ends with a backtick or a space; elsewhere the
# padding would be shown.
code_span() { # text
	local text="$1" tick='`' pad=""
	while [[ "$text" == *"$tick"* ]]; do tick+='`'; done
	case "$text" in
	'`'* | *'`' | ' '* | *' ') pad=" " ;;
	*) ;;
	esac
	printf '%s%s%s%s%s' "$tick" "$pad" "$text" "$pad" "$tick"
}

# How many comments one verdict may span when the project sets no `Max
# comments`. Three, not one: a trimmed comment loses reviewer analysis that a
# PR reader has no other way to reach, since the full report stays in the
# session directory of whoever ran the review. Three GitHub comments hold
# roughly a hundred findings at full fidelity.
#
# Two readers, as above: prepare-changes.sh resolves the project's value
# against it, and rc-render-comment.sh falls back to it for a session whose
# recorded value is missing or malformed.
# shellcheck disable=SC2034 # read by the scripts that source this file.
RC_DEFAULT_MAX_COMMENTS=3

if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
	echo '{"status":"skip","message":"Bash 4+ is required. macOS ships Bash 3 — install a modern version: brew install bash"}'
	exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
	echo '{"status":"skip","message":"jq is required but not installed. Install it: apt-get install jq | brew install jq | dnf install jq"}'
	exit 0
fi

# `file(1)` classifies candidates for the binary filter, but it is a capability,
# not a prerequisite: a host without it is not a host that should be refused a
# review. Probe once here so callers can degrade to admitting the candidate
# rather than silently rejecting every one of them.
if command -v file >/dev/null 2>&1; then
	_RC_HAVE_FILE="yes"
else
	_RC_HAVE_FILE="no"
fi

# JSON output helper.
# Optional 3rd arg is a JSON object merged into the result; defaults to {}.
# NOTE: assign via a local first — the inline form ${3:-{}} is a brace-parsing
# trap (the expansion closes at the first '}', leaving a stray literal '}').
json_output() {
	local extra="${3:-}"
	[[ -z "$extra" ]] && extra="{}"
	jq -n \
		--arg status "$1" \
		--arg message "$2" \
		--argjson extra "$extra" \
		'$extra + {status: $status, message: $message}'
}

# Build --repo flag for gh/glab CLI from forge owner and repo variables.
# Usage: repo_flag=$(build_repo_flag "$forge_owner" "$forge_repo")
build_repo_flag() {
	local owner="$1" repo="$2"
	if [[ -n "$owner" ]] && [[ -n "$repo" ]]; then
		echo "--repo ${owner}/${repo}"
	fi
}

# Split a git remote into rc_remote_{host,owner,repo,path}. Four return values is
# why these are set rather than printed: reading them back from a command
# substitution would put the parse in a subshell for no gain. Every call site —
# the origin in rc-prepare.sh, and both the origin and an explicit --url in
# rc-clone-target.sh — goes through here so the parses can never drift apart.
# https://, ssh:// and scp-style (git@host:owner/repo) remotes are handled, with
# or without a trailing `.git`.
#
# The host is matched on its own, so a remote whose path this parser cannot
# reduce to owner/repo still names the host it points at. That covers a remote
# carrying extra path segments (a nested GitLab subgroup): the host is real and
# both callers ask about it first, while owner/repo stay blank because two
# segments cannot express it. rc_remote_path carries the whole path instead,
# `.git` stripped, for the GitLab caller that can: a GitLab project is every
# segment, and the caller validates each one before using any.
#
# A port is the one thing the host group refuses outright: `:` followed by
# digits leaves all four blank rather than yielding a host with the port shaved
# off. The port is part of the endpoint — `ghe.corp.net:8443` and
# `ghe.corp.net` are two different services — so dropping it would make unequal
# endpoints compare equal, which is exactly the identity confusion the host is
# checked for in the first place. It is refused rather than kept because
# `host:8443/o/r` cannot be told from scp-style `host:1234/repo`, where the
# digits are an owner; that ambiguity is worth resolving the day a caller can
# actually name a ported host.
#
# So a port, a filesystem path, and a bare hostname all leave the four blank.
# That is safe in both callers, but for different reasons, and each is a
# separate claim about a different consequence:
#   - rc-clone-target.sh compares the host to decide whether the checkout it is
#     standing in is the repository the caller named. A blank host never equals
#     the target host, so it neither enables the in-place fast path nor keeps
#     the gh path open: it can only ever cost the caller an optimisation, and a
#     ported remote losing that is the intended trade.
#   - rc-prepare.sh compares the host to pick a forge. A blank host matches
#     none, so the session degrades to forge=local: the branch diff is reviewed
#     without forge enrichment. A pull request number needs a forge, so there
#     it asks parse_forge_remote (below) instead.
rc_remote_host="" rc_remote_owner="" rc_remote_repo="" rc_remote_path=""
# shellcheck disable=SC2034 # the four are this function's return values, read
# by the scripts that source this library rather than anywhere inside it.
parse_remote() { # url -> sets rc_remote_host / rc_remote_owner / rc_remote_repo / rc_remote_path
	local host sep path
	rc_remote_host="" rc_remote_owner="" rc_remote_repo="" rc_remote_path=""
	[[ "$1" =~ ^([a-zA-Z][a-zA-Z0-9+.-]*://)?([^@/]+@)?([^/:]+)([:/]+)(.+)$ ]] || return 0
	# Read every group out before the next `=~`, which overwrites BASH_REMATCH.
	host="${BASH_REMATCH[3]}"
	sep="${BASH_REMATCH[4]}"
	path="${BASH_REMATCH[5]}"
	# Ambiguous port or digit-owner: refuse the whole parse, host included.
	[[ "$sep" == *:* ]] && [[ "$path" =~ ^[0-9]+(/|$) ]] && return 0
	rc_remote_host="$host"
	rc_remote_path="${path%.git}"
	if [[ "$path" =~ ^([^/:]+)/([^/]+)$ ]]; then
		rc_remote_owner="${BASH_REMATCH[1]}"
		# `[^/]+` is greedy, so a trailing `.git` lands inside the repo group.
		rc_remote_repo="${BASH_REMATCH[2]%.git}"
	fi
}

# parse_remote, for the one question an SSH port has no bearing on: which forge
# serves this checkout? The port of an `ssh://` remote belongs to the SSH
# daemon, never to the API a forge CLI calls, and self-hosted instances often
# move it. An http(s) port may well be the API's own, so it is still refused,
# as is every scp-like form parse_remote refuses.
#
# Never for deciding whether two remotes are the same endpoint: that is what
# parse_remote keeps the port strict for.
parse_forge_remote() { # url -> sets the same four globals as parse_remote
	local url="$1"
	# git accepts a trailing slash, as pasted from a browser; the path does not.
	while [[ "$url" == */ ]]; do url="${url%/}"; done
	[[ "$url" =~ ^([Ss][Ss][Hh]://([^@/]+@)?[^@/:]+):[0-9]+(/.*)$ ]] &&
		url="${BASH_REMATCH[1]}${BASH_REMATCH[3]}"
	parse_remote "$url"
}

# Status 0 when <owner>/<repo> is a project path safe to hand a forge CLI.
# Every path segment is validated on its own. The character class alone admits
# `.` and `..`, and an owner may legitimately carry `/` (a GitLab subgroup), so
# checking the pair as two flat strings would let a traversal segment through.
# A segment may not start with `-` either: it would read as an option to the
# forge CLI, and `-` alone is GitLab's route separator, so a project path
# holding one is a repeated route, not a project. This is a security control,
# not a tidiness check: build_repo_flag's output is expanded UNQUOTED at four
# `gh` call sites, so a segment carrying whitespace or a shell metacharacter
# would land as extra argv words. The whole-string check runs first because
# `read` stops at a newline and would leave everything after one unchecked.
# <repo> is the final segment, so it may not hold a `/` itself: `read` drops a
# trailing empty field, and `p/` would otherwise pass as `p`.
#
# Shared by rc-prepare.sh, which gates a project before any forge call, and
# rc-clone-target.sh, which gates it again before the path reaches a clone URL
# and a cache directory name. One definition, so the two cannot disagree about
# what a safe project path is.
project_path_ok() { # owner repo
	local segments segment
	[[ -n "$1" ]] && [[ -n "$2" ]] && [[ "$2" != */* ]] &&
		[[ "${1}/${2}" =~ ^[a-zA-Z0-9._/-]+$ ]] || return 1
	IFS='/' read -r -a segments <<<"${1}/${2}"
	for segment in "${segments[@]}"; do
		[[ "$segment" =~ ^[a-zA-Z0-9._][a-zA-Z0-9._-]*$ ]] &&
			[[ "$segment" != "." ]] && [[ "$segment" != ".." ]] || return 1
	done
}

# GNU timeout bounds every forge call, so a hung `gh`/`git` cannot stall a
# review indefinitely. macOS ships no `timeout` at all, and Homebrew's coreutils
# formula installs the GNU tools under a `g` prefix — the unprefixed names live
# in an un-PATHed libexec/gnubin. Accept either name so `brew install coreutils`
# is sufficient without PATH surgery.
#
# Called by the four scripts that make forge calls — rc-prepare.sh,
# rc-clone-target.sh, rc-post-comment-github.sh, rc-post-comment-gitlab.sh —
# and by nobody else. It used to run at source time, which gated all eight
# sourcing scripts of the day on a dependency five of them never touch: on a
# macOS host without coreutils, evidence verification, consolidation, verdict
# extraction and comment rendering each printed a skip and did nothing, for
# want of a timeout none of them calls.
#
# Called EAGERLY at the top of those four, not lazily from rc_timeout below.
# rc-prepare.sh does not reach its first forge call until it has created the
# session directory and written several files into it; failing there would leave
# a half-built session behind a message that reads like nothing happened.
# Usage: rc_require_timeout   (call once, immediately after rc_trap_errors)
rc_require_timeout() {
	_RC_TIMEOUT_BIN="$(command -v timeout || command -v gtimeout || true)"
	if [[ -z "$_RC_TIMEOUT_BIN" ]]; then
		echo '{"status":"skip","message":"GNU timeout is required but not installed. Install it: brew install coreutils | apt-get install coreutils | dnf install coreutils"}'
		exit 0
	fi
}

# Run a command under the resolved GNU timeout binary. Exit status is the
# command's own, or 124 when the deadline is hit.
#
# _RC_TIMEOUT_BIN is deliberately left unset unless rc_require_timeout ran, so
# a caller that reaches here without requiring it dies on `set -u` rather than
# silently running the command unbounded — which is the failure this wrapper
# exists to prevent.
# Usage: rc_timeout <seconds> <command> [args...]
# rc_git_network_env <forge> <host> — the environment every git call that may
# reach a forge runs in, as two arrays to prefix a command with:
#
#   RC_GIT_NO_PROMPT  `env` with each credential prompt disabled. A private
#                     host with no credential helper otherwise makes git ask for
#                     a username on the terminal or through an askpass program,
#                     and the run waits out its timeout before falling back. A
#                     configured credential helper still answers; an empty
#                     GIT_ASKPASS/SSH_ASKPASS is read as unset. GCM_INTERACTIVE
#                     is Git Credential Manager's own switch for its prompts.
#   RC_GIT_GH_AUTH    for github.com, gh as the credential helper; else empty.
#                     `gh repo clone` hands its helper to that one clone and
#                     stores nothing, so on a private repository every later
#                     fetch, and every read of a blob a blobless clone has not
#                     downloaded yet, had no credentials unless the operator had
#                     run `gh auth setup-git`. Passed the way gh passes it, as
#                     process-scoped configuration: scoped to https://github.com
#                     so no other host ever asks gh for a token, appended after
#                     any GIT_CONFIG_* entries the caller set, and written to no
#                     config file. A non-numeric GIT_CONFIG_COUNT is left alone;
#                     git refuses it either way.
# shellcheck disable=SC2034 # read by rc-clone-target.sh, prepare-target.sh and prepare-config.sh.
rc_git_network_env() { # forge host
	local index
	RC_GIT_NO_PROMPT=(env GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never GIT_ASKPASS= SSH_ASKPASS=)
	RC_GIT_GH_AUTH=()
	if [[ "$1" == "github" && "$2" == "github.com" ]] && command -v gh >/dev/null 2>&1 &&
		[[ "${GIT_CONFIG_COUNT:-0}" =~ ^[0-9]+$ ]]; then
		index=$((10#${GIT_CONFIG_COUNT:-0}))
		RC_GIT_GH_AUTH=("GIT_CONFIG_COUNT=$((index + 1))"
			"GIT_CONFIG_KEY_${index}=credential.https://github.com.helper"
			"GIT_CONFIG_VALUE_${index}=!gh auth git-credential")
	fi
}

# <command> <status> <seconds> <stderr> — one line saying why <command>, run
# under `rc_timeout <seconds>`, failed: the time limit, else the error it
# printed, else its status. `fatal:` and `error:` lines are preferred, since git
# prints progress before them.
rc_why_failed() {
	local line
	if [[ "$2" -eq 124 ]]; then
		line="timed out after $3 seconds"
	else
		line=$(grep -m1 -iE '^(fatal|error|http)' <<<"$4") || line=$(grep -m1 . <<<"$4") || line="$1 exited $2"
	fi
	rc_single_line "${line%.}"
}

# <forge> <host> <reason> <otherwise> — what the user should do about <reason>,
# the text a forge CLI or git failed with. <otherwise> is the answer when the
# reason is not one of the common ones.
rc_next_step() {
	local cli="gh" reason="${3,,}"
	[[ "$1" != "gitlab" ]] || cli="glab"
	# HTTP codes only where they are named as such: the text also holds pull
	# request numbers and repository names, and #401 is not a login problem.
	case "$reason" in
	*"could not resolve to"*)
		echo "Check the number and the repository. If it is private, the login that '${cli} auth status' shows must have access to it."
		;;
	*"rate limit"*)
		echo "Wait a few minutes for the rate limit to reset, then re-run the review."
		;;
	*"no space left"*)
		echo "Free some disk space, then re-run the review."
		;;
	*"timed out"* | *"could not resolve host"* | *"no such host"* | *"dial tcp"* | *"connection "* | *"error connecting"*)
		echo "Check your network connection, then re-run the review."
		;;
	*"http 401"* | *"401 unauthorized"* | *"auth login"* | *"authentication"* | *"could not read username"* | *"bad credentials"*)
		echo "Run '${cli} auth status' to see the login in use, renew it with '${cli} auth login --hostname ${2:-github.com}' (or replace the token variable it names), then re-run the review."
		;;
	*"http 404"* | *"not found"* | *"http 403"* | *"403 forbidden"*)
		echo "Check the number and the repository. If it is private, the login that '${cli} auth status' shows must have access to it."
		;;
	*)
		echo "$4"
		;;
	esac
}

# <name> <default> — the integer in environment variable <name>, else <default>.
# Base 10 is forced: a leading zero would otherwise read as octal.
cap_from_env() {
	local value="${!1:-}"
	if [[ "$value" =~ ^[0-9]{1,18}$ ]]; then
		echo "$((10#$value))"
	else
		echo "$2"
	fi
}

rc_timeout() {
	local secs="$1"
	shift
	"$_RC_TIMEOUT_BIN" "$secs" "$@"
}

# Read the value of a "- Key: value" or "Key: value" line from a file.
# Returns the first match's value, trimmed. Empty string if not found.
# Usage: value=$(rc_parse_kv "$file" "Forge")
# <value> — <value> with every control character replaced by a space: C0
# (newline, carriage return, tab, ESC ...), DEL, and C1 (U+0080-U+009F, two
# bytes in UTF-8). Everything else, multi-byte text included, is kept. For a
# forge-supplied value written into a line-oriented file such as session.txt:
# one holding a newline would add a line of its author's choosing, and
# rc_parse_kv reads the first match. Matched byte-wise (LC_ALL=C), so the
# result does not depend on the caller's locale.
rc_single_line() {
	local LC_ALL=C value="$1"
	value="${value//$'\xc2'[$'\x80'-$'\x9f']/ }"
	printf '%s' "${value//[[:cntrl:]]/ }"
}

rc_parse_kv() {
	local file="$1" key="$2"
	[[ -f "$file" ]] || return 0
	grep -m1 -E "^[-[:space:]]*${key}:" "$file" 2>/dev/null |
		sed -E "s/^[-[:space:]]*${key}:[[:space:]]*//" |
		sed -E 's/[[:space:]]+$//' || true
}

# The packs a run loads, one path per line, in the order rc-resolve-packs.sh
# wrote them (language, framework, additional): the `selected` rows of
# <session_dir>/review-config/resolved/packs.tsv, narrowed to the kinds named
# after the session (all three when none are). Returns 1 when preparation left
# no packs.tsv, so a caller can tell "no packs selected" from "never resolved".
rc_selected_packs() {
	local tsv="$1/review-config/resolved/packs.tsv" kinds="language framework additional"
	shift
	(($# == 0)) || kinds="$*"
	[[ -f "$tsv" ]] || return 1
	awk -F'\t' -v kinds=" ${kinds} " '$5 == "selected" && index(kinds, " " $1 " ") { print $3 }' "$tsv"
}

# An integer setting from a session's tracking.md, at least <min> (default 1).
# A missing key takes the default silently, the fail-open reading a session
# prepared before the key existed needs; an unusable value is reported on stderr
# under <caller>'s name and the default used. Dropped rather than clamped: a
# typo that silently became the minimum would change what gets reviewed while
# reading as though it had been honoured.
rc_config_int() { # tracking_file key default caller [min]
	local file="$1" key="$2" default="$3" caller="$4" min="${5:-1}" value
	value=$(rc_parse_kv "$file" "$key")
	if [[ -z "$value" ]]; then
		printf '%s' "$default"
		return 0
	fi
	if [[ "$value" =~ ^[1-9][0-9]*$ ]] && [[ "$value" -ge "$min" ]]; then
		printf '%s' "$value"
		return 0
	fi
	echo "${caller}: ignoring '${key}: ${value}' (expected an integer of at least ${min}); using ${default}" >&2
	printf '%s' "$default"
}

# Git's C-style path quoting, undone. With core.quotePath (the default) git
# wraps a path holding a control character, a quote, a backslash or any
# non-ASCII byte in double quotes and escapes those bytes, octal for the
# non-ASCII ones; in a diff header the a/ b/ prefix sits inside the quotes.
# Awk source, so rc_diff_index decodes in its own pass and the shell helpers
# below share the one decoder:
#   rc_unq(s)       the decoded path; an unquoted s comes back as it is
#   rc_unq_line(s)  the same, except that a path decoding to any control byte
#                   (\001-\037, \177) stays exactly as quoted. The author of
#                   the change picks file names: a tab or newline would split
#                   a row or a line of changeset.txt, a CR ends a markdown line
#                   so the rest of the name could forge a heading in a prompt,
#                   and an ESC reaches the terminal. `git diff --name-only`
#                   quotes the same names, so changeset and diff still agree.
# Run under LC_ALL=C, so an octal escape becomes the one byte it names.
RC_AWK_UNQUOTE='
function rc_unq(s,   body, out, i, c) {
	if (length(s) < 2 || substr(s, 1, 1) != "\"" || substr(s, length(s), 1) != "\"") return s
	body = substr(s, 2, length(s) - 2); out = ""
	for (i = 1; i <= length(body); i++) {
		c = substr(body, i, 1)
		if (c != "\\") { out = out c; continue }
		c = substr(body, ++i, 1)
		if (c ~ /[0-3]/ && substr(body, i + 1, 2) ~ /^[0-7][0-7]$/) {
			out = out sprintf("%c", c * 64 + substr(body, i + 1, 1) * 8 + substr(body, i + 2, 1))
			i += 2
		} else if (c == "a") out = out "\007"
		else if (c == "b") out = out "\010"
		else if (c == "f") out = out "\014"
		else if (c == "n") out = out "\n"
		else if (c == "r") out = out "\r"
		else if (c == "t") out = out "\t"
		else if (c == "v") out = out "\013"
		else out = out c
	}
	return out
}
function rc_unq_line(s,   d) { d = rc_unq(s); return (d ~ /[\001-\037\177]/) ? s : d }
'

# Print <text> with git's path quoting undone (rc_unq). Through ENVIRON, since
# awk -v would interpret the backslashes being decoded.
rc_git_unquote() { # text
	RC_UNQ_IN="$1" LC_ALL=C awk "$RC_AWK_UNQUOTE"'BEGIN { printf "%s", rc_unq(ENVIRON["RC_UNQ_IN"]) }'
}

# Filter `git diff --name-only` output, one path per line, into the names
# rc_diff_index gives the same files (rc_unq_line). Every changeset.txt writer
# reads git through this, so a non-ASCII name is the file's real name there,
# which the review root can open and the diff's hunks are keyed by.
rc_unquote_lines() {
	LC_ALL=C awk "$RC_AWK_UNQUOTE"'{ print rc_unq_line($0) }'
}

# rc_diff_index <diff_file>
# One pass over a unified git diff, printing tab-separated rows:
#   F<TAB>path<TAB>bytes<TAB>first<TAB>last  one per file section; first and
#                                 last are the section's line numbers in the diff
#   H<TAB>path<TAB>start<TAB>end  one per hunk: its new-side line range
# rc-plan-batches.sh prices batches on the F rows, rc_diff_sections cuts a
# file's diff out by their line spans, and rc-build-context.sh locates
# hunks from the H rows. They share this parser so they can never disagree
# about which section belongs to which path (#101).
#
# The path is read from the `+++ b/<path>` header rather than from the
# `diff --git a/<p> b/<p>` line, which is genuinely ambiguous for a path
# containing " b/" — git writes both halves unquoted and there is no way back.
# A deletion has `+++ /dev/null`, so the `--- a/<path>` half is kept as the
# fallback, and a binary or malformed section falls back to the first " b/" in
# the header line. Only the lines BEFORE the section's first `@@` are read as
# headers: an added line of content may itself begin with `+++`.
#
# Git appends one TAB to a `---`/`+++` path that contains a space, so that
# TAB is stripped. A path git C-quotes (`+++ "b/caf\303\251.go"`, the prefix
# inside the quotes) is decoded by rc_unq_line, the rule preparation also
# applies to changeset.txt, so the two name every file the same way. One that
# stays quoted (a control byte in the name) loses its prefix inside the
# quotes, which is how `git diff --name-only` writes it.
#
# A hunk range includes its context lines, because they are visible in the
# diff too. A hunk whose new-side count is 0 (a pure deletion) adds no lines
# and prints no H row. LC_ALL=C makes length() count bytes, the unit a context
# budget is denominated in. A missing file prints nothing: an empty diff is
# the `--scope all` case, not an error.
rc_diff_index() { # diff_file
	[[ -f "$1" ]] || return 0
	LC_ALL=C awk "$RC_AWK_UNQUOTE"'
		function flush(last) { if (path != "") printf "F\t%s\t%d\t%d\t%d\n", path, bytes, first, last; path = ""; bytes = 0 }
		/^diff --git / {
			flush(NR - 1)
			hdr = 1; apath = ""; bytes = length($0) + 1; first = NR
			line = $0; sub(/^diff --git /, "", line)
			path = ""
			if ((i = index(line, " \"b/")) > 0) {
				path = rc_unq_line(substr(line, i + 1)); sub(/^b\//, "", path); sub(/^"b\//, "\"", path)
			} else if ((i = index(line, " b/")) > 0) path = substr(line, i + 3)
			next
		}
		{
			bytes += length($0) + 1
			if (hdr && $0 ~ /^--- /) {
				p = substr($0, 5); sub(/\t$/, "", p); p = rc_unq_line(p)
				if (p != "/dev/null") { sub(/^a\//, "", p); sub(/^"a\//, "\"", p); apath = p }
			} else if (hdr && $0 ~ /^\+\+\+ /) {
				p = substr($0, 5); sub(/\t$/, "", p); p = rc_unq_line(p)
				if (p != "/dev/null") { sub(/^b\//, "", p); sub(/^"b\//, "\"", p); path = p }
				else if (apath != "") path = apath
			} else if ($0 ~ /^@@ /) {
				hdr = 0
				if (path != "" && match($0, /\+[0-9]+(,[0-9]+)?/)) {
					n = split(substr($0, RSTART + 1, RLENGTH - 1), r, ",")
					start = r[1] + 0
					count = (n > 1) ? r[2] + 0 : 1
					if (count > 0) printf "H\t%s\t%d\t%d\n", path, start, start + count - 1
				}
			}
		}
		END { flush(NR) }
	' "$1"
}

# rc_diff_sections <diff_file> <path>...
# Print the file sections of <diff_file> whose rc_diff_index path is one of
# <path>, whole and in diff order: what a reviewer of those files is shown, and
# what a path filter keeps of a diff git cannot be re-asked for.
rc_diff_sections() { # diff_file path...
	local diff_file="$1" spans
	shift
	[[ -f "$diff_file" && $# -gt 0 ]] || return 0
	spans=$(rc_diff_index "$diff_file" | LC_ALL=C awk -F'\t' '
		NR == FNR { want[$0] = 1; next }
		$1 == "F" && ($2 in want) { print $4 " " $5 }' <(printf '%s\n' "$@") - | sort -n -u)
	[[ -n "$spans" ]] || return 0
	LC_ALL=C awk '
		NR == FNR { s[++n] = $1; e[n] = $2; next }
		FNR == 1 { i = 1 }
		{ while (i <= n && FNR > e[i]) i++; if (i > n) exit; if (FNR >= s[i]) print }' - "$diff_file" <<<"$spans"
}

# <text> in a code fence one backtick longer than its longest backtick run, so
# nothing in an untrusted block can close it and pass for prompt text.
fenced() { # info text
	local fence='```'
	while [[ "$2" == *"$fence"* ]]; do fence+='`'; done
	printf '%s%s\n%s\n%s\n' "$fence" "$1" "$2" "$fence"
}

# Extract the first fenced ```json ... ``` block from a file to stdout. A
# leading UTF-8 byte-order mark is dropped first: it is an artifact of how the
# file was written, and left in place it hides a fence on line 1. LC_ALL=C so
# substr() counts the mark's three bytes rather than one character.
extract_block() { # file
	LC_ALL=C RC_BOM=$'\xef\xbb\xbf' awk '
		NR == 1 && index($0, ENVIRON["RC_BOM"]) == 1 { $0 = substr($0, length(ENVIRON["RC_BOM"]) + 1) }
		/^```json[[:space:]]*$/ && !inb { inb=1; next }
		/^```[[:space:]]*$/ && inb { exit }
		inb { print }
	' "$1"
}

# The PR/MR description a session holds, or nothing.
pr_body() { # session_dir
	[[ -f "$1/pr-metadata.txt" ]] || return 0
	awk '
		!on && $0 == "--- BODY ---" { on = 1; next }
		on && $0 == "--- END BODY ---" { exit }
		on { print }' "$1/pr-metadata.txt"
}

# Fail loudly. With pipefail set, a failing pipeline stage can otherwise abort
# a script (under set -e) or be missed with no trace, producing non-reproducible
# behavior. rc_trap_errors installs an ERR trap that reports the script and line
# of any UNHANDLED command failure to stderr (stdout stays reserved for the
# script's JSON/markdown payload). Errors you handle with `|| ...`, `if`, or
# `&&`/`||` lists are exempt per bash ERR semantics, so only genuine surprises
# print. Call rc_trap_errors once, immediately after sourcing this library.
rc_on_err() {
	local code="$1" line="$2" src="${3##*/}"
	echo "rc-error: ${src}:${line}: command failed (exit ${code}) under 'set -o pipefail'" >&2
}
rc_trap_errors() {
	set -o errtrace
	trap 'rc_on_err "$?" "$LINENO" "${BASH_SOURCE[0]}"' ERR
}

# `spec` and `specs` are NOT in the directory list. In this module they are
# specification directories, and a spec artifact is not a test artifact — the
# `*.spec.*` and `*_spec.rb` basenames below still catch the two languages that
# spell a test file that way.
rc_is_test() { # path basename
	case "/$1/" in
	*/test/* | */tests/* | */__tests__/* | */__mocks__/* | */testdata/* | */e2e/*) return 0 ;;
	*) ;;
	esac
	case "$2" in
	*_test.* | *.test.* | *.spec.*) return 0 ;;
	test_*.py | conftest.py | *_spec.rb) return 0 ;;
	*Test.java | *Tests.java | *Test.cs | *Tests.cs) return 0 ;;
	*.venom.yml | *.venom.yaml) return 0 ;;
	*) return 1 ;;
	esac
}
