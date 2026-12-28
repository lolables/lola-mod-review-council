#!/usr/bin/env bash
# The GitHub half of the forge adapter contract: every `gh` invocation the batch
# scripts make lives here, behind forge_* functions that prs.sh and the entry
# scripts call. Source this file; do not execute it.
#
# Requires nothing else to be sourced first, but prs.sh and the entry scripts
# call these functions and so need it sourced before they run.
#
# Every function reads the global REPO ("owner/name"), which resolve_target
# sets. Output shapes are the contract: another forge's adapter answers the
# same questions in the same shapes.
#
# shellcheck shell=bash
# shellcheck disable=SC2250 # Bare $var, as every other shell source here writes
# it. Enabling the braces-always style in these files would make them the only
# ones of their kind in the tree; consistency is worth more than the check.
#
# shellcheck disable=SC2154 # REPO and TARGET_PR are set by resolve_target in
# target.sh before any function here runs. `shellcheck -x` resolves them through
# the entry script, but `task lint` also checks this file standalone, where they
# look unassigned.

[[ -n "${_RC_FORGE_GITHUB_LOADED:-}" ]] && return 0
_RC_FORGE_GITHUB_LOADED=1

# forge_auth_check -> returns when gh is authenticated; otherwise explains and
# exits 1. `exit`, not `return`: this runs at the top level of an entry script,
# where it is the same unconditional stop require_commands makes.
forge_auth_check() {
	gh auth status >/dev/null 2>&1 || {
		echo "gh is not authenticated. Run 'gh auth login' (or set GITHUB_TOKEN)." >&2
		exit 1
	}
}

# forge_collect_prs -> "<number>\t<headRefOid>\t<updatedAt>" lines on stdout,
# newest first (a named PR carries no updatedAt: nothing filters it), and one of:
#
#   0  the lookup answered. Output may still be empty, which means the
#      repository genuinely has no open PRs.
#   1  a PR was named (TARGET_PR) and could not be read.
#   2  the listing itself failed.
#
# THIS IS THE ONE LOOKUP HERE THAT FAILS LOUD. Everywhere else an unanswered gh
# call means "review it". Here an empty answer is indistinguishable from "there
# is nothing to review", so failing open would turn a typo'd --repo, a 502 or a
# secondary rate limit into "everything is reviewed, nothing to do" — a silent
# success at zero work, which for a tool that spends money and comments in
# public is the worst outcome available.
forge_collect_prs() {
	local raw
	if [[ -n "${TARGET_PR:-}" ]]; then
		raw="$(gh pr view "$TARGET_PR" --repo "$REPO" \
			--json number,headRefOid --jq '[.number, .headRefOid] | @tsv' 2>/dev/null)" || return 1
		[[ -n "$raw" ]] || return 1
	else
		# gh's own stderr is left alone here: when this fails the operator is
		# about to be told the listing broke, and gh's message is the only
		# thing that says why.
		raw="$(gh pr list --repo "$REPO" --state open --limit 500 \
			--json number,headRefOid,updatedAt --jq 'sort_by(.number) | reverse | .[] | [.number, .headRefOid, .updatedAt] | @tsv')" || return 2
	fi
	printf '%s' "$raw"
}

# forge_comments_for <pr> -> the PR's comment timeline as gh returns it
# ({comments: [...]}), or empty on failure. Fetched once per PR and handed to
# each reader in comments.sh, so one request answers the verdict, the re-review
# requests and the rate-limit ledger.
#
# GraphQL names a GitHub App "ci-bot" where REST, CODEOWNERS and a review say
# "ci-bot[bot]", so a declared "ci-bot[bot]" would never match a verdict. When
# one is declared, comment authors are renamed from the REST list, joined on
# the id (a GraphQL comment id is the REST node_id), and only for Bot-typed
# accounts. The declared name is not stripped of "[bot]" instead: a user who
# registered the bare name would then pass as the app. A failed REST read
# renames nothing, so the bot's verdict does not count, which reviews more,
# never less. The rename applies to every Bot-typed commenter, not only the
# declared ones: a renamed "x[bot]" fails forge_member_can_write's login check,
# so a bot can never be a re-review requester (fails closed). Once any "[bot]"
# account is declared, a declared bare "x" no longer matches the app, which is
# correct. Needs load_council_accounts to have run.
forge_comments_for() {
	local timeline bots
	timeline="$(gh pr view "$1" --repo "$REPO" --json comments 2>/dev/null)" || return 0
	if jq -e 'any(.[]; endswith("[bot]"))' <<<"${COUNCIL_ACCOUNTS_JSON:-[]}" >/dev/null 2>&1; then
		bots="$(gh api --paginate "repos/${REPO}/issues/$1/comments" \
			--jq '.[] | select(.user.type == "Bot") | {(.node_id): .user.login}' 2>/dev/null)" || bots=""
		bots="$(jq -sc 'add // {}' <<<"$bots" 2>/dev/null)" || bots='{}'
		timeline="$(jq -c --argjson bots "$bots" \
			'.comments |= map(if $bots[.id] then .author.login = $bots[.id] else . end)' <<<"$timeline")" || return 0
	fi
	printf '%s\n' "$timeline"
}

# forge_member_can_write <login> -> success when the account has admin or write
# access to REPO. FAILS CLOSED: any unreadable answer is a refusal, because the
# caller is deciding whether a stranger may spend the review budget.
#
# `.permission` is the legacy four-value field (admin|write|read|none) and it
# folds the finer roles the way this wants them folded: maintain reports as
# write, triage reports as read. Triage can label and close but cannot push,
# and should not be able to spend the API budget either.
# forge_read_file <path> -> the file's content on the default branch. Status 0
# with the content, possibly empty, so an empty file is told from a missing
# one. Status 1 when the file is absent (HTTP 404) or is not a regular file.
# Status 2 for any other failure (network, 5xx, rate limit, a failed raw
# fetch): the caller cannot tell whether the file exists, and must not read
# the next location as if it did not. <path> is one of the fixed configuration
# paths, gated anyway since it goes into a URL. Decoded by jq, not base64(1),
# whose flags differ between GNU and BSD. The contents API returns no content
# for a file over 1 MB (encoding "none"); that one is fetched again as raw
# bytes.
#
# gh's stderr rides along in $out so the failure can be classified; on success
# the program's marker letter must come first, and anything else is a failure.
forge_read_file() {
	local out
	[[ "$1" =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ && "$1" != *..* ]] || return 1
	if ! out="$(gh api "repos/${REPO}/contents/$1" --jq 'if type != "object" or .type != "file" then error("not a file")
		elif .encoding == "base64" then "b" + (.content | gsub("\n"; "") | @base64d)
		else "r" end' 2>&1)"; then
		[[ "$out" == *"HTTP 404"* || "$out" == *"not a file"* ]] && return 1
		return 2
	fi
	case "$out" in
	b*) printf '%s' "${out#b}" ;;
	r*) gh api -H 'Accept: application/vnd.github.raw+json' "repos/${REPO}/contents/$1" 2>/dev/null || return 2 ;;
	*) return 2 ;;
	esac
}

forge_member_can_write() {
	local login="$1" perm
	# The login is interpolated into an API path. GitHub logins are alphanumeric
	# with hyphens; anything else is refused rather than sent.
	[[ "$login" =~ ^[A-Za-z0-9-]+$ ]] || return 1
	perm="$(gh api "repos/${REPO}/collaborators/${login}/permission" \
		--jq '.permission' 2>/dev/null || true)"
	[[ "$perm" = "admin" || "$perm" = "write" ]]
}

# forge_commit_emails <pr> -> one commit-author email per line, or empty on
# failure.
forge_commit_emails() {
	gh pr view "$1" --repo "$REPO" --json commits \
		--jq '.commits[].authors[].email' 2>/dev/null || true
}

# forge_is_approved <pr> -> success when the forge reports the PR as approved.
#
# `reviewDecision` is GitHub's own summary of the human reviews on a PR, and it
# reports exactly one of APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED or
# nothing at all. Only the first is an approval: the other two both mean the PR
# is still waiting on somebody, and "no decision" is what an unreviewed PR in a
# repository with no review requirement looks like.
#
# Compared as an exact value rather than a substring, and a lookup that answers
# nothing is not an approval, so a gh failure fails open to reviewing.
#
# Note what this reads and what it does not: reviewDecision is a statement
# about the PR's current review state, not about the commit that state was
# reached on. GitHub keeps an approval across later pushes unless the branch is
# protected with "dismiss stale approvals", so a PR approved and then pushed to
# still reports APPROVED here and is still skipped. forge_approval_covers tells
# the two apart, so the plan can name such a PR.
forge_is_approved() {
	local decision
	decision="$(gh pr view "$1" --repo "$REPO" --json reviewDecision \
		--jq '.reviewDecision // ""' 2>/dev/null || true)"
	[[ "$decision" = "APPROVED" ]]
}

# forge_approval_covers <pr> <head-sha> -> `current` when a standing approval was
# given on <head-sha>, `moved` when every one was given on another commit, or
# `unknown` when that cannot be read.
#
# Anyone may approve a public PR, so only an approval from an account that can
# push counts, or a stranger could approve the head to hide the notice. GraphQL
# answers that directly. authorAssociation does not: a maintainer whose
# organisation membership is private reads as CONTRIBUTOR. A dismissed approval
# has another state, so it is not returned.
forge_approval_covers() {
	local reviews answer
	# shellcheck disable=SC2016 # GraphQL variables, filled in by gh.
	reviews="$(gh api graphql -f query='
		query($owner: String!, $repo: String!, $pr: Int!) {
			repository(owner: $owner, name: $repo) { pullRequest(number: $pr) {
				reviews(last: 100, states: APPROVED) { nodes { authorCanPushToRepository commit { oid } } }
			} }
		}' -f owner="${REPO%%/*}" -f repo="${REPO#*/}" -F pr="$1" 2>/dev/null)" || reviews=""
	answer="$(printf '%s' "$reviews" | jq -r --arg head "$2" '
		[ .data.repository.pullRequest.reviews.nodes[]?
			| select(.authorCanPushToRepository == true) | .commit.oid // "" ]
		| if length == 0 then "unknown"
		  elif any(.[]; . == $head) then "current"
		  elif any(.[]; . == "") then "unknown"
		  else "moved" end' 2>/dev/null)" || answer=""
	printf '%s' "${answer:-unknown}"
}

# forge_pr_meta <pr> -> gh's {changedFiles, author, files} JSON, or empty on
# failure. effort_for reads `.author.is_bot` and `.files[].path` from it.
forge_pr_meta() {
	gh pr view "$1" --repo "$REPO" \
		--json changedFiles,author,files 2>/dev/null || true
}

# forge_post_comment <pr> <body-file> -> success when the comment was posted.
forge_post_comment() {
	gh pr comment "$1" --repo "$REPO" --body-file "$2" >/dev/null 2>&1
}

# forge_pr_url <pr> -> the PR's web URL.
forge_pr_url() {
	printf 'https://github.com/%s/pull/%s' "$REPO" "$1"
}

# forge_pr_label <pr> -> how this forge names a PR in display text.
forge_pr_label() {
	printf '#%s' "$1"
}
