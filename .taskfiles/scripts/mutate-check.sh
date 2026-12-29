#!/usr/bin/env bash
# Mutation check: break each fixed defect on purpose and confirm a suite fails.
#
# A green suite tells you nothing on its own — it might be green because the
# code is right, or because the tests assert nothing that matters. Two of the
# regression tests written for these very defects passed on their first run,
# before any fix existed, because the fixture geometry happened to satisfy
# them. They only became real tests after being reshaped until they failed
# against the broken code.
#
# This makes that check routine rather than something someone remembers to do.
# Each mutation below reintroduces one defect into a throwaway copy of the
# module and asserts the named suite goes red. A mutation nobody catches is a
# hole in the suite and is reported as a failure.
# Every mutation below is a sed expression. The `$` in them is sed's
# end-of-line anchor or a literal dollar in the target source, never a shell
# expansion — single quotes are required, not an oversight. The directive has
# to sit immediately before the first command to apply file-wide.
#
# The expressions are POSIX BRE, which rules out GNU escapes on both sides of
# the substitution. `\t` in particular is a GNU extension: BSD sed hands the
# pattern to regcomp untouched, which reads `\t` as the letter `t`, so a
# leading-tab anchor would match nothing and every mutation using one would be
# reported as BROKEN on macOS. Leading indentation is matched with
# `^[[:space:]]*` and dropped from the replacement — the mutated copy is only
# ever fed to bash, which does not care what column a statement starts in.
# shellcheck disable=SC2016
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
caught=0
missed=0
broken=0
applied=0
snapshot=""

# Freeze module/ once, and hand every mutation a copy of that rather than of the
# tree as it currently stands.
#
# Each mutation used to copy `$root/module` itself, so a run was 44 separate
# reads of a directory anything else may be writing. Two mutations either side
# of an edit ran against different source, and one that copied a file mid-write
# mutated a half-written script. Neither announces itself: both come out as
# MISSED or BROKEN against code that is in fact guarded, which reads as a hole
# in a suite and sends whoever acts on the report looking for a defect that is
# not there. It is not hypothetical — an edit landing during a run produced a
# false MISSED and a mutation count that could not be reconciled against the
# number of entries in this file.
#
# Taken on first use rather than at load so that the harness can be sourced,
# pointed at a fixture tree and driven by test-mutate-check.sh. In a real run
# first use is the first mutation, so the snapshot is still the tree as it stood
# when the run began.
module_snapshot() {
	[[ -n "$snapshot" ]] && return 0
	snapshot=$(mktemp -d)
	cp -R "$root/module" "$snapshot/module"
}

# check_mutation <label> <script> <sed-expr> <suite>
#
# <script> is relative to module/skills/review-council/scripts/, <suite> to
# module/tests/. Preparation targets carry a lib/ prefix: rc-prepare.sh is an
# entry point that sources seven stages, and each defect lives in the stage that
# owns that step. Anchor each expression tightly: a mutation that fails to apply
# is reported as BROKEN rather than silently counted as caught, because "the
# suite went red" means nothing if the code was never actually changed. A suite
# that goes red without firing a single assertion is BROKEN for the same reason.
check_mutation() {
	local label="$1" script="$2" expr="$3" suite="$4"
	local work target before after detail
	work=$(mktemp -d)
	module_snapshot
	cp -R "$snapshot/module" "$work/module"
	target="$work/module/skills/review-council/scripts/$script"

	# cksum, not md5sum: the latter is GNU coreutils and absent on macOS. A
	# CRC is weak against a forger and entirely adequate here — the only
	# question being asked is whether sed changed the bytes at all.
	before=$(cksum <"$target")
	# Filter on write rather than `sed -i`: BSD sed reads `-i EXPR` as a backup
	# suffix, so an in-place edit silently leaves the file untouched.
	if ! sed "$expr" "$target" >"$work/mutated"; then
		echo "BROKEN  $label"
		echo "        sed rejected the mutation expression"
		broken=$((broken + 1))
		rm -rf "$work"
		return
	fi
	# Redirect into the existing file rather than renaming over it. The
	# redirection truncates the inode in place and keeps its mode; a rename
	# would replace the 0755 script with sed's 0644 output. Every suite today
	# runs `bash "$SCRIPT"`, so the exec bit does not matter yet, but one that
	# ran the mutant directly would fail on the missing bit and score a
	# spurious `caught`. `chmod --reference` is not the fix — it is GNU-only.
	if ! cat "$work/mutated" >"$target"; then
		echo "BROKEN  $label"
		echo "        could not write the mutated $script back"
		broken=$((broken + 1))
		rm -rf "$work"
		return
	fi
	after=$(cksum <"$target")

	if [[ "$before" == "$after" ]]; then
		echo "BROKEN  $label"
		echo "        expression no longer matches $script, so this defect is unguarded here"
		broken=$((broken + 1))
		rm -rf "$work"
		return
	fi

	# MUTATE_EXPRESSIONS_ONLY=1 stops here, once sed has shown it applies the
	# expression. The macOS CI leg runs this mode: BSD sed is what it exists to
	# check, and the suites it would skip run nightly on Ubuntu.
	if [[ "${MUTATE_EXPRESSIONS_ONLY:-}" == "1" ]]; then
		echo "applies $label"
		applied=$((applied + 1))
		rm -rf "$work"
		return
	fi

	if bash "$work/module/tests/$suite" >"$work/out.log" 2>&1; then
		echo "MISSED  $label"
		echo "        $suite still passes with the defect reintroduced"
		missed=$((missed + 1))
	else
		detail=$(grep -cE '^[[:space:]]+FAIL:' "$work/out.log" || true)
		if [[ "$detail" -eq 0 ]]; then
			# A non-zero exit with no failed assertion means the suite died
			# rather than detected anything — a syntax error, or jq erroring
			# against a half-applied mutation. That demonstrates nothing about
			# the guard, so it is not a catch. This is precisely how a
			# partially-applied RC-11 scored `caught` while three of its four
			# substitutions silently no-oped.
			echo "BROKEN  $label"
			echo "        $suite hard-errored with no assertion fired, so nothing here proves the defect is guarded"
			broken=$((broken + 1))
		else
			echo "caught  $label"
			echo "        $suite: $detail failing assertion(s)"
			caught=$((caught + 1))
		fi
	fi
	rm -rf "$work"
}

# Sourced rather than executed: hand back the definitions above and run nothing.
# test-mutate-check.sh drives check_mutation against a fixture tree of its own,
# which it cannot do if loading this file runs every mutation below it first.
if (return 0 2>/dev/null); then
	return 0
fi

# Only when executed: a sourced copy leaves its snapshot to the caller, whose
# own EXIT trap this would otherwise replace.
trap '[[ -n "$snapshot" ]] && rm -rf "$snapshot"' EXIT

# Consolidation deleted every finding except one cluster primary because a jq
# `def` was evaluated against the wrong subject inside `any()`.
#
# Retargeted when the array rewrite became a `reduce`: the old expression
# mutated `($f | ident)`, which under a reduce indexes the accumulator ARRAY and
# makes jq hard-error. A mutation that crashes proves nothing — the defect being
# guarded here is the silent one, where `.` inside `any()` binds to the element
# of $secids rather than the finding, every test reduces to `secid == secid`,
# and every non-primary finding including the bystanders is deleted without a
# word. Mutating the `any()` body reproduces exactly that.
check_mutation "RC-1  consolidation ident scoping" \
	jq/consolidate-clusters.jq \
	's/any(. == \$fid)/any(. == ident)/' \
	test-rc-jq-programs.sh

# Multi-line evidence was searched as N independent literals by `grep -F`.
check_mutation "RC-2  contiguous evidence matching" \
	lib/evidence.sh \
	's#^[[:space:]]*occurrences=\$(evidence_lines.*#occurrences=$(grep -nF -- "$ev" "$fpath" | cut -d: -f1)#' \
	test-rc-verify-evidence.sh

# `head -1` on the matcher took SIGPIPE under pipefail once the quote occurred
# more times than the pipe buffer held, killing the phase before findings.json
# was written. The substitution drops the `|| astatus=$?` capture along with the
# pipe, and has to: leaving the capture in place absorbs the 141 into
# EVIDENCE_SCAN_ERROR, so the phase writes findings.json and exits 0. The suite
# still goes red — but on the truncation assertions, because `head -1` also
# discards every occurrence after the first. Test 15's own SIGPIPE assertion
# passes, so that form of the mutation is scored `caught` while proving nothing
# about the abort this entry exists to guard.
check_mutation "RC-3  full matcher output" \
	lib/evidence.sh \
	's#^[[:space:]]*occurrences=\$(evidence_lines.*#occurrences=$(evidence_lines "$fpath" "$ev" | head -1)#' \
	test-rc-verify-evidence.sh

# The verdict glob ingested clusters.json, which verify.md mandates writing.
check_mutation "RC-4  verdict allow-list glob" \
	rc-verify-evidence.sh \
	"s/-name 'divisor-\*\.json'/-name '*.json' ! -name 'findings.json' ! -name 'verdicts-map.json'/" \
	test-rc-verify-evidence.sh

# The renderer emitted no council verdict at all. Both lines live inside the
# header heredoc since the verdict moved to the head of the report, so the
# mutation deletes the heading and its value rather than neutering an `echo`.
check_mutation "RC-5  council verdict rendering" \
	rc-render-report.sh \
	'/^## Council Verdict$/d; /^\$council_verdict_line$/d' \
	test-rc-render-report.sh

# The jq fallback ignored "additionalProperties": false.
check_mutation "RC-6  additionalProperties enforcement" \
	rc-extract-verdict.sh \
	's/((\[keys\[\]\] - \$topkeys) | length) == 0 and/true and/' \
	test-rc-extract-verdict.sh

# The jq fallback compared enums with substring containment, so "HIG" passed.
check_mutation "RC-7  exact enum membership" \
	rc-extract-verdict.sh \
	's/any(\$allowed\[\]; \. == \$v)/true/' \
	test-rc-extract-verdict.sh

# Findings citing a path outside the review root were verified, not stripped.
check_mutation "RC-8  review-root containment" \
	lib/evidence.sh \
	's/^[[:space:]]*if ! path_in_root "\$fpath"; then$/if false; then/' \
	test-rc-verify-evidence.sh

# Numbering jumps 8 -> 10. The RC-N labels come from a defect list that predates
# this file and is not tracked in the repo, so RC-9 itself cannot be looked up
# from here. What is checkable is that no suite under module/tests/ asserts
# anything about it — which is why there is no entry. A mutation with no
# regression test behind it could only ever report MISSED.

# An unresolvable ref range reported "no changes to review".
check_mutation "RC-10 ref range resolution" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*require_resolvable_range .*$/:/' \
	test-rc-prepare-git-edges.sh

# The findings arrays were passed to jq as single argv entries, so a review
# large enough to push one past MAX_ARG_STRLEN aborted the phase.
check_mutation "RC-11 findings assembly via files" \
	rc-verify-evidence.sh \
	's#^[[:space:]]*--slurpfile verified ".*#--argjson verified "$verified" \\#;
	 s#^[[:space:]]*--slurpfile correctable ".*#--argjson correctable "$correctable" \\#;
	 s#^[[:space:]]*--slurpfile stripped ".*#--argjson stripped "$stripped" \\#;
	 s/\$verified\[0\]/$verified/g;
	 s/\$correctable\[0\]/$correctable/g;
	 s/\$stripped\[0\]/$stripped/g' \
	test-rc-verify-evidence.sh

# The repo name parsed from the local remote kept its trailing `.git`. The strip
# now lives in parse_remote in rc-lib.sh, which rc-prepare.sh shares with
# rc-clone-target.sh; the suite asserting it is still the prepare one.
check_mutation "RC-12 remote .git suffix strip" \
	rc-lib.sh \
	's/%\.git}/}/' \
	test-rc-prepare-owner.sh

# The language tally counted every extension, so CI YAML outvoted the source.
check_mutation "RC-13 language tally source filter" \
	rc-resolve-packs.sh \
	's/^[[:space:]]*\[\[ -n "\$owner" \]\] && pack_count\[\$owner\]=\$((\${pack_count\[\$owner\]:-0}/owner="${owner:-$e}"; pack_count[$owner]=$((${pack_count[$owner]:-0}/' \
	test-rc-resolve-packs.sh

# APPROVE filed over a CRITICAL or HIGH finding was accepted as coherent.
check_mutation "RC-14 verdict/severity coupling" \
	rc-extract-verdict.sh \
	's/^[[:space:]]*if \[\[ "\$verdict_mismatch" != "no" \]\]; then$/if false; then/' \
	test-rc-extract-verdict.sh

# in_place asked only for a matching owner/repo, which any host can serve.
check_mutation "RC-15 clone target host identity" \
	rc-clone-target.sh \
	's/"\${cur_host,,}" == "\${target_host,,}"/true/' \
	test-rc-clone-target.sh

# The clone cache was keyed on owner/repo, so one host's checkout was served
# back for another host's same-named repository and the PR head was fetched
# from the wrong origin. The substitution drops the host from the entry name
# and leaves the slug computed but unused, which is exactly the shipped state
# before the fix.
check_mutation "RC-16 clone cache endpoint key" \
	rc-clone-target.sh \
	's#^[[:space:]]*dest="\$.cache_root./\$.host_slug.+#dest="${cache_root}/#' \
	test-rc-clone-target.sh

# The coherence gate fired and left no trace. The rejection buys one
# re-dispatch which overwrites <agent>.raw.md and <agent>.json, so an agent that
# answers the gate by deleting its own CRITICAL produces a session
# indistinguishable from a reviewer that found nothing. Redirecting the record
# to /dev/null is the shipped state before this log existed: the gate still
# rejects, the remediation still goes out, and nothing survives the second pass.
check_mutation "RC-17 gate firing log" \
	rc-extract-verdict.sh \
	's#^[[:space:]]*>>"\$session_dir/gate-firings\.jsonl"$#>/dev/null#' \
	test-rc-extract-verdict.sh

# The seven tracking fields were read with `grep | cut | xargs`. xargs applies
# shell quoting to its input, so a branch name containing an apostrophe — which
# git permits — was rejected and the report published "Branch: unknown".
check_mutation "RC-18 tracking parse quoting" \
	rc-render-report.sh \
	's#^branch=\$(rc_parse_kv "\$tracking_file" "Branch")$#branch=$(grep "^- Branch:" "$tracking_file" | cut -d: -f2- | xargs || echo "unknown")#' \
	test-rc-render-report.sh

# "Agents absent" was the literal string "none", written once and updated by
# nothing, so a host missing half its council published a report whose Discovery
# Summary claimed complete coverage.
check_mutation "RC-19 absent persona roster" \
	lib/prepare-emit.sh \
	's#^[[:space:]]*echo "- Agents absent: \${agents_absent_line}"$#\techo "- Agents absent: none"#' \
	test-rc-prepare.sh

# Exact dedup kept the higher severity and discarded everything else about the
# duplicate, so a second reviewer's angle vanished — while semantic
# consolidation, describing the same event, preserved it in consolidated_from.
check_mutation "RC-20 dedup credits the other agent" \
	jq/dedup-findings.jq \
	's#^[[:space:]]*elif \$x\.agent != \.\[\$idx\]\.agent then$#\t  elif false then#' \
	test-rc-jq-programs.sh

# --mode accepted any string and fell through to a `code` default, so `--mode
# spec` — the natural typo, since the mode is called `spec` everywhere but the
# flag — silently ran a code review under a mode the caller never asked for.
check_mutation "RC-21 mode value validation" \
	lib/prepare-args.sh \
	's/^\t\tcode | specs | auto) mode_override="\$2" ;;$/\t\t*) mode_override="$2" ;;/' \
	test-rc-prepare-mode.sh

# A dispatched reviewer that returned nothing was indistinguishable from one
# that was never in the council: both are simply absent from the verdicts glob.
# Reporting the empty list is the shipped state before the manifest diff.
check_mutation "RC-22 missing verdict detection" \
	rc-verify-evidence.sh \
	's|^if \[\[ -f "\$manifest" \]\]; then$|if false; then|' \
	test-rc-verify-evidence.sh

# Pipeline state written beside the verdicts rather than under _meta/ is how
# RC-4 happened: clusters.json parsed as an agent verdict, aborting the phase.
check_mutation "RC-23 phase state kept out of verdicts/" \
	rc-consolidate.sh \
	's|^manifest="\$vdir/_meta/clusters.json"$|manifest="$vdir/clusters.json"|' \
	test-rc-consolidate.sh

# Verdict files were ingested in `find` order, which is the filesystem's
# directory order, so the same session credited a different reviewer under "Also
# flagged by" depending on the host it ran on.
#
# Test 30 used to make that visible by writing its two verdict files in reverse
# agent order, which only reads back adversely on a filesystem reporting
# creation order. On one reporting hash order that happens to agree with the
# sort for those two names, the unsorted read and the sorted read are the same
# sequence and this scored MISSED — green on a developer's XFS box, MISSED on
# both CI legs, over code that was never at fault. Test 30 now mocks `find` to
# return the entries in descending order on any host, so what this mutation
# reintroduces is observable everywhere and the entry is as strong as the rest.
check_mutation "RC-24 deterministic verdict ingestion" \
	rc-verify-evidence.sh \
	's/ | LC_ALL=C sort -z//' \
	test-rc-verify-evidence.sh

# Counting matched findings rather than distinct ones let a cluster naming one
# member twice through the guard. Nothing was folded, so a record claiming a
# merge was appended — and nothing was removed, so the guard never engaged on
# the next pass and the record was appended again on every run of the iteration
# loop.
check_mutation "RC-25 cluster guard counts distinct findings" \
	jq/consolidate-clusters.jq \
	's/(\$idents | length) < 2/($found | length) < 2/' \
	test-rc-consolidate.sh

# Two findings in one cluster can share {file,line,agent}. Emitting the primary
# on every identity match rather than only the first duplicated it in the
# surviving array, while the sibling's angle was folded nowhere.
check_mutation "RC-26 cluster primary emitted once" \
	jq/consolidate-clusters.jq \
	's/map(select(script | not) | key) | any(. == \$fid)/false/' \
	test-rc-consolidate.sh

# Every finding headline in every artifact was a 60-byte mid-word cut, because
# .title could not reach findings.json and the fallback was the only path.
check_mutation "RC-27 finding headline is not byte-truncated" \
	lib/render-findings.sh \
	's/.title \/\/ (.description | split(". ")\[0\] | rtrimstr("."))/.title \/\/ (.description[0:60])/' \
	test-rc-render-report.sh

# An optional property the schema does not declare is one additionalProperties
# rejects outright, taking the whole verdict with it.
check_mutation "RC-28 schema declares the title property" \
	../references/verdict-schema.json \
	's/"title": { "type": "string", "minLength": 1 },//' \
	test-rc-extract-verdict.sh

# consolidation_records accumulate across runs by design, so reporting the
# document's running total told the reader the re-run had merged everything the
# session had ever merged. Reverting to the total is the shipped defect.
check_mutation "RC-29 merge count is this run's delta" \
	rc-consolidate.sh \
	's/^sem=\$((after - before))$/sem=$after/' \
	test-rc-consolidate.sh

# Each finding is labelled with a persona glyph. While this table printed agent
# filenames, nothing in report.md decoded that glyph — and on a report with no
# consolidation no persona label appeared anywhere in the file.
check_mutation "RC-30 report table names the persona" \
	rc-render-report.sh \
	's/^[[:space:]]*agent_persona=\$(persona_label "\$agent_name")$/agent_persona="$agent_name"/' \
	test-rc-render-report.sh

# Consolidation wrote whatever the reducer returned. RC-1 is the defect that
# makes this matter: it deleted every finding outside the cluster while the
# `consolidated` count stayed plausible, so nothing downstream could tell a
# thinned set from a correctly merged one. Neutering the condition is the
# shipped state before the guard — the fold still runs and its result is still
# written, exactly as it was.
check_mutation "RC-31 consolidation conserves findings" \
	rc-consolidate.sh \
	's/^if \[\[ \$removed -lt 0 || \$removed -gt \$sem \]\]; then$/if false; then/' \
	test-rc-consolidate.sh

# The format gate rejected a block and told the agent only that the block had
# "a missing required key, bad enum, or non-array findings" — one constant
# sentence for every defect. An extra key, the commonest defect of all, is none
# of those three, so the agent was handed a diagnosis that ruled out its own
# problem and spent its single re-dispatch re-emitting the same block. Dropping
# the key name from the message is the shipped state before the fix: the
# sentence still renders, still reads like a diagnosis, and still names nothing.
check_mutation "RC-34 rejection detail names the offending key" \
	rc-extract-verdict.sh \
	's/^[[:space:]]*\["unrecognised top-level key(s): " + quote(\$extra)$/["unrecognised top-level key(s): " + ""/' \
	test-rc-extract-verdict.sh

# The council's own comment is identified by marker AND author. The marker is
# public and GitHub's "Quote reply" copies the body it quotes wholesale, HTML
# comment included, so any participant can post one. Dropping the author clause
# is the shipped state before the fix, and it is the silent kind: the file is
# still written, it is simply missing the reply that quotes a finding to argue
# with it -- the most engaged human on the thread.
#
# Two entries, because the clause is tested in two jq programs that fail apart.
# The exclusion decides WHICH comments are dropped; the anchor decides WHERE the
# window opens. Since the marker is matched at the start of a line, quoting no
# longer trips either one, so what the exclusion's clause now guards is a
# participant putting a marker at column 0 deliberately -- and what the anchor's
# guards is the window opening on someone else's comment. Neither mutation
# reproduces the other's symptom.
check_mutation "RC-039 re-review exclusion tests the author" \
	lib/prepare-context.sh \
	's#then (if (\.author // "") | ascii_downcase | IN(\$ids\[\]) then "verdict" else "foreign" end)#then "verdict"#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-039 re-review anchor tests the author" \
	lib/prepare-context.sh \
	's#and ((\.author // "") | ascii_downcase | IN(\$ids\[\])))\] | last#and true)] | last#' \
	test-rc-prepare-conversation.sh

# The marker only counts at the START of a line. rc-render-comment.sh emits it
# that way and GitHub's "Quote reply" indents what it copies, so column 0 is
# what tells a verdict from a quote of one when there is no author to compare
# against. Matching it anywhere in the body -- the shipped state before the fix
# -- costs the whole artifact on that path: the anchor lands on the quote, the
# exclusion then drops that same quote as ours, nothing is left to write, and
# the disclosure that exists to say "your input may be short" goes with it.
#
# Two entries again, and again they fail apart: neutering the anchor closes the
# window, neutering the exclusion drops the quoting reply out of a file that is
# still written. `.*` spans the `split("\n")` rather than spelling it -- `\n` in
# a POSIX BRE is a GNU escape that BSD sed reads as the letter `n`, the same
# portability trap as `\t` described at the top of this file.
check_mutation "RC-039 a verdict is a marker line, not the marker anywhere in the body" \
	lib/prepare-context.sh \
	's#and ((\.body // "") | split("\\n") | any(startswith(\$open)));#and ((.body // "") | contains($open));#' \
	test-rc-prepare-conversation.sh

# GitHub wraps every batch of inline comments in an empty COMMENTED review.
# Those comments are already in the timeline, so keeping the container adds one
# empty "reply" per batch, which Disposition then reads as someone speaking.
check_mutation "RC-215 timeline drops the empty review container" \
	lib/forge/github.sh \
	's#| select((\.body // "") != "" or \.state != "COMMENTED")#| .#' \
	test-rc-forge-adapters.sh

# A `seen=` later than the comment carrying it is refused: a snapshot precedes
# its post, and a later one opens the window past replies nobody has read.
check_mutation "RC-216 seen= is bounded by its comment's created_at" \
	lib/prepare-context.sh \
	's#(\$seen | test(\$re)) and \$seen <= \.created_at#($seen | test($re))#' \
	test-rc-prepare-conversation.sh

# The condensed history is what keeps prior-reviews.txt from growing with every
# round of review; without the cap it is only shorter per entry, still linear
# in history.
check_mutation "RC-217 condensed review history is capped" \
	lib/prepare-context.sh \
	's#utf8bytelength) > \$cap#utf8bytelength) > 1000000#' \
	test-rc-prepare-conversation.sh

# The previous run read every entry up to and including the seen= second, but
# prior-reviews.txt compared inclusively whatever the window, so an entry at
# that second was condensed by neither and re-presented in full as new.
check_mutation "RC-221 history honours the window's strict seen= bound" \
	lib/prepare-context.sh \
	's#if \$strict then \$t > \$cutoff#if $strict then $t >= $cutoff#' \
	test-rc-prepare-conversation.sh

# Answering by editing an earlier comment leaves its created_at outside the
# window, and a window on created_at alone never read the edit.
check_mutation "RC-222 an edit inside the window is a reply" \
	lib/prepare-context.sh \
	's#select(in_window(\.created_at) or (\.edited_at != "" and in_window(\.edited_at)))#select(in_window(.created_at))#' \
	test-rc-prepare-conversation.sh

# The Edited: line is column-0 envelope; a forge time holding a newline would
# write a delimiter of its own there.
check_mutation "RC-223 only an exact-shape edit time reaches the envelope" \
	lib/prepare-context.sh \
	's#if type == "string" and test(\$re) then \. else "" end#.#' \
	test-rc-prepare-conversation.sh

# A reviewer whose findings consolidation folded into another's read
# "Changes | none": its verdict stands on them, but neither table said so.
# Every inline batch on GitHub sits in an empty COMMENTED review; in full they
# were bare headings in every reviewer prompt.
check_mutation "RC-226 an empty COMMENTED container is no review in full" \
	lib/prepare-context.sh \
	's#select(is_new(\.submitted_at) and ((\.body // "") != "" or \.state != "COMMENTED"))#select(is_new(.submitted_at))#' \
	test-rc-prepare-conversation.sh

# Another account's verdict stays up beside this run's (the poster retires only
# its own account's comments): counted unless it opens with the obsolete banner,
# and said on the This run line only as a plain count, never a name.
check_mutation "RC-227 a retired verdict is not counted as still shown" \
	lib/prepare-context.sh \
	's#| test(\$obs) | not)#| true)#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-228 only a positive count of other verdicts is rendered" \
	rc-render-comment.sh \
	's#\[\[ "\$run_other" =~ ^\[1-9\]\[0-9\]{0,5}\$ \]\] || run_other=""#true#' \
	test-rc-render-comment.sh

# A bot that edits its own comment every push was a reply on every re-review,
# and forced a fresh verdict post each time.
check_mutation "RC-229 a bot account's comment is not a reply" \
	lib/prepare-context.sh \
	's#elif \.bot == true then "bot"#elif false then "bot"#' \
	test-rc-prepare-conversation.sh

# A second council account's verdict (CI as a bot, a maintainer re-running
# under their own token) was read as a human reply by the other.
check_mutation "RC-230 any column-0 marker comment is a verdict, not a reply" \
	lib/prepare-context.sh \
	's#| \.kind = (if is_verdict_shape(\$open)$#| .kind = (if false#' \
	test-rc-prepare-conversation.sh

# Only \n was indented: CR, U+2028/2029, NEL, VT or FF carried a forged
# envelope line to column 0.
check_mutation "RC-231 every line separator is indented" \
	lib/prepare-context.sh \
	's#gsub("\\r\\n|\[\\r\\u2028\\u2029\\u0085\\u000b\\u000c\]"; "\\n")#gsub("\\r\\n"; "\\n")#' \
	test-rc-prepare-conversation.sh

# The council's identity: the run's login plus the base's CODEOWNERS users and
# `Council accounts:`. A marker from anyone else is discarded.
check_mutation "RC-241 a CODEOWNERS user on the base is a council account" \
	lib/council-accounts.sh \
	's#\[\[ "\$owner" == \*@\* \]\] && rc_council_add "\$owner"#:#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-266 a CRLF CODEOWNERS still names its last owner on each line" \
	lib/council-accounts.sh \
	'/line="\${line%\$.\\r.}"/d' \
	test-rc-prepare-conversation.sh

check_mutation "RC-242 the Council accounts setting names council accounts" \
	lib/council-accounts.sh \
	's#^\(\t\t\)rc_council_add "\$owner"$#\1:#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-243 only a council account's verdict counts as also shown" \
	lib/prepare-context.sh \
	's#and (\$who | IN(\$ids\[\])) and \$who != \$me#and $who != $me#' \
	test-rc-prepare-conversation.sh

# A verdict split across comments was counted once per part as "still shown".
check_mutation "RC-236 a multi-part verdict from another account counts once" \
	lib/prepare-context.sh \
	's#| capture(" part=(?<p>\[0-9\]+) ") | \.p\] | all(\. == "1")#| capture(" part=(?<p>[0-9]+) ") | .p] | all(true)#' \
	test-rc-prepare-conversation.sh

# The council's own earlier parts sat inside the window beside the anchor and
# were reported as verdicts "left out".
check_mutation "RC-237 the council's own parts are not reported as left out" \
	lib/prepare-context.sh \
	's#and (((\.author // "") | ascii_downcase) != \$window\.who or \.created_at > \$window\.at)#and (.created_at != $window.at or ((.author // "") | ascii_downcase) != $window.who)#' \
	test-rc-prepare-conversation.sh

# A reply posted inside the window is not an edit-only entry, whatever was
# edited later; the comment counts Edited: entries apart from replies.
check_mutation "RC-233 Edited: marks only an edit of a comment from before the window" \
	lib/prepare-context.sh \
	's#| \.edited_at = (if in_window(\.created_at) then "" else \.edited_at end)##' \
	test-rc-prepare-conversation.sh

check_mutation "RC-234 an edited earlier comment is not counted as a reply" \
	rc-render-comment.sh \
	's#run_n=\$((run_n - run_e))#run_n=$((run_n))#' \
	test-rc-render-comment.sh

# A re-review that read no replies rendered exactly like a first review.
check_mutation "RC-235 a quiet re-review says it read no new replies" \
	rc-render-comment.sh \
	's#|| run_replies="no new replies since the previous verdict"#|| true#' \
	test-rc-render-comment.sh

# Adversarial pass (#135): a file path holding a newline put a forged marker
# line at column 0 of an inline comment, dropping a reviewer's reply on that
# file or, from a council account, anchoring the window on it.
check_mutation "RC-244 an inline origin line keeps its path on one line" \
	lib/forge/github.sh \
	's#\.path // "?" | tostring | gsub("\[\\r\\n\\u2028\\u2029\\u0085\\u000b\\u000c\]"; " ")#.path // "?"#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-245 only an issue comment can be a council verdict" \
	lib/prepare-context.sh \
	's#def is_verdict_shape(\$open): (\.channel // "issue") == "issue" and #def is_verdict_shape($open): #' \
	test-rc-prepare-conversation.sh

# The string alone can be quoted in a live verdict; only the banner line the
# poster writes retires one.
check_mutation "RC-246 only the banner line retires a verdict in preparation" \
	lib/prepare-context.sh \
	's#(\.body // "") | gsub("\\r"; "") | split("\\n")\[0\] // "" | test(\$obs) | not#(.body // "") | contains("review-council:obsolete") | not#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-247 a triage skip reason is neutralised before it is printed" \
	rc-render-comment.sh \
	's#| tostring | rc_md_title | gsub#| tostring | gsub#' \
	test-rc-render-comment.sh

check_mutation "RC-248 ignored would-be verdicts are reported on the comment" \
	rc-render-comment.sh \
	's#\[\[ -f "\$session_dir/ignored-verdicts.txt" \]\] && run_ignored=#true || run_ignored=#' \
	test-rc-render-comment.sh

# A hostile thread put 13 MB into pr-conversation.txt and 1.8 MB into
# prior-reviews.txt. The first goes whole into a model prompt.
check_mutation "RC-249 a long reply is cut, keeping its start and end" \
	lib/prepare-context.sh \
	's#+ \$nl + \$tail end;#+ $nl end;#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-250 pr-conversation.txt keeps the newest replies within its budget" \
	lib/prepare-context.sh \
	's#fair_within(65536)#fair_within(1000000000)#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-251 prior-reviews.txt keeps the newest reviews within its budget" \
	lib/prepare-context.sh \
	's#cap_bytes(4096; "\\n    ")#cap_bytes(1000000000; "\\n    ")#' \
	test-rc-prepare-conversation.sh

# What a person would not see on the forge (an HTML comment, an image,
# invisible Unicode) was read whole by the models: an injection channel.
check_mutation "RC-252 someone else's reply is scrubbed before a model reads it" \
	lib/prepare-context.sh \
	's#precut(16000) | rc_md_scrub | gsub#precut(16000) | gsub#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-253 an HTML comment is removed from a reply" \
	jq/md-neutralise.jq \
	's#elif \.cmt then "\[HTML comment removed\]"#elif .cmt then .cmt#' \
	test-rc-jq-programs.sh

check_mutation "RC-254 code spans are kept verbatim when scrubbing" \
	jq/md-neutralise.jq \
	's#elif \.code then \.code#elif .code then (.code | gsub("<[^>]*>"; ""))#' \
	test-rc-jq-programs.sh

check_mutation "RC-255 an HTML block starting with a comment hides what follows, code included" \
	jq/md-neutralise.jq \
	's#elif \$s | test("\\\\A<!--") then "-->"#elif false then "-->"#' \
	test-rc-jq-programs.sh

check_mutation "RC-256 a code span never crosses a line or a table cell" \
	jq/md-neutralise.jq \
	's#\[\^\\\\n|\]\*?(?<!#(?s:.)*?(?<!#' \
	test-rc-jq-programs.sh

check_mutation "RC-257 any well-formed tag is stripped, not only a named list" \
	jq/md-neutralise.jq \
	's#</?(?<tn>\[A-Za-z\]\[A-Za-z0-9-\]\*)(?:" + _rc_scrub_attr#</?(?<tn>(?i:img|svg))(?:" + _rc_scrub_attr#' \
	test-rc-jq-programs.sh

check_mutation "RC-258 link reference definitions are removed" \
	jq/md-neutralise.jq \
	's#else \.text | _rc_scrub_defs$#else .text#' \
	test-rc-jq-programs.sh

check_mutation "RC-259 invisible tag characters are removed" \
	jq/md-neutralise.jq \
	's#\\ufeff\\uffa0󠀀-󠿿\]#\\ufeff\\uffa0]#' \
	test-rc-jq-programs.sh

check_mutation "RC-260 a fence inside an HTML block is raw, not code" \
	jq/md-neutralise.jq \
	's#|ul)(?:\[ \\\\t>\]|/>|\\\\z)") then ""#|ul)(?:[ \\\\t>]|/>|\\\\z)") then null#' \
	test-rc-jq-programs.sh

check_mutation "RC-261 unclosed script or style hides the rest of the reply" \
	jq/md-neutralise.jq \
	's#elif \.cut or \.ucut then "\\u0000"#elif .cut or .ucut then ""#' \
	test-rc-jq-programs.sh

check_mutation "RC-262 a cut middle that can change markup state drops the tail" \
	lib/prepare-context.sh \
	's#(if \$stateful then "" else \.\[length - \$t:\] end)#.[length - $t:]#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-263 every author keeps an equal share of a budget" \
	lib/prepare-context.sh \
	's#group_by(\.value\.author)#group_by(0)#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-264 a reply's cap is measured in bytes after indentation" \
	lib/prepare-context.sh \
	's#cap_bytes(8192; "\\n    ")#cap_bytes(1000000000; "\\n    ")#' \
	test-rc-prepare-conversation.sh

check_mutation "RC-267 a paragraph with an unpaired backtick loses code protection" \
	jq/md-neutralise.jq \
	's#\.string != null)\] | length > 0)#.string != null)] | length > 1000000)#' \
	test-rc-jq-programs.sh

check_mutation "RC-224 the comment's agent table counts merged findings" \
	rc-render-comment.sh \
	's#\[\[ "\$merged" -gt 0 \]\] && out=#[[ "$merged" -lt 0 ]] \&\& out=#' \
	test-rc-render-comment.sh

check_mutation "RC-225 the report's agent table counts merged findings" \
	rc-render-report.sh \
	's#if \[\[ "\$merged_count" -gt 0 \]\]; then#if [[ "$merged_count" -lt 0 ]]; then#' \
	test-rc-render-report.sh

# The renderer's last resort keeps whole lines from the top until the limit is
# reached, and the marker is the last line of the body — so the cut took it.
# Dropping the re-append is the shipped state: the body is still written, still
# fits, and still carries the verdict heading and the finding counts, but no
# listing selects on it. The next run finds no part to update, posts a fresh
# comment beside the orphan, and the pull request accumulates one more on every
# run after that.
check_mutation "RC-041 a cut body keeps its marker" \
	rc-render-comment.sh \
	's/^[[:space:]]*_RC_PART_BODIES=("\${out}\${marker}")$/_RC_PART_BODIES=("$out")/' \
	test-rc-render-comment.sh

# The cut took the disclosure with it for the same reason, and that half is the
# one the ladder's own doctrine calls worse than an overflow error: what is left
# announces a finding count, shows no findings, and says nothing was trimmed, so
# a maintainer cannot tell a cut review from a clean one. Neutering the
# re-append leaves the reserve in place, so the body still fits — it is only
# silent.
check_mutation "RC-041 a cut body keeps its disclosure" \
	rc-render-comment.sh \
	's/^[[:space:]]*out+="\$disc"$/:/' \
	test-rc-render-comment.sh

# Reserving the two before the fill rather than after is what keeps the result
# inside the limit; filling to the whole limit and then appending overshoots by
# their combined length every time. Guarded separately because the two entries
# above pass with the reserve gone: the marker and the disclosure are both still
# there, the body is simply too big.
check_mutation "RC-041 the cut reserves what it re-appends" \
	rc-render-comment.sh \
	's/^[[:space:]]*fill_budget=\$((limit - \$(_rc_bytes "\${disc}\${marker}")))$/fill_budget="$limit"/' \
	test-rc-render-comment.sh

# The GitHub poster decides which comments on a pull request are the council's
# and which part of a chained verdict each one holds, and it decides both by
# reading a marker out of the comment. A finding's evidence is a verbatim quote
# of the source under review, so it is author-controlled text rendered into that
# same comment, and the marker key is public — it ships in every verdict and
# verbatim in references/forge-adapters.md. Every entry below reintroduces one
# way of reading that marker loosely enough for the quote to answer instead.
#
# The failure is never an error. The run reports `posted`, and the pull request
# quietly ends up with a duplicate verdict, an overwritten third-party comment,
# or its fresh verdict folded away as outdated.

# The subject. Matching over the whole body finds the counterfeit in the quoted
# source, because jq's `capture` returns the FIRST match and the real marker is
# the LAST line. Widest of the five: it takes the ordinary single-comment upsert
# down with it, which is what Test 9 reports.
check_mutation "RC-042 marker read from its own line" \
	rc-lib.sh \
	's/^RC_MARKER_LINE_JQ=.*$/RC_MARKER_LINE_JQ=".body"/' \
	test-rc-post-comment-github.sh

# The direction. Scanning back is what makes the real marker win: a counterfeit
# lives in the evidence, and evidence renders ABOVE the marker the renderer
# appends after the footer. Taking the first marker line instead reads the
# forgery — with the subject and both patterns otherwise intact, which is why
# this is guarded apart from the entry above.
check_mutation "RC-042 the last marker line wins" \
	rc-lib.sh \
	's/^\(RC_MARKER_LINE_JQ=.*\)| last)/\1| first)/' \
	test-rc-post-comment-github.sh

# The same two reads, through the GitLab poster: RC_MARKER_LINE_JQ is shared,
# so a defect there lands on both forges and each suite must see it.
check_mutation "RC-042 marker read from its own line (GitLab)" \
	rc-lib.sh \
	's/^RC_MARKER_LINE_JQ=.*$/RC_MARKER_LINE_JQ=".body"/' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-042 the last marker line wins (GitLab)" \
	rc-lib.sh \
	's/^\(RC_MARKER_LINE_JQ=.*\)| last)/\1| first)/' \
	test-rc-post-comment-gitlab.sh

# The selector. "Is this comment part of the verdict for the commit under
# review?" answered by searching the body for `sha=<head>` adopts a PRIOR
# commit's verdict that merely quotes this commit's sha: it is overwritten in
# place with the new verdict instead of being banner-stamped and folded away.
# Distinct symptom — the comment is claimed rather than misread.
check_mutation "RC-042 sha selector tests the marker line" \
	rc-post-comment-github.sh \
	's/^[[:space:]]*| select(\\\$m | startswith.*$/| select(.body | contains(\\"sha=$4\\"))/' \
	test-rc-post-comment-github.sh

# The sweep's half of the same read. Searching the body for the sha makes the
# supersede listing report a counterfeit sha for a comment it just posted, and
# an edited prior verdict as one it has never seen — so the prior verdict is
# never retired and the pull request carries two live verdicts for good. No
# other entry here produces that: the others lose comments, this one keeps one
# too many.
check_mutation "RC-042 supersede sha read off the marker line" \
	rc-post-comment-github.sh \
	's/((\\\$m | capture(\\"\^\${RC_MARKER_OPEN}(?<s>/((.body | capture(\\"sha=(?<s>/' \
	test-rc-post-comment-github.sh

# The field's shape. `sha=` is one space-delimited token and NOT necessarily
# hex: an unresolvable HEAD renders `sha=unknown`. A hex-only class reads
# nothing out of those markers, so every part of a chain falls back to its
# `part=1` default — parts 2..N are re-created as duplicates on every run while
# part 1 is written over whichever comment last landed in that slot. Invisible
# on a hex sha, which is every other test here.
check_mutation "RC-042 marker captures accept a non-hex sha" \
	rc-post-comment-github.sh \
	's/capture(\\"\^\${RC_MARKER_OPEN}\[\^ \]+ part=/capture(\\"^${RC_MARKER_OPEN}[0-9a-fA-F]+ part=/' \
	test-rc-post-comment-github.sh

# --- RC-043: `--scope paths` could not name a file ---------------------------
#
# Six ways to lose the same capability. `--scope paths` was a filter over a git
# diff and nothing more, so it could only ever surface a path that already had
# changes in it: "review this one file" came back "No changes to review" for
# every untracked, ignored, or committed-and-unmodified file in the repository.

# The disk read itself. Without it the scope reverts to diff-only discovery,
# which is the whole defect — every file target that is not already in the diff
# vanishes and the run reports a clean tree.
check_mutation "RC-043 a named file is taken from disk" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*\[\[ -f "\$scope_path" \]\] && changeset_files+=.*$/:/' \
	test-rc-prepare-file-targets.sh

# The split. scope_dir is comma-separated everywhere else; passing it to git as
# one pathspec makes a two-target run match nothing at all — and, because each
# entry is then tested for existence as one glued string, refuses it as a
# missing path rather than reviewing either half.
check_mutation "RC-043 targets split on commas" \
	lib/prepare-changes.sh \
	"s/^[[:space:]]*IFS=',' read -ra scope_paths <<<\"\$scope_dir\"\$/scope_paths=(\"\$scope_dir\")/" \
	test-rc-prepare-file-targets.sh

# The refusal. A path that is neither on disk nor in the changeset was never
# reviewed, and reporting that as "no changes" makes a mistyped target read as a
# clean result — including the subset case, where one good path fills the
# changeset and the mistyped one beside it goes unmentioned.
check_mutation "RC-043 a missing target is refused" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*if \[\[ ${#scope_missing.*$/if false; then/' \
	test-rc-prepare-file-targets.sh

# The filter's match. `$file == $fp*` is a prefix test, so a target of
# `src/fresh.go` also admits `src/fresh.go.bak`: a review that quietly covers a
# file nobody named. Distinct from the entries above — this one adds files
# rather than losing them.
check_mutation "RC-043 path filter matches a path, not a prefix" \
	lib/prepare-target.sh \
	's/if \[\[ "\$file" == "\$fp" \]\]/if [[ "$file" == "$fp"* ]]/' \
	test-rc-prepare-file-targets.sh

# Spec mode's half. collect_specs_in walks directories, so a named spec FILE
# falls straight through it and the run reports "no spec artifacts found" for a
# document sitting right there on disk.
check_mutation "RC-043 spec mode accepts a file target" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*if \[\[ -f "\$dir" \]\]; then$/if false; then/' \
	test-rc-prepare-file-targets.sh

# Mode detection. Classifying the whole branch diff instead of what was named
# dispatches the wrong council at full confidence: one Go file named on a branch
# that otherwise touched only docs is reviewed by the spec personas, with every
# code convention pack unloaded. The review completes and reads as normal.
check_mutation "RC-043 the named target decides the mode" \
	lib/prepare-target.sh \
	's/^[[:space:]]*elif \[\[ -n "\${scope_dir:-}" \]\]; then$/elif false; then/' \
	test-rc-prepare-file-targets.sh

# The same stage's empty case. A scope with no changes leaves blank lines
# behind, and a newline is not the empty string: the no-changes branch is
# skipped, classification counts zero files of either kind, and the run
# resolves to spec mode by falling off the end of a tally that never ran.
check_mutation "RC-043 an empty target diff stays empty" \
	lib/prepare-target.sh \
	's/^[[:space:]]*changeset_for_mode_detection=\$(sed .*$/:/' \
	test-rc-prepare-file-targets.sh

# The normalisation, which lives in the arg parser so that the changeset
# builders and mode detection cannot disagree about what was named. `-e path/`
# and `-f path/` are false for a regular file, so a target carrying a trailing
# slash was refused as "Target not found: <path>" — naming as missing a path
# that is plainly there — and, where only one stage normalised, sent a Go file
# to the spec council.
#
# The loop CONDITION is what gets broken, not the strip inside it: replacing the
# body leaves `while [[ $x == */ ]]; do : ; done` spinning forever, and a
# mutation that hangs takes the whole run with it rather than reporting.
check_mutation "RC-043 a trailing slash is dropped from a target" \
	lib/prepare-args.sh \
	's/^[[:space:]]*while \[\[ "\$scope_entry" == \*\/ \]\]; do$/while false; do/' \
	test-rc-prepare-file-targets.sh

# The blank. `read -ra` keeps an interior empty field, so a doubled comma in a
# generated flag string becomes an entry that exists nowhere and refuses the
# whole run — naming, in the message, nothing at all.
check_mutation "RC-043 an empty entry is dropped, not refused" \
	lib/prepare-args.sh \
	's/^[[:space:]]*\[\[ -z "\$scope_entry" \]\] && continue$/:/' \
	test-rc-prepare-file-targets.sh

# --- RC-044: council selection could narrow past what it can justify ---------
#
# Contextual persona selection is the one feature here whose failures are
# silent by construction. A council that is too small still produces a verdict,
# still renders a report, and still reads as a completed review — the finding
# nobody made is the only evidence, and there is no artifact that shows it. Each
# mutation below removes one of the three properties that keep that from
# happening, and none of them breaks anything a human would notice.

# The floor. A partial install can hold fewer personas than a shape licenses
# dropping, and without this guard a lockfile-only changeset on a two-persona
# host narrows to an empty council: zero reviewers dispatched, zero findings,
# APPROVE.
check_mutation "RC-044 narrowing never empties the council" \
	rc-select-council.sh \
	's/^[[:space:]]*elif \[\[ "\$n_council" -eq 0 \]\]; then$/elif [[ "$n_council" -eq -1 ]]; then/' \
	test-rc-select-council.sh

# The prompt-surface carve-out. In a repository where markdown IS the
# behaviour — agent definitions, skill bodies, phase documents — treating it as
# prose drops the Tester and the Operator from exactly the reviews that change
# how the tool behaves. This module is such a repository, so the mutation would
# degrade the council on its own pull requests first.
check_mutation "RC-044 prose under a prompt surface is not plain prose" \
	rc-select-council.sh \
	"s/if rc_is_prompt_surface \"\$path\" \"\$base\"; then printf 'prompt-doc'; else printf 'doc'; fi/printf 'doc'/" \
	test-rc-select-council.sh

# The third coverage state. Diffing arriving verdicts against the DISCOVERED
# roster rather than the DISPATCHED council reports every deliberate skip as a
# dropped verdict, which inverts the disclosure: a narrowed run reads as a
# broken one, and a reader learns to ignore `missing_verdicts` entirely.
check_mutation "RC-044 a deselected persona is not a missing verdict" \
	rc-verify-evidence.sh \
	's/(\$m\[0\].council \/\/ \$m\[0\].agents \/\/ \[\])/($m[0].agents \/\/ [])/' \
	test-rc-verify-evidence.sh

# --- RC-045: a tracking key that is also a regex -----------------------------
#
# rc_parse_kv interpolates the key it is asked for into an ERE. The skipped
# reviewers line was first written as `Skipped (out of scope):`, whose
# parentheses compiled as a GROUP: the reader searched for `Skipped out of
# scope:`, matched nothing, and fell through to its `none` default. The report
# then stated that no reviewer had been skipped on precisely the runs where two
# had been — the silent full-coverage claim the line exists to prevent, arrived
# at through the disclosure itself. Nothing failed, and no artifact disagreed.
check_mutation "RC-045 the skipped-reviewers key is not read as a regex" \
	rc-render-report.sh \
	's/"Skipped reviewers"/"Skipped (out of scope)"/' \
	test-rc-render-report.sh

# --- RC-046: triage could narrow past "where", into "whether" ----------------
#
# Subsystem triage lets a cheap model move a reviewer between subsystems. The
# three invariants below are the entire reason that is permissible: without
# them the same mechanism removes a lens from the review, silences a subsystem,
# or takes away the reviewer who has to check its own finding's fix. Every one
# of those still produces a verdict, a report and a green pipeline.

# The row. Excluded from every subsystem is not "look elsewhere" — there is no
# elsewhere left. This is the one that turns triage into the whole-changeset
# judgement the design refuses to make.
check_mutation "RC-046 a lens excluded everywhere is restored" \
	rc-apply-triage.sh \
	's/select(.present > 0 and .cut >= .present)/select(false)/' \
	test-rc-apply-triage.sh

# The column. A subsystem is a slice of the changeset; below two reviewers it
# is being skimmed, not reviewed, and shape selection can already have taken it
# to two before triage sees it.
check_mutation "RC-046 a subsystem keeps at least two reviewers" \
	rc-apply-triage.sh \
	's/select(.remaining < 2)/select(false)/' \
	test-rc-apply-triage.sh

# The open finding. On a re-review the agent that filed a finding has to be
# present to judge the fix. Remove it and the finding is neither confirmed nor
# withdrawn — it simply stops being mentioned.
check_mutation "RC-046 a reviewer with an open finding is not routed away" \
	rc-apply-triage.sh \
	's/(\$findings.verified + \$findings.correctable)\[\]/[][]/' \
	test-rc-apply-triage.sh

# Batching triggered on file count while the resource a delegation round spends
# is context bytes. The two do not track each other — measured across 20
# reviews, diff bytes per changed file spanned 0.9 KB to 18.4 KB — so a 44 KB
# changeset was split and a 176 KB one was not.
check_mutation "RC-047 a batch closes on the byte budget" \
	rc-plan-batches.sh \
	's#bytes + fbytes\[i\] > budget || ##' \
	test-rc-plan-batches.sh

# The secondary cap, which bytes cannot express: a rename-only changeset is
# almost no diff and a great many files the reviewer must still open.
check_mutation "RC-047 a batch closes on the file cap" \
	rc-plan-batches.sh \
	's# || count + 1 > cap##' \
	test-rc-plan-batches.sh

# Planning reads the changeset in sorted order, never the order it was written
# in. Every local filesystem hands back creation order and CI's does not, so an
# unsorted rule produces a different split per host over identical inputs —
# which is the same non-reproducibility the byte budget exists to remove.
check_mutation "RC-047 batch composition is host-independent" \
	rc-plan-batches.sh \
	's#^[[:space:]]*LC_ALL=C sort |$#cat |#' \
	test-rc-plan-batches.sh

# Outside git, paths and all review files from disk instead of refusing. Closing
# the gate again brings back the scratch-repo workaround for a lone file.
check_mutation "RC-048 paths scope runs outside git" \
	lib/prepare-repo.sh \
	's/^[[:space:]]*if \[\[ "\$input_type" == "dir_scope" || "\$input_type" == "all" \]\]; then$/if false; then/' \
	test-rc-prepare-no-git.sh

# A named directory outside git classifies by its files. Without this branch it
# falls through to a `git diff` that finds nothing, and auto mode guesses.
check_mutation "RC-048 a non-git directory decides the mode" \
	lib/prepare-target.sh \
	's/^[[:space:]]*elif \$rc_no_git; then$/elif false; then/' \
	test-rc-prepare-no-git.sh

# The warning is the only thing telling the user the review had no diff, base or
# forge behind it.
check_mutation "RC-048 a non-git review warns" \
	lib/prepare-emit.sh \
	's/^[[:space:]]*if \$rc_no_git; then$/if false; then/' \
	test-rc-prepare-no-git.sh

# The file echo is what catches a transposed validator answer. Without it the
# two outcomes are applied to each other's findings and nothing says so.
check_mutation "RC-049 a validator outcome must echo its finding's file" \
	jq/apply-validation.jq \
	's/^[[:space:]]*elif \$e\.file != \$f\.file then {id: \$id, reject: "FILE_MISMATCH"}$/elif false then null/' \
	test-rc-apply-validation.sh

# The --final pass is the only thing that stops a finding the validator never
# answered from sitting pending forever: without it the report cannot tell a
# validated finding from one the gate skipped. (The renderers do not read
# provenance.validator; it is verification.txt that could not tell the two apart.)
check_mutation "RC-049 --final marks unanswered findings UNVALIDATED" \
	jq/apply-validation.jq \
	's/^[[:space:]]*if \$final and (\$f\.provenance\.validator\.result \/\/ null) == null$/if false/' \
	test-rc-apply-validation.sh

# --dispute is how the orchestrator stops a retraction whose evidence does not
# hold up. Without the DISPUTED branch the retraction is applied anyway and the
# finding leaves the report.
check_mutation "RC-050 a disputed retraction is rejected" \
	jq/apply-validation.jq \
	's/^[[:space:]]*elif \$e\.result == "RETRACTED" and any(\$disputed\[\]; \. == \$id)$/elif false/' \
	test-rc-apply-validation.sh

# A mistyped dispute id names no finding. Without the refusal, the retraction it
# was meant to stop goes through and the typo is never reported.
check_mutation "RC-050 an unknown dispute id refuses the pass" \
	rc-apply-validation.sh \
	's/^[[:space:]]*if \[\[ -n "\$unknown_disputes" \]\]; then$/if false; then/' \
	test-rc-apply-validation.sh

# find reads a dash-first start point as part of its expression: a target named
# `-delete` deleted the working directory. The `./-` rewrite in rc_walk_files,
# which every walk outside git goes through, is all that stands between a path
# and an option.
check_mutation "RC-051 a dash-first target never reaches find as an option" \
	lib/prepare-target.sh \
	's|find "\${@/#-/\./-}"|find "$@"|' \
	test-rc-prepare-no-git.sh

# Walking into a vendored tree before dropping it costs a full traversal and
# lets its files outvote the real contents in auto-mode classification.
check_mutation "RC-051 walks outside git prune excluded directories" \
	lib/prepare-target.sh \
	's|-prune \\) -o|-false \\) -o|' \
	test-rc-prepare-no-git.sh

# A target outside the directory the review runs from has every finding
# stripped by evidence verification, so the review reads clean. Without the
# resolution step it is prepared anyway.
check_mutation "RC-051 a target outside the directory is refused" \
	lib/prepare-args.sh \
	's/^[[:space:]]*if \[\[ -e "\$scope_entry" \]\]; then$/if false; then/' \
	test-rc-prepare-no-git.sh

# SKILL.md routes a named directory as `--scope changed --scope paths <dir>`.
# Without the conversion outside git, that refuses and the directory review is
# unreachable from the skill.
check_mutation "RC-052 the skill's directory routing works outside git" \
	lib/prepare-repo.sh \
	's/^[[:space:]]*elif \[\[ "\$input_type" == "auto" && -n "\$scope_dir" \]\]; then$/elif false; then/' \
	test-rc-prepare-no-git.sh

# Outside git there is no ignore list: without the credential filter, a walked
# tree hands .env files and private keys to the reviewers.
check_mutation "RC-052 walked trees outside git drop credential files" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*if \$rc_no_git; then$/if false; then/' \
	test-rc-prepare-no-git.sh

# A named file is a target outside git as inside it. Without the bypass, naming
# a smart-excluded or binary file reviews nothing.
check_mutation "RC-052 a named file outside git skips every exclusion" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*if \$rc_no_git && \[\[ ",\${scope_dir}," == \*",\${file},"\* \]\]; then$/if false; then/' \
	test-rc-prepare-no-git.sh

# --- RC-055: batch artifacts had no named home ------------------------------
#
# Issue #27: six batched runs invented six layouts, because delegate.md named
# `batches.txt` and left the rest unnamed. The convention that fixed it puts a
# round's verdicts at verdicts/batch{N}/{agent}.raw.md, which costs no script
# change ONLY because both discovery globs recurse. Narrowing either one is the
# quiet way to break it: deep mode's own suite would still pass, since a
# maxdepth of 1 and a maxdepth of 2 are the same thing to a single subsystem
# level, and every batch after the first would vanish with nothing said.
check_mutation "RC-055 verdict extraction reaches nested batch rounds" \
	rc-extract-verdict.sh \
	's#find "\$vdir"#find "\$vdir" -maxdepth 1#' \
	test-rc-batch-verdicts.sh

check_mutation "RC-055 verification reaches nested batch rounds" \
	rc-verify-evidence.sh \
	's#find "\$vdir"#find "\$vdir" -maxdepth 1#' \
	test-rc-batch-verdicts.sh

# --- RC-061: mode detection classified a different scope than capture --------
#
# `/review-council HEAD` on a merged Terraform commit stopped with "No spec
# artifacts found": detection had no range branch, read the empty
# `base...HEAD`, found a gitignored spec directory on disk and chose spec mode,
# and spec capture dropped every file the range changed. Each mutation puts
# back one way the two stages disagreed about what is under review.
check_mutation "RC-061 a range classifies its own diff" \
	lib/prepare-target.sh \
	's/^[[:space:]]*elif \[\[ "\$input_type" == "ref_range" \]\]; then$/elif false; then/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 an empty range is not classified by specs on disk" \
	lib/prepare-target.sh \
	's/^[[:space:]]*if \[\[ -z "\$changeset_for_mode_detection" \]\] && \$mode_scope_explicit; then$/if false; then/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 --scope all classifies the whole tree" \
	lib/prepare-target.sh \
	's/^[[:space:]]*elif \[\[ "\$input_type" == "all" \]\] && ! \$rc_no_git; then$/elif false; then/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 detection sees staged changes" \
	lib/prepare-target.sh \
	's/git diff --name-only HEAD/git diff --name-only/g' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 capture keeps staged changes" \
	lib/prepare-changes.sh \
	's/git diff --name-only HEAD/git diff --name-only/g' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 spec capture shares detection's spec definition" \
	lib/prepare-changes.sh \
	's/if rc_is_spec_path "\$file"; then/if [[ "$file" =~ ^(${spec_dir_re})\/ ]]; then/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 changed-but-not-spec is reported as such" \
	lib/prepare-changes.sh \
	's/^[[:space:]]*if \[\[ -z "\$changeset_files" \]\] && grep -q \. <<<"\$changed"; then$/if false; then/' \
	test-rc-prepare-mode-scope.sh

# The range covers the PR branch only: the range and --scope all branches
# carry the same filter line, and a mutation of all three would be caught by
# their own tests rather than the PR's.
check_mutation "RC-061 a PR classifies only its filtered files" \
	lib/prepare-target.sh \
	'/pr_diff_cache:-}" \]\]; then$/,/mode_scope_explicit=true/s/^\([[:space:]]*\)changeset_for_mode_detection=\$(rc_filter_to_scope .*$/\1true/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 a scopeless spec run reviews the changes that chose it" \
	lib/prepare-target.sh \
	's/^[[:space:]]*mode_from_changeset=true$/:/' \
	test-rc-prepare-mode-scope.sh

check_mutation "RC-061 a planning-document name is a spec only as a whole word" \
	lib/prepare-target.sh \
	's#(.|/|\[-_.\])(spec|plan#(spec|plan#' \
	test-rc-prepare-mode-scope.sh

# --- RC-062: a total collection loss read as "reviewers returned nothing" ----
#
# Every reviewer returned a verdict, the orchestrator wrote none of them to
# verdicts/, and extraction's bare nothing_to_do sent the run to a stop with
# the responses still in hand. Each mutation drops one part of the diagnosis.
check_mutation "RC-062 nothing_to_do names the expected council" \
	rc-extract-verdict.sh \
	's/\[\[ -f "\$manifest" \]\] && extra=/false \&\& extra=/' \
	test-rc-extract-verdict.sh

check_mutation "RC-062 expected is the council, not the discovered roster" \
	rc-extract-verdict.sh \
	's#(.council // .agents)#(.agents // .council)#' \
	test-rc-extract-verdict.sh

check_mutation "RC-062 a manifest without council falls back to agents" \
	rc-extract-verdict.sh \
	's#(.council // .agents)#(.council)#' \
	test-rc-extract-verdict.sh

check_mutation "RC-062 a wrong-shaped manifest claims no council" \
	rc-extract-verdict.sh \
	's/if type == "array" and all(type == "string") then/if true then/' \
	test-rc-extract-verdict.sh

check_mutation "RC-062 nothing_to_do says the orchestrator owns the write" \
	rc-extract-verdict.sh \
	's/the orchestrator writes each one/someone writes each one/' \
	test-rc-extract-verdict.sh

# --- RC-063: an explicit range refused for a missing main/master -------------
#
# `HEAD~1..HEAD` in a single-branch clone stopped at preparation with "main and
# master both not found", although a range never diffs against a base branch.
check_mutation "RC-063 a range prepares without main or master" \
	lib/prepare-repo.sh \
	's/^elif \[\[ "\$input_type" == "ref_range" \]\]; then$/elif false; then/' \
	test-rc-prepare-git-edges.sh

check_mutation "RC-063 only a range is labelled as having no base" \
	lib/prepare-emit.sh \
	's/ && "\$input_type" == "ref_range" \]\] && display_base/ ]] \&\& display_base/' \
	test-rc-prepare-git-edges.sh

# --- RC-064: a range value smuggled a git option ------------------------------
#
# `--scope-value --output=<path>` reached `git diff` as an option and overwrote
# the named file with the diff, then reported "No changes to review".
check_mutation "RC-064 a range beginning with - is refused" \
	lib/prepare-args.sh \
	's/if \[\[ "\$scope_value" == -\* \]\]; then/if false; then/' \
	test-rc-prepare-git-edges.sh

# --- RC-065: one reviewer's verdict filed under another's name ---------------
#
# A response written to the wrong reviewer's path passed extraction and
# verification: the misfiled reviewer's coverage vanished, unreported.
check_mutation "RC-065 a block naming another agent is refused" \
	rc-extract-verdict.sh \
	's/if \[\[ "\$claimed" != "\$agent" \]\]; then/if false; then/' \
	test-rc-extract-verdict.sh

# --- RC-067: raw-file inputs that are not a reviewer's verdict ---------------
#
# A stray *.raw.md under verdicts/_meta was extracted as a verdict, a leading
# byte-order mark hid the fence and cost a re-dispatch, and a file named just
# `.raw.md` was told to re-emit as agent ".raw.md".
check_mutation "RC-067 _meta is never searched for verdicts" \
	rc-extract-verdict.sh \
	's# -path "\$vdir/_meta" -prune -o##' \
	test-rc-extract-verdict.sh

check_mutation "RC-067 a leading byte-order mark is dropped" \
	rc-lib.sh \
	's/^[[:space:]]*NR == 1 && index(\$0, ENVIRON\["RC_BOM"\]) == 1 .*$//' \
	test-rc-extract-verdict.sh

check_mutation "RC-067 a nameless raw file is told to move" \
	rc-extract-verdict.sh \
	's/if \[\[ -z "\$agent" \]\]; then/if false; then/' \
	test-rc-extract-verdict.sh

# --- RC-068: a merged duplicate carried one defect's text at another's severity
#
# Two reviewers quoting one line for different defects merged into the first
# finding's text raised to the second's severity.
check_mutation "RC-068 the more severe duplicate survives whole" \
	jq/dedup-findings.jq \
	's#^[[:space:]]*elif sevrank(\$x\.severity) > sevrank(\.\[\$idx\]\.severity) then$#\t  elif false then#' \
	test-rc-jq-programs.sh

check_mutation "RC-068 carried credits never name the survivor's author" \
	jq/dedup-findings.jq \
	's#^\([[:space:]]*\)| map(select(\.agent != \$x\.agent))))$#\1))#' \
	test-rc-jq-programs.sh

# --- RC-132: a folded finding's credit dropped its impact ----------------------
#
# The credit kept angle and recommendation only, so a folded HIGH's stated
# consequence vanished from the report.
check_mutation "RC-132 dedup credit keeps the folded finding's impact" \
	jq/dedup-findings.jq \
	's#^\([[:space:]]*\)+ (if \.impact != null then {impact} else {} end);$#\1+ {};#' \
	test-rc-jq-programs.sh

check_mutation "RC-132 cluster credit keeps the folded finding's impact" \
	jq/consolidate-clusters.jq \
	's#^\([[:space:]]*\)+ (if \.impact != null then {impact} else {} end);$#\1+ {};#' \
	test-rc-jq-programs.sh

# --- RC-069: the correction round moved findings by hand, unchecked ------------
#
# Orchestrators promoted corrected findings by editing findings.json, so a
# corrected quote that still missed the source shipped as verified evidence.
check_mutation "RC-069 a correction is re-checked before it is verified" \
	rc-apply-corrections.sh \
	's/if \[\[ "\$check" == "verified" \]\]; then/if true; then/' \
	test-rc-apply-corrections.sh

check_mutation "RC-069 a correction must name a correctable finding" \
	rc-apply-corrections.sh \
	's/elif (\$ids | index(\$r.id)) == null then/elif false then/' \
	test-rc-apply-corrections.sh

check_mutation "RC-069 promoted findings are deduplicated" \
	rc-apply-corrections.sh \
	's#jq -f "\$(dirname "\$0")/jq/dedup-findings.jq" "\$work/merged.json"#cat "\$work/merged.json"#' \
	test-rc-apply-corrections.sh

check_mutation "RC-069 verification discards a stale correction reply" \
	rc-verify-evidence.sh \
	's# "\$vdir/_meta/corrections.json"##' \
	test-rc-verify-evidence.sh

# --- RC-070: verification died on a manifest extraction had handled ----------
#
# A string `council` or a top-level array aborted rc-verify-evidence.sh one
# stage after rc-extract-verdict.sh had treated the same file as no manifest.
check_mutation "RC-070 a wrong-shaped manifest claims no missing verdicts" \
	rc-verify-evidence.sh \
	's/if (\$c | type) == "array" and (\$c | all(type == "string"))$/if true/' \
	test-rc-verify-evidence.sh

# --- RC-071: a stale GitLab verdict was never retired ------------------------
#
# The GitLab poster took any note containing `review-council:obsolete` as
# already retired, so a verdict quoting the tag in its evidence was never
# bannered — and GitLab cannot hide a note, so it stayed live for good. Only
# the first line decides, as it does for the batch scripts. A retire that
# could not read or rewrite the note was swallowed and still counted.
check_mutation "RC-071 retired means a banner first line, not a substring" \
	rc-post-comment-gitlab.sh \
	's/split("\\n")\[0\] | test(\$re)/test("review-council:obsolete")/' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-071 a failed banner write is not counted as superseded" \
	rc-post-comment-gitlab.sh \
	's/^\([[:space:]]*gl_update "\$id" "\$supersede_file"\)$/\1 || true/' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-071 an unreadable note is not bannered blind" \
	rc-post-comment-gitlab.sh \
	's/old_body=\$(gl_get_body "\$id") || return 1/old_body=$(gl_get_body "$id") || true/' \
	test-rc-post-comment-gitlab.sh

# --- RC-072: GitLab note selection and identity ------------------------------
#
# The GitLab poster's half of RC-042's contract. Each entry removes one of the
# checks that keep its writes on the council's own notes, or keep a listing it
# could not read from passing as "nothing posted yet".
check_mutation "RC-072 GitLab listings require the viewer as author" \
	rc-post-comment-gitlab.sh \
	's/select(.author.id == \\\$viewer and /select(/g' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-072 the GitLab sweep skips the notes it just created" \
	rc-post-comment-gitlab.sh \
	'/\[\[ -n "\${created_ids\[\$id\]:-}" \]\] && continue/d' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-072 the GitLab viewer id must be a positive integer" \
	rc-post-comment-gitlab.sh \
	's/^if \[\[ ! "\$viewer_id" =~ \^\[1-9\]\[0-9\]\*\$ \]\]; then$/if false; then/' \
	test-rc-post-comment-gitlab.sh

check_mutation "RC-072 a notes page that is not an array is an error" \
	rc-post-comment-gitlab.sh \
	's/if length > 0 and all(.\[\]; type == "array")/if length > 0/' \
	test-rc-post-comment-gitlab.sh

# --- RC-073: the GitLab poster asks the credential gate first ----------------
#
# glab sends its stored token to any host it is pointed at. The poster must
# not contact the recorded host until rc_forge_glab_admits has passed it.
check_mutation "RC-073 the GitLab poster refuses a host glab is not logged in to" \
	rc-post-comment-gitlab.sh \
	's/^if ! rc_forge_glab_admits /if false \&\& ! rc_forge_glab_admits /' \
	test-rc-post-comment-gitlab.sh

# --- RC-074: GitHub list calls read only their first page --------------------
#
# `gh api` returns one page of a list endpoint unless told to paginate. The
# council read a 110-comment PR as its oldest 30, and the poster, past 100
# comments, neither retired old verdicts nor found its own to update.
check_mutation "RC-074 the adapter reads every page of a list" \
	lib/forge/github.sh \
	's/ --paginate --slurp 2>\/dev\/null)/ 2>\/dev\/null)/' \
	test-rc-forge-adapters.sh

check_mutation "RC-074 the poster reads every page of the timeline" \
	rc-post-comment-github.sh \
	's/ --paginate --slurp) || return 1$/) || return 1/' \
	test-rc-post-comment-github.sh

check_mutation "RC-074 the poster refuses a page that is not an array" \
	rc-post-comment-github.sh \
	's/ and all(\.\[0\]\[\]; type == "array")//' \
	test-rc-post-comment-github.sh

check_mutation "RC-074 the adapter refuses a page that is not an array" \
	lib/forge/github.sh \
	's/ and all(\.\[0\]\[\]; type == "array")//' \
	test-rc-forge-adapters.sh

# --- RC-075: a re-review rendered without its Disposition phase --------------
#
# Disposition was an instruction only; a standard re-review skipped it and
# posted anyway. The render refuses until disposition.txt exists. The gate
# lives in rc-lib.sh so the report shares it.
check_mutation "RC-075 rendering refuses a re-review that skipped Disposition" \
	rc-lib.sh \
	's/^[[:space:]]*\[\[ -f "\$sdir\/pr-conversation.txt" || -f "\$sdir\/prior-settlements.txt" \]\] || needed=false$/needed=false/' \
	test-rc-render-comment.sh

# --- RC-076: committed symlinks reached reviewers live -----------------------
#
# A PR adding a link to a host file was put in front of every reviewer, and
# nothing flagged it. The check files an escaping link as a HIGH no LLM phase
# can revise; the GitHub checkout writes links as inert files.
check_mutation "RC-076 an absolute symlink target escapes" \
	lib/symlinks.sh \
	's/\[\[ "\$target" == \/\* || /[[ /' \
	test-rc-symlinks-lib.sh

check_mutation "RC-076 the script finding survives a diff-only review root" \
	rc-verify-evidence.sh \
	's/^\([[:space:]]*\)if \[\[ "\$origin" == "SCRIPT" \]\]; then$/\1if false; then/' \
	test-rc-verify-evidence.sh

check_mutation "RC-076 the script verdict is admitted from the top level only" \
	rc-verify-evidence.sh \
	's/find "\$vdir" -name .divisor-\*\.json. -type f/find "$vdir" \\( -name "divisor-*.json" -o -name "rc-check-symlinks.json" \\) -type f/' \
	test-rc-verify-evidence.sh

check_mutation "RC-076 dedup never merges a script finding" \
	jq/dedup-findings.jq \
	's/^\([[:space:]]*\)if (\$x | script) then/\1if false then/' \
	test-rc-jq-programs.sh

check_mutation "RC-076 no cluster takes a script finding as a member" \
	jq/consolidate-clusters.jq \
	's/select((script | not) and (\$m | names(\$f)))/select($m | names($f))/' \
	test-rc-jq-programs.sh

check_mutation "RC-076 extraction refuses the script's reserved name" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if \[\[ "\$agent" == "\$RC_SCRIPT_AGENT" \]\]; then$/\1if false; then/' \
	test-rc-extract-verdict.sh

check_mutation "RC-076 the GitHub checkout writes links as files" \
	rc-clone-target.sh \
	's/ config core\.symlinks false / config core.symlinks true /' \
	test-rc-clone-target.sh

check_mutation "RC-076 a surviving link fails closed" \
	rc-clone-target.sh \
	's/^\([[:space:]]*\)\[\[ -n "\$live_links" \]\]; then$/\1false; then/' \
	test-rc-clone-target.sh

check_mutation "RC-076 an escaping tracked link refuses in-place review" \
	rc-clone-target.sh \
	's/^\([[:space:]]*\)if inplace_link_escapes; then$/\1if false; then/' \
	test-rc-clone-target.sh

# --- RC-077: the council verdict was the model's to write --------------------
#
# verdict.txt is a function of the verified severities, but the model decided
# it and the renderers printed whatever it said.
check_mutation "RC-077 a verified HIGH blocks" \
	rc-lib.sh \
	's/any(\$s\[\]; \. == "CRITICAL" or \. == "HIGH")/any($s[]; . == "CRITICAL")/' \
	test-rc-decide-verdict.sh

check_mutation "RC-077 the comment refuses a verdict the findings do not decide" \
	rc-lib.sh \
	's/^[[:space:]]*\[\[ "\$have" == "\$want" \]\] && return 0$/return 0/' \
	test-rc-render-comment.sh

# --- RC-078: symlinks judged from the diff alone ------------------------------
#
# A pure rename (similarity 100%) carries no mode or target in the diff, and a
# new link can escape only by chaining through a link already on the base; both
# merged with no finding. The check now judges changes against every link in
# the head tree (head-links.json) and reports an untouched link a change makes
# escape. A forge that cannot list the tree whole is disclosed, not trusted.
check_mutation "RC-078 a pure rename is judged from the head tree's list" \
	rc-check-symlinks.sh \
	's/print "R" moved$/moved = moved/' \
	test-rc-check-symlinks.sh

check_mutation "RC-078 the map is seeded from the head tree's list" \
	rc-check-symlinks.sh \
	's/^\([[:space:]]*\)rc_symlink_map_add "\${head_paths\[h\]}" "\${head_targets\[h\]}"$/\1:/' \
	test-rc-check-symlinks.sh

check_mutation "RC-078 an untouched link a change makes escape is reported" \
	rc-check-symlinks.sh \
	's/^\([[:space:]]*\)\[\[ -n "\$via" \]\] || continue$/\1continue/' \
	test-rc-check-symlinks.sh

check_mutation "RC-078 a missing list is disclosed" \
	rc-check-symlinks.sh \
	's/^\([[:space:]]*\)if \[\[ "\$head_links" == unavailable \]\]; then$/\1if false; then/' \
	test-rc-check-symlinks.sh

check_mutation "RC-078 an unknown target escapes" \
	lib/symlinks.sh \
	's/_RC_SYMLINK_MAP\["p:\$1"\]=\/$/_RC_SYMLINK_MAP["p:$1"]=./' \
	test-rc-symlinks-lib.sh

check_mutation "RC-078 the walk names the changed link it follows" \
	lib/symlinks.sh \
	's/^\([[:space:]]*\)_rc_symlink_followed_changed="\$cur"$/\1:/' \
	test-rc-symlinks-lib.sh

check_mutation "RC-078 GitHub refuses a truncated tree" \
	lib/forge/github.sh \
	's/ and \.truncated == false and / and true and /' \
	test-rc-forge-adapters.sh

check_mutation "RC-078 GitHub refuses a list over the cap" \
	lib/forge/github.sh \
	's/| if length <= \$max then \.\[\] else error("over the cap") end/| .[]/' \
	test-rc-forge-adapters.sh

check_mutation "RC-078 GitLab refuses a list over the cap" \
	lib/forge/gitlab.sh \
	's/| if length <= \$max then \.\[\] else error("over the cap") end/| .[]/' \
	test-rc-forge-adapters.sh

check_mutation "RC-078 GitLab nulls a target holding NUL" \
	lib/forge/gitlab.sh \
	's/if \$fetched and (\$target | explode | all(\. != 0)) then/if $fetched then/' \
	test-rc-forge-adapters.sh

check_mutation "RC-078 a local review lists the index" \
	lib/prepare-links.sh \
	's/^\([[:space:]]*\)head_links_json=\$(rc_index_links) || head_links_json=""$/\1head_links_json=""/' \
	test-rc-prepare-git-edges.sh

# --- RC-079: concurrent GitHub reviews shared one tree ------------------------
#
# Every review of a repository fetched into the shared cache clone and checked
# out FETCH_HEAD there; a second review moved the first one's files mid-review
# (seen live: a false-clean review). Each review now gets its own worktree at
# its own pinned commit.
check_mutation "RC-079 each GitHub review gets its own tree" \
	rc-clone-target.sh \
	'/ worktree add -q --detach /,/^[[:space:]]*review_root="\$run_tree"$/ s/^\([[:space:]]*\)review_root="\$run_tree"$/\1review_root="$dest"/' \
	test-rc-clone-target.sh

check_mutation "RC-079 the head is fetched into the pull request's own ref" \
	rc-clone-target.sh \
	's/ fetch origin "+\${head_ref}:\${pr_ref}" / fetch origin "${head_ref}" /' \
	test-rc-clone-target.sh

check_mutation "RC-079 --head-sha pins the GitHub tree" \
	rc-clone-target.sh \
	's/^\([[:space:]]*\)if \[\[ -n "\$head_sha" \]\]; then$/\1if false; then/' \
	test-rc-clone-target.sh

check_mutation "RC-079 a pruned GitHub tree's worktree metadata is pruned" \
	rc-clone-target.sh \
	's/^\([[:space:]]*\)if \[\[ "\$stale_name" == github@\* \]\]; then$/\1if false; then/' \
	test-rc-clone-target.sh

# --- RC-080: two runs of one project shared a session directory -------------
#
# The session directory was named to the second and created non-exclusively,
# so two preparations started together wrote into one session (seen live: the
# second PR's orchestrator found the first PR's metadata). It is now created
# exclusively with mktemp.
check_mutation "RC-080 a same-second preparation gets its own session directory" \
	lib/prepare-repo.sh \
	's|mktemp -d "\${project_dir}/\${run_id}-XXXXXX"|mkdir -p "${project_dir}/${run_id}" \&\& echo "${project_dir}/${run_id}"|' \
	test-rc-prepare-session-cache.sh

# --- RC-081: a re-review rendering identical text edited nothing -------------
#
# The poster upserts a same-sha verdict only when the body differs, so a forced
# re-review with unchanged findings left the comment untouched and the batch
# driver reported it as never posted. The marker now carries the session id.
check_mutation "RC-081 every part's marker carries the run that rendered it" \
	rc-render-comment.sh \
	's|of=\${2}\${seen}\${run} -->|of=${2}${seen} -->|' \
	test-rc-render-comment.sh

# --- RC-082..RC-089: the change never configures its own review (#75) --------
#
# Inside git the configuration used to be read off disk, which in every
# in-place scope is the head of the change, so a change could write the block,
# the Constitution or the packs that governed its own review. They are now read
# from a base revision the change cannot write. Each guard below puts back one
# way of letting the change reach its own configuration.
#
# No guard exists for the reader's object-identity check (the one tying the
# object `rev-parse` names to the entry `ls-tree` vouches for). Removing it
# alone is not caught, because `cat-file blob` already refuses a tree and so
# covers the same case; a guard would only pass by also breaking `cat-file`.
check_mutation "RC-082 inside git, config is read from a revision, not disk" \
	lib/prepare-config.sh \
	's|^if \$rc_no_git; then$|if true; then|' \
	test-rc-prepare-config-source.sh

check_mutation "RC-083 an in-place PR reads the PR base" \
	lib/prepare-config.sh \
	's|^\([[:space:]]*\)if \[\[ "\${clone_status:-}" == "in_place" \]\]; then$|\1if false; then|' \
	test-rc-prepare-config-source.sh

check_mutation "RC-084 a '..' Constitution segment is refused" \
	lib/prepare-config.sh \
	's|^\([[:space:]]*\)elif \[\[ "/\${constitution_path}/" == \*/\.\./\* \]\]; then$|\1elif false; then|' \
	test-rc-prepare-config-source.sh

check_mutation "RC-085 an absolute Constitution path is refused" \
	lib/prepare-config.sh \
	's|^\([[:space:]]*\)if \[\[ "\$constitution_value" == /\* \]\]; then$|\1if false; then|' \
	test-rc-prepare-config-source.sh

check_mutation "RC-086 a symlink at the source is not read" \
	lib/prepare-config.sh \
	's#^\([[:space:]]*\)\[\[ "\$mode" == 100644 || "\$mode" == 100755 \]\] || return 1$#\1:#' \
	test-rc-prepare-config-source.sh

# Listing a path because its bytes differ, not because the changeset names it:
# under --scope all and --scope paths the changeset is every file in the tree.
check_mutation "RC-087 changed-config listing compares content" \
	lib/prepare-config.sh \
	's|^\([[:space:]]*\)if rc_config_differs "\$rel_path" "\${config_cand_what\[\$i\]}"; then$|\1if true; then|' \
	test-rc-prepare-config-source.sh

# The same symlink test also sits in the worktree branch of rc_config_read, so
# the expression is addressed to rc_config_head_read to match one line only.
check_mutation "RC-088 the head-side read refuses symlinks" \
	lib/prepare-config.sh \
	'/^rc_config_head_read() {/,/^}$/s#^\([[:space:]]*\)\[\[ -f "\$path" && ! -L "\$path" \]\] || return 1$#\1[[ -f "$path" ]] || return 1#' \
	test-rc-prepare-config-source.sh

check_mutation "RC-089 the report names configuration the change modified" \
	rc-render-report.sh \
	's|^\([[:space:]]*\)if \[\[ -n "\$config_changed" && "\$config_changed" != "none" \]\]; then$|\1if false; then|' \
	test-rc-render-report.sh

# A pull request reviewed in a clone took its configuration from the directory
# the run started in: none at all outside a checkout, another project's in one.
# It is read from the pull request's own base, in its clone.
check_mutation "RC-238 a cloned pull request reads its configuration from its base" \
	lib/prepare-config.sh \
	's#git -C "\$config_clone_top" merge-base --is-ancestor "\$forge_base_sha" HEAD 2>/dev/null; then#false; then#' \
	test-rc-prepare-config-source.sh

# The clone is blobless, so a file only the base holds is fetched when read:
# on a private repository, without gh's credentials every read came back empty.
check_mutation "RC-240 configuration reads from the clone carry its network environment" \
	lib/prepare-config.sh \
	's#config_git=(rc_timeout 60 "\${RC_GIT_NO_PROMPT\[@\]}" \${RC_GIT_GH_AUTH\[@\]+"\${RC_GIT_GH_AUTH\[@\]}"} git -C "\$config_clone_top")#config_git=(git -C "$config_clone_top")#' \
	test-rc-prepare-config-source.sh

check_mutation "RC-239 only a checkout of the same project stands in for the clone" \
	lib/prepare-config.sh \
	's#"\${rc_remote_path,,}" == "\${forge_owner,,}/\${forge_repo,,}" \]\]; then#true ]]; then#' \
	test-rc-prepare-config-source.sh

# In place matched the PR's bare head branch name, so a fork PR from main, or a
# local branch behind the PR, had reviewers read the operator's tree (#63).
check_mutation "RC-090 in place only at the PR head commit" \
	rc-clone-target.sh \
	's/ && \[\[ "\$cur_commit" == "\$head_sha" \]\]//' \
	test-rc-clone-target.sh

# A previous run's findings.json survived every nothing_to_do exit, so the
# renderers and rc-decide-verdict.sh reported its findings as this run's (#55).
check_mutation "RC-094 verification moves a stale findings.json aside" \
	rc-verify-evidence.sh \
	's|^\([[:space:]]*\)mv -f "\$findings_file" "\$findings_file\.stale"$|\1:|' \
	test-rc-verify-evidence.sh

# -e is false for a dangling link: without -L it stays put and the findings.json
# write follows it out of the session directory.
check_mutation "RC-095 a dangling findings.json symlink is moved aside too" \
	rc-verify-evidence.sh \
	's/ || -L "\$findings_file"//' \
	test-rc-verify-evidence.sh

# --- #53: Disposition's edits to findings.json, checked by script ------------
#
# The subagent reads replies the PR author writes and edits findings.json; the
# verdict depends only on severities left in verified. One injected reply that
# moved a HIGH to stripped flipped REQUEST CHANGES to APPROVE.
check_mutation "RC-097 the Disposition check refuses a resolved HIGH" \
	jq/check-disposition.jq \
	's/\$act == "resolved" and \$o\.severity != "MEDIUM"/false/' \
	test-rc-check-disposition.sh

check_mutation "RC-099 a broken Disposition rule restores the snapshot" \
	rc-check-disposition.sh \
	's|^\([[:space:]]*\)mv -f "\$restore" "\$findings"$|\1:|' \
	test-rc-check-disposition.sh

check_mutation "RC-100 rendering refuses findings.json changed since the Disposition check" \
	rc-lib.sh \
	'/^rc_disposition_gate() {/,/^}$/s/^\([[:space:]]*\)\[\[ "\$have" == "\$want" \]\] && return 0$/\1return 0/' \
	test-rc-render-comment.sh

# The orchestrator sets REVIEW_COUNCIL_ALLOW_POST, so that gate alone let a run
# post although the user never asked to (#56). The intent session.txt records
# is the user's; opening it unconditionally posts on `Post intent: no`. The
# function is shared, so one suite proves it for both posters.
check_mutation "RC-091 --send requires the user's recorded post intent" \
	rc-render-comment.sh \
	's/^\([[:space:]]*\)\[\[ "\$intent" == "yes" \]\] && return 0$/\1return 0/' \
	test-rc-post-comment-github.sh

# --- #54: the evidence scripts checked against the caller's directory --------
#
# The review root defaulted to `.`, so an orchestrator that forgot to pass it
# had quotes checked against whatever tree it stood in, and the run reported ok.
# The recorded root replaces that default; with no root from any source the
# scripts refuse, and the refusal precedes the cd because `cd ""` succeeds and
# stays put.
check_mutation "RC-102 verification falls back to session.txt's Review root" \
	rc-verify-evidence.sh \
	's|\$(rc_parse_kv "\$session_dir/session.txt" "Review root")|.|' \
	test-rc-verify-evidence.sh

check_mutation "RC-102 the correction round falls back to session.txt's Review root" \
	rc-apply-corrections.sh \
	's|\$(rc_parse_kv "\$session_dir/session.txt" "Review root")|.|' \
	test-rc-apply-corrections.sh

check_mutation "RC-103 verification refuses with no review root" \
	rc-verify-evidence.sh \
	's#^\[\[ -n "\$review_root" \]\] || {$#true || {#' \
	test-rc-verify-evidence.sh

check_mutation "RC-103 the correction round refuses with no review root" \
	rc-apply-corrections.sh \
	's#^\[\[ -n "\$review_root" \]\] || {$#true || {#' \
	test-rc-apply-corrections.sh

# findings.json is assembled in a temp file and renamed into place; a redirect
# straight onto it truncates it before jq runs, so a jq that dies leaves a
# partial file for the verdict script and renderers to trust (#82).
check_mutation "RC-106 findings.json is written directly, not renamed into place" \
	rc-verify-evidence.sh \
	's|>"\$findings_tmp"$|>"\$findings_file"|;s|^mv -f "\$findings_tmp" "\$findings_file"$|:|' \
	test-rc-verify-evidence.sh

# Same defect in the validation gate: its write replaces the findings the
# verdict script and renderers trust, so a jq that dies must leave them as they
# were (#82).
check_mutation "RC-107 validated findings are written directly, not renamed into place" \
	rc-apply-validation.sh \
	's|>"\$findings_tmp"$|>"\$findings"|;s|^mv -f "\$findings_tmp" "\$findings"$|:|' \
	test-rc-apply-validation.sh

# A GitHub cache entry was reused without looking at its origin, so an entry
# filed by another repository (or hand-placed) had the pull request fetched from
# the wrong repository and the run still reported ok (#64). Taking the exact-URL
# arm as always true removes the whole origin comparison and reuses every entry.
check_mutation "RC-108 cache entry reused without checking its origin" \
	rc-clone-target.sh \
	's#^\([[:space:]]*\)if \[\[ "\$entry_origin" == "\$clone_url" \]\] ||$#\1if true ||#' \
	test-rc-clone-target.sh

# GitHub owner and repo names may hold `-`, so the old `-` join filed a-b/c and
# a/b-c under one entry and the second run fetched its pull request from the
# first's repository (#64). Reverting the join to `-` renames every entry and
# fails nearly every assertion on a hard-coded path, which proves nothing about
# the collision. This keeps the `+` layout but folds `-` into `+` in the owner
# and repo, so both names land on github.com+a+b+c, as they did under `-`.
check_mutation "RC-109 cache key folds hyphens, so a-b/c and a/b-c share an entry" \
	rc-clone-target.sh \
	's#^dest="\${cache_root}/\${host_slug}+\${owner//\\//+}+\${repo}"$#dest="${cache_root}/${host_slug}+${owner//[\\/-]/+}+${repo//-/+}"#' \
	test-rc-clone-target.sh

# The seed wrote each persona's tier label, which every header then printed as
# the model used on runs that never requested one (#59). Seeding a tier as the
# request again must fail the seed's own assertions.
check_mutation "RC-110 models.json seeded with a tier label instead of host default" \
	rc-select-council.sh \
	's#{requested: "host default", reported: \[\]}#{requested: "Capable tier", reported: []}#' \
	test-rc-select-council.sh

# Model IDs and role names reach the header only through the allow-list; any
# string passing makes a hostile ID (markdown, a newline, a link) render.
check_mutation "RC-111 provenance prints IDs without the allow-list" \
	lib/render-provenance.sh \
	's#def allowed: type == "string" and test([^)]*);#def allowed: type == "string";#' \
	test-rc-render-comment.sh

# Deep mode and retries report the same model more than once; without the
# membership test each report is appended again.
check_mutation "RC-112 reported models are appended without deduplication" \
	rc-extract-verdict.sh \
	's#| if any(\.\[\]; \. == \$r\.model) then \. else#| if false then . else#' \
	test-rc-extract-verdict.sh

# Roles are printed outside a code span, so they get a tighter class than IDs;
# widening it back lets @org/team, a URL or _a_ reach the header.
check_mutation "RC-124 provenance checks roles against the general ID class" \
	lib/render-provenance.sh \
	's#def allowed_role: type == "string" and test([^)]*);#def allowed_role: allowed;#' \
	test-rc-render-comment.sh

# The Rules line reads only "Constitution path:", which prepare writes for an
# accepted constitution alone. Falling back to the "Constitution:" line prints
# the session path, and for a refusal publishes the refusal text (#79).
check_mutation "RC-125 provenance reads the constitution from the Constitution line" \
	lib/render-provenance.sh \
	's#rc_parse_kv "\$session_txt" "Constitution path")#rc_parse_kv "$session_txt" "Constitution")#' \
	test-rc-render-comment.sh

# A Base SHA that is not 40 hex characters is either absent or not a commit, so
# the header leaves it out (#79). Without the check, junk from session.txt is
# printed as the reviewed base.
check_mutation "RC-114 Base SHA printed without validation" \
	lib/render-provenance.sh \
	's#^\([[:space:]]*\)\[\[ "\$base_sha" =~ .*#\1:#' \
	test-rc-render-comment.sh

# The branch name comes from the forge or the change; printed raw, a backtick
# in it closes the span and the rest renders as markup (#79).
check_mutation "RC-115 base branch printed raw instead of a sized code span" \
	lib/render-provenance.sh \
	's#base_span=\$(rc_md_code_span "\$base")#base_span="$base"#' \
	test-rc-render-comment.sh

# A pull request's diff is the forge's, so its base is the forge's merge-base;
# the one prepare-config.sh resolved belongs to the invoking checkout, which
# for a clone is not the PR's at all (#79).
check_mutation "RC-116 Base SHA of a forge diff taken from the local checkout" \
	lib/prepare-emit.sh \
	's#^\([[:space:]]*\)base_sha="\$forge_base_sha"$#\1base_sha="$config_rev"#' \
	test-rc-prepare-config-source.sh

# GitHub's compare answer goes into session.txt; anything but a full commit id
# must be dropped, not passed on (#79). This pins the adapter's own contract:
# prepare-target.sh re-validates the value, so only the adapter suite kills it.
check_mutation "RC-122 GitHub merge-base returned without validation" \
	lib/forge/github.sh \
	's#^\([[:space:]]*\)\[\[ "\$merge_base" =~ .*#\1:#' \
	test-rc-forge-adapters.sh

# GitLab's diff_refs are taken at one head; paired with a newer head they name
# a base that diff was never cut from (#79).
check_mutation "RC-123 GitLab diff base used for a different head" \
	lib/forge/gitlab.sh \
	's# && "\$RC_FORGE_GL_DIFF_HEAD" == "\$head_sha" \]\]# ]]#' \
	test-rc-forge-adapters.sh

# Batches and retries run the extractor more than once; a later run that found
# the validator must not overwrite a recorded `minimal`, or the header hides
# the blocks only the jq fallback checked (#70).
check_mutation "RC-117 schema-validation.txt overwritten instead of worst-of" \
	rc-extract-verdict.sh \
	's#^\([[:space:]]*\)if \[\[ "\$recorded_validation" != "minimal" \]\]; then$#\1if true; then#' \
	test-rc-extract-verdict.sh

# The fallback must be disclosed as what it is (#70).
check_mutation "RC-118 the jq fallback reported as full validation" \
	rc-extract-verdict.sh \
	's#^\([[:space:]]*\)schema_validation="minimal"$#\1schema_validation="full"#' \
	test-rc-extract-verdict.sh

# A dispatched reviewer that returned nothing must cap APPROVE; without the
# cap a hole in the council reads as a clean pass (#57).
check_mutation "RC-119 missing verdicts no longer cap APPROVE" \
	rc-lib.sh \
	's# or \$missing > 0 then# then#' \
	test-rc-decide-verdict.sh

# The comment's table is built from the verdicts that arrived; a silent
# reviewer needs its own row or the table reads as a full council (#57).
check_mutation "RC-120 the reviewer table drops No-verdict rows" \
	rc-render-comment.sh \
	's#^\([[:space:]]*\)agent_rows+=.* No verdict | - |.*#\1:#' \
	test-rc-render-comment.sh

# A HIGH or CRITICAL finding with no `impact` was accepted, so "this is scope
# creep" passed as its own justification. The mutant drops the jq fallback's
# conditional; the suite's jq-path cases are what must notice.
check_mutation "RC-126 HIGH or CRITICAL accepted without an impact" \
	rc-extract-verdict.sh \
	's/(((\.severity | oneof(\$impactsevs)) | not) or (\.impact | nonempty_string)) and/true and/' \
	test-rc-extract-verdict.sh

# A validator correction raised a MEDIUM to HIGH with no impact, and the finding
# rendered as blocking with no Impact line. The mutant drops the rule that a
# correction leaving a finding HIGH or CRITICAL must end up with an impact.
check_mutation "RC-130 a correction raises to HIGH without an impact" \
	jq/apply-validation.jq \
	's#and ((\$c\.impact // \$f\.impact // null) | nonblank | not));$#and false);#' \
	test-rc-apply-validation.sh

# An impact-only correction rewrote a finding's impact, though a wrong impact
# is downgraded, not rewritten. The mutant drops the rule that a corrected
# impact needs a severity correction into HIGH or CRITICAL.
check_mutation "RC-131 a corrected impact without a raise to HIGH" \
	jq/apply-validation.jq \
	's#^\([[:space:]]*\)or ((\$c | has("impact")) and .*$#\1or false#' \
	test-rc-apply-validation.sh

# A validator severity correction left no calibration record, so
# verification.txt's SEVERITY CALIBRATION section had nothing to be written
# from. The mutant drops the append.
check_mutation "RC-133 a severity correction is not recorded in calibrated_from" \
	jq/apply-validation.jq \
	's/^\([[:space:]]*\)then \.provenance\.calibrated_from += .*$/\1then ./' \
	test-rc-apply-validation.sh

# A correction that echoed the finding's own level was recorded as a calibration.
check_mutation "RC-133 an unchanged severity is recorded as a calibration" \
	jq/apply-validation.jq \
	's/ and \$e\.corrections\.severity != \$f\.severity$//' \
	test-rc-apply-validation.sh

# Rule 1 of jq/md-neutralise.jq: raw HTML in reviewer prose would let a
# reviewer close the comment's <details> or hide the rest of it. The "&" in
# the replacement text is not in the sed pattern, so it needs no escaping.
check_mutation "RC-136 reviewer prose can carry raw HTML" \
	jq/md-neutralise.jq \
	's/_rc_md_replace("<"; "&lt;")/./' \
	test-rc-jq-programs.sh

# Rule 2: a mention in reviewer prose pings from the bot account.
check_mutation "RC-137 reviewer prose can ping people" \
	jq/md-neutralise.jq \
	's/then _rc_md_mentions else \. end/then . else . end/' \
	test-rc-jq-programs.sh

# Rule 5 at its call site: the title is printed on the bullet's own line.
check_mutation "RC-138 a finding title can span lines" \
	lib/render-findings.sh \
	's/\.\[2\] |= rc_md_title/.[2] |= rc_md_neutralise/' \
	test-rc-render-comment.sh

# The change author names a finding's file: printed raw in a code span, a
# backtick in the path closes it and the rest renders live.
check_mutation "RC-140 a file path prints as a raw code span" \
	lib/render-findings.sh \
	's/\.\[9\] |= rc_md_code/.[9] |= ("`" + . + "`")/' \
	test-rc-render-comment.sh

# Unencoded, a space, ")" or "<" in the path ends the deep-link URL.
check_mutation "RC-141 a file path reaches the link URL unencoded" \
	lib/render-findings.sh \
	's/split("\/") | map(@uri) | join("\/")/./' \
	test-rc-post-comment-github.sh

# The council version line is posted to a public comment, and the stamp sits in
# an install anyone can edit: without the shape check its text is printed raw
# (#89).
check_mutation "RC-151 council version printed without the shape check" \
	lib/council-version.sh \
	's#if \[\[ ${\#stamp} -gt 64 || ! "\$stamp" =~ \$re || "\$stamp" == "0.0.0" \]\]; then#if [[ -z "$stamp" ]]; then#' \
	test-rc-render-comment.sh

# Truncating the read is not a length check: the first 64 bytes of a longer
# line can be a valid version on their own (#89).
check_mutation "RC-152 council version stamp read without the length cap" \
	lib/council-version.sh \
	's#if \[\[ ${\#stamp} -gt 64 || #if [[ #' \
	test-rc-render-comment.sh

# An install from main between releases carries X.Y.Z+dev; shown as the
# release it follows, a stale main install is indistinguishable from it (#89).
check_mutation "RC-153 a development stamp is shown as the release it follows" \
	lib/council-version.sh \
	's#"unreleased, after v${stamp%+dev}"#"v${stamp%+dev}"#' \
	test-rc-render-comment.sh

# --- #52: the per-agent verdict map, derived by script ----------------------
#
# After rc-verify-evidence.sh built .verdicts, its rules were hand-edits from
# prose, and both renderers print the map as is.
check_mutation "RC-160 a verified HIGH no longer forces REQUEST CHANGES" \
	jq/recompute-verdicts.jq \
	's/\.agent == \$a and (\.severity == "HIGH" or \.severity == "CRITICAL")/false/' \
	test-rc-jq-programs.sh

# A scoping hint never changes a verdict (disposition.md rule 3).
check_mutation "RC-161 a suppressed-low strip lets its agent upgrade to APPROVE" \
	jq/recompute-verdicts.jq \
	's/, (\.stripped\[\] | select(\.reason == "DISPOSITION_SUPPRESSED_LOW"))//' \
	test-rc-jq-programs.sh

# After Disposition the check is the recompute: nobody else writes .verdicts,
# so a resolved reply that empties an agent must upgrade it here.
check_mutation "RC-162 the Disposition check keeps the verdicts it was handed" \
	rc-check-disposition.sh \
	"s/^if jq -e '\.changes | length > 0' \"\$work\/recompute\.json\" >\/dev\/null; then$/if false; then/" \
	test-rc-check-disposition.sh

# The snapshot carries any .verdicts edit made before it was taken; only the
# filed map can correct one when Verification's recompute was skipped.
check_mutation "RC-164 the Disposition check takes filed verdicts from the snapshot" \
	rc-check-disposition.sh \
	's|^declared=$(jq -c \. "\$declared_file")$|declared=$(jq -c .verdicts "$snapshot")|' \
	test-rc-check-disposition.sh

# snapshot_ok does not require .verdicts; keys on a missing one crashed the
# check after findings.json was already replaced.
check_mutation "RC-165 a snapshot without a .verdicts object crashes the check" \
	rc-check-disposition.sh \
	's/((\$pre\[0\]\.verdicts | objects) \/\/ {}) as \$o/$pre[0].verdicts as $o/' \
	test-rc-check-disposition.sh

# The subagent can write beside findings.json, so the filed verdicts are read
# from the copy --snapshot took, never the live map.
check_mutation "RC-166 the Disposition check reads the live verdicts-map.json" \
	rc-check-disposition.sh \
	's|^declared=$(jq -c \. "\$declared_file")$|declared=$(jq -c . "$vdir/verdicts-map.json")|' \
	test-rc-check-disposition.sh

# #101: the gate's polarity. Accepting on anything but "ok" would pass a
# context_gate that printed nothing or a rejection.
check_mutation "RC-177 a failed context check is accepted" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if \[\[ "\$gate_out" != "ok" \]\]; then$/\1if false; then/' \
	test-rc-extract-verdict.sh

# #101: hunk overlap. Dropping the overlap test lets a quote inside a diff
# hunk, visible from the diff alone, count as grounding.
check_mutation "RC-178 a quote inside a hunk passes the context check" \
	rc-extract-verdict.sh \
	's/all(\.\[0\] > \$hi or \.\[1\] < \$lo)/true/' \
	test-rc-extract-verdict.sh

# #101: the full-line rule. Without it a one-letter fragment, present on line
# 1 of nearly every file, grounds an APPROVE no one read a file for.
check_mutation "RC-179 a fragment of the cited line passes the context check" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if \[\[ -z "\$line_text" || "\$cev" != \*"\$line_text"\* \]\]; then$/\1if false; then/' \
	test-rc-extract-verdict.sh

# #101: one quote per line per round. Without it an orchestrator can paste one
# reviewer's passing quote into every other reviewer's re-dispatch (case-032).
check_mutation "RC-185 a copied quote passes the context check" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)elif \[\[ -n "\${context_claims\["\$claim"\]:-}" \]\]; then$/\1elif false; then/' \
	test-rc-extract-verdict.sh

# #101: a refused block revokes the reviewer's earlier json. Without it an
# old accepted verdict outlives this run's refusal and verification reads it.
check_mutation "RC-186 a refused verdict's earlier json survives" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)rm -f "\$(dirname "\$raw")\/\$agent\.json"$/\1:/' \
	test-rc-extract-verdict.sh

# #101: an unchanged accepted quote keeps its line across runs. Plain sorted
# order lets a re-dispatched reviewer take it and revoke the holder (case-032).
check_mutation "RC-187 a re-dispatched reviewer displaces an accepted quote" \
	rc-extract-verdict.sh \
	's/^raw_files=("\${held_raw\[@\]}" "\${new_raw\[@\]}")$/raw_files=("${new_raw[@]}" "${held_raw[@]}")/' \
	test-rc-extract-verdict.sh

# #101: the bundle reads files named by the changeset. A path that resolves
# outside the review root must be left out, not inlined.
check_mutation "RC-180 a path outside the review root is inlined in the bundle" \
	rc-build-context.sh \
	's/^\([[:space:]]*\)elif ! path_in_root "\$fpath"; then$/\1elif false; then/' \
	test-rc-build-context.sh

# #101: with root ".", resolve() must prefix "./" so a file named like an
# option or an assignment (x=1, a=b) is not read as one.
check_mutation "RC-181 a bare path is resolved for review root ." \
	lib/evidence.sh \
	's/echo "\.\/\$1"/echo "$1"/' \
	test-rc-build-context.sh

# #121: a user severity pack is the operator's file read from disk. Following a
# symlink there reads a file nobody placed as configuration.
check_mutation "RC-191 a symlinked user severity pack is obeyed" \
	lib/prepare-config.sh \
	's/^\([[:space:]]*\)elif \[\[ -f "\$severity_user" && ! -L "\$severity_user" \]\]; then$/\1elif [[ -f "$severity_user" ]]; then/' \
	test-rc-prepare-config-source.sh

# #121: the user pack's config home must be absolute. A relative XDG_CONFIG_HOME
# resolves inside the reviewed tree, where the change can commit the "user" pack.
check_mutation "RC-198 a relative XDG_CONFIG_HOME is accepted for the user severity pack" \
	lib/prepare-config.sh \
	's/^\([[:space:]]*\)if \[\[ "\${XDG_CONFIG_HOME:-}" == \/\* \]\]; then$/\1if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then/' \
	test-rc-prepare-config-source.sh

# #121: the preamble reads the run's severity pack. Reading the shipped one
# silently drops a project or user override for every code reviewer.
check_mutation "RC-192 the preamble reads the shipped severity pack" \
	rc-build-context.sh \
	's/^severity_file="\$session_dir\/review-config\/severity\.md"$/severity_file="$refs_dir\/severity.md"/' \
	test-rc-build-context.sh

# #101: the protocol is read by almost no reviewer, so Evidence Discipline,
# Standards Anchors and Engineering Discipline reach them only through the
# preamble. Copying Output Format alone silently drops those rules again.
check_mutation "RC-199 the preamble copies only the protocol's Output Format" \
	rc-build-context.sh \
	's/^protocol_headings=(.*)$/protocol_headings=("Output Format")/' \
	test-rc-build-context.sh

# #121: a script finding's severity is computed from the diff; the SCRIPT mark,
# not the agent name, is what protects it from the override.
check_mutation "RC-193 the Severity override re-levels a script finding" \
	jq/severity-override.jq \
	's/select((\$f\.provenance\.validator\.result? \/\/ null) != "SCRIPT")/select(true)/' \
	test-rc-apply-severity-override.sh

# #121: a cap only ever lowers. Turned into a floor, `guard<=LOW` would leave
# every Guard HIGH blocking while reading as though it had been applied.
check_mutation "RC-194 a Severity override cap raises instead of lowering" \
	jq/severity-override.jq \
	's/if \$t\.op == "<=" then (if \$have > \$want/if $t.op == "<=" then (if $have < $want/' \
	test-rc-apply-severity-override.sh

# #121: one term per persona. A second term would be applied after the first
# and silently decide which bound the persona ends with.
check_mutation "RC-195 a second Severity override term for one persona is accepted" \
	lib/prepare-config.sh \
	's/^\([[:space:]]*\)elif \[\[ -n "\${severity_override_seen\[\$so_persona\]:-}" \]\]; then$/\1elif false; then/' \
	test-rc-prepare.sh

# The read receipt: a verdict must echo the receipt its dispatch's prompt ends
# with. Comparing nothing accepts a verdict from a reviewer that never read to
# the end of its prompt.
check_mutation "RC-204 a verdict missing its dispatch's receipt is accepted" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if \[\[ "\$got_receipt" != "\$want_receipt" \]\]; then$/\1if false; then/' \
	test-rc-extract-verdict.sh

# The bundle receipt (#108): a code verdict must echo the token its round's
# bundle ends with. Comparing nothing accepts a verdict from a reviewer that
# never opened the bundle it was told to read first.
check_mutation "RC-289 a code verdict missing its bundle's receipt is accepted" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if \[\[ -n "\$bundle_want" \&\& "\$got_bundle" != "\$bundle_want" \]\]; then$/\1if false; then/' \
	test-rc-extract-verdict.sh

# --salvage only repairs a listed set of defects; the repaired block must
# still pass full validation. Skipping it for a repaired block accepts a
# finding with no evidence because it also carried a stray key.
check_mutation "RC-212 a salvaged block skips validation" \
	rc-extract-verdict.sh \
	's/^\([[:space:]]*\)if ! validate "\$block"; then$/\1if [[ "\$repairs" == "[]" ]] \&\& ! validate "\$block"; then/' \
	test-rc-extract-verdict.sh

# The reply count reaches a public comment, and a reply body is the PR author's
# text. prepare-context.sh indents every body, so only a column-0 delimiter is
# a reply; unanchored, a body quoting the delimiter inflates the count.
check_mutation "RC-218 reply count matches column 0 only" \
	rc-render-comment.sh \
	"s#grep -c '^--- comment ---\\$'#grep -c -- '--- comment ---\\$'#" \
	test-rc-render-comment.sh

# Started is written with the local offset; printing its wall clock as UTC
# would be wrong by hours. Bypassing the normaliser prints the raw digits.
check_mutation "RC-219 run start is converted to UTC" \
	rc-render-comment.sh \
	's#\$t | utc | if#$t | if#' \
	test-rc-render-comment.sh

# prepare-context.sh drops replies past its size budget and says how many in
# a header; the PR comment must repeat the count or it overstates coverage.
check_mutation "RC-265 the PR comment says how many replies were left out for size" \
	rc-render-comment.sh \
	's#run_replies+=" (\${run_left} more left out for size)"#run_replies+=""#' \
	test-rc-render-comment.sh

# #138: a deferred entry above LOW must be refused on read, or an edited ledger
# could carry a HIGH as "deferred".
check_mutation "RC-268 a deferred ledger entry must be LOW" \
	jq/ledger.jq \
	's#elif .action == "deferred" and .severity != "LOW" then "a deferred entry is not LOW"#elif false then ""#' \
	test-rc-ledger.sh

# Revoked settlements must leave the next ledger.
check_mutation "RC-269 revoked settlements are dropped from the next ledger" \
	jq/ledger.jq \
	's#select(.id as $i | (\$revoked | index(\[\$i\])) == null)#select(true)#' \
	test-rc-ledger.sh

# A line separator in a free-text field would reach column 0 of the model file.
check_mutation "RC-270 ledger text fields refuse line separators" \
	jq/ledger.jq \
	's#def _ledger_line(\$max): type == "string" and (test(_ledger_ctl) | not) and#def _ledger_line($max): type == "string" and#' \
	test-rc-ledger.sh

# A disposition attributed to a reply nobody wrote must be refused.
check_mutation "RC-271 reply attributions are matched against the conversation" \
	jq/check-disposition.jq \
	's#elif ({by, at} | IN(\$pairs\[\]) | not) then#elif false then#' \
	test-rc-check-disposition.sh

# A settlement id must exist in the snapshot's ledger.
check_mutation "RC-272 settlement ids are checked against the prior ledger" \
	jq/check-disposition.jq \
	's#if (\$id | type) != "string" or (\$ledger | has(\$id) | not)#if false#' \
	test-rc-check-disposition.sh

# The prior ledger is the snapshot's copy; reading the live file lets
# Disposition plant entries the next comment carries.
check_mutation "RC-273 the check reads the snapshot's prior ledger, not the live one" \
	rc-check-disposition.sh \
	's#if \[\[ -f "\$prior_snap" \]\] \&\&#if [[ -f "$prior_file" ]] \&\& prior_snap="$prior_file" \&\&#' \
	test-rc-check-disposition.sh

# The render gate must refuse a ledger.json changed after the check. The range
# starts at the ledger hash so the verdict gate's identical comparison is spared.
check_mutation "RC-274 the render gate hash-checks ledger.json" \
	rc-lib.sh \
	'/want=\$(rc_sha256 "\$sdir\/verdicts\/_meta\/ledger.json")/,$ s#\[\[ "\$have" == "\$want" \]\] \&\& return 0#return 0#' \
	test-rc-render-comment.sh

# Earlier settlements alone require Disposition.
check_mutation "RC-275 prior settlements open the Disposition gate" \
	rc-lib.sh \
	's#\[\[ -f "\$sdir/pr-conversation.txt" || -f "\$sdir/prior-settlements.txt" \]\]#[[ -f "$sdir/pr-conversation.txt" ]]#' \
	test-rc-render-comment.sh

# Only the line directly above the last marker is the ledger; widening the read
# lets a counterfeit in quoted evidence through.
check_mutation "RC-276 the ledger is read only directly above the last marker" \
	lib/prepare-context.sh \
	's#(\[\$l | to_entries\[\] | select(.value | startswith(\$open))\] | last) as \$m#([$l | to_entries[] | select(.value | startswith($open))] | first) as $m#' \
	test-rc-prepare-conversation.sh

# The ledger line must survive the last-resort cut.
check_mutation "RC-277 part 1's marker block carries the ledger line" \
	rc-render-comment.sh \
	's#\[\[ "\$1" -ne 1 \]\] || _RC_OUT="\${_RC_LEDGER_LINE:-}\${_RC_OUT}"#:#' \
	test-rc-render-comment.sh

# Pack discovery (#76). Hints come from external packs, so the row shape and the
# length bound are the only thing between pack text and a reviewer's prompt.
check_mutation "RC-330 a reviewer hint need not read as a check-for row" \
	rc-assemble-prompts.sh \
	's#if (hint !~ /^Check for / || length(hint) > 400#if (length(hint) > 400#' \
	test-rc-assemble-prompts.sh

check_mutation "RC-331 a reviewer hint may be any length" \
	rc-assemble-prompts.sh \
	's# || length(hint) > 400 ||# ||#' \
	test-rc-assemble-prompts.sh

# The reviewers' calibration comes from the packs the run resolved, wherever
# they live, not from the shipped copy of the same name.
check_mutation "RC-332 the preamble reads the shipped pack, not the resolved one" \
	rc-build-context.sh \
	's#md_section "\$pack" "Calibration Notes"#md_section "$refs_dir/$(basename "$pack")" "Calibration Notes"#' \
	test-rc-build-context.sh

# Every prompt names the packs the run resolved.
check_mutation "RC-333 the delegation prompts omit the Packs line" \
	rc-assemble-prompts.sh \
	's#echo "Packs: \$packs_line"#:#' \
	test-rc-assemble-prompts.sh

# Different defects that quote one line were merged on the quote alone, so all
# but one never reached the arbiter or the posted comment.
check_mutation "RC-354 dedup ignores what the findings say" \
	jq/dedup-findings.jq \
	'/\.description == \$x\.description and$/d' \
	test-rc-jq-programs.sh

# A reviewer credited only on a folded finding lost its credit with the fold,
# and its filed REQUEST CHANGES was published as APPROVE.
check_mutation "RC-355 a fold drops the credits the finding carried" \
	jq/consolidate-clusters.jq \
	's/\[ \$secs\[\] | credit, (\.provenance\.consolidated_from \/\/ \[\])\[\] \]/[ $secs[] | credit ]/' \
	test-rc-jq-programs.sh

check_mutation "RC-356 a cluster member's id is ignored" \
	jq/consolidate-clusters.jq \
	's/(if \.id != null then \.id == \$f\.id else \.line == \$f\.line end)/.line == $f.line/' \
	test-rc-jq-programs.sh

# On a tiny round every reviewer after the first had nothing left to quote. The
# opposite mutation, accepting every repeat, is RC-185's to catch.
check_mutation "RC-357 a line with no alternative is still refused" \
	rc-extract-verdict.sh \
	's/if free_line_left "\$vd" "\$round"; then/if true; then/' \
	test-rc-extract-verdict.sh

check_mutation "RC-357 a repeat is accepted while other lines are free" \
	rc-extract-verdict.sh \
	's/if free_line_left "\$vd" "\$round"; then/if false; then/' \
	test-rc-extract-verdict.sh

# An issue URL's owner and repository were dropped, so its number was fetched
# from the reviewed repository: a different issue, shown as the linked one.
check_mutation "RC-358 a foreign issue URL is read from this repository" \
	lib/prepare-context.sh \
	's/^\([[:space:]]*\)if \[\[ "\${issue_repo,,}" == "\${reviewed_repo,,}" \]\]; then$/\1if true; then/' \
	test-rc-prepare-conversation.sh

# Reviewers shown a maintainer's inline comment filed its point as their own,
# and the run called it independent agreement.
check_mutation "RC-359 existing reviews reach the reviewers again" \
	rc-assemble-prompts.sh \
	's/^for pair in "Linked Issues:linked-issues\.txt" /for pair in "Linked Issues:linked-issues.txt" "Linked Issues:prior-reviews.txt" /' \
	test-rc-assemble-prompts.sh

# Operator guidance was accepted, recorded as present and shown to no reviewer.
check_mutation "RC-360 review instructions stop at preparation" \
	rc-assemble-prompts.sh \
	's/^\([[:space:]]*\)printf .%s. "\$instructions_text"$/\1:/' \
	test-rc-assemble-prompts.sh

check_mutation "RC-360 review instructions sit below the material under review" \
	rc-assemble-prompts.sh \
	's/^\([[:space:]]*\)printf .%s. "\$instructions_text"$/\1:/; s/^\([[:space:]]*\)echo "## Bundle"$/\1printf %s "$instructions_text"; echo "## Bundle"/' \
	test-rc-assemble-prompts.sh

check_mutation "RC-361 instructions missing from the session are dropped" \
	rc-assemble-prompts.sh \
	's/if \[\[ ! -s "\$session_dir\/review-instructions\.txt" \]\]; then/if false; then/' \
	test-rc-assemble-prompts.sh

check_mutation "RC-361 instructions the session does not record are dropped" \
	rc-assemble-prompts.sh \
	's/if \[\[ "\$instructions_flag" != "present" && -s .*\]\]; then/if false; then/' \
	test-rc-assemble-prompts.sh

check_mutation "RC-362 the verdict says instructions were given when none were" \
	lib/render-provenance.sh \
	's/\[\[ "\$flag" == "present" \]\] || return 0/[[ -n "$flag" ]] || return 0/' \
	test-rc-render-comment.sh

check_mutation "RC-362 the verdict does not say instructions were given" \
	lib/render-provenance.sh \
	's/^\([[:space:]]*\)line=\$(_rc_prov_instructions "\$session_dir")$/\1line=""/' \
	test-rc-render-comment.sh

# --- RC-343..352: large pull requests, and failures that read as "no changes" --
# An adapter that hid a refused diff made a 353-file pull request "empty".
check_mutation "RC-343 a refused diff is not an empty one" \
	lib/forge/github.sh \
	's/^\([[:space:]]*\)rc_why_failed "gh pr diff" .*$/\1return 0/' \
	test-rc-prepare-pr-diff.sh

# So did a pull request that could not be read at all.
check_mutation "RC-344 an unreadable pull request stops the review" \
	lib/prepare-target.sh \
	's/^\([[:space:]]*\)if \[\[ -z "\$pr_title" \]\]; then$/\1if false; then/' \
	test-rc-prepare-pr-diff.sh

# Git reads .gitattributes from its work tree and its current directory, which
# for a pull request are the author's: `-diff` blanked a file with status 0.
check_mutation "RC-345 the pull request's attributes do not shape its diff" \
	lib/prepare-target.sh \
	's/git -C "\$pr_diff_empty" --git-dir="\$pr_diff_git_dir" --work-tree="\$pr_diff_empty"/git -C "$review_root"/' \
	test-rc-prepare-pr-diff.sh

check_mutation "RC-346 a moved submodule is never hidden" \
	lib/prepare-target.sh \
	's/--submodule=short --ignore-submodules=untracked)/)/' \
	test-rc-prepare-pr-diff.sh

# In a partial clone, asking about a missing commit downloads its history.
check_mutation "RC-347 looking for the head never fetches it" \
	lib/prepare-target.sh \
	's/ GIT_NO_LAZY_FETCH=1 / /' \
	test-rc-prepare-pr-diff.sh

check_mutation "RC-348 an oversized diff is refused" \
	lib/prepare-target.sh \
	's/^\([[:space:]]*\)if ((pr_diff_bytes > pr_diff_max)); then$/\1if false; then/' \
	test-rc-prepare-pr-diff.sh

check_mutation "RC-349 an oversized repository is not cloned" \
	rc-clone-target.sh \
	's/ && ((10#\$repo_kb \* 1024 > max_clone)); then$/ \&\& false; then/' \
	test-rc-clone-target.sh

check_mutation "RC-350 a head that does not fit is not checked out" \
	rc-clone-target.sh \
	's/^\([[:space:]]*\)if ((total + bytes > max)); then$/\1if false; then/' \
	test-rc-clone-target.sh

# The author's own attributes could grow a file past the size measured.
check_mutation "RC-351 files are checked out as committed" \
	rc-clone-target.sh \
	's/\* -text -ident -filter !working-tree-encoding/# none/' \
	test-rc-clone-target.sh

# A clone that timed out was repeated, unchanged, for as long again.
check_mutation "RC-352 a timed-out clone is not repeated" \
	rc-clone-target.sh \
	's/ && "\$clone_status" -ne 124 \]\]; then$/ ]]; then/' \
	test-rc-clone-target.sh

# A shallow clone lacks the commit shared with the base, so git could not say
# what the branch changed, and that was reported as "no changes".
check_mutation "RC-353 a base that cannot be compared stops the review" \
	lib/prepare-repo.sh \
	's/^\([[:space:]]*\)! git merge-base "\$base_branch" HEAD .*$/\1false; then/' \
	test-rc-prepare-git-edges.sh

# A pull request number on a self-hosted origin. Unmarked as inferred, the host
# is not put to glab up front, and the refusal no longer says where it came from.
check_mutation "RC-368 an origin's host is confirmed before it is used" \
	lib/prepare-repo.sh \
	's/^\([[:space:]]*\)forge_host_inferred=true$/\1forge_host_inferred=false/' \
	test-rc-prepare-owner.sh

# The port of an ssh:// remote hid the host, so the number was never looked up.
check_mutation "RC-369 an SSH port does not hide the forge" \
	lib/prepare-repo.sh \
	's/^\([[:space:]]*\)parse_forge_remote "\$remote_url"$/\1parse_remote "$remote_url"/' \
	test-rc-prepare-owner.sh

# Reviewing a local diff must not contact the checkout's private host.
check_mutation "RC-370 a local diff review makes no login check" \
	lib/prepare-repo.sh \
	's/^\([[:space:]]*\)if \[\[ "\$input_type" == "pr_number" \]\] &&$/\1if true \&\&/' \
	test-rc-prepare-owner.sh

# An http(s) port can be the API's own; dropping it aims calls elsewhere.
check_mutation "RC-371 only an SSH port is read past" \
	rc-lib.sh \
	's/=~ ^(\[Ss\]\[Ss\]\[Hh\]:/=~ ^([A-Za-z]+:/' \
	test-rc-lib.sh

# The origin's port hid the host here too, and the project's own review
# configuration was dropped without the user asking for that.
check_mutation "RC-372 an MR number keeps its checkout's configuration" \
	lib/prepare-config.sh \
	's/^\([[:space:]]*\)if \[\[ "\$input_type" == "pr_number" \]\] ||$/\1if false ||/' \
	test-rc-prepare-config-source.sh

# RC-370 covers unrecognised hosts; github.com and gitlab.com are matched by
# name, so only the strict parse keeps a ported origin's diff review local.
check_mutation "RC-373 a local diff review keeps the strict parse" \
	lib/prepare-repo.sh \
	's/^\([[:space:]]*\)if \[\[ "\$input_type" == "pr_number" \]\]; then$/\1if true; then/' \
	test-rc-prepare-owner.sh

# A change checked out as a local branch named like its target was its own base,
# so its own configuration was obeyed.
check_mutation "RC-374 a change does not configure its own review" \
	lib/prepare-config.sh \
	's#^\([[:space:]]*\)for config_ref in "refs/remotes/origin/${config_name}" #\1for config_ref in #' \
	test-rc-prepare-config-source.sh

check_mutation "RC-375 a local branch holding the change is not its base" \
	lib/prepare-config.sh \
	's#^\([[:space:]]*\)if \[\[ "\$config_ref" == refs/heads/\* .*$#\1if false \&\&#' \
	test-rc-prepare-config-source.sh

check_mutation "RC-376 the pull request's target branch is its base" \
	lib/prepare-config.sh \
	's/^\([[:space:]]*\)for config_name in .* main master; do$/\1for config_name in main master; do/' \
	test-rc-prepare-config-source.sh

total=$((caught + missed + broken + applied))
echo ""
echo "========================================"
if [[ "${MUTATE_EXPRESSIONS_ONLY:-}" == "1" ]]; then
	echo "Mutation expressions: $total  applied: $applied  broken: $broken (no suite run)"
else
	echo "Mutations: $total  caught: $caught  missed: $missed  broken: $broken"
fi
echo "========================================"
[[ $missed -eq 0 && $broken -eq 0 ]] || exit 1
exit 0
