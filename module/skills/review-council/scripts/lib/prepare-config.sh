# prepare-config.sh — the configuration the review obeys, and where it came from.
#
# Section 11 of the preparation pipeline, sourced by rc-prepare.sh after
# prepare-changes.sh (it needs the changeset and review_root). Not executable
# on its own.
#
# The rule this file exists to keep: the change under review never configures
# its own review. Inside a git repository the working tree is, in every
# in-place scope, the head of the change — so the "Review Council
# Configuration" block, the Constitution and the project packs are read from a
# base revision the change cannot write, never from disk. This is the model
# `pull_request_target` uses for workflow files. Outside git there is no
# change, only the operator's own files, and the working tree is the source.
#
# What the review obeys is copied into ${session_dir}/review-config/ and
# reviewers read only that copy, so nothing later can reach back into the tree.
#
# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034 # A fragment reads globals its
# predecessors set (SC2154) and sets globals its successors read (SC2034);
# standalone both look like mistakes. `shellcheck -x` resolves them through
# rc-prepare.sh but reports nothing from a sourced file, so each fragment is
# linted standalone too — these two codes are the price, and every other
# check still runs over this file.

# Restating the caller's options: a no-op at runtime, since rc-prepare.sh
# sets them before sourcing anything. It is here so this file is analysed
# under the options it actually runs with. `-e` stays off deliberately; see
# the note in rc-prepare.sh.
set -uo pipefail

# ============================================================================
# SECTION 11: Resolve the configuration source
# ============================================================================

config_kind="none" # rev | worktree | none
config_rev=""
config_how=""
config_failure="" # overrides "<config_how> did not resolve" when set
config_source=""
config_dir="${session_dir}/review-config"
mkdir -p "$config_dir"
# The repository every configuration read runs in: the current directory's,
# unless a pull request's clone supplies its own base (below).
config_git=(git)

# The commit <ref> names, or nothing. Every ref reaches git through this or
# through a sha it returned, and `--end-of-options` keeps one that begins with
# `-` from being read as an option.
rc_config_commit() { # ref
	"${config_git[@]}" rev-parse --verify --quiet --end-of-options "${1}^{commit}" 2>/dev/null || true
}

rc_config_merge_base() { # ref ref
	local a b
	a=$(rc_config_commit "$1")
	b=$(rc_config_commit "$2")
	[[ -n "$a" && -n "$b" ]] || return 0
	"${config_git[@]}" merge-base "$a" "$b" 2>/dev/null || true
}

if $rc_no_git; then
	config_kind="worktree"
	config_source="working tree (no git repository)"
	config_root=$(pwd -P)
else
	case "$input_type" in
	ref_range)
		# `...` before `..`: "a...b" also contains "..". An empty end is HEAD,
		# as it is to git.
		if [[ "$input_value" == *...* ]]; then
			range_a="${input_value%%...*}"
			range_b="${input_value#*...}"
			config_how="merge-base of ${range_a:-HEAD} and ${range_b:-HEAD}"
			config_rev=$(rc_config_merge_base "${range_a:-HEAD}" "${range_b:-HEAD}")
		elif [[ "$input_value" == *..* ]]; then
			range_a="${input_value%%..*}"
			config_how="start of range ${input_value}"
			config_rev=$(rc_config_commit "${range_a:-HEAD}")
		else
			config_how="range base ${input_value}"
			config_rev=$(rc_config_commit "$input_value")
		fi
		;;
	*)
		if [[ "${clone_status:-}" == "in_place" ]]; then
			# The tree is the PR head. Its base is a branch name from the forge;
			# the remote-tracking ref is preferred because the operator's local
			# branch of that name may be anywhere.
			config_how="merge-base of the pull request base and HEAD"
			if [[ -n "${pr_base:-}" ]]; then
				for config_ref in "refs/remotes/origin/${pr_base}" "refs/heads/${pr_base}"; do
					config_rev=$(rc_config_merge_base "$config_ref" HEAD)
					if [[ -n "$config_rev" ]]; then
						config_how="merge-base of ${config_ref#refs/*/} and HEAD"
						break
					fi
				done
			fi
		elif [[ "$input_type" == "pr_number" || "$input_type" == "url" ]]; then
			# A pull request materialised elsewhere. Its own base is the trust
			# anchor: the commit the forge diffed against, which the change
			# cannot write, read from the pull request's clone, so the answer is
			# the same wherever the run was started. The forge is believed about
			# WHICH commit; the clone must hold it below the head it checked out.
			#
			# Without that (a GitLab review materialises an archive with no
			# history; a clone can fail), the directory the run started in stands
			# in only when it is a checkout of the same repository: same host and
			# project path, the clone script's own test. Anything else is another
			# project's configuration, or none, and never this pull request's.
			# A pull request number needs no comparison: its project was read from
			# this checkout's origin, which parse_remote may not name (an ssh://
			# remote with a port).
			config_clone_top=""
			[[ "$review_root" != "." ]] &&
				config_clone_top=$(git -C "$review_root" rev-parse --show-toplevel 2>/dev/null) || true
			if [[ -n "$config_clone_top" && "${forge_base_sha:-}" =~ ^[0-9a-f]{40}$ ]] &&
				git -C "$config_clone_top" merge-base --is-ancestor "$forge_base_sha" HEAD 2>/dev/null; then
				# The clone is blobless: a file only the base holds is fetched
				# from the forge when read, so the reads need the clone's own
				# network environment, and a bound on how long one may take.
				config_clone_host="${forge_host:-}"
				[[ -n "$config_clone_host" || "$forge" != "github" ]] || config_clone_host="github.com"
				rc_git_network_env "$forge" "$config_clone_host"
				config_git=(rc_timeout 60 "${RC_GIT_NO_PROMPT[@]}" ${RC_GIT_GH_AUTH[@]+"${RC_GIT_GH_AUTH[@]}"} git -C "$config_clone_top")
				config_rev="$forge_base_sha"
				config_how="the pull request's base, from its clone"
			else
				if [[ -z "$config_clone_top" ]]; then
					config_failure="no clone of the pull request"
				else
					config_failure="the pull request's base is not in its clone"
				fi
				config_origin=$(git remote get-url origin 2>/dev/null) || config_origin=""
				parse_remote "$config_origin"
				config_want_host="${forge_host:-}"
				[[ -n "$config_want_host" ]] || case "$forge" in
				github) config_want_host="github.com" ;;
				gitlab) config_want_host="gitlab.com" ;;
				*) ;;
				esac
				if [[ "$input_type" == "pr_number" ]] ||
					[[ -n "$rc_remote_host" && "${rc_remote_host,,}" == "${config_want_host,,}" &&
						"${rc_remote_path,,}" == "${forge_owner,,}/${forge_repo,,}" ]]; then
					# The remote-tracking ref first, as for an in-place review: a
					# change checked out as a local branch named like its target
					# (a fork's `main`) would otherwise be its own base, and its
					# own configuration would be obeyed. Without that ref, a local
					# branch that holds the change's head is no base either. That
					# test runs in the operator's own checkout, so it is bounded
					# and may not fetch a head a partial clone lacks, as in
					# prepare-target.sh; rc_git_network_env has run there.
					config_base=""
					for config_name in ${pr_base:+"$pr_base"} main master; do
						for config_ref in "refs/remotes/origin/${config_name}" "refs/heads/${config_name}"; do
							config_probe=$(rc_config_commit "$config_ref")
							[[ -n "$config_probe" ]] || continue
							if [[ "$config_ref" == refs/heads/* && -n "${pr_head_sha:-}" ]] &&
								rc_timeout 30 "${RC_GIT_NO_PROMPT[@]}" GIT_NO_LAZY_FETCH=1 \
									git merge-base --is-ancestor "$pr_head_sha" "$config_probe" >/dev/null 2>&1; then
								continue
							fi
							config_base="$config_ref"
							break 2
						done
					done
					if [[ -n "$config_base" ]]; then
						config_how="merge-base of ${config_base#refs/*/} and HEAD"
						config_rev=$(rc_config_merge_base "$config_base" HEAD)
						config_failure=""
					else
						config_failure+=", and this checkout has no usable base branch"
					fi
				else
					config_failure+=", and the review was not started from a checkout of ${forge_owner}/${forge_repo}"
				fi
			fi
		else
			# Every other scope inside git: changed, all and paths, read from the
			# merge-base of the base branch and the working tree's HEAD.
			config_base="${base_branch:-}"
			if [[ -z "$config_base" ]]; then
				for config_ref in main master; do
					config_probe=$(rc_config_commit "$config_ref")
					if [[ -n "$config_probe" ]]; then
						config_base="$config_ref"
						break
					fi
				done
			fi
			if [[ -n "$config_base" ]]; then
				config_how="merge-base of ${config_base} and HEAD"
			else
				config_how="merge-base of main and HEAD"
				config_failure="no main or master branch"
			fi
			[[ -n "$config_base" ]] && config_rev=$(rc_config_merge_base "$config_base" HEAD)
		fi
		;;
	esac

	if [[ -n "$config_rev" ]]; then
		config_kind="rev"
		config_source="${config_rev:0:12} (${config_how})"
	else
		config_source="none (${config_failure:-${config_how} did not resolve})"
		# A shallow clone is the usual reason a real base is missing; say so on
		# stderr only, since tracking.md records what was decided, not advice.
		config_hint=""
		config_shallow=$(git rev-parse --is-shallow-repository 2>/dev/null) || config_shallow=""
		if [[ "$config_shallow" == "true" ]]; then
			config_hint=" (shallow clone: fetch the base branch history)"
		fi
		echo "rc-prepare: no base revision for the review configuration (${config_failure:-${config_how} did not resolve}); using built-in defaults${config_hint}" >&2
	fi
fi

# Content of <path> at the configuration source, on stdout. Fails, printing
# nothing, when the path is absent there or is not a regular file. A symlink is
# refused at a revision (mode 120000) and on disk alike: following one reads a
# file the source does not contain. On disk, a regular file reached through a
# symlinked directory is refused too, by its physical location.
#
# <path> is relative to the directory the review runs from, as it was when this
# read the disk. Git resolves that itself: an `ls-tree` pathspec and a
# `rev:./path` object name are both taken relative to the current directory,
# and tolerate a leading `./`, so no repository-root prefix is computed.
# `ls-tree` also honours pathspec magic (`:(top)x`, globs) that `rev:path`
# does not, so the mode check could vouch for a different path than the one
# read; `--literal-pathspecs` makes both mean the same path.
rc_config_read() { # path relative to the review's directory
	local path="$1" mode oid entry dir_abs
	case "$config_kind" in
	rev)
		# The object that will be read, and the one entry `ls-tree` reports for
		# the same path, must be one and the same. A directory path (`.`,
		# `docs/`) makes `ls-tree` list its children, whose regular-file mode
		# would otherwise vouch for the tree that `cat-file` then prints.
		oid=$("${config_git[@]}" rev-parse --verify --quiet "${config_rev}:./${path#./}" 2>/dev/null) || return 1
		entry=$("${config_git[@]}" --literal-pathspecs ls-tree "$config_rev" -- "$path" 2>/dev/null) || return 1
		# `<mode> SP <type> SP <oid> TAB <path>`: past the first two fields the
		# entry starts with the oid.
		[[ "$entry" != *$'\n'* && "${entry#* * }" == "${oid}"$'\t'* ]] || return 1
		mode="${entry%% *}"
		[[ "$mode" == 100644 || "$mode" == 100755 ]] || return 1
		"${config_git[@]}" cat-file blob "$oid" 2>/dev/null
		;;
	worktree)
		[[ -f "$path" && ! -L "$path" ]] || return 1
		dir_abs=$(CDPATH='' cd -- "$(dirname -- "$path")" 2>/dev/null && pwd -P) || return 1
		[[ "$dir_abs" == "$config_root" || "$dir_abs" == "$config_root"/* ]] || return 1
		cat -- "$path"
		;;
	*) return 1 ;;
	esac
}

# The body of the "## Review Council Configuration" section on stdin, without
# its heading and without the heading that ends it.
rc_config_block() {
	sed -n '/^## Review Council Configuration$/,/^## /{/^## Review Council Configuration$/d;/^## /d;p;}'
}

# Both AGENTS.md and CLAUDE.md may carry the block. They are concatenated in
# that order and then read key by key, so a key defined in both resolves to the
# AGENTS.md value.
rc_config_section=""
for config_file in AGENTS.md CLAUDE.md; do
	config_text=$(rc_config_read "$config_file") || continue
	rc_config_section+=$(rc_config_block <<<"$config_text")$'\n'
done

# First value for <key> in the collected block, trimmed. Anchored at the start
# of the line, matching rc_parse_kv, so prose that happens to mention a key name
# mid-sentence cannot be read as configuration.
rc_config_value() { # key
	printf '%s\n' "$rc_config_section" |
		grep -m1 -E "^[-[:space:]]*${1}:" 2>/dev/null |
		sed -E "s/^[-[:space:]]*${1}:[[:space:]]*//" |
		sed -E 's/[[:space:]]+$//' || true
}

# --- Constitution ---
#
# The guard treats the file this names as governing, so it is confined to the
# repository: an absolute path or a `..` segment is refused outright rather
# than resolved, and the reader refuses symlinks. A refusal is reported and
# recorded, never silently dropped — "no constitution" and "a constitution
# that was refused" are different facts about the review. The accepted file is
# copied into the session; reviewers read the copy.
constitution="none"
constitution_source=""
constitution_accepted_path="" # leading ./ stripped, as git prints paths
constitution_value=$(rc_config_value "Constitution")
constitution_value=$(rc_single_line "$constitution_value")
if [[ -n "$constitution_value" ]]; then
	constitution_refusal=""
	constitution_path="${constitution_value#./}"
	if [[ "$constitution_value" == /* ]]; then
		constitution_refusal="'${constitution_value}' is absolute; give a path inside the repository"
	elif [[ "$constitution_path" == /* || "$constitution_path" == *//* || "$constitution_path" == */ ]]; then
		# `.//x` loses its `./` and would be read as `/x`, an absolute path on
		# disk outside git. `a//b` and `a/` name the same file as their clean
		# forms to the filesystem but not to every reader, so no empty segment
		# is accepted.
		constitution_refusal="'${constitution_value}' has an empty path segment; give a path inside the repository"
	elif [[ "/${constitution_path}/" == */../* ]]; then
		constitution_refusal="'${constitution_value}' has a '..' segment; give a path inside the repository"
	elif ! rc_config_read "$constitution_path" >"${config_dir}/constitution.md"; then
		constitution_refusal="'${constitution_value}' is not a regular file at ${config_source}"
	fi
	if [[ -n "$constitution_refusal" ]]; then
		rm -f "${config_dir}/constitution.md"
		constitution_source="refused: ${constitution_refusal}"
		echo "rc-prepare: Constitution refused: ${constitution_refusal}" >&2
	else
		constitution="${config_dir}/constitution.md"
		constitution_source="explicit: ${constitution_value}"
		constitution_accepted_path="$constitution_path"
	fi
fi

# --- Project packs ---
#
# `.review-council/packs/*.md` at the source, copied into the session. Only
# regular files directly in that directory, with a name that is safe to write
# into the session, are taken; anything else is reported and skipped.
project_pack_count=0
# The loaded packs by name (file name without .md), ", "-joined for the verdict
# header's Rules line, which reads it from session.txt. The name check below
# admits no comma or space, so the join cannot split a name.
project_pack_names=""
mkdir -p "${config_dir}/packs"
# NUL-separated entries. At a revision `ls-tree` prints each as the
# cwd-relative path it was given plus the name; the loop below takes the
# basename, so the prefix does not matter.
rc_config_pack_paths() {
	local f
	case "$config_kind" in
	rev)
		"${config_git[@]}" --literal-pathspecs ls-tree -z --name-only "$config_rev" -- .review-council/packs/ 2>/dev/null || true
		;;
	worktree)
		for f in .review-council/packs/*.md; do
			[[ -e "$f" || -L "$f" ]] && printf '%s\0' "$f"
		done
		;;
	*) ;;
	esac
}
while IFS= read -r -d '' pack_path; do
	pack_name="${pack_path##*/}"
	[[ "$pack_name" == *.md ]] || continue
	if [[ ! "$pack_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.md$ ]]; then
		echo "rc-prepare: project pack '${pack_name}' skipped: name is not [A-Za-z0-9._-]" >&2
		continue
	fi
	if rc_config_read ".review-council/packs/${pack_name}" >"${config_dir}/packs/${pack_name}"; then
		project_pack_count=$((project_pack_count + 1))
		project_pack_names+="${project_pack_names:+, }${pack_name%.md}"
	else
		rm -f "${config_dir}/packs/${pack_name}"
		echo "rc-prepare: project pack '${pack_name}' skipped: not a regular file at ${config_source}" >&2
	fi
done < <(rc_config_pack_paths || true)
if ((project_pack_count > 0)); then
	project_packs="${config_dir}/packs (${project_pack_count})"
else
	rmdir "${config_dir}/packs" 2>/dev/null || true
	project_packs="none"
fi

# --- Severity pack ---
#
# The one severity.md the run obeys, resolved here so every reader gets the
# same text: reviewers through the preamble (code) or the `Severity pack:`
# line of their prompt (spec), the arbiter, and the cost estimate. First found
# wins. The project's was copied from the base revision by the loop above, so
# a change cannot supply its own. The user's is the operator's file, outside
# any change, and is read from disk; a symlink there is refused, as a symlinked
# pack is at a revision, because following one reads a file nobody placed as
# configuration. The shipped pack is the fallback.
#
# The user's config home must be an absolute path. rc-prepare runs with its
# cwd in the reviewed tree, so a relative XDG_CONFIG_HOME (say `cfg`) would
# resolve to a file the change itself can commit and have obeyed as the
# operator's. The XDG Base Directory spec says to ignore relative values, so
# one is ignored with a note, and HOME is tried next under the same rule. With
# neither absolute, severity_user stays empty: the tests below are false for an
# empty path, so no user pack is looked for.
severity_pack="module"
severity_user=""
config_home=""
if [[ "${XDG_CONFIG_HOME:-}" == /* ]]; then
	config_home="$XDG_CONFIG_HOME"
else
	if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
		echo "rc-prepare: XDG_CONFIG_HOME '${XDG_CONFIG_HOME}' is not absolute; ignored for the user severity pack" >&2
	fi
	if [[ "${HOME:-}" == /* ]]; then
		config_home="${HOME}/.config"
	fi
fi
if [[ -n "$config_home" ]]; then
	severity_user="${config_home}/review-council/packs/severity.md"
fi
if [[ -f "${config_dir}/packs/severity.md" ]]; then
	severity_pack="project"
	cp -- "${config_dir}/packs/severity.md" "${config_dir}/severity.md"
elif [[ -f "$severity_user" && ! -L "$severity_user" ]]; then
	severity_pack="user"
	cp -- "$severity_user" "${config_dir}/severity.md"
else
	if [[ -n "$severity_user" ]] && [[ -e "$severity_user" || -L "$severity_user" ]]; then
		echo "rc-prepare: user severity pack '${severity_user}' skipped: not a regular file" >&2
	fi
	cp -- "${RC_LIB_DIR}/../../references/severity.md" "${config_dir}/severity.md"
fi

# --- Language, framework and additional packs ---
#
# Decided by rc-resolve-packs.sh from the packs' own frontmatter, over the
# project packs copied above (the base revision's, never the reviewed tree),
# the user's, and the shipped references. It runs here, not with the changeset
# capture, because the project packs only exist now.
resolved_refs=$(CDPATH='' cd -- "${RC_LIB_DIR}/../../references" && pwd -P)
resolved_user_packs="/nonexistent"
[[ -z "$config_home" ]] || resolved_user_packs="${config_home}/review-council/packs"
resolved_project_packs="none"
[[ "$project_packs" == "none" ]] || resolved_project_packs="${config_dir}/packs"
mkdir -p "${config_dir}/resolved"
bash "${RC_LIB_DIR}/../rc-resolve-packs.sh" --refs "$resolved_refs" \
	--project-packs "$resolved_project_packs" --user-packs "$resolved_user_packs" \
	--changeset "${session_dir}/changeset.txt" --review-root "$review_root" \
	--out "${config_dir}/resolved"
language="unknown"
framework="none"
language_pack="none"
framework_pack="none"
additional_packs=""
skipped_packs=""
while IFS=$'\t' read -r pack_kind pack_name pack_file pack_source pack_status pack_reason; do
	case "${pack_status}:${pack_kind}" in
	selected:language)
		language="${pack_name#lang-}"
		language_pack="${pack_file} (${pack_source})"
		;;
	selected:framework)
		framework="${pack_name#fw-}"
		framework_pack="${pack_file} (${pack_source})"
		;;
	selected:additional) additional_packs+="${additional_packs:+, }${pack_file} (${pack_source})" ;;
	skipped:*) skipped_packs+="${skipped_packs:+; }${pack_name} (${pack_source}: ${pack_reason})" ;;
	*) ;;
	esac
done <"${config_dir}/resolved/packs.tsv"
: "${additional_packs:=none}" "${skipped_packs:=none}"

# --- Integrations the orchestrator and reviewers act on ---
#
# Carried through tracking.md so no reviewer reads them out of a context file
# the change may have written. Single-lined: tracking.md is read first match
# wins, so a value must not carry a line of its own.
docs_repo=$(rc_config_value "Docs repo")
docs_repo=$(rc_single_line "$docs_repo")
[[ -n "$docs_repo" ]] || docs_repo="none"
knowledge_tool=$(rc_config_value "Knowledge tool")
knowledge_tool=$(rc_single_line "$knowledge_tool")
[[ -n "$knowledge_tool" ]] || knowledge_tool="none"

# --- Comment size policy ---
#
# `Comment limit` is the forge's per-comment character cap. It is normally
# supplied by the per-forge post script and needs configuring only when the
# effective limit is smaller than the forge's own — self-hosted GitLab, or GHE
# behind a proxy that truncates bodies. `Max comments` is policy, not a fact
# about the API: it is how many comments the council may spend on one verdict.
#
# Both are validated here rather than at the point of use. A value that is not a
# positive integer is dropped, not clamped: a typo that silently became "1" would
# change what gets posted while reading as if it had been honoured.
comment_limit=$(rc_config_value "Comment limit")
[[ "$comment_limit" =~ ^[1-9][0-9]*$ ]] || comment_limit=""
max_comments=$(rc_config_value "Max comments")
[[ "$max_comments" =~ ^[1-9][0-9]*$ ]] || max_comments="$RC_DEFAULT_MAX_COMMENTS"

# --- Delegation batching budgets ---
#
# What a single delegation round may carry: diff bytes first, file count as the
# cap that bytes cannot express. Resolved here and carried into tracking.md
# because rc-plan-batches.sh runs as a later stage in a different process, the
# same route `Comment limit` takes to rc-render-comment.sh. The defaults live in
# rc-lib.sh, where the planner reads them too.
#
# Validated the same way as the two above, and dropped rather than clamped for
# the same reason: a `Batch size: 0` read as 1 would dispatch a reviewer per
# file, at council-sized cost, while reading as though it had been honoured.
batch_bytes=$(rc_config_value "Batch bytes")
[[ "$batch_bytes" =~ ^[1-9][0-9]*$ ]] || batch_bytes="$RC_DEFAULT_BATCH_BYTES"
batch_size=$(rc_config_value "Batch size")
[[ "$batch_size" =~ ^[1-9][0-9]*$ ]] || batch_size="$RC_DEFAULT_BATCH_FILES"

# Lines offered to each code reviewer for its context check (#107). Resolved
# here, like the batching budgets, so tracking.md always carries a usable value;
# below the minimum falls back rather than clamps, for the reason `Batch size`
# does: a typo that quietly became 2 would read as honoured.
context_check_lines=$(rc_config_value "Context check lines")
[[ "$context_check_lines" =~ ^[1-9][0-9]*$ && "$context_check_lines" -ge "$RC_CONTEXT_CHECK_LINES_MIN" ]] ||
	context_check_lines="$RC_DEFAULT_CONTEXT_CHECK_LINES"

# --- Council-shaping policy ---
#
# Read here and carried into tracking.md, because rc-select-council.sh and
# rc-apply-triage.sh run as later stages in different processes and this block
# is the only place the project's configuration is parsed. Same route
# `Comment limit` takes to rc-render-comment.sh.
#
# Values are resolved but not interpreted: what a change shape licenses
# dropping, and what a triage matrix may narrow, belong to those two scripts,
# and duplicating any part of either rule here would give it two homes.

# An on/off switch across four layers, in this order:
#
#   1. the CLI flag      — this run, stated explicitly, outranks everything
#   2. the environment   — this shell or this CI job
#   3. the config block  — this project's standing preference
#   4. the built-in      — what the module does when nobody has said anything
#
# An unusable value at any layer is reported and skipped rather than treated as
# "off": a typo that silently disabled a reviewer-selection policy would change
# what gets reviewed while reading as though the configuration had been
# honoured, which is the same failure `Max comments` guards against by dropping
# a non-numeric value instead of clamping it.
rc_resolve_switch() { # cli_value env_name config_key default
	local cli="$1" env_name="$2" key="$3" default="$4"
	local env_value="${!env_name:-}" config_value candidate
	config_value=$(rc_config_value "$key")
	for candidate in "$cli" "$env_value" "$config_value"; do
		candidate="${candidate,,}"
		case "$candidate" in
		on | off)
			printf '%s' "$candidate"
			return 0
			;;
		"") ;;
		*)
			echo "rc-prepare: ignoring '${candidate}' for ${key} (expected on or off)" >&2
			;;
		esac
	done
	printf '%s' "$default"
}

persona_selection=$(rc_resolve_switch "${persona_selection_cli:-}" \
	REVIEW_COUNCIL_PERSONA_SELECTION "Persona selection" "on")

# Triage defaults OFF. It trades recall for cost on the strength of a cheap
# model's judgement, and unlike change-shape selection it has no measured recall
# behind it yet — `.lola-eval/tests/case-026-triage-recall/` is the case that
# would justify flipping this, and it has not been run. Shipping it on by
# default would put an unmeasured recall risk in the default path of the one
# mode people reach for when they most want thoroughness.
subsystem_triage=$(rc_resolve_switch "${triage_cli:-}" \
	REVIEW_COUNCIL_TRIAGE "Subsystem triage" "off")

# Persona base names that must never be deselected, comma- or space-separated.
# Normalised to a comma-joined lowercase list, with anything that cannot be a
# persona base name dropped — the selector reports a name that matches no
# discovered reviewer, which it can do and this cannot, having no roster yet.
pin_personas=$(rc_config_value "Pin personas")
if [[ -n "$pin_personas" ]]; then
	pin_personas=$(printf '%s' "${pin_personas,,}" | tr ',' ' ' | tr -s '[:space:]' '\n' |
		grep -E '^[a-z][a-z0-9-]*$' | paste -sd ',' - || true)
fi
[[ -n "$pin_personas" ]] || pin_personas="none"

# --- Severity override ---
#
# `persona OP LEVEL` terms, comma-separated: `<=` caps a persona's findings at
# LEVEL, `>=` floors them, `=` sets them. rc-apply-severity-override.sh applies
# them after verification, reading the normalised line written here, the one
# place the block is parsed. Each term stands alone: a bad one is recorded with
# its reason and dropped and the others still apply, the same "report, never
# guess" rule the switches above follow. An empty term (a stray comma) carries
# no intent and is skipped.
severity_override=""
severity_override_rejected=()
declare -A severity_override_seen=()
so_term_re='^([A-Za-z]+)[[:space:]]*(<=|>=|=)[[:space:]]*([A-Za-z]+)$'
so_value=$(rc_config_value "Severity override")
so_value=$(rc_single_line "$so_value")
so_terms=()
[[ -z "$so_value" ]] || IFS=',' read -r -a so_terms <<<"$so_value"
for so_term in ${so_terms[@]+"${so_terms[@]}"}; do
	so_term="${so_term#"${so_term%%[![:space:]]*}"}"
	so_term="${so_term%"${so_term##*[![:space:]]}"}"
	[[ -n "$so_term" ]] || continue
	so_reason=""
	if [[ ! "$so_term" =~ $so_term_re ]]; then
		so_reason="malformed term"
	else
		so_persona="${BASH_REMATCH[1]}"
		so_op="${BASH_REMATCH[2]}"
		so_level="${BASH_REMATCH[3]^^}"
		if [[ ! "$so_persona" =~ ^(adversary|curator|guard|sre|testing)$ ]]; then
			so_reason="unknown persona"
		elif [[ ! "$so_level" =~ ^(CRITICAL|HIGH|MEDIUM|LOW)$ ]]; then
			so_reason="unknown level"
		elif [[ -n "${severity_override_seen[$so_persona]:-}" ]]; then
			so_reason="persona already set"
		fi
	fi
	if [[ -n "$so_reason" ]]; then
		severity_override_rejected+=("${so_term} (${so_reason})")
		echo "rc-prepare: Severity override term '${so_term}' rejected (${so_reason})" >&2
	else
		severity_override_seen["$so_persona"]=1
		severity_override+="${severity_override:+, }${so_persona}${so_op}${so_level}"
	fi
done
[[ -n "$severity_override" ]] || severity_override="none"

# --- Council identity ---
#
# Which accounts' verdicts are the council's own, besides the account this run
# posts as (prepare-context.sh asks the forge): CODEOWNERS @user owners and the
# `Council accounts:` setting, both read from the configuration source so a
# change cannot name itself. The rule lives in council-accounts.sh, shared with
# the batch driver.
# shellcheck source=module/skills/review-council/scripts/lib/council-accounts.sh
source "$(dirname "${BASH_SOURCE[0]}")/council-accounts.sh"
rc_council_reset
# shellcheck disable=SC2312 # rc_council_codeowners_paths only prints; it has no failure to mask.
while IFS= read -r council_path; do
	council_text=$(rc_config_read "$council_path") || continue
	rc_council_from_codeowners "$council_path" "$council_text"
	break
done < <(rc_council_codeowners_paths "${forge:-}")
# shellcheck disable=SC2312 # rc_config_value cannot fail: it ends in `|| true`.
rc_council_from_setting "$(rc_config_value "Council accounts")"

# ============================================================================
# Changes to review configuration
# ============================================================================
#
# The change's own version of anything above is never obeyed; the report says
# so, so a maintainer does not take the run as having exercised the new
# configuration. A path is listed only when its content differs between the
# configuration source and the reviewed tree. AGENTS.md/CLAUDE.md are compared
# by their configuration block alone, so prose edits do not count. Absent on one
# side and present on the other is a difference, which is also how a pack
# deleted or added by the change is caught. A constitution the guard refused is
# not listed: it governed nothing, and the block edit that named it is listed
# through AGENTS.md/CLAUDE.md.
#
# What is compared is a fixed candidate set, not changeset.txt: AGENTS.md,
# CLAUDE.md, the accepted constitution, and every safely named pack found at
# the source or in the reviewed tree. The changeset is the wrong list twice
# over. Under `--scope all` and `--scope paths` it names every file in the tree,
# and in spec mode or under a scope filter it omits the very files that matter.
# Content comparison makes the unchanged candidates fall out.
#
# The exception is a cloned review (review_root is not `.`: a PR or url
# materialised elsewhere). There the source is the pull request's base in its
# clone or, failing that, a checkout of the same repository whose base may lag
# the forge's, so a difference is not necessarily the change's doing.
# Candidates are then intersected with changeset.txt, which lists the PR's own
# diff, so only files the PR touches can be listed. That
# diff covers every file, so spec mode loses nothing there. The cost is that a
# rename is reported by `--name-only` as its new path only, so in that case a
# config file moved elsewhere is not listed under its old path.
#
# Candidates are relative to the directory the review runs from, while git
# prints paths relative to the repository root; the listed path carries the
# prefix (`git rev-parse --show-prefix`) so it reads like a changeset path. In a
# clone no prefix applies: the paths are relative to the clone root, which is
# where its base is read too; only the same-project fallback reads the invoking
# checkout's own subdirectory, comparing its `sub/AGENTS.md` with the clone's
# root `AGENTS.md`. The constitution path is compared
# with its leading `./` stripped, the form git prints.

head_root=$(CDPATH='' cd -- "$review_root" 2>/dev/null && pwd -P) || head_root=""
config_prefix=""
if ! $rc_no_git && [[ "$review_root" == "." ]]; then
	config_prefix=$(git rev-parse --show-prefix 2>/dev/null) || config_prefix=""
fi

# Content of <path> in the reviewed tree, on stdout; fails, printing nothing,
# unless it is a regular file, not a symlink, whose physical directory lies
# inside review_root. Mirrors the worktree branch of rc_config_read: the tree
# belongs to the change, and a symlink there (to /dev/zero, a FIFO, a file
# outside the tree) must not be followed.
rc_config_head_read() { # path relative to review_root
	local path="${review_root}/$1" dir_abs
	[[ -f "$path" && ! -L "$path" ]] || return 1
	dir_abs=$(CDPATH='' cd -- "$(dirname -- "$path")" 2>/dev/null && pwd -P) || return 1
	[[ "$dir_abs" == "$head_root" || "$dir_abs" == "$head_root"/* ]] || return 1
	cat -- "$path"
}

# Whether <path> differs between the source and the reviewed tree. <what> is
# `block` to compare only the Review Council Configuration section, `file` to
# compare the whole content. Compared through files, so trailing newlines count.
config_cmp_src="${session_dir}/config-cmp-src.tmp"
config_cmp_head="${session_dir}/config-cmp-head.tmp"
rc_config_differs() { # path what
	local path="$1" what="$2" src_ok=false head_ok=false
	rc_config_read "$path" >"$config_cmp_src" && src_ok=true
	rc_config_head_read "$path" >"$config_cmp_head" && head_ok=true
	if ! $head_ok; then
		# Something at the path that is not a readable regular file (a
		# symlink, a directory) is a change in its own right: turning a
		# config file into a link is how one would smuggle content in.
		[[ -e "${review_root}/${path}" || -L "${review_root}/${path}" ]] && return 0
		$src_ok
		return
	fi
	$src_ok || return 0
	if [[ "$what" == block ]]; then
		rc_config_block <"$config_cmp_src" >"${config_cmp_src}.blk"
		rc_config_block <"$config_cmp_head" >"${config_cmp_head}.blk"
		! cmp -s "${config_cmp_src}.blk" "${config_cmp_head}.blk"
	else
		! cmp -s "$config_cmp_src" "$config_cmp_head"
	fi
}

# Candidates as parallel arrays: path relative to the review's directory, and
# how to compare it.
config_cand_path=()
config_cand_what=()
declare -A config_seen
rc_config_candidate() { # path what
	[[ -z "${config_seen[$1]:-}" ]] || return 0
	config_seen["$1"]=1
	config_cand_path+=("$1")
	config_cand_what+=("$2")
}
rc_config_candidate AGENTS.md block
rc_config_candidate CLAUDE.md block
[[ -z "$constitution_accepted_path" ]] || rc_config_candidate "$constitution_accepted_path" file
# Pack names from both sides: a pack the change deleted is only at the source,
# one it added only in the tree. The name rules are the loader's, so a name
# that could never have been loaded as a pack is not a candidate.
config_pack_names=()
while IFS= read -r -d '' pack_path; do
	config_pack_names+=("${pack_path##*/}")
done < <(rc_config_pack_paths || true)
for pack_path in "${review_root}/.review-council/packs/"*.md; do
	[[ -e "$pack_path" || -L "$pack_path" ]] && config_pack_names+=("${pack_path##*/}")
done
for pack_name in "${config_pack_names[@]}"; do
	[[ "$pack_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.md$ ]] &&
		rc_config_candidate ".review-council/packs/${pack_name}" file
done

config_changed=()
for i in "${!config_cand_path[@]}"; do
	rel_path="${config_cand_path[$i]}"
	changed_path="${config_prefix}${rel_path}"
	if [[ "$review_root" != "." ]] && ! grep -qxF -- "$changed_path" "${session_dir}/changeset.txt"; then
		continue
	fi
	if rc_config_differs "$rel_path" "${config_cand_what[$i]}"; then
		# A filename is the change author's text; it goes into a one-line
		# tracking.md value, so control bytes are flattened first.
		config_changed+=("$(rc_single_line "$changed_path")")
	fi
done
rm -f "$config_cmp_src" "${config_cmp_src}.blk" "$config_cmp_head" "${config_cmp_head}.blk"
if ((${#config_changed[@]} > 0)); then
	# Tab-separated: rc_single_line has turned any tab inside a name into a
	# space, so a name cannot forge the separator, which ", " would not
	# guarantee. rc_parse_kv trims only trailing whitespace, so interior tabs
	# survive to the renderer.
	config_changed_line=$(
		IFS=$'\t'
		printf '%s' "${config_changed[*]}"
	)
else
	config_changed_line="none"
fi
