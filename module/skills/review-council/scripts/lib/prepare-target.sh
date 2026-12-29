# prepare-target.sh — PR metadata, target materialization, review mode, agent discovery.
#
# Sections 6-8 of the preparation pipeline, sourced by rc-prepare.sh in order.
# Not executable on its own: these are straight-line statements over the
# globals the caller and the earlier fragments set, exactly as they were
# when this was one 1,400-line file. An `exit` on a skip path still ends
# the whole program, because `source` runs in the same shell.
#
# Resolves WHAT is reviewed and WHO reviews it. Mode detection belongs here
# rather than with the changeset because agent discovery depends on it —
# the -code/-spec suffix is chosen from the mode.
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
# under the options it actually runs with — without it shellcheck assumes
# defaults and reports 22 SC2312 command-substitution warnings that do not
# apply. `-e` stays off deliberately; see the note in rc-prepare.sh.
set -uo pipefail

# ============================================================================
# SECTION 6: Fetch PR Metadata (if applicable)
# ============================================================================

pr_number=""
pr_title=""
pr_base=""
pr_head=""
pr_head_sha=""
pr_url=""
pr_state=""
pr_body=""
pr_status_checks=""
pr_created_at=""
# Set by rc_forge_fetch_pr when the pull request cannot be read: why, in a line.
pr_fetch_error=""

if [[ "$input_type" == "pr_number" ]] || [[ "$input_type" == "url" ]]; then
	pr_number="$input_value"

	# A pull request that cannot be read stops the review here, before anything
	# slow. Going on found no changes, and a wrong number, an expired login or a
	# dead network was reported as a pull request with nothing to review.
	pr_where="#${pr_number} of ${forge_owner}/${forge_repo}"
	if [[ -z "$forge_owner" || -z "$forge_repo" ]]; then
		json_output "skip" "Pull request #${pr_number} cannot be looked up: this repository has no origin that names a host and project to ask. A local path does not, nor does an http(s) URL with a port. Nothing was reviewed. For a pull request on GitHub or GitLab, give its full URL with --scope url. If a GitLab host's web address has a port, set it as that host's api_host in the GitLab CLI and leave it out of the URL. For any other host, check its branch out and review it with --base <target branch>."
		exit 0
	fi
	if [[ "$forge_tool" == "none" ]]; then
		json_output "skip" "Reading pull request ${pr_where} needs ${RC_FORGE_CLI}, which is not installed. Nothing was reviewed. Install it from ${RC_FORGE_CLI_URL}, run '${RC_FORGE_CLI} auth login', then re-run the review."
		exit 0
	fi

	if [[ "$forge_tool" != "none" ]]; then
		# The adapter for the detected forge, if any, was sourced by
		# rc-prepare.sh. Testing for the function rather than for the forge name
		# is what keeps this stage forge-agnostic: a forge whose adapter is not
		# installed falls through to the no-metadata path instead of needing a
		# branch here.
		if declare -F rc_forge_fetch_pr >/dev/null; then
			rc_forge_fetch_pr "$pr_number" "$forge_owner" "$forge_repo"
		fi
		if [[ -z "$pr_title" ]]; then
			pr_fetch_error="${pr_fetch_error:-the forge answered without its details}"
			# Named with its host, or the CLI asks its default one instead.
			pr_repo_arg="${forge_owner}/${forge_repo}"
			[[ "$forge_host" == "github.com" ]] || pr_repo_arg="${forge_host}/${pr_repo_arg}"
			pr_next=$(rc_next_step "$forge" "$forge_host" "$pr_fetch_error" \
				"Run '${RC_FORGE_PR_CMD} view ${pr_number} -R ${pr_repo_arg}' to see the problem in full, then re-run the review.")
			json_output "skip" "Could not read pull request ${pr_where}: ${pr_fetch_error%.}. Nothing was reviewed. ${pr_next}"
			exit 0
		fi
		# Every one-line value the forge supplied is the PR author's to write
		# and lands in line-oriented files (pr-metadata.txt, session.txt,
		# tracking.md) that are read first match wins, so none may carry a
		# line break or other control character. Done here, once, rather than
		# in each adapter or at each writer: this is the one point every forge's
		# values pass before any of them is written. pr_body and
		# pr_status_checks are multi-line by design and go only into their own
		# delimited sections of pr-metadata.txt; pr_head_sha is already
		# validated as 40-hex by the adapter.
		pr_title=$(rc_single_line "$pr_title")
		pr_base=$(rc_single_line "$pr_base")
		pr_head=$(rc_single_line "$pr_head")
		pr_url=$(rc_single_line "$pr_url")
		pr_state=$(rc_single_line "$pr_state")

		# Write pr-metadata.txt
		if [[ -n "$pr_title" ]]; then
			{
				echo "number: $pr_number"
				echo "title: $pr_title"
				echo "base: $pr_base"
				echo "head: $pr_head"
				echo "url: $pr_url"
				echo "state: $pr_state"
				echo ""
				echo "--- BODY ---"
				echo "$pr_body"
				echo "--- END BODY ---"

				if [[ -n "$pr_status_checks" ]]; then
					echo ""
					echo "--- STATUS CHECKS ---"
					echo "$pr_status_checks"
					echo "--- END STATUS CHECKS ---"
				fi
			} >"${session_dir}/pr-metadata.txt"
		fi
	fi
fi

# ============================================================================
# SECTION 6b: Materialize Target Repo (PR/URL scope, github and gitlab)
# ============================================================================

review_root="."
clone_status=""
# Why a pull request was not materialized, for the ok message (prepare-emit.sh):
# the review then reads the diff alone, and a cap's reason says how to lift it.
clone_skip_reason=""

if [[ "$input_type" == "pr_number" ]] || [[ "$input_type" == "url" ]]; then
	if [[ "$forge" == "github" || "$forge" == "gitlab" ]] && [[ -n "$pr_number" ]]; then
		# The host travels as --url whenever it is known. Without it the clone
		# script falls back to the forge's canonical host, and a self-hosted
		# GitLab project would be cloned from a same-named one on gitlab.com.
		# forge_host is a validated hostname and owner/repo are segment-gated
		# by prepare-repo.sh, so the URL holds nothing they did not. The `.git`
		# suffix keeps it the URL the clone script builds by default.
		clone_url_args=()
		[[ -n "$forge_host" ]] &&
			clone_url_args=(--url "https://${forge_host}/${forge_owner}/${forge_repo}.git")
		# The adapter has already read (and validated) the head commit. GitLab
		# materializes the archive at it, so the clone script need not ask;
		# GitHub checks it out, so the tree is the commit the diff was read at
		# even when the pull request moves on before the fetch.
		[[ -n "${pr_head_sha:-}" ]] &&
			clone_url_args+=(--head-sha "$pr_head_sha")
		clone_json=$(AGENTS_DIR="${AGENTS_DIR:-}" bash "$(dirname "$0")/rc-clone-target.sh" \
			--forge "$forge" --owner "$forge_owner" --repo "$forge_repo" \
			--pr "$pr_number" "${clone_url_args[@]}" 2>/dev/null || echo '{}')
		rr=$(echo "$clone_json" | jq -r '.review_root // "."' 2>/dev/null || echo ".")
		[[ -n "$rr" && "$rr" != "null" ]] && review_root="$rr"
		# `in_place` means the operator's working tree IS the pull request head.
		# prepare-config.sh needs to know: there, the tree is the change, and its
		# configuration must come from the PR base instead.
		clone_status=$(jq -r '.status // empty' <<<"$clone_json" 2>/dev/null) || clone_status=""
		if [[ "$clone_status" != "ok" && "$clone_status" != "in_place" ]]; then
			clone_skip_reason=$(jq -r '.message // empty' <<<"$clone_json" 2>/dev/null) || clone_skip_reason=""
			clone_skip_reason=$(rc_single_line "${clone_skip_reason:-the clone script gave no reason.}")
		fi
	fi
fi

# ============================================================================
# SECTION 6c: Fetch PR Diff (PR/url scope) — used by mode detection and Section 9
# ============================================================================

# Take the PR diff once, independent of mode. Section 7 auto-detect and
# Section 9 changeset capture both reuse this cache. Taking it here (not inside
# the auto-detect branch) keeps explicit --mode runs from yielding an empty
# changeset on PR/url scope.
#
# diff.patch must be git's plain format with a/ b/ prefixes whatever the
# operator configured: color.diff=always, diff.external, diff.mnemonicPrefix,
# diff.noprefix, diff.relative or a textconv driver would each hide a symlink
# section from rc-check-symlinks.sh, or name it at the wrong path. A moved
# submodule must show too: diff.submodule and diff.ignoreSubmodules, or an
# `ignore = all` in the reviewed tree's .gitmodules, would reformat or drop it.
# `untracked` is git's own default, stated so that neither can override it.
# Shared with Section 9 (prepare-changes.sh).
git_diff_plain=(diff --no-color --no-ext-diff --no-textconv --no-relative --src-prefix=a/ --dst-prefix=b/
	--submodule=short --ignore-submodules=untracked)
pr_diff_cache=""
forge_base_sha=""
if [[ -f "${session_dir}/pr-metadata.txt" ]] && [[ "$forge_tool" != "none" ]]; then
	pr_diff_cache=$(mktemp "${session_dir}/pr-diff-cache.XXXXXX")
	# The commit the forge diffs against, for the verdict header's Reviewed
	# line (prepare-emit.sh records it as Base SHA) and for the local diff
	# below. Asked of the forge, not of git: this checkout may be a clone
	# without the base branch at all, or hold a stale remote-tracking ref.
	# Optional like every enrichment: an adapter without it, or a forge that
	# cannot say, leaves it empty and the header names only the head. The
	# adapter answers with a full commit id or nothing; anything else is
	# dropped here as well, since the value is written into session.txt.
	if declare -F rc_forge_fetch_merge_base >/dev/null; then
		forge_base_sha=$(rc_forge_fetch_merge_base "$pr_number" "$forge_owner" "$forge_repo" "$pr_head_sha")
		[[ "$forge_base_sha" =~ ^[0-9a-f]{40}$ ]] || forge_base_sha=""
	fi

	# Git first. The merge-base and the head are commit ids, so any repository
	# holding both yields the forge's own diff, and the review root does
	# whenever there is one: a clone fetched the head and with it every
	# ancestor, the merge-base included, and an in-place checkout stands at
	# the head. The ancestry test is what proves it holds both; a shallow
	# clone, an archive or a diff-only review does not. Taken here, the diff
	# is pinned to the head the tree was checked out at. The forge's answers
	# for whatever the head is when it is asked, so a push between reading the
	# head and fetching the diff gave reviewers one commit's diff and
	# another's files. Git also has no size limit; GitHub refuses the diff of
	# a pull request changing more than 300 files.
	pr_diff_local_failure=""
	# What the user should do if the forge does not serve the diff either.
	pr_diff_next="Run '${RC_FORGE_PR_CMD} checkout ${pr_number}' in a clone of ${forge_owner}/${forge_repo} and re-run the review there."
	# Both git calls below may reach the network: the ancestry test in a partial
	# clone that lacks a commit, the diff in a blobless clone that lacks a blob.
	# They run in the clone's network environment and under a bound, as the
	# clone did.
	pr_diff_host="${forge_host:-}"
	[[ -n "$pr_diff_host" || "$forge" != "github" ]] || pr_diff_host="github.com"
	rc_git_network_env "$forge" "$pr_diff_host"
	# The author decides how large the diff is, and prepare-changes.sh holds it
	# in memory.
	pr_diff_max=$(cap_from_env REVIEW_COUNCIL_DIFF_MAX_BYTES 52428800)
	if [[ -z "$forge_base_sha" ]]; then
		pr_diff_local_failure="the forge did not report the merge-base it diffs against"
		pr_diff_next="Re-run the review: the forge may answer the next time. If it does not, check its status page."
	elif [[ ! "${pr_head_sha:-}" =~ ^[0-9a-f]{40}$ ]]; then
		pr_diff_local_failure="the forge did not report the head commit"
		pr_diff_next="Re-run the review: the forge may answer the next time. If it does not, check its status page."
	elif ! rc_timeout 30 "${RC_GIT_NO_PROMPT[@]}" GIT_NO_LAZY_FETCH=1 \
		git -C "$review_root" merge-base --is-ancestor "$forge_base_sha" "$pr_head_sha" >/dev/null 2>&1; then
		# No lazy fetch: after a skipped clone this asks the operator's own
		# directory, and a partial clone there would download the head's history
		# just to answer. Git older than 2.45 ignores the variable; the time
		# limit still holds.
		pr_diff_local_failure="no local checkout holds the merge-base ${forge_base_sha:0:12} below the head ${pr_head_sha:0:12}"
		# Why there is none, and what to do, when the clone script said. Its
		# "reviewing from diff only" is dropped: whether there is a diff to
		# review is not known yet.
		if [[ -n "$clone_skip_reason" ]]; then
			clone_skip_cause="${clone_skip_reason%%; reviewing from diff only.*}"
			pr_diff_local_failure+=". The pull request was not materialized: ${clone_skip_cause%.}"
			[[ "$clone_skip_reason" != *"; reviewing from diff only. "* ]] ||
				pr_diff_next="${clone_skip_reason#*; reviewing from diff only. }"
		elif pr_diff_shallow=$(git -C "$review_root" rev-parse --is-shallow-repository 2>/dev/null) &&
			[[ "$pr_diff_shallow" == "true" ]]; then
			# A cached clone is reused as it is, so a re-run alone stops here too.
			if [[ "$clone_status" == "in_place" ]]; then
				pr_diff_local_failure+=", as this checkout is shallow"
				pr_diff_next="Run 'git fetch --unshallow' and re-run the review."
			elif pr_diff_git_dir=$(git -C "$review_root" rev-parse --git-common-dir 2>/dev/null); then
				pr_diff_local_failure+=", as the cached clone is shallow"
				pr_diff_next="Delete ${pr_diff_git_dir%/.git} and re-run the review to clone its history."
			fi
		fi
	else
		# The review tree is the pull request's, and git takes .gitattributes
		# from the work tree, then from the index: a line `auth.go -diff` there
		# would reduce that file to "Binary files differ", its removed lines
		# gone, with status 0. An empty work tree and no index leave git no
		# attributes but the operator's own; content still decides what is
		# binary. It starts in the empty tree as well (-C), since attribute
		# files are opened relative to the current directory, which for an
		# in-place review is the checkout. (--attr-source does the same, but
		# needs git 2.41.)
		pr_diff_status=0
		pr_diff_error=""
		pr_diff_empty="${pr_diff_cache}.empty"
		if pr_diff_git_dir=$(git -C "$review_root" rev-parse --absolute-git-dir 2>/dev/null) &&
			mkdir "$pr_diff_empty"; then
			# Read to one byte past the cap: enough to know it is over. Git's
			# stderr goes around the pipe, to the capture.
			pr_diff_error=$({
				rc_timeout 120 "${RC_GIT_NO_PROMPT[@]}" ${RC_GIT_GH_AUTH[@]+"${RC_GIT_GH_AUTH[@]}"} \
					GIT_INDEX_FILE="${pr_diff_empty}/index" \
					git -C "$pr_diff_empty" --git-dir="$pr_diff_git_dir" --work-tree="$pr_diff_empty" \
					"${git_diff_plain[@]}" "$forge_base_sha" "$pr_head_sha" -- 2>&3 |
					head -c "$((pr_diff_max + 1))" >"$pr_diff_cache"
			} 3>&1) || pr_diff_status=$?
			rm -rf "$pr_diff_empty"
			# Cut short by `head`, git reports a broken pipe. That is the cap,
			# judged below, not a failure to ask the forge about.
			pr_diff_bytes=$(wc -c <"$pr_diff_cache")
			((pr_diff_bytes <= pr_diff_max)) || pr_diff_status=0
		else
			pr_diff_status=1
			pr_diff_error="no scratch directory, or no git directory, to diff in"
		fi
		if [[ "$pr_diff_status" -ne 0 ]]; then
			: >"$pr_diff_cache"
			pr_diff_error=$(rc_why_failed "git" "$pr_diff_status" 120 "$pr_diff_error")
			pr_diff_next=$(rc_next_step "$forge" "$pr_diff_host" "$pr_diff_error" "$pr_diff_next")
			pr_diff_local_failure="git could not diff ${forge_base_sha:0:12}..${pr_head_sha:0:12} in the review tree: ${pr_diff_error}"
			echo "rc-prepare: ${pr_diff_local_failure}; asking the forge for the diff of #${pr_number}, which may be of a later head" >&2
		fi
	fi

	# The forge when git could not answer. Called in this shell, not in
	# `$( )`: an adapter may cache state across its calls (gitlab.sh's login
	# gate), so its reason goes through a file. A refusal (non-zero) leaves
	# no diff at all, and the review stops naming both reasons rather than
	# reporting an empty change: an empty file then is not the forge saying
	# there is nothing to review.
	if [[ -n "$pr_diff_local_failure" ]] && declare -F rc_forge_fetch_diff >/dev/null; then
		if ! rc_forge_fetch_diff "$pr_number" "$forge_owner" "$forge_repo" "$pr_diff_cache" "$pr_diff_max" \
			>"${pr_diff_cache}.reason"; then
			pr_diff_refusal=$(<"${pr_diff_cache}.reason")
			rm -f "${pr_diff_cache}.reason"
			pr_diff_refusal=$(rc_single_line "${pr_diff_refusal:-the forge gave no reason}")
			json_output "skip" "The forge did not serve the diff of #${pr_number} (${pr_diff_refusal}), and it could not be built locally: ${pr_diff_local_failure}. Nothing was reviewed. ${pr_diff_next}"
			exit 0
		fi
		rm -f "${pr_diff_cache}.reason"
		if [[ -z "$forge_base_sha" && -s "$pr_diff_cache" ]]; then
			echo "rc-prepare: the forge did not report the merge-base of #${pr_number}; the verdict header names only the head commit" >&2
		fi
	fi

	# Refused whole, whoever made it: a cut-off diff would hide changes.
	pr_diff_bytes=$(wc -c <"$pr_diff_cache")
	if ((pr_diff_bytes > pr_diff_max)); then
		rm -f "$pr_diff_cache"
		json_output "skip" "The diff of #${pr_number} is larger than REVIEW_COUNCIL_DIFF_MAX_BYTES (${pr_diff_max} bytes). Nothing was reviewed. Set REVIEW_COUNCIL_DIFF_MAX_BYTES above ${pr_diff_max} and re-run the review."
		exit 0
	fi
fi

# ============================================================================
# SECTION 6d: Exclusion Lists, and the Walk That Honours Them
# ============================================================================

SMART_EXCLUDES=(
	"node_modules/"
	"vendor/"
	".git/"
	".next/"
	".nuxt/"
	"dist/"
	"build/"
	"out/"
	"__pycache__/"
	".pytest_cache/"
	"target/"
	"coverage/"
	".nyc_output/"
	"package-lock.json"
	"go.sum"
	"yarn.lock"
	"pnpm-lock.yaml"
	"Gemfile.lock"
	"poetry.lock"
	"Cargo.lock"
	"composer.lock"
)

# Succeed when <path> lies under an excluded directory or is an excluded file.
# The changeset builder and the test-suite count (#136) filter git's file list
# with it; rc_walk_files below prunes the same list during a walk.
rc_smart_excluded() { # path
	local pattern
	for pattern in "${SMART_EXCLUDES[@]}"; do
		if [[ "$pattern" == */ ]]; then
			[[ "$1" == "$pattern"* || "$1" == *"/$pattern"* ]] && return 0
		elif [[ "${1##*/}" == "$pattern" ]]; then
			return 0
		fi
	done
	return 1
}

# Basename globs for files that commonly hold credentials. Applied only to trees
# walked outside a git repository, where no ignore list exists: inside one,
# untracked files already honour .gitignore, which is where .env and keys live.
# A file named explicitly in --scope paths is never dropped — naming it is the
# intent. Matched as globs (unquoted on the right of ==), unlike SMART_EXCLUDES.
CREDENTIAL_EXCLUDES=(
	".env"
	".env.*"
	"*.pem"
	"*.key"
	"*.p12"
	"*.pfx"
	"*.jks"
	"*.kdbx"
	"id_rsa"
	"id_dsa"
	"id_ecdsa"
	"id_ed25519"
	".netrc"
	".pgpass"
	".npmrc"
	".pypirc"
	"credentials"
	"credentials.json"
)

# Every regular file under the start points, relative to the current
# directory, without descending into an excluded directory. The four walks
# outside git (both changeset builders and both mode-detection branches) share
# it. Pruning during the walk rather than filtering after it is what keeps a
# vendored tree from costing a full traversal (a 3000-file node_modules took
# 80s) and from voting when auto mode classifies the files. The directory
# patterns are the same SMART_EXCLUDES the changeset builder filters with, so
# a pruned path is one it would have dropped anyway. A leading `-` becomes
# `./-`: find reads a dash-first start point as part of its expression, so a
# target named `-delete` deleted the working directory.
#
# Returns non-zero when find could not read part of the tree (the output is
# still every file it could). Callers record that with
# `|| rc_walk_incomplete=true` rather than discarding it, so the result message
# can say part of the tree went unreviewed; a bare assignment would also trip
# the error trap under pipefail.
rc_walk_incomplete=false
rc_walk_files() { # start...
	local pattern
	local prune=()
	for pattern in "${SMART_EXCLUDES[@]}"; do
		[[ "$pattern" == */ ]] && prune+=(-name "${pattern%/}" -o)
	done
	unset 'prune[${#prune[@]}-1]'
	find "${@/#-/./-}" \( -type d \( "${prune[@]}" \) -prune \) -o -type f -print 2>/dev/null |
		sed 's|^\./||'
}

# Print the lines of stdin that are one of the given scope paths or lie under
# one — never merely something starting with one. `$file == $fp*` admitted
# `src/auth.go.bak` for a filter of `src/auth.go`, and `src/quiet.go` for a
# filter of `src/q`: a review that quietly covers files nobody named. Mode
# detection and changeset capture both filter through this, so the files that
# decide the mode are the files that get reviewed.
rc_filter_to_scope() { # path...
	local file fp
	while IFS= read -r file; do
		[[ -z "$file" ]] && continue
		for fp in "$@"; do
			fp="${fp%/}"
			if [[ "$file" == "$fp" ]] || [[ "$file" == "$fp/"* ]]; then
				printf '%s\n' "$file"
				break
			fi
		done
	done
}

# What counts as a spec is defined once, here, and read by mode detection and
# by every spec-mode discovery branch in prepare-changes.sh. Detection used to
# carry its own shorter list, so a file could select spec mode and then fail
# spec capture's filter — the run reported "No spec artifacts found" for the
# very file that chose the mode.
#
# Extensions. `.mdx` is what Mintlify, Docusaurus and Nextra publish, and
# what the MCP specification itself is written in; `.rst` is Sphinx and
# `.adoc` is AsciiDoc. Excluding them made spec mode unusable on most modern
# documentation sites for no reason a user could discover.
#
# Directories. This list can only ever be a guess at someone else's layout,
# so both it and the extension list are overridable. Bare `docs/` is
# deliberately absent: it is where projects keep tutorials, blog posts and
# release notes as well as specs, and sweeping all of it turns a spec review
# into a review of the whole site. A project that does want that says so
# with REVIEW_COUNCIL_SPEC_DIRS.
IFS=', ' read -ra spec_exts <<<"${REVIEW_COUNCIL_SPEC_EXTS:-md mdx markdown txt rst adoc}"
IFS=', ' read -ra spec_default_dirs <<<"${REVIEW_COUNCIL_SPEC_DIRS:-specs docs/specs docs/specification docs/design docs/superpowers docs/rfcs docs/adr rfcs adr design}"

# find(1) predicate for the extension set: `\( -name "*.md" -o … \)`.
spec_find_args=()
for ext in "${spec_exts[@]}"; do
	[[ -z "$ext" ]] && continue
	[[ ${#spec_find_args[@]} -gt 0 ]] && spec_find_args+=(-o)
	spec_find_args+=(-name "*.${ext}")
done

# The same set as an anchored ERE, for filtering a list of changed paths
# rather than walking the tree. Built from the same array so the two forms
# cannot drift.
spec_ext_re=$(
	IFS='|'
	printf '%s' "${spec_exts[*]}"
)
spec_dir_re=$(
	IFS='|'
	printf '%s' "${spec_default_dirs[*]}"
)

# A changed path is a spec when it has a spec extension under a spec
# directory, or is one of the planning documents a spec workflow writes
# wherever it keeps them (feature-spec.md, plan.md, tasks.md, ...). The name
# must be a whole word: unanchored, respec.md and redesign.md were specs too.
rc_is_spec_path() { # path
	{ [[ "$1" =~ \.(${spec_ext_re})$ ]] && [[ "$1" =~ ^(${spec_dir_re})/ ]]; } ||
		[[ "$1" =~ (^|/|[-_.])(spec|plan|tasks|design|research)\.md$ ]]
}

# ============================================================================
# SECTION 7: Determine Review Mode
# ============================================================================

mode="code"
mode_reason="default"
mode_from_changeset=false

# The flag parser admits only code, specs or auto, so this branch is
# exhaustive rather than a catch-all: reaching the else means "code".
if [[ -n "$mode_override" ]] && [[ "$mode_override" != "auto" ]]; then
	if [[ "$mode_override" == "specs" ]]; then
		mode="spec"
		mode_reason="explicit override"
	else
		mode="code"
		mode_reason="explicit override"
	fi
else
	# Auto-detect mode, from the same file set the changeset builder will
	# capture for this scope. Detection once read `base...HEAD` for every git
	# scope it had no branch for, so `--scope range HEAD~1..HEAD` on a merged
	# commit classified an empty list, found a gitignored spec directory on
	# disk, and resolved to spec mode — and spec capture then dropped every
	# Terraform file the range actually changed. Nothing was reviewed.
	changeset_for_mode_detection=""
	# A range or a PR names its changeset outright. Documents outside it say
	# nothing about what it is, so an empty one stays empty rather than being
	# classified by whatever spec directories happen to be on disk.
	mode_scope_explicit=false
	IFS=',' read -ra mode_filter_paths <<<"${scope_dir:-}"

	if [[ -n "${pr_diff_cache:-}" ]] && [[ -f "${pr_diff_cache:-}" ]]; then
		# Reuse the PR diff fetched in Section 6c
		changeset_for_mode_detection=$(grep '^diff --git' "$pr_diff_cache" |
			sed -E 's|^diff --git a/(.*) b/.*|\1|' || echo "")
		if [[ -n "${scope_dir:-}" ]]; then
			changeset_for_mode_detection=$(rc_filter_to_scope "${mode_filter_paths[@]}" <<<"$changeset_for_mode_detection")
		fi
		mode_scope_explicit=true
	elif [[ "$input_type" == "ref_range" ]]; then
		require_resolvable_range "$input_value"
		changeset_for_mode_detection=$(git diff --name-only --ignore-submodules=untracked "$input_value" -- 2>/dev/null | rc_unquote_lines || echo "")
		if [[ -n "${scope_dir:-}" ]]; then
			changeset_for_mode_detection=$(rc_filter_to_scope "${mode_filter_paths[@]}" <<<"$changeset_for_mode_detection")
		fi
		mode_scope_explicit=true
	elif [[ "$input_type" == "all" ]] && ! $rc_no_git; then
		# `--scope all` reviews every tracked and untracked non-ignored file, so
		# that is what it classifies as — not a branch diff that is empty on a
		# clean main.
		changeset_for_mode_detection=$(git ls-files 2>/dev/null || echo "")
		changeset_for_mode_detection+=$'\n'$(git ls-files --others --exclude-standard 2>/dev/null || echo "")
		if [[ -n "${scope_dir:-}" ]]; then
			changeset_for_mode_detection=$(rc_filter_to_scope "${mode_filter_paths[@]}" <<<"$changeset_for_mode_detection")
		fi
	elif [[ -n "${scope_dir:-}" ]]; then
		# Classify what is actually under review, not the branch it sits on.
		# Detection read the whole branch diff regardless of scope, so naming a
		# single Go file on a branch that had otherwise touched only docs came
		# back mode=spec: the spec council reviewing source, the code personas
		# and every code convention pack never dispatched. The file the user
		# named is the strongest statement of intent available here.
		#
		# A named file classifies as itself; a named directory contributes what
		# changed under it, which is what that scope reviews. Both use the same
		# comma-separated split the changeset builder does, so the two cannot
		# disagree about what was named.
		IFS=',' read -ra mode_scope_paths <<<"$scope_dir"
		for mode_scope_path in "${mode_scope_paths[@]}"; do
			if [[ -f "$mode_scope_path" ]]; then
				changeset_for_mode_detection+="${mode_scope_path}"$'\n'
			elif $rc_no_git; then
				# Outside git a directory reviews every file under it, so that
				# is what it classifies as.
				mode_scope_files=$(rc_walk_files "$mode_scope_path") || rc_walk_incomplete=true
				[[ -n "$mode_scope_files" ]] && changeset_for_mode_detection+="${mode_scope_files}"$'\n'
			else
				# Committed, staged and unstaged changes under the directory: what
				# the changeset builder captures for it. A directory with none
				# contributes only blank lines, which the normalisation after this
				# chain removes.
				changeset_for_mode_detection+=$(git diff --name-only --ignore-submodules=untracked "${base_branch}...HEAD" -- "$mode_scope_path" 2>/dev/null | rc_unquote_lines || echo "")$'\n'
				changeset_for_mode_detection+=$(git diff --name-only HEAD --ignore-submodules=untracked -- "$mode_scope_path" 2>/dev/null | rc_unquote_lines || echo "")$'\n'
			fi
		done
	elif $rc_no_git; then
		# Outside git `--scope all` reviews the whole tree, so the tree is what
		# it classifies as. A git diff here is always empty, which sent any
		# plain directory holding a specs/ folder to spec mode.
		changeset_for_mode_detection=$(rc_walk_files .) || rc_walk_incomplete=true
	else
		# The branch plus staged and unstaged work: what `--scope changed`
		# captures. Committed-only detection sent a staged code change on a
		# clean branch to the on-disk spec search below.
		changeset_for_mode_detection=$(git diff --name-only --ignore-submodules=untracked "${base_branch}...HEAD" 2>/dev/null | rc_unquote_lines || echo "")
		changeset_for_mode_detection+=$'\n'$(git diff --name-only HEAD --ignore-submodules=untracked 2>/dev/null | rc_unquote_lines || echo "")
	fi
	# Blank lines are not files. Left in, a scope with no changes is not the
	# empty string: the no-changes branch below is skipped, classification
	# counts zero files of either kind, and the run silently resolves to spec.
	changeset_for_mode_detection=$(sed '/^$/d' <<<"$changeset_for_mode_detection")

	# Check if changeset is empty first
	if [[ -z "$changeset_for_mode_detection" ]] && $mode_scope_explicit; then
		# Code mode's capture reports the empty changeset truthfully; spec mode
		# would report missing spec directories the request never asked about.
		mode="code"
		mode_reason="requested changeset is empty"
	elif [[ -z "$changeset_for_mode_detection" ]]; then
		# Empty changeset - check for spec artifacts to decide mode
		has_specs=false
		for dir in "${spec_default_dirs[@]}"; do
			if [[ -d "$dir" ]] && [[ ${#spec_find_args[@]} -gt 0 ]] &&
				find "${dir/#-/./-}" -type f \( "${spec_find_args[@]}" \) -print -quit 2>/dev/null | grep -q .; then
				has_specs=true
				break
			fi
		done

		if $has_specs; then
			mode="spec"
			mode_reason="no changes, spec artifacts present"
		else
			mode="code"
			mode_reason="no changes, no spec artifacts"
		fi
	else
		# Spec capture reads this: a mode chosen from changed files must review
		# those files, not sweep the spec directories as a scopeless run does.
		mode_from_changeset=true
		# Classify files
		spec_files=0
		code_files=0

		while IFS= read -r file; do
			[[ -z "$file" ]] && continue

			if rc_is_spec_path "$file"; then
				spec_files=$((spec_files + 1))
			else
				code_files=$((code_files + 1))
			fi
		done <<<"$changeset_for_mode_detection"

		if [[ $code_files -gt 0 ]]; then
			mode="code"
			mode_reason="code files changed"
		else
			mode="spec"
			mode_reason="only spec files changed"
		fi
	fi
fi

# ============================================================================
# SECTION 8: Discover Agents
# ============================================================================

if [[ -z "${AGENTS_DIR:-}" ]]; then
	json_output "skip" "AGENTS_DIR is not set, so there are no reviewers to run. Set it to the directory holding the installed divisor-*.md agent files and re-run."
	exit 0
fi

agents=()
suffix="code"
[[ "$mode" == "spec" ]] && suffix="spec"

for agent_file in "${AGENTS_DIR}"/divisor-*-"${suffix}".md; do
	[[ -f "$agent_file" ]] || continue
	agent_name=$(basename "$agent_file" ".md")
	agents+=("$agent_name")
done

if [[ ${#agents[@]} -eq 0 ]]; then
	json_output "skip" "No ${mode} reviewer agents found in ${AGENTS_DIR}. Point AGENTS_DIR at the directory holding the divisor-*-${mode}.md files, or reinstall the review-council module, and re-run."
	exit 0
fi

# The council the module ships, as base names. Discovery above stays the sole
# source of truth for who is DISPATCHED — this roster only answers the separate
# question of who is MISSING, so a partial install cannot publish a report that
# reads as full coverage. Before this existed, tracking.md carried the literal
# string "none" and no phase ever updated it: a host with two of five personas
# produced a review whose Discovery Summary claimed nothing was absent.
#
# The list mirrors the persona table in phases/delegate.md, and
# test-rc-doc-guards.sh diffs the two so neither can drift — the same guard the
# module already puts on RC_TOP_KEYS vs verdict-schema.json and on the severity
# list shared across five scripts. Keep it on one line: the test extracts it
# with sed.
RC_PERSONAS=(adversary curator guard sre testing)

agents_absent=()
for persona in "${RC_PERSONAS[@]}"; do
	[[ -f "${AGENTS_DIR}/divisor-${persona}-${suffix}.md" ]] && continue
	agents_absent+=("divisor-${persona}-${suffix}")
done
# Joined with ", " for the tracking line; "none" when the roster is complete.
# A persona present on disk but outside the roster is not reported here — it is
# discovered, dispatched, and counted, and calling an extra reviewer "absent"
# would invert the field's meaning.
# Joined with printf rather than IFS: "${array[*]}" separates on the FIRST
# character of IFS only, so IFS=', ' yields a comma with no space.
if [[ ${#agents_absent[@]} -eq 0 ]]; then
	agents_absent_line="none"
else
	agents_absent_line=$(printf '%s, ' "${agents_absent[@]}")
	agents_absent_line="${agents_absent_line%, }"
fi
