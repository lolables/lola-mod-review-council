#!/usr/bin/env bash
set -euo pipefail

# The two prerequisite guards below run BEFORE rc-lib.sh is sourced, and report
# a missing prerequisite as markdown rather than the JSON every other script
# emits — stdout here is the report itself. Nothing between this line and the
# source can trip the ERR trap: both guards are `if` conditions, which bash
# exempts. The trap is therefore installed from the library afterwards, via
# rc_trap_errors, instead of being hand-rolled here and then silently
# overwritten by the library's identical definition at source time.
if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
	echo "# Review Council Report"
	echo ""
	echo "**Error:** Bash 4+ is required. macOS ships Bash 3; install a modern version: \`brew install bash\`"
	exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
	echo "# Review Council Report"
	echo ""
	echo "**Error:** jq is required but not installed."
	echo "Install it: \`apt-get install jq\` | \`brew install jq\` | \`dnf install jq\`"
	exit 0
fi

# Sourced AFTER the two guards above, never before. Those guards report a
# missing prerequisite as markdown, because stdout here is the report; rc-lib.sh
# reports it as JSON, because stdout in every other script is a JSON payload.
# Ordering them this way means rc-lib.sh's own Bash and jq guards are already
# satisfied by the time it loads and can never fire, so the markdown contract
# holds by construction rather than by coincidence. The library is wanted only
# for rc_parse_kv — this script makes no forge calls and so never requires GNU
# timeout.
# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
source "$(dirname "$0")/rc-lib.sh"
# The per-finding block is shared with the PR comment. This script defines no
# rc_url_file hook, so link_location degrades to a plain code span — no forge
# knowledge enters the report, and a future forge-aware report gains deep links
# by defining the hook rather than by rewriting the block.
# shellcheck source=module/skills/review-council/scripts/lib/render-findings.sh
source "$(dirname "$0")/lib/render-findings.sh"
# The provenance block under the banner, and the code-span escaping below, are
# shared with the PR comment.
# shellcheck source=module/skills/review-council/scripts/lib/render-provenance.sh
source "$(dirname "$0")/lib/render-provenance.sh"
rc_trap_errors # report script:line on any unhandled failure (never silent)

# rc-render-report.sh: renders structured markdown report template
# Usage: rc-render-report.sh <session_dir>
# Outputs: structured markdown report to stdout

session_dir="${1:-}"

# Graceful handling of missing session
if [[ -z "$session_dir" ]] || [[ ! -d "$session_dir" ]]; then
	echo "# Review Council Report"
	echo ""
	echo "Session data not available."
	exit 0
fi

tracking_file="$session_dir/tracking.md"
if [[ ! -f "$tracking_file" ]]; then
	echo "# Review Council Report"
	echo ""
	echo "Session tracking data not found."
	exit 0
fi

# ---------------------------------------------------------------------------
# Verification pre-condition
#
# phases/report.md has always carried this gate, and phases/verify.md has always
# described it as one this renderer enforces — "it refuses unconditionally [...]
# because such an exemption would rest on the orchestrator's own account of a
# status only it observed". That was true of the instructions and of nothing
# else: no check existed here, so an orchestrator that skipped Verification got
# a full report. Observed on a real zero-finding run — empty _meta/, complete
# report.md, verdict.txt and comment-summary.md, no verification log ever
# written. A control the constrained party can skip is not a control, so the
# three mechanical checks now live in the script.
#
# The two remaining checks in report.md stay prose because they are judgements a
# grep cannot make: whether the recorded evidence checks reflect real tool calls
# rather than recollection.
#
# There is no exemption for a review that found nothing. verify.md's
# `nothing_to_do` path writes an abbreviated log precisely so it can pass here.
verification_file="$session_dir/verdicts/_meta/verification.txt"
verification_refusal=""
if [[ ! -s "$verification_file" ]]; then
	verification_refusal="verification.txt is missing or empty — the Verification phase was not executed."
elif ! grep -qF "=== SUMMARY ===" "$verification_file"; then
	verification_refusal="verification.txt has no \`=== SUMMARY ===\` section — the Verification phase did not run to completion."
elif grep -qE '\{[A-Za-z_][A-Za-z0-9_]*\}' "$verification_file"; then
	# A summary still holding {N}-shaped placeholders was copied from the
	# template and never filled in: verification was described, not performed.
	verification_refusal="verification.txt still contains template placeholders — the Verification phase was templated, not executed."
fi

if [[ -n "$verification_refusal" ]]; then
	echo "# Review Council Report"
	echo ""
	echo "**Not rendered.** $verification_refusal"
	echo ""
	echo "Return to the Verification phase and execute it, then render again."
	echo "Expected at: \`${verification_file}\`"
	exit 0
fi

# A re-review must have run Disposition, and its edits to findings.json must be
# the ones rc-check-disposition.sh accepted (rc_disposition_gate, rc-lib.sh).
# The same gate as the PR comment's: the report states the same verdict.
disposition_refusal=$(rc_disposition_gate "$session_dir")
if [[ -n "$disposition_refusal" ]]; then
	echo "# Review Council Report"
	echo ""
	echo "**Not rendered.** ${disposition_refusal#Not rendering: }"
	exit 0
fi

# The verdict must be the one the findings decide (rc_verdict_refusal,
# rc-lib.sh). An empty review (no findings.json, no verdict.txt) passes here
# and renders "not recorded" below, which is the truth for it. The refusal
# opens "Not rendering: " for the comment renderer's JSON message; the report's
# own "**Not rendered.**" already says it.
verdict_refusal=$(rc_verdict_refusal "$session_dir")
if [[ -n "$verdict_refusal" ]]; then
	echo "# Review Council Report"
	echo ""
	echo "**Not rendered.** ${verdict_refusal#Not rendering: }"
	exit 0
fi

evidence_file="$session_dir/verdicts/findings.json"

# Parse tracking.md through the shared reader, which trims with sed. These were
# read with `grep | cut | xargs`, and xargs applies SHELL QUOTING to its input:
# a value carrying a quote is rewritten or rejected outright. Git permits both
# `'` and `"` in a refname, so a branch named `feature/don't-panic` made xargs
# exit non-zero and the report published `Branch: unknown` — the wrong branch,
# stated as fact, with the only warning going to stderr where nobody reads it.
#
# The `|| echo <default>` fallbacks those lines carried never fired either:
# xargs exits 0 on empty input, so an absent key yielded an empty pipeline that
# succeeded, and the value rendered blank rather than falling back. The defaults
# are applied here as parameter expansions, where an empty result is what
# actually triggers them.
mode=$(rc_parse_kv "$tracking_file" "Mode")
branch=$(rc_parse_kv "$tracking_file" "Branch")
base=$(rc_parse_kv "$tracking_file" "Base")
pr_line=$(rc_parse_kv "$tracking_file" "PR")
agents_discovered=$(rc_parse_kv "$tracking_file" "Agents discovered")
agents_absent=$(rc_parse_kv "$tracking_file" "Agents absent")
changeset=$(rc_parse_kv "$tracking_file" "Changeset size")
config_source=$(rc_parse_kv "$tracking_file" "Config source")
config_changed=$(rc_parse_kv "$tracking_file" "Config changed by changeset")
# The third coverage state. "Absent" is a persona this host does not have
# installed; "skipped" is one it has and deliberately did not dispatch, because
# the changeset holds nothing for that persona to review. Neither is a verdict
# that went missing, and a report that showed only the first two would read as
# full coverage on every narrowed run — the one thing contextual persona
# selection must never publish. A session that never ran selection has no such
# line, and the default below says so.
agents_skipped=$(rc_parse_kv "$tracking_file" "Skipped reviewers")
selection_shape=$(rc_parse_kv "$tracking_file" "Changeset shape")
mode="${mode:-Unknown}"
branch="${branch:-unknown}"
base="${base:-main}"
pr_line="${pr_line:-none}"
agents_discovered="${agents_discovered:-0}"
agents_absent="${agents_absent:-none}"
agents_skipped="${agents_skipped:-none}"
selection_shape="${selection_shape:-not evaluated}"
changeset="${changeset:-unknown}"

# A changeset that edits the review's own configuration was reviewed under the
# configuration at its base, not the one it carries. Say so, so a maintainer
# does not read the run as having exercised the new configuration. The note is
# a whole line including its newline, or nothing, so an absent note leaves no
# blank line in the Session Information list it sits in.
config_changed_note=""
if [[ -n "$config_changed" && "$config_changed" != "none" ]]; then
	# Each path is a filename the change's author chose, so it is rendered as
	# a code span nothing in it can close (rc_md_code_span). tracking.md joins
	# paths with a TAB, which no name can contain (rc_single_line flattened
	# them), so a path holding ", " stays one span; the spans are joined here
	# with ", ".
	config_changed_spans=""
	while IFS= read -r config_changed_path; do
		config_changed_span=$(rc_md_code_span "$config_changed_path")
		config_changed_spans+="${config_changed_spans:+, }${config_changed_span}"
	done < <(printf '%s\n' "${config_changed//$'\t'/$'\n'}")
	config_changed_note="- **Review configuration changed by this changeset**: ${config_changed_spans} — not obeyed; this review ran under the configuration at ${config_source:-an unrecorded source}."$'\n'
fi

# Parse findings.json if exists
total_findings=0
verified_count=0
correctable_count=0
stripped_count=0
dedup_count=0
if [[ -f "$evidence_file" ]]; then
	total_findings=$(jq -r '.total_findings // 0' "$evidence_file" 2>/dev/null || echo 0)
	verified_count=$(jq -r '.verified | length' "$evidence_file" 2>/dev/null || echo 0)
	correctable_count=$(jq -r '.correctable | length' "$evidence_file" 2>/dev/null || echo 0)
	stripped_count=$(jq -r '.stripped | length' "$evidence_file" 2>/dev/null || echo 0)
	dedup_count=$(jq -r '.duplicates_consolidated // 0' "$evidence_file" 2>/dev/null || echo 0)
fi

# How the review ran, as the scripts recorded it. Shared with the PR comment
# (lib/render-provenance.sh), so the two cannot describe one run differently.
# The head is resolved by the function the comment's marker uses, and no link
# hook is passed: the report holds no forge knowledge.
head_sha=$(rc_session_head_sha "$session_dir")
provenance=$(rc_render_provenance "$session_dir" "$head_sha")

# Council verdict. rc-decide-verdict.sh decides it (phases/report.md, "Final
# Verdict Determination") and records it as the first line of verdict.txt; this
# script renders it, after rc_verdict_refusal above has checked it against the
# findings. Keeping the render here rather than asking the
# orchestrator to append a section keeps SKILL.md's EXECUTION-CONTRACT intact —
# the model fills the markers this script emits and nothing else — and
# gives the report and the PR comment (rc-render-comment.sh) one shared source
# for the verdict, so the two can never disagree.
#
# Resolved before the header heredoc because the verdict leads the report
# (AGENTS.md Output Principle 1): the reader must reach the outcome before any
# table or detail dump.
verdict_file="$session_dir/verdict.txt"
council_verdict=""
if [[ -f "$verdict_file" ]]; then
	# `head` is the producer here, so this is not the `producer | head` shape
	# that takes SIGPIPE and, under this script's `set -euo pipefail`, would
	# abort the render (exit 141). Keep it that way if this line grows.
	council_verdict=$(head -n1 "$verdict_file" | tr -d '\r\n')
fi
if [[ -n "$council_verdict" ]]; then
	case "$council_verdict" in
	*"REQUEST CHANGES"*) verdict_emoji="🔴" ;;
	*"ADVISOR"*) verdict_emoji="🟡" ;;
	*) verdict_emoji="🟢" ;;
	esac
	council_verdict_line="$verdict_emoji **$council_verdict**"
else
	# Never infer a verdict from the findings here: a silent default would read
	# as a council decision that was never made, and APPROVE is the unsafe
	# direction to guess in. verdict.txt has already been checked against the
	# findings (rc_verdict_refusal), so reaching this branch with it missing
	# means there is no findings.json either: an empty review, with no verdict.
	council_verdict_line="_Not recorded — the orchestrator did not write \`verdict.txt\` before rendering._"
fi

# Start rendering report. The TLDR marker is the one splice point that is never
# dropped: the one-line TL;DR is written to comment-summary.md at report.md
# Step 2, after this script has already run at Step 1, so the renderer cannot
# read it and can only anchor it.
cat <<EOF
# Review Council Report

> **This report was generated by an LLM, not a human reviewer.** It was
> produced by the Review Council automated agent panel. Findings are
> machine-generated, may contain errors, and are advisory input to human
> judgment, not a substitute for it.

$provenance

## Council Verdict

$council_verdict_line

<!-- TLDR -->

## Session Information
- **Mode**: $mode
- **Branch**: $branch
- **Base**: $base
- **PR**: $pr_line
${config_changed_note}- **Session Directory**: $session_dir

## Discovery Summary
- **Agents discovered**: $agents_discovered
- **Agents absent**: $agents_absent
- **Reviewers skipped (out of scope)**: $agents_skipped
- **Changeset shape**: $selection_shape
- **Changeset**: $changeset

EOF

# CI Status section if available
ci_status_file="$session_dir/ci-status.txt"
if [[ -f "$ci_status_file" ]]; then
	# Drop the `# UNTRUSTED` envelope rc-prepare.sh writes at the head of the
	# file. It exists to frame the content for a reviewer reading it inside a
	# prompt; here it would render as two H1s sitting alongside the report
	# title. Only an envelope starting at line 1 is stripped, and only up to
	# its terminating blank line, so a `#` line in a check summary survives.
	#
	# Check names come from the forge, and a pull request can name its own CI
	# jobs, so the rest is as hostile as quoted evidence and is fenced the same
	# way (evidence_block sizes the fence past every backtick run in it).
	# Neutralising line by line would escape the script's own heading and table
	# rows too, so the table would not render either way; the fence at least
	# shows it verbatim.
	ci_status=$(awk 'NR == 1 && /^# UNTRUSTED/ { skip = 1 }
	     skip && /^#/ { next }
	     skip && /^$/ { skip = 0; next }
	     { print }' "$ci_status_file")
	if [[ -n "$ci_status" ]]; then
		evidence_block "$ci_status"
	fi
	echo ""
fi

# Verification Summary
cat <<EOF
## Verification Summary
- **Total findings**: $total_findings
- **Verified**: $verified_count
- **Correctable**: $correctable_count
- **Stripped**: $stripped_count
- **Duplicates consolidated**: $dedup_count

EOF

# Anchor for the deep-mode subsystem tree (phases/report.md, "Subsystem
# Analysis"), which introduces the findings list. Emitted bare, like every
# marker: a placeholder sentence beside it would publish as content.
cat <<'EOF'
<!-- SUBSYSTEM-ANALYSIS -->

EOF

# Findings by Severity (from verified list)
#
# The per-finding block is rc_finding_block, shared with the PR comment — the
# two used to describe the same findings.json differently, which is the defect
# this section exists to not repeat. Only the GROUP wrapper is local: a heading
# here, <details> there. report.md is read as a file, where a collapsible never
# collapses and its contents are visible anyway, so the group stays flat and
# only the long reviewer analysis is folded away.
if [[ -f "$evidence_file" ]] && [[ $verified_count -gt 0 ]]; then
	echo "## Findings by Severity"
	echo ""

	for severity in CRITICAL HIGH MEDIUM LOW; do
		count=$(jq -r --arg sev "$severity" '[.verified[] | select(.severity == $sev)] | length' "$evidence_file" 2>/dev/null || echo 0)
		[[ $count -gt 0 ]] || continue
		case "$severity" in
		CRITICAL) sev_emoji="🔴" ;;
		HIGH) sev_emoji="🟠" ;;
		MEDIUM) sev_emoji="🟡" ;;
		*) sev_emoji="🔵" ;;
		esac
		echo "### $sev_emoji $severity ($count)"
		echo ""
		for ((fidx = 0; fidx < count; fidx++)); do
			base=$(jq -c --arg s "$severity" "[.verified[] | select(.severity == \$s)][$fidx]" "$evidence_file")
			rc_finding_block "$base"
			# Cross-agent consolidation folds secondary findings into a
			# surviving primary and records each fold in
			# provenance.consolidated_from. Emit those angles beneath the block
			# so no reviewer's perspective is silently dropped from the report.
			#
			# Labelled with persona_label, the same way the block labels the
			# primary. The list used to name every reviewer by agent filename,
			# which matched a primary that did the same; now that the primary
			# carries a persona emoji, a raw filename here would name one
			# reviewer two ways inside a single finding.
			cf_count=$(jq '(.provenance.consolidated_from // []) | length' <<<"$base")
			if [[ "$cf_count" -gt 0 ]]; then
				echo "  Also flagged by:"
				for ((cidx = 0; cidx < cf_count; cidx++)); do
					cf=$(jq -c "(.provenance.consolidated_from // [])[$cidx]" <<<"$base")
					cf_agent=$(jq -r '.agent' <<<"$cf")
					cf_sev=$(jq -r '.severity' <<<"$cf")
					# Reviewer-written, so untrusted (jq/md-neutralise.jq).
					cf_angle=$(jq -r -L "$RC_JQ_DIR" 'include "md-neutralise"; .angle | tostring | rc_md_neutralise' <<<"$cf")
					cf_rec=$(jq -r -L "$RC_JQ_DIR" 'include "md-neutralise"; .recommendation | tostring | rc_md_neutralise' <<<"$cf")
					cf_impact=$(jq -r -L "$RC_JQ_DIR" 'include "md-neutralise"; .impact // empty | tostring | rc_md_neutralise' <<<"$cf")
					cf_label=$(persona_label "$cf_agent")
					printf '  - %s (%s): %s — %s\n' \
						"$cf_label" "$cf_sev" "$cf_angle" "$cf_rec${cf_impact:+ — Impact: $cf_impact}"
				done
			fi
		done
		echo ""
	done
fi

# Per-agent verdict table
echo "## Per-Agent Verdicts"
echo ""
echo "| Agent | Verdict | Findings |"
echo "|-------|---------|----------|"

# Read the verdict map from findings.json: verdict verbatim, count from
# verified findings. Single source — table cannot disagree with the findings
# listed above.
#
# The Agent column carries persona_label, matching what rc-render-comment.sh
# already prints. This table is the only place the report can decode the glyph
# every finding above is tagged with; while it printed agent filenames, a report
# with no consolidation contained no persona label anywhere and the reader had
# nothing to resolve "🛡️" against. The agent filename stays available verbatim
# in verdicts/findings.json for anything parsing rather than reading.
verdict_map="$session_dir/verdicts/findings.json"
if [[ -f "$verdict_map" ]]; then
	agent_names=$(jq -r '.verdicts | keys[]' "$verdict_map" 2>/dev/null || true)
	while IFS= read -r agent_name; do
		[[ -n "$agent_name" ]] || continue
		# The extractor enum-checks verdicts, but this reads findings.json, not
		# the extractor. A table cell must stay one line with no bare pipe, the
		# same rule as the comment's deselection reasons.
		verdict=$(jq -r -L "$RC_JQ_DIR" --arg a "$agent_name" 'include "md-neutralise";
			.verdicts[$a] // "UNKNOWN" | tostring
			| rc_md_title | gsub("\\|"; "&#124;")' "$verdict_map")
		finding_count=$(jq -r --arg a "$agent_name" '[.verified[] | select(.agent==$a)] | length' "$verdict_map")
		# Findings consolidation folded into another agent's: credited in its
		# provenance.consolidated_from, and this agent's verdict stands on them
		# (recompute-verdicts.jq), so a bare 0 left that verdict unexplained.
		merged_count=$(jq -r --arg a "$agent_name" '[.verified[] | select(.agent != $a
			and any((.provenance | objects | .consolidated_from | arrays)[]; (objects | .agent) == $a))] | length' "$verdict_map")
		if [[ "$merged_count" -gt 0 ]]; then
			if [[ "$finding_count" -gt 0 ]]; then
				finding_count="${finding_count} + ${merged_count} merged into others"
			else
				finding_count="${merged_count} merged into others"
			fi
		fi
		agent_persona=$(persona_label "$agent_name")
		echo "| $agent_persona | $verdict | $finding_count |"
	done <<<"$agent_names"
fi

echo ""

# Salvaged and unverified reviewer output (rc-extract-verdict.sh --salvage).
# A salvaged verdict sits in the table above and its repairs are named here, so
# a reader knows its block was normalised rather than filed as written. An
# unverified reply counts as a missing verdict; its raw text is quoted so a
# maintainer can still read the review it held. Local report only: the PR
# comment names neither (phases/verify.md, Step 0).
#
# Every field is reviewer-written or read from disk: repairs carry reviewer key
# names and values, so they pass through rc_md_title; paths and reasons are
# printed as rc_md_code elements; the reply is fenced by evidence_block, whose
# fence outgrows any backtick run inside. A copy is read only from a regular
# file, not a symlink, whose directory resolves (`pwd -P`) to the session's own
# verdicts/_meta/unverified/ or below it, so neither an edited record nor a
# symlinked directory anywhere on the way can quote a file from elsewhere.
salvage_file="$session_dir/verdicts/_meta/salvage.json"
if [[ -f "$salvage_file" ]]; then
	if ! jq -e '(.salvaged | type == "array" and all(.[]; type == "object" and (.repairs | type) == "array"))
		and (.unverified | type == "array" and all(.[]; type == "object"))' "$salvage_file" >/dev/null 2>&1; then
		echo "- **Salvage record**: <code>verdicts/_meta/salvage.json</code> is unreadable, so salvaged and unverified reviewer output cannot be listed."
		echo ""
	else
		salvaged_n=$(jq '.salvaged | length' "$salvage_file")
		for ((i = 0; i < salvaged_n; i++)); do
			s_agent=$(jq -r --argjson i "$i" '.salvaged[$i].agent | tostring' "$salvage_file")
			s_line=$(jq -r -L "$RC_JQ_DIR" --argjson i "$i" 'include "md-neutralise";
				.salvaged[$i] | "(\(.path | tostring | rc_md_code)) — accepted after repair: \([.repairs[] | tostring | rc_md_title] | join("; "))"' "$salvage_file")
			s_persona=$(persona_label "$s_agent")
			echo "- **Salvaged verdict**: $s_persona $s_line"
		done
		[[ "$salvaged_n" -eq 0 ]] || echo ""
		unverified_n=$(jq '.unverified | length' "$salvage_file")
		if [[ "$unverified_n" -gt 0 ]]; then
			# The root as it must resolve: the session's own path, physical, with
			# no link anywhere below it. Empty when it does not exist, which no
			# resolved directory equals.
			unverified_root=""
			session_phys=$(cd "$session_dir" 2>/dev/null && pwd -P) || session_phys=""
			if [[ -n "$session_phys" ]]; then
				unverified_root=$(cd "$session_dir/verdicts/_meta/unverified" 2>/dev/null && pwd -P) || unverified_root=""
				[[ "$unverified_root" == "$session_phys/verdicts/_meta/unverified" ]] || unverified_root=""
			fi
			echo "<details>"
			echo "<summary>Unverified reviewer output (${unverified_n}): replies still invalid after salvage, counted as missing verdicts</summary>"
			echo ""
			for ((i = 0; i < unverified_n; i++)); do
				u_agent=$(jq -r --argjson i "$i" '.unverified[$i].agent | tostring' "$salvage_file")
				u_copy=$(jq -r --argjson i "$i" '.unverified[$i].copy | tostring' "$salvage_file")
				u_line=$(jq -r -L "$RC_JQ_DIR" --argjson i "$i" 'include "md-neutralise";
					.unverified[$i] | "(\(.path | tostring | rc_md_code)), rejected as \(.reason | tostring | rc_md_code)"' "$salvage_file")
				u_persona=$(persona_label "$u_agent")
				echo "- **$u_persona** $u_line:"
				echo ""
				u_dir=""
				if [[ -n "$unverified_root" && "$u_copy" == verdicts/_meta/unverified/* && "/$u_copy/" != */../* ]]; then
					u_dir=$(cd "$(dirname "$session_dir/$u_copy")" 2>/dev/null && pwd -P) || u_dir=""
				fi
				if [[ -n "$u_dir" && ("$u_dir" == "$unverified_root" || "$u_dir" == "$unverified_root"/*) &&
					! -L "$session_dir/$u_copy" && -f "$session_dir/$u_copy" ]]; then
					u_raw=$(cat "$session_dir/$u_copy")
					evidence_block "$u_raw"
				else
					echo "  _The raw reply is not available under <code>verdicts/_meta/unverified/</code>._"
				fi
				echo ""
			done
			echo "</details>"
			echo ""
		fi
	fi
fi

# The findings-context slot: sections that qualify the findings above without
# being findings themselves, so the reader has them before reaching the
# verdict. Each is anchored here because the EXECUTION-CONTRACT lets the
# orchestrator fill markers and nothing else — an unanchored section is one it
# has to either drop or hand-append, and both are defects. Bare markers, no
# placeholder prose, for the reason given at SUBSYSTEM-ANALYSIS above; every
# one of these sections is conditional on a phase having run.
#
# CI-COMMENTARY, not FORGE-CI-STATUS: the `## Forge CI Status` table is already
# script-rendered from ci-status.txt further up. A marker sharing that name
# reads as an invitation to paste the table a second time, which is how the
# file's `# UNTRUSTED` envelope reaches a maintainer-facing report.
cat <<'EOF'
<!-- MERGE-ADVISORIES -->

<!-- ACCEPTANCE-CRITERIA -->

<!-- DISPOSITION-OUTCOMES -->

<!-- CI-COMMENTARY -->

EOF

# Narrative and learnings markers. Both sections appear in every report, so the
# headings are emitted here and the markers carry the body alone (the Heading
# column in phases/report.md). Nothing follows either marker: splicing replaces
# the marker LINE, so a placeholder sentence after it outlived every splice and
# published as content.
cat <<'EOF'
## Council Synthesis

<!-- NARRATIVE -->

## Prior Learnings

<!-- LEARNINGS -->

EOF

# The operator's private direction brief, when one was asked for. Never read by
# rc-render-comment.sh. A brief that cannot be rendered says so: silence would
# read as a review that was never asked for one.
direction_section=$(bash "$(dirname "$0")/rc-render-direction.sh" "$session_dir" --format report) ||
	direction_section=$'## Direction\n\n_Private to whoever ran this review. It does not affect the verdict._\n\nThe brief could not be rendered. Its record, if any, is `direction/brief.json` in the session directory.'
[[ -z "$direction_section" ]] || printf '%s\n\n' "$direction_section"

# Source / issue-tracker footer. Override REVIEW_COUNCIL_REPO to point a
# fork's reports at its own repository.
repo_url="${REVIEW_COUNCIL_REPO:-https://github.com/lolables/lola-mod-review-council}"
cat <<EOF
---

_Produced by [Review Council]($repo_url)._<br>
_Found a problem with this review, or want the source? [Open an issue]($repo_url/issues) or browse the [repository]($repo_url)._
EOF

exit 0
