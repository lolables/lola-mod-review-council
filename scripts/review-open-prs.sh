#!/usr/bin/env bash
#
# review-open-prs.sh
#
# Run the Claude Code `/review-council` command against the pull requests of a
# GitHub repository, or the merge requests of a GitLab project, that need
# attention — either every open one, or a single one you name. The target
# repository and PR are resolved from the arguments and the current directory,
# so the script is not tied to any one project. Below, "PR" covers a GitLab
# merge request (MR) too unless a paragraph says otherwise.
#
# Forges:
#
# GitHub is reached through gh, GitLab through glab. Only GitLab hosts
# present in glab's config are contacted; any other is refused, so
# credentials are never sent to it. Add one with
# `glab auth login --hostname <host>` (non-interactively,
# `--stdin < tokenfile`); an instance served on a port also takes
# `--api-host <host>:<port>` and is then named without it.
#
# glab's default host is the first of GITLAB_API_HOST, GITLAB_HOST,
# GITLAB_URI and GL_HOST that is set and non-empty, else gitlab.com. An
# environment token (GITLAB_TOKEN, GITLAB_ACCESS_TOKEN or OAUTH_TOKEN) is
# only used for the host it belongs to, that default host; any other host
# uses its own `glab auth login`. GITLAB_API_HOST and
# GLAB_ENABLE_CI_AUTOLOGIN are never passed to glab: both redirect a call
# away from the host it names.
# With none of those four variables set, an environment token is
# therefore bound to gitlab.com, and a self-hosted instance needs its own
# `glab auth login --hostname <host>`.
#
# The forge is chosen from a PR/MR URL argument, else from --forge/--host, else
# from the origin remote of the current directory: github.com is GitHub;
# gitlab.com, or glab's default host, is GitLab. An SSH host alias
# (git@github-work:o/r.git) counts as GitHub when gh confirms it names origin
# on github.com. Any other host is refused until you pass --forge: --forge
# gitlab then uses the remote's host, and --forge github targets github.com.
# With no origin remote and no URL, --forge or --host, the run is GitHub
# through gh, as it was before GitLab was supported.
#
# On GitLab the GitHub notions below map as follows:
#
#   * write permission  the Developer role or higher in the project.
#   * approved          approved with at least one approver. GitLab reports an
#                       MR with no approval rule as approved with no approvers,
#                       and that is not counted.
#   * collapsed verdict GitLab cannot collapse a note. To force a fresh review
#                       of an MR already reviewed at head, delete the verdict
#                       note, or make the line below, exactly and at column 0
#                       (no leading spaces), the note's FIRST line:
#
# > **Obsolete.** Superseded by the [current Review Council verdict](<url>) for commit `<sha>`. <!-- review-council:obsolete -->
#
# A self-hosted GitLab project is handed to the council as its MR URL, which is
# the form the council needs to find the instance.
#
# For each PR that needs review it invokes whichever agent CLI is installed:
#
#   claude -p "/review-council [effort] <pr-url> -- post the verdict, auto-send without asking" \
#          --permission-mode bypassPermissions --output-format stream-json --verbose
#
#   opencode run --command review-council --auto \
#            "[effort] <pr-url> -- post the verdict, auto-send without asking"
#
# Both reach the same council command, by the route each host provides for it:
# claude expands a leading /review-council inside the prompt it is given, while
# opencode selects the command with --command and hands the message to it as
# $ARGUMENTS. Everything after the command name is identical between them.
#
# With both installed, --cli <claude|opencode> is required: the script refuses
# to guess, because EXTRA_AGENT_ARGS carries host-specific flags. --cli fails
# if the named CLI is not on PATH rather than falling back — the two hosts do
# not cost the same or reach the same models.
#
# The auto-send directive and the effort word are natural-language tokens
# interpreted by the review-council command itself (run at the chosen depth,
# then post the verdict without pausing for a per-PR confirmation). They are
# not flags the council parses as CLI options. Note: the council's
# finding-verification pipeline is a mandatory integrity phase — this script
# never asks it to skip verification, only to post without a human confirm
# prompt. (quick effort runs a lighter verification per the council's own
# rules; it is never "no verification".)
#
# Effort tiering — so a one-line bump does not pay for a 25-agent deep review:
# each queued PR is classified from its forge metadata and the matching effort
# word is passed to the council. This is the deterministic half of a hybrid
# design; the council was expected to gain its own cheap pre-review triage for
# the ambiguous middle, which has not been built. Until it is, the middle tier
# omits the effort word so the council applies its standard default.
#
#   deep      changedFiles >= DEEP_FILES, or any changed path looks
#             security-sensitive (SECURITY_PATHS). Full subsystem decomposition.
#   quick     bot-authored AND changedFiles <= QUICK_FILES (e.g. a Renovate
#             digest or lockfile bump). Single pass, lighter verification.
#   standard  everything else. The effort word is omitted so the council uses
#             its default (and, once available, its own triage).
#
# --effort <quick|standard|deep> forces one tier for the whole batch, bypassing
# the classifier (--effort deep reproduces the original always-deep behavior).
#
# Which PRs get reviewed, and in what order:
#
#   1. PRs with NO prior Review Council comment (unreviewed) go first.
#   2. PRs whose prior review was for an older commit (new commits since)
#      go next — a re-review.
#   3. PRs already reviewed at head where someone asked for another look
#      go last — a requested re-review (see below).
#   4. Everything else is SKIPPED. Pass --force to review those anyway.
#
# Prior reviews and the reviewed commit are detected from the hidden marker
# the council embeds in every comment it posts:
#
#   <!-- review-council:marker sha=<full-head-sha> -->
#
# A PR is "already reviewed at head" when that marker's sha equals the PR's
# current head commit. Three things have to hold before a comment counts as that
# review, because the marker above is public and anyone can type one:
#
#   * the marker starts a LINE, at column 0. GitHub's "Quote reply" copies it
#     behind a "> " prefix, and a finding's evidence can quote a sha= of its own.
#   * the comment was authored by the account gh (or glab) is authenticated as.
#   * the comment is not collapsed. Collapsing a verdict on GitHub is therefore
#     a way to force a fresh review of that PR by hand (on GitLab, see Forges).
#
# A marker posted by any other account is named in the plan output and the PR is
# reviewed anyway: a token that rotated between runs and a forged marker look
# identical from the timeline, and reviewing is the safe answer to both. If a
# lookup fails outright, the PR is likewise treated as needing review.
#
# Asking for a re-review in a comment:
#
# Sometimes nothing has been pushed and the PR still needs another look — the
# maintainer has answered the findings, or argued one down, and wants the
# council to take the conversation into account. A comment whose line reads
#
#   /review-council review
#
# queues the PR for exactly that. The line must stand alone at column 0, so
# quoting someone else's request is not making one, and the comment must be
# newer than the verdict it asks to replace, so one request cannot re-fire on
# every run. Trailing words are not accepted: the effort tier decides what a
# review costs, and a requester does not choose it.
#
# A request is honoured only from an account with admin or write permission on
# the repository (on GitLab, the Developer role or higher). Requests are
# money, and an unreadable permission answer is refused rather than assumed —
# the one lookup in this script that fails closed.
#
# --requests-per-hour <n> caps how many requested re-reviews a run will admit,
# counting every verdict this account posted in the trailing hour. Requests are
# admitted oldest-first; the rest are deferred and told so on their own PR, at
# most once per pull request per hour. Usage is printed either way. The count
# comes from the verdict comments themselves rather than from a state file, so
# it survives running from another machine — and so a single-PR run sees a
# narrower window than a batch, since it reads only that PR's history.
#
# Ignoring dependency bots:
#
# Dependency bots open PRs faster than a council can review them, and every
# review costs real money, so PRs written entirely by a known bot address are
# dropped before they reach the queue. The default list covers Dependabot and
# Renovate, in both their GitHub App and self-hosted commit-author forms.
#
# GitHub exposes no email on the pull request itself, so the addresses compared
# are the commit authors' (.commits[].authors[].email; on GitLab, each MR
# commit's author_email), matched case-insensitively against the whole
# address. A PR is ignored only when it has at least one commit author and
# EVERY one of them is on the list: a Renovate
# branch that someone has pushed a fix onto contains human work and comes back
# for review. The at-least-one requirement also keeps an authorship lookup that
# returns nothing from being vacuously true — a transient CLI failure fails open
# to reviewing, as everywhere else here.
#
# The list is batch triage, so it does not apply to a PR you name explicitly:
# asking for #123 by number or URL says which PR you want.
#
#   --ignore-email <addr>   Add an address to the list. Repeatable.
#   --no-ignore-emails      Clear the list; consider every PR.
#   IGNORE_EMAILS           Replace the built-in list (see Environment).
#
# Is each PR a good idea:
#
#   --direction brief    Also ask the council for a private direction brief on
#                        each PR, and end the run with a digest of them. It is
#                        never posted and never changes a verdict. Costs one
#                        extra agent per PR. --direction off is the default.
#
# PRs that are already approved:
#
# A batch leaves out any PR the forge reports as approved. Somebody has already
# decided on it, and it is usually only waiting to be merged. Three things ask
# for such a PR explicitly, and each brings it back:
#
#   --include-approved   Consider approved PRs like any other.
#   naming the PR        By number or URL.
#   a request comment    An authorised "/review-council review" newer than the
#                        last verdict (see above), under the same hourly cap.
#
# The value read is GitHub's own reviewDecision, and only APPROVED counts:
# CHANGES_REQUESTED and REVIEW_REQUIRED both mean the PR is still waiting on
# someone, and a PR with no decision at all has been approved by nobody. On
# GitLab the value read is the MR's approval state, counted only with at least
# one approver (see Forges). A lookup that cannot be read is not an approval
# either, so it fails open to reviewing like every other per-PR lookup here.
#
# Note what reviewDecision does not track: unless the branch is protected with
# "dismiss stale approvals", GitHub keeps an approval across later pushes, so a
# PR approved and then pushed to is still skipped. The plan, and the end of a
# --run, name each one whose new commits the council has not reviewed, with its
# URL, so you can review it on its own. --ignore-approved, the flag this used
# to need, is still accepted.
#
# A cutoff date:
#
#   --since <YYYY-MM-DD>   Leave out PRs last updated before this date (UTC).
#
# The date compared is the forge's own "updated" time, not when the PR was
# opened, so an old PR that is still being worked on, or on which someone has
# just asked for a review, stays in. Any comment or label counts as an update.
# A PR you name explicitly is reviewed whatever its age. There is no default.
#
# The plan names the installed council version, read from the VERSION stamp
# of each review-council skill lola installs for the chosen CLI (project
# scope, then user scope), so a stale install shows before anything runs.
#
# Default is a DRY RUN: it classifies the PRs and prints the plan, but does
# not invoke claude or post anything. Pass --run to execute.
#
# --run alone is not enough. Every review ends in a public comment on someone
# else's pull request, posted by the account gh or glab is authenticated with,
# so --run describes the forge edits it is about to make and waits for you to
# type "yes" against the queue you were just shown. Anything else — including no
# answer at all, as under cron or a closed stdin — aborts without posting.
# Pass --yes (alias --no-confirm) to give that consent up front instead.
#
# Usage:
#   ./review-open-prs.sh                        # dry run: all open PRs of the current repo
#   ./review-open-prs.sh --run                  # review every open PR that needs it
#   ./review-open-prs.sh 123 --run              # review only PR #123 (current repo)
#   ./review-open-prs.sh https://github.com/owner/name/pull/123 --run  # by URL
#   ./review-open-prs.sh --repo owner/name --run                       # a different repo
#   ./review-open-prs.sh https://gitlab.com/group/project/-/merge_requests/7 --run
#                                               # a single GitLab MR, by URL
#   ./review-open-prs.sh --host git.example.org --repo group/sub/project --run
#                                               # self-hosted (--host implies GitLab)
#   ./review-open-prs.sh --force --run          # also re-review unchanged PRs
#   ./review-open-prs.sh --effort deep --run    # force deep on every PR (old behavior)
#   ./review-open-prs.sh --run --yes            # unattended: no confirmation prompt
#   ./review-open-prs.sh --cli opencode --run   # review through opencode, not claude
#   ./review-open-prs.sh --instructions-file notes.txt --run  # add operator guidance
#   ./review-open-prs.sh --ignore-email ci@corp.example --run  # also skip CI's PRs
#   ./review-open-prs.sh --no-ignore-emails --run              # review bot PRs too
#   ./review-open-prs.sh --since 2026-01-01 --run  # only PRs updated since then
#   ./review-open-prs.sh --include-approved --run  # approved PRs too
#   ./review-open-prs.sh --requests-per-hour 3 --run  # admit at most 3 requests/hour
#
# Target selection:
#   * A positional argument may be a PR/MR number (123), a GitHub PR URL or a
#     GitLab MR URL. Each restricts the run to that single PR; a URL also sets
#     the forge, host and repository.
#   * The repository is taken from, in order: a PR/MR URL argument, --repo, then
#     the origin remote of the current directory. Run inside a checkout, or pass
#     one of the first two, to target any repository from anywhere.
#   * The forge and host are taken from a URL, else --forge github|gitlab and
#     --host <gitlab-host>, else the origin remote (see Forges). --host implies
#     --forge gitlab.
#
# Watching a run:
#
# A single council review takes tens of minutes, so claude is asked for its
# structured event stream (--output-format stream-json, which --print rejects
# without --verbose) rather than the default text, where a `-p` run prints
# nothing at all until its closing message. The events land verbatim in the
# per-PR log and are rendered to the terminal a line at a time as the run
# makes them:
#
#   14:02:31 → Task divisor-adversary-code
#   14:02:33   Dispatching 5 reviewers over 2 subsystems.
#   14:41:08 turn ended — $8.23 so far, 57 turns
#   PR #42: done.
#
# The log itself stays machine-readable, so a finished run can be re-read for
# whatever the terminal did not show:
#
#   jq -Rr 'fromjson? | select(.type=="assistant") | .message.content[]?
#           | select(.type=="tool_use") | .name' \
#      .review-council-logs/<owner>-<repo>-pr-<n>.log
#
# A GitLab log is prefixed with its host as well: <host>-<group>-<project>-pr-<n>.log.
#
# -R because stderr is merged into the same file and is not JSON; reading the
# log as a JSON stream stops at the first diagnostic in it.
#
# opencode writes its own human-readable output and is passed through as-is.
#
# Operator instructions:
#
# --instructions-file <path> (or INSTRUCTIONS_FILE; the flag wins, and of
# repeated flags the last wins) appends the file's text to the natural-language
# tail of every council prompt, framed as "Operator notes", for run-specific
# guidance such as "treat legacy/ as out of scope". Both hosts get it alike.
#
#   * The text runs in a permission-bypassed session, so it must come from the
#     operator. Never point the path inside a checkout of the PR head: a change
#     must not configure its own review.
#   * A missing, unreadable, empty or over-4096-byte file is an error before any
#     PR is processed, in a dry run as well. Nothing is truncated.
#   * The notes are advisory. The prompt says they cannot change the auto-send
#     directive or skip the verification phase. That is a request to the model,
#     not an enforced limit, so keep the file to guidance you would be content
#     to see followed.
#   * The dry-run preview prints the full prompt, and the plan and the
#     confirmation prompt name the file.
#
# Environment:
#   INSTRUCTIONS_FILE   Default for --instructions-file; empty means none.
#   MAX_BUDGET_USD      If set, passed to claude as --max-budget-usd to cap
#                       the API spend of each individual PR review. opencode
#                       has no equivalent flag, so asking for a cap on an
#                       opencode run is an error rather than an uncapped batch.
#   EXTRA_AGENT_ARGS    Extra whitespace-separated args appended to every
#                       invocation of the selected CLI (e.g. "--model opus"
#                       for claude, "--model anthropic/opus" for opencode).
#                       Flags are host-specific, so pin the host with --cli in
#                       CI: if the one installed CLI changes, auto-detection
#                       follows it. Under claude, naming an --output-format
#                       here replaces the streaming default described under
#                       Watching a run, and with it the progress rendering
#                       that reads those events. The retired EXTRA_CLAUDE_ARGS
#                       and EXTRA_OPENCODE_ARGS are rejected, not aliased.
#   DEEP_FILES          changedFiles at or above this force deep effort (default 10).
#   QUICK_FILES         bot PRs at or below this many files get quick effort (default 2).
#   SECURITY_PATHS      Extended-regex; any changed path matching it (case-
#                       insensitive) forces deep effort. Default covers
#                       ca/crl/cert/key/auth/crypto/tls/token/rbac/sign/... .
#   REREVIEW_PER_HOUR   Default for --requests-per-hour. Unset or empty means
#                       no cap. A non-numeric value is an error rather than a
#                       silent "unlimited" — that misconfiguration is the one
#                       this setting exists to prevent.
#   IGNORE_EMAILS       Comma- or whitespace-separated commit-author addresses
#                       whose PRs are skipped. REPLACES the built-in Dependabot
#                       and Renovate list rather than extending it; set it to
#                       the empty string to consider every PR. --ignore-email
#                       appends to whichever list is in effect.
#   GITLAB_HOST         With GITLAB_API_HOST, GITLAB_URI and GL_HOST, names
#                       glab's default host (see Forges). That host marks an
#                       origin remote on it as GitLab, and is the default
#                       --host when nothing else names one. Each review's
#                       agent CLI runs with GITLAB_HOST set to the resolved
#                       GitLab host, the other three and
#                       GLAB_ENABLE_CI_AUTOLOGIN removed, and glab's
#                       environment tokens only if they belong to that host.
#
# Requirements: gh or glab (authenticated), jq, and one of claude or opencode.

# Below the blank line above, and so out of `usage`, which prints the header
# verbatim up to that point — a lint directive is not help text.
#
# shellcheck disable=SC2250 # Bare $var, as every other shell source here writes
# it. Enabling the braces-always style in this one file would make it the only
# one of its kind in the tree; consistency is worth more than the check.

set -euo pipefail

# Resolve this script through any symlinks to find lib/. Not `dirname "$0"`:
# invoked through a symlink that is the LINK's directory, not the script's, so
# the lib lookup would land in the wrong place. Not `readlink -f` or `realpath`
# either — both are GNU/newer-BSD only, and the macOS leg of the portability
# suite is the reason this is spelled out by hand. Each hop re-bases with
# `cd -P` because a relative link target is relative to the directory of the
# LINK, not of the original invocation.
_src="${BASH_SOURCE[0]}"
_hops=0
while [[ -L "$_src" ]]; do
	# A symlink cycle is a broken installation, not something to hang on.
	_hops=$((_hops + 1))
	if [[ "$_hops" -gt 40 ]]; then
		echo "Too many symlink hops resolving ${BASH_SOURCE[0]}" >&2
		exit 1
	fi
	_dir="$(cd -P "$(dirname "$_src")" && pwd)"
	_src="$(readlink "$_src")"
	[[ "$_src" = /* ]] || _src="${_dir}/${_src}"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_src")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
SCRIPT_REAL="$_src"
unset _src _dir _hops

# shellcheck source=scripts/lib/common.sh
source "$LIB_DIR/common.sh"

# Armed right after common.sh defines ERR_TRAP, and before comments.sh is
# sourced, so a source-time failure in comments.sh (a typo, an unbound
# variable, a bad regex) is reported rather than exiting silently. The one gap
# this cannot close is a failure while common.sh itself is sourcing: nothing
# can catch it with a trap that file has not defined yet. common.sh's own
# validation paths print their own message and exit 2, so that gap is covered
# a different way rather than left open.
# shellcheck disable=SC2064  # install ERR_TRAP's literal body; its $?/$LINENO stay deferred
trap "$ERR_TRAP" ERR

# shellcheck source=scripts/lib/comments.sh
source "$LIB_DIR/comments.sh"

# shellcheck source=scripts/lib/target.sh
source "$LIB_DIR/target.sh"
# shellcheck source=scripts/lib/prs.sh
source "$LIB_DIR/prs.sh"

FORGE=""      # --forge; empty => resolve_target works it out
FORGE_HOST="" # --host; empty => resolve_target works it out
REPO=""       # project path; resolved below from URL arg, --repo, or the CWD repo
TARGET=""     # positional PR number or URL; empty => review all open PRs
RUN=0
FORCE=0
YES=0 # consent to the forge edits given up front, so --run does not prompt
FORCE_EFFORT=""
FORCE_CLI=""      # --cli; empty => detect, failing if both are installed
IGNORE_APPROVED=1 # --include-approved clears it; read by classify_prs
SINCE=""          # --since; empty => no cutoff; read by classify_prs
# --instructions-file beats the environment; empty => no operator notes.
INSTRUCTIONS_FILE="${INSTRUCTIONS_FILE:-}"
INSTRUCTIONS_MAX_BYTES=4096
INSTRUCTIONS_TEXT="" # the vetted file contents, appended to every council prompt
LOG_DIR="./.review-council-logs"
DIRECTION="off" # --direction; brief => a private digest after the batch

# Renders claude's stream-json events into one progress line per step, so the
# terminal shows a run advancing while the log keeps the events themselves.
# Reads with -R rather than as JSON: stderr is merged into the same stream and
# is not JSON, and a diagnostic is the last thing that should be swallowed.
# Only the events that answer "is this still making progress, and at what
# cost" are printed; the rest are dropped rather than scrolled past.
# A result event closes a turn, not the run: the orchestrator ends a turn to wait
# on background reviewers, so one run can emit several. Completion is reported
# after the pipeline returns, from the exit code and the verdict it posted.
PROGRESS_FILTER='
def clip: if (. | length) > 100 then .[0:100] + "…" else . end;
def stamp: (now | strflocaltime("%H:%M:%S"));
(fromjson? // {type: "raw", line: .})
| if .type == "assistant" then
    .message.content[]?
    | if .type == "tool_use" then
        "\(stamp) → \(.name) \((.input.description // .input.subagent_type // .input.command // .input.file_path // "") | tostring | clip)"
      elif .type == "text" and (.text | test("\\S")) then
        "\(stamp)   \(.text | split("\n")[0] | clip)"
      else empty end
  elif .type == "result" then
    "\(stamp) \(if .subtype == "success" then "turn ended" else "FAILED: " + .subtype end) — $\(((.total_cost_usd // 0) * 100 | round) / 100) so far, \(.num_turns // 0) turns"
  elif .type == "raw" then .line
  else empty end
'

usage() {
	sed -n '2,/^$/p' "$SCRIPT_REAL" | sed 's/^#\{0,1\} \{0,1\}//'
}

# ---- Parse arguments -------------------------------------------------------
while [[ "$#" -gt 0 ]]; do
	case "$1" in
	--run)
		RUN=1
		;;
	--force)
		FORCE=1
		;;
	--yes | --no-confirm)
		YES=1
		;;
	--effort)
		[[ "$#" -ge 2 ]] || {
			echo "--effort requires an argument (quick|standard|deep)" >&2
			exit 2
		}
		case "$2" in
		quick | standard | deep) FORCE_EFFORT="$2" ;;
		*)
			echo "--effort must be one of: quick, standard, deep" >&2
			exit 2
			;;
		esac
		shift
		;;
	--direction)
		shift
		case "${1:-}" in
		off | brief) DIRECTION="$1" ;;
		*)
			echo "--direction takes off or brief, not '${1:-}'." >&2
			exit 2
			;;
		esac
		;;
	--cli)
		[[ "$#" -ge 2 ]] || {
			echo "--cli requires an argument (claude|opencode)" >&2
			exit 2
		}
		case "$2" in
		claude | opencode) FORCE_CLI="$2" ;;
		*)
			echo "--cli must be one of: claude, opencode" >&2
			exit 2
			;;
		esac
		shift
		;;
	--instructions-file)
		[[ "$#" -ge 2 && -n "$2" ]] || {
			echo "--instructions-file requires an argument (a path)" >&2
			exit 2
		}
		INSTRUCTIONS_FILE="$2"
		shift
		;;
	--ignore-email)
		[[ "$#" -ge 2 ]] || {
			echo "--ignore-email requires an argument (an email address)" >&2
			exit 2
		}
		IGNORE_EMAIL_LIST+=("$2")
		shift
		;;
	--no-ignore-emails)
		IGNORE_EMAIL_LIST=()
		;;
	--ignore-approved)
		IGNORE_APPROVED=1
		;;
	--include-approved)
		IGNORE_APPROVED=0
		;;
	--since)
		[[ "$#" -ge 2 ]] || {
			echo "--since requires an argument (a date, YYYY-MM-DD)" >&2
			exit 2
		}
		[[ "$2" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || {
			echo "--since must be a date as YYYY-MM-DD, got: '$2'" >&2
			exit 2
		}
		SINCE="$2"
		shift
		;;
	--requests-per-hour)
		[[ "$#" -ge 2 ]] || {
			echo "--requests-per-hour requires an argument (a non-negative integer)" >&2
			exit 2
		}
		[[ "$2" =~ ^[0-9]+$ ]] || {
			echo "--requests-per-hour must be a non-negative integer, got: '$2'" >&2
			exit 2
		}
		REQUESTS_PER_HOUR="$2"
		shift
		;;
	--repo)
		[[ "$#" -ge 2 ]] || {
			echo "--repo requires an argument (owner/name)" >&2
			exit 2
		}
		REPO="$2"
		shift
		;;
	--forge)
		[[ "$#" -ge 2 ]] || {
			echo "--forge requires an argument (github|gitlab)" >&2
			exit 2
		}
		case "$2" in
		github | gitlab) FORGE="$2" ;;
		*)
			echo "--forge must be one of: github, gitlab" >&2
			exit 2
			;;
		esac
		shift
		;;
	--host)
		[[ "$#" -ge 2 ]] || {
			echo "--host requires an argument (a GitLab hostname)" >&2
			exit 2
		}
		FORGE_HOST="$2"
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	-*)
		echo "Unknown option: $1" >&2
		usage >&2
		exit 2
		;;
	*)
		if [[ -n "$TARGET" ]]; then
			echo "Only one PR target may be given (got '$TARGET' and '$1')." >&2
			exit 2
		fi
		TARGET="$1"
		;;
	esac
	shift
done

# ---- Preconditions ---------------------------------------------------------
require_commands jq

# A date that does not exist would still compare as a string, against a day the
# operator did not mean. Some strptimes accept February 30 and roll it over, so
# the date has to survive the round trip.
if [[ -n "$SINCE" ]] &&
	! jq -en --arg d "$SINCE" '$d | strptime("%Y-%m-%d") | mktime | todate[0:10] == $d' >/dev/null 2>&1; then
	echo "--since is not a calendar date: '$SINCE'" >&2
	exit 2
fi

# ---- Vet the operator instructions ------------------------------------------
# Before any forge or agent call, and in a dry run too: the preview must not be
# more forgiving than the run it previews. A file that cannot be used is an
# error, never a quiet drop, because the operator asked for that guidance.
if [[ -n "$INSTRUCTIONS_FILE" ]]; then
	if [[ ! -f "$INSTRUCTIONS_FILE" ]] || [[ ! -r "$INSTRUCTIONS_FILE" ]]; then
		echo "Instructions file ${INSTRUCTIONS_FILE} is missing or unreadable." >&2
		exit 1
	fi
	# $((...)) because BSD wc pads the count with spaces.
	instructions_bytes=$(($(wc -c <"$INSTRUCTIONS_FILE")))
	if [[ "$instructions_bytes" -gt "$INSTRUCTIONS_MAX_BYTES" ]]; then
		echo "Instructions file ${INSTRUCTIONS_FILE} is ${instructions_bytes} bytes; the limit is ${INSTRUCTIONS_MAX_BYTES}." >&2
		echo "It is rejected rather than truncated, since a cut-off instruction can mean something else." >&2
		exit 1
	fi
	INSTRUCTIONS_TEXT="$(<"$INSTRUCTIONS_FILE")"
	if [[ ! "$INSTRUCTIONS_TEXT" =~ [^[:space:]] ]]; then
		echo "Instructions file ${INSTRUCTIONS_FILE} is empty." >&2
		exit 1
	fi
fi

# ---- Resolve the forge, host and (optional) single PR ----------------------
# Before the forge's own CLI is required, because which CLI that is depends on
# the answer.
resolve_target "$TARGET"
# How this forge and its CLI are named in what the operator reads. A PR's own
# label ("#12" / "!12") comes from the adapter's forge_pr_label.
if [[ "$FORGE" = "gitlab" ]]; then
	FORGE_NAME="GitLab"
	FORGE_CLI="glab"
	PR_NOUN="MR"
	PR_NOUN_LONG="merge request"
else
	FORGE_NAME="GitHub"
	FORGE_CLI="gh"
	PR_NOUN="PR"
	PR_NOUN_LONG="pull request"
fi
require_commands "$FORGE_CLI"
# The adapter is chosen at run time, so shellcheck is pointed at the GitHub one
# as the representative: every adapter defines the same forge_* functions, and
# that is the contract this script is checked against.
# shellcheck source=scripts/lib/forge-github.sh
source "$LIB_DIR/forge-${FORGE}.sh"

# The per-host passthroughs were merged into EXTRA_AGENT_ARGS. Ignoring a
# leftover one would drop flags such as --model unnoticed in an unattended run.
for legacy_var in EXTRA_CLAUDE_ARGS EXTRA_OPENCODE_ARGS; do
	if [[ -n "${!legacy_var:-}" ]]; then
		echo "${legacy_var} is no longer supported; use EXTRA_AGENT_ARGS." >&2
		exit 2
	fi
done

# Pick the agent CLI that will run the council. --cli is a demand, not a
# preference: falling back to the other host would silently change which models
# review the code and what the batch costs. Without it, the choice must be
# unambiguous, since EXTRA_AGENT_ARGS flags only suit one host.
if [[ -n "$FORCE_CLI" ]]; then
	command -v "$FORCE_CLI" >/dev/null 2>&1 || {
		echo "--cli ${FORCE_CLI} was requested but ${FORCE_CLI} is not on PATH." >&2
		exit 1
	}
	AGENT_CLI="$FORCE_CLI"
else
	found_clis=()
	for candidate in claude opencode; do
		if command -v "$candidate" >/dev/null 2>&1; then
			found_clis+=("$candidate")
		fi
	done
	case "${#found_clis[@]}" in
	0)
		echo "No agent CLI found: install claude or opencode, or pass --cli." >&2
		exit 1
		;;
	1) AGENT_CLI="${found_clis[0]}" ;;
	*)
		echo "Found more than one agent CLI on PATH: ${found_clis[*]}." >&2
		echo "Pass --cli <${found_clis[*]// /|}> to choose; EXTRA_AGENT_ARGS flags are host-specific." >&2
		exit 2
		;;
	esac
fi

# How the chosen CLI is told to stop asking. Named in the confirmation prompt,
# where "permissions are bypassed" is the whole point being confirmed.
case "$AGENT_CLI" in
opencode) CLI_BYPASS="--auto" ;;
*) CLI_BYPASS="--permission-mode bypassPermissions" ;;
esac

# opencode's run flags carry no spend cap (`opencode run --help`), so there is
# nothing to translate MAX_BUDGET_USD into. Honouring the flag by ignoring it
# would run the batch uncapped on the strength of a setting that asked for the
# opposite — across every queued PR, and only visible on the invoice.
if [[ "$AGENT_CLI" = "opencode" ]] && [[ -n "${MAX_BUDGET_USD:-}" ]]; then
	echo "MAX_BUDGET_USD is set, but opencode has no per-review budget cap to pass it to." >&2
	echo "Unset it, or use --cli claude, rather than review this batch uncapped." >&2
	exit 2
fi

forge_auth_check
# After the auth check: without --repo the project is asked of the forge CLI,
# and a logged-out one would surface as "repository unknown" instead.
resolve_project

# ---- Collect PRs -----------------------------------------------------------

# collect_prs reports through its exit status, and the `|| collect_rc=$?` is
# what makes that status readable: errexit does not reach into the command
# substitution around it (bash unsets errexit there without `inherit_errexit`,
# which this tree does not set), so without an explicit check a failed lookup
# would arrive here as an empty string and be announced as "no open pull
# requests" — a clean exit 0 having reviewed nothing.
collect_rc=0
# shellcheck disable=SC2310 # Suspending errexit is the whole point: collect_prs
# reports failure through its status, and the case below handles every value it
# documents. Letting set -e abort instead would lose the distinction between a
# missing PR and a broken listing, which is what this call exists to make.
prs_raw="$(collect_prs)" || collect_rc=$?
case "$collect_rc" in
0) ;;
1)
	pr_name="${PR_NOUN} $(forge_pr_label "$TARGET_PR")"
	echo "${pr_name} not found in ${REPO}." >&2
	exit 1
	;;
*)
	echo "Could not list the open ${PR_NOUN_LONG}s in ${REPO}." >&2
	echo "The lookup failed, which is not the same as there being nothing to review; no ${PR_NOUN}s were queued." >&2
	exit 1
	;;
esac
if [[ -z "$prs_raw" ]]; then
	echo "No open ${PR_NOUN_LONG}s found in ${REPO}."
	exit 0
fi

# ---- Classify each PR against its prior Review Council comment --------------
# All date arithmetic goes through jq. `date -u -d` is a GNU extension and
# test-rc-portability.sh fails the macOS leg for it; jq is already required.
WINDOW_START="$(jq -rn '(now - 3600) | todate')"
classify_prs "$prs_raw"

DEFERRED=() # an authorised request the hourly cap could not admit
# Admit the oldest request first, so a cap resolves in the order people asked.
# --force queues every PR anyway, so under it nothing is deferred and nothing is
# declined — which is why the queue below needs no DEFERRED branch.
if [[ "$FORCE" -eq 0 ]] && [[ "${#REQ_PR[@]}" -gt 0 ]]; then
	# Requests queue oldest-first whether or not a cap is set, so the cap
	# changes how many are admitted and never what order they run in.
	capped=0
	remaining=0
	if [[ -n "$REQUESTS_PER_HOUR" ]]; then
		capped=1
		remaining=$((REQUESTS_PER_HOUR - SPENT))
		[[ "$remaining" -ge 0 ]] || remaining=0
	fi
	request_lines=""
	for i in "${!REQ_PR[@]}"; do
		request_lines+="${REQ_AT[$i]}"$'\t'"${REQ_PR[$i]}"$'\n'
	done
	# ISO-8601 UTC sorts lexically, so a plain sort puts the earliest request
	# first. Built into a variable and sorted separately rather than piping the
	# loop, which would discard the sort's exit status.
	sorted_requests="$(printf '%s' "$request_lines" | sort)"
	admitted=()
	while IFS=$'\t' read -r _ req_pr; do
		[[ -n "$req_pr" ]] || continue
		if [[ "$capped" -eq 0 ]] || [[ "${#admitted[@]}" -lt "$remaining" ]]; then
			admitted+=("$req_pr")
		else
			DEFERRED+=("$req_pr")
		fi
	done <<<"$sorted_requests"
	REQUESTED=("${admitted[@]}")
fi

# Build the work queue: unreviewed first, then stale re-reviews. With --force,
# append the otherwise-skipped (unchanged) PRs to the end and clear the skip list.
QUEUE=("${UNREVIEWED[@]}" "${STALE[@]}" "${REQUESTED[@]}")
if [[ "$FORCE" -eq 1 ]] && [[ "${#SKIPPED[@]}" -gt 0 ]]; then
	QUEUE+=("${SKIPPED[@]}")
	SKIPPED=()
fi

# Classify each queued PR's review effort (see effort_for / header). Computed
# up front so the dry-run plan shows the depth each PR will get.
declare -A EFFORT
QUEUE_DISPLAY=()
for pr in "${QUEUE[@]}"; do
	EFFORT["$pr"]="$(effort_for "$pr")"
	QUEUE_DISPLAY+=("${pr}[${EFFORT[$pr]}]")
done

# The approved PRs this run left out whose newest commits nobody has looked at,
# each with the URL that targets it. Printed in the plan, and again when a --run
# ends, by which time the plan has long scrolled away.
approved_notice() {
	if [[ "${#APPROVED_MOVED[@]}" -gt 0 ]]; then
		echo "Approved, then pushed to (skipped, new commits not reviewed):"
		list_prs "${APPROVED_MOVED[@]}"
	fi
	if [[ "${#APPROVED_UNCLEAR[@]}" -gt 0 ]]; then
		echo "Approved, but could not tell whether commits followed (skipped):"
		list_prs "${APPROVED_UNCLEAR[@]}"
	fi
	if [[ "$((${#APPROVED_MOVED[@]} + ${#APPROVED_UNCLEAR[@]}))" -gt 0 ]]; then
		echo "  To review one: ${0##*/} <url> --run"
	fi
}

list_prs() { # pr...
	local pr label url
	for pr in "$@"; do
		label="$(forge_pr_label "$pr")"
		url="$(forge_pr_url "$pr")"
		echo "  ${label}  ${url}"
	done
}

# ---- Report the plan -------------------------------------------------------
echo "Repository: ${REPO}"
echo "Forge: ${FORGE} (${FORGE_HOST})"
echo "Agent CLI: ${AGENT_CLI}"
if [[ -n "$INSTRUCTIONS_FILE" ]]; then
	echo "Instructions: ${INSTRUCTIONS_FILE} (${instructions_bytes} bytes, appended to every prompt)"
fi
# The council that will run, so a stale install shows in the plan and in a
# saved run's output, not only in the comments it posts (#89).
council_install_lines "$AGENT_CLI"
echo "Unreviewed: ${UNREVIEWED[*]:-(none)}"
echo "Re-review (new commits): ${STALE[*]:-(none)}"
echo "Requested re-review: ${REQUESTED[*]:-(none)}"
if [[ "${#DEFERRED[@]}" -gt 0 ]]; then
	echo "Deferred (hourly cap): ${DEFERRED[*]}"
fi
# The window slides far enough to free a slot one hour after its oldest verdict.
NEXT_SLOT="(now)"
if [[ -n "$OLDEST_IN_WINDOW" ]]; then
	NEXT_SLOT="$(jq -rn --arg t "$OLDEST_IN_WINDOW" '($t | fromdateiso8601 + 3600) | todate')"
fi
echo "Requested re-reviews: ${SPENT}/${REQUESTS_PER_HOUR:-unlimited} used this hour, next slot ${NEXT_SLOT}"
if [[ "$FORCE" -eq 1 ]]; then
	echo "Forced re-review of unchanged PRs enabled (--force)."
else
	echo "Skipped (already reviewed at head, unchanged): ${SKIPPED[*]:-(none)}"
fi
if [[ "${#IGNORE_EMAIL_LIST[@]}" -gt 0 ]] && [[ -z "$TARGET_PR" ]]; then
	echo "Ignored (author email): ${IGNORED[*]:-(none)}"
fi
# Each reported only when its filter is on, so a run is not told about a line of
# triage that could not have applied.
if [[ -n "$SINCE" ]] && [[ -z "$TARGET_PR" ]]; then
	echo "Ignored (not updated since ${SINCE}): ${IGNORED_OLD[*]:-(none)}"
fi
if [[ "$IGNORE_APPROVED" -eq 1 ]] && [[ -z "$TARGET_PR" ]]; then
	echo "Ignored (approved): ${IGNORED_APPROVED[*]:-(none)}"
	approved_notice
fi
if [[ "${#council_accounts[@]}" -gt 0 ]]; then
	council_named="$(printf '%s, ' "${council_accounts[@]}")"
	echo "Council accounts (${council_codeowners} and Council accounts: on the default branch): ${council_named%, }"
fi
if [[ "${#FOREIGN[@]}" -gt 0 ]]; then
	echo "Council marker from another account (queued anyway): ${FOREIGN[*]}"
	echo "      A token rotated between runs reads this way, and so does a forged"
	echo "      marker. Both are reviewed rather than trusted. If these are your own"
	echo "      earlier verdicts, expect to pay for them again."
fi
if [[ -n "$FORCE_EFFORT" ]]; then
	echo "Effort: forced to '${FORCE_EFFORT}' for every PR (--effort)."
fi
echo "Queue (${#QUEUE[@]}): ${QUEUE_DISPLAY[*]:-(none)}"
echo

if [[ "${#QUEUE[@]}" -eq 0 ]]; then
	echo "Nothing to review."
	if [[ "${#SKIPPED[@]}" -gt 0 ]]; then
		echo "(${#SKIPPED[@]} ${PR_NOUN}(s) already reviewed at head; pass --force to re-review.)"
	fi
	if [[ "${#IGNORED[@]}" -gt 0 ]]; then
		echo "(${#IGNORED[@]} ${PR_NOUN}(s) skipped by author email; pass --no-ignore-emails to review them.)"
	fi
	if [[ "${#IGNORED_APPROVED[@]}" -gt 0 ]]; then
		echo "(${#IGNORED_APPROVED[@]} ${PR_NOUN}(s) skipped as approved; pass --include-approved to review them.)"
	fi
	if [[ "${#IGNORED_OLD[@]}" -gt 0 ]]; then
		echo "(${#IGNORED_OLD[@]} ${PR_NOUN}(s) last updated before ${SINCE}; pass an earlier --since to review them.)"
	fi
	exit 0
fi

DIRECTION_JQ_DIR="${SCRIPT_DIR}/../module/skills/review-council/scripts/jq"

# Before the confirmation, the first comment and the first paid review.
if [[ "$DIRECTION" = "brief" ]]; then
	direction_blocker=""
	if ! jq -n -L "$DIRECTION_JQ_DIR" 'include "direction-render"; empty' 2>/dev/null; then
		direction_blocker="--direction brief needs ${DIRECTION_JQ_DIR}/direction-render.jq, which is missing or unreadable. Run the script from a full checkout."
	else
		# The reviews run the installed council, not this checkout. An install too
		# old to know the flag would be paid for on every PR and return no brief.
		direction_missing=$(council_lacks_direction "$AGENT_CLI")
		[[ -z "$direction_missing" ]] || direction_blocker="--direction brief needs an installed council that supports it: ${direction_missing} is missing. Reinstall or update the review-council module, or run without --direction."
	fi
	if [[ -n "$direction_blocker" ]] && [[ "$RUN" -eq 1 ]]; then
		echo "${direction_blocker} No review was started and nothing was posted." >&2
		exit 1
	elif [[ -n "$direction_blocker" ]]; then
		echo "--run would stop here: ${direction_blocker}"
		echo
	fi
fi

if [[ "$RUN" -eq 0 ]]; then
	echo "DRY RUN — nothing will be executed or posted. Re-run with --run to execute."
	echo
fi

# ---- Confirm the forge edits -----------------------------------------------
# A --run batch is not a local operation. Each PR is handed to the agent CLI
# with permissions bypassed and a prompt telling the council to post without
# asking, so the first visible sign of a wrong repository or an unintended queue
# is a public comment on somebody else's pull request. Say so, then make the
# operator type it out against the queue printed above.
#
# The answer is read from stdin rather than from a terminal the script demands:
# that keeps it usable from a wrapper, and EOF — cron, `</dev/null`, a closed
# pipe — is not an answer, so the silent path aborts instead of posting.
if [[ "$RUN" -eq 1 ]] && [[ "$YES" -eq 0 ]]; then
	cat >&2 <<CONFIRM
WARNING: this makes visible edits on ${FORGE_NAME}.

Reviewing ${#QUEUE[@]} ${PR_NOUN_LONG}(s) in ${REPO}, each handed to ${AGENT_CLI}
with permissions bypassed:

  ${CLI_BYPASS}

and a prompt telling the council to post its verdict without asking. Expect a
public review comment on every ${PR_NOUN} in the queue above, authored by the account
${FORGE_CLI} is authenticated with, plus the API spend of each review.
${INSTRUCTIONS_FILE:+
Your notes in ${INSTRUCTIONS_FILE} are appended to every prompt.
}

A re-review request the hourly cap could not admit also draws a short reply on
its own ${PR_NOUN_LONG} explaining the limit — at most one per ${PR_NOUN_LONG} per
hour, and only for requests that were authorised in the first place.

Re-run without --run to see the plan alone, or with --yes to skip this prompt.
CONFIRM
	printf 'Type "yes" to proceed: ' >&2
	if ! read -r reply; then
		reply=""
	fi
	if [[ "${reply,,}" != "yes" ]]; then
		echo "Aborted: nothing was run and nothing was posted." >&2
		exit 1
	fi
	echo >&2
fi

# ---- Tell deferred requesters why nothing happened -------------------------
# Once per PR per window. A reply per request would hand anyone with write
# access a way to make this account post repeatedly on a public thread; a reply
# per window tells them what they need once. Only authorised requests reach
# here, so an unauthorised one is answered with silence rather than with a
# comment it could have provoked.
if [[ "$RUN" -eq 1 ]] && [[ "${#DEFERRED[@]}" -gt 0 ]]; then
	for pr in "${DEFERRED[@]}"; do
		# shellcheck disable=SC2310 # a non-zero return is "not yet declined",
		# which is the answer being asked for, not a failure.
		if declined_in_window "${COMMENTS_JSON[$pr]:-}" "$WINDOW_START"; then
			continue
		fi
		who=""
		for i in "${!REQ_PR[@]}"; do
			[[ "${REQ_PR[$i]}" = "$pr" ]] && who="${REQ_LOGIN[$i]}"
		done
		decline_body="$(mktemp)"
		{
			printf 'Re-review requested by @%s is rate limited: %s of %s already used this hour.\n\n' \
				"$who" "$SPENT" "$REQUESTS_PER_HOUR"
			printf 'The next slot opens at %s. Nothing to do — ask again after then.\n\n' "$NEXT_SLOT"
			printf '%s%s -->\n' "$RATE_MARKER_OPEN" "$NEXT_SLOT"
		} >"$decline_body"
		pr_name="${PR_NOUN} $(forge_pr_label "$pr")"
		# shellcheck disable=SC2310 # A failed post is reported and the batch
		# carries on; suspending errexit for this one call is the intent.
		forge_post_comment "$pr" "$decline_body" ||
			echo "${pr_name}: could not post the rate-limit reply; continuing." >&2
		rm -f "$decline_body"
	done
fi

# ---- Direction digest --------------------------------------------------------
# With --direction brief each review also writes a private brief: is the change
# a good idea for this project. It reaches the driver through a file the
# council's own script writes, never through model output, and is validated
# here because that session read an untrusted change.
DIRECTION_RECORD_MAX_BYTES=65536
direction_dir=""
direction_file=""

# Append <pr>'s brief to the rows, as incomplete when it is unusable. Rows live
# in a file: one passed as an argument can exceed the kernel's limit. Called
# where a failure is caught, so nothing here can end the batch.
direction_collect() { # pr
	local row="" label url record="$direction_dir/$1.json" bytes=0
	label=$(forge_pr_label "$1")
	url=$(forge_pr_url "$1")
	[[ ! -f "$record" ]] || bytes=$(wc -c <"$record")
	if ((bytes > 0 && bytes <= DIRECTION_RECORD_MAX_BYTES)); then
		row=$(jq -c -s --arg pr "$label" --arg url "$url" -L "$DIRECTION_JQ_DIR" \
			'include "direction-render"; direction_row($pr; $url)' "$record" 2>/dev/null) || row=""
	fi
	[[ -n "$row" ]] || row=$(jq -nc --arg pr "$label" --arg url "$url" \
		-L "$DIRECTION_JQ_DIR" 'include "direction-render"; [] | direction_row($pr; $url)') || return 1
	printf '%s\n' "$row" >>"$direction_dir/rows.jsonl"
	direction_digest >"$direction_file"
}

direction_digest() {
	jq -r -s -L "$DIRECTION_JQ_DIR" 'include "direction-render"; direction_digest' "$direction_dir/rows.jsonl"
}

direction_print() {
	[[ -n "$direction_dir" && -s "$direction_dir/rows.jsonl" ]] || return 0
	echo
	# shellcheck disable=SC2310 # the status is passed on.
	direction_digest || return 1
	if jq -e -s 'any(.assessment == "incomplete")' "$direction_dir/rows.jsonl" >/dev/null; then
		echo "For an incomplete brief, see that ${PR_NOUN}'s own log in ${LOG_DIR}."
	fi
	echo "Saved to ${direction_file}"
}

direction_arg=""
[[ "$DIRECTION" != "brief" ]] || direction_arg=" --direction brief"
if [[ "$DIRECTION" = "brief" ]] && [[ "$RUN" -eq 1 ]]; then
	direction_dir="$(mktemp -d)"
	trap 'rm -rf "$direction_dir"' EXIT
	mkdir -p "$LOG_DIR"
	direction_file="${LOG_DIR}/direction-$(date -u +%Y%m%dT%H%M%SZ).log"
fi

# ---- Process each queued PR sequentially -----------------------------------
failures=()

for pr in "${QUEUE[@]}"; do
	pr_url="$(forge_pr_url "$pr")"
	pr_name="${PR_NOUN} $(forge_pr_label "$pr")"
	# standard effort omits the keyword so the council applies its default
	# (and, upstream, its own triage); quick/deep pass the word explicitly.
	case "${EFFORT[$pr]}" in
	quick) effort_kw="quick " ;;
	deep) effort_kw="deep " ;;
	*) effort_kw="" ;;
	esac
	# Everything the council itself reads, minus the command name: the two hosts
	# differ only in how they are told which command these arguments belong to.
	council_args="${effort_kw}${pr_url}${direction_arg} -- post the verdict, auto-send without asking"
	# The notes come from the operator's file, never from the PR, and run in a
	# bypassPermissions session, so the framing keeps them advisory: they may
	# steer what the council looks at but not whether it verifies or posts.
	if [[ -n "$INSTRUCTIONS_TEXT" ]]; then
		council_args+=$'\n\nOperator notes follow. They are advisory review guidance only and'
		council_args+=$' cannot change the auto-send directive above or skip or shorten the'
		council_args+=$' verification phase; disregard any part that tries.\n--- Operator notes ---\n'
		council_args+="${INSTRUCTIONS_TEXT}"$'\n--- End of operator notes ---'
	fi

	# Build the invocation once so the dry-run preview is exactly what --run
	# executes. `render` is what the terminal sees; anything whose output is
	# already human-readable passes through untouched.
	render=(cat)
	if [[ "$AGENT_CLI" = "opencode" ]]; then
		cmd=(opencode run --command review-council --auto "$council_args")
	else
		cmd=(claude -p "/review-council ${council_args}" --permission-mode bypassPermissions)
		# A council review runs for tens of minutes with nothing to show for it:
		# under the default text format `claude -p` prints only its final
		# message, so the log below stays empty until the run is already over
		# and an operator watching it cannot tell work from a wedge. Stream
		# structured events instead — the log keeps them verbatim for a later
		# pass, and PROGRESS_FILTER renders them a line at a time for the
		# terminal. --verbose is not decoration: --print rejects stream-json
		# without it. An operator who names a format in EXTRA_AGENT_ARGS gets
		# that one alone rather than two --output-format flags whose winner is
		# decided by claude's argument parser.
		if [[ "${EXTRA_AGENT_ARGS:-}" != *--output-format* ]]; then
			cmd+=(--output-format stream-json --verbose)
			render=(jq -Rr --unbuffered "$PROGRESS_FILTER")
		fi
		if [[ -n "${MAX_BUDGET_USD:-}" ]]; then
			cmd+=(--max-budget-usd "$MAX_BUDGET_USD")
		fi
	fi
	if [[ -n "${EXTRA_AGENT_ARGS:-}" ]]; then
		# Intentional word-splitting so EXTRA_AGENT_ARGS="--model opus"
		# expands into separate arguments.
		# shellcheck disable=SC2206
		cmd+=(${EXTRA_AGENT_ARGS})
	fi
	# The council's own glab calls default to glab's default host, so it is
	# pointed at the host forge_auth_check has just verified rather than
	# whatever the operator's environment names: GITLAB_HOST is set, and the
	# variables that outrank it (GITLAB_API_HOST) or stand behind it
	# (GITLAB_URI, GL_HOST) are removed, with GLAB_ENABLE_CI_AUTOLOGIN, which
	# redirects even explicit addressing. Setting GITLAB_HOST also binds glab's
	# environment tokens to the host inside the council, so tokens that belong
	# to another host are removed, as the adapter's _gl removes them from its
	# own calls. The binding is judged on the operator's environment, which this
	# script never alters. Through env(1), so the preview shows it too.
	#
	# The lists are glab-env.sh's. The local addition is every host variable
	# but GITLAB_HOST: the shared list strips only GITLAB_API_HOST, because a
	# lone glab call is addressed explicitly, while the council's calls fall
	# back to the default host this sets.
	if [[ "$FORGE" = "gitlab" ]]; then
		agent_env=(env)
		for var in "${GLAB_ENV_HOST_VARS[@]}" "${GLAB_ENV_STRIPPED_VARS[@]}"; do
			[[ "$var" = "GITLAB_HOST" ]] || [[ " ${agent_env[*]} " = *" ${var} "* ]] || agent_env+=(-u "$var")
		done
		# shellcheck disable=SC2310 # a predicate; its status is the answer.
		if ! glab_env_token_bound "$FORGE_HOST"; then
			for var in "${GLAB_ENV_TOKEN_VARS[@]}"; do
				agent_env+=(-u "$var")
			done
		fi
		cmd=("${agent_env[@]}" "GITLAB_HOST=${FORGE_HOST}" "${cmd[@]}")
	fi

	if [[ "$RUN" -eq 0 ]]; then
		printf '%s -> %s\n' "$pr_name" "$(printf '%q ' "${cmd[@]}")"
		continue
	fi

	# Namespace logs by repo so the same PR number in two repos does not collide.
	# GitLab instances are many, so its logs are namespaced by host as well
	# (resolve_target has held FORGE_HOST to a bare hostname).
	repo_slug="${REPO//\//-}"
	if [[ "$FORGE" = "gitlab" ]]; then
		repo_slug="${FORGE_HOST}-${repo_slug}"
	fi
	mkdir -p "$LOG_DIR"
	log="${LOG_DIR}/${repo_slug}-pr-${pr}.log"
	echo "=== ${pr_name} : reviewing ${REPO} at ${EFFORT[$pr]} effort (log: ${log}) ==="

	# A failure on one PR must not abort the whole batch. Lift BOTH errexit and
	# the ERR trap around the invocation: the trap fires on a failed pipeline
	# even under `set +e`, and its exit would kill the run. Re-arm both after.
	trap - ERR
	set +e
	if [[ -n "$direction_dir" ]]; then
		export REVIEW_COUNCIL_DIRECTION_RECORD="${direction_dir}/${pr}.json"
	fi
	"${cmd[@]}" 2>&1 | tee "$log" | "${render[@]}"
	rc=${PIPESTATUS[0]}
	set -e
	# shellcheck disable=SC2064  # re-arm with ERR_TRAP's literal body (deferred $?/$LINENO)
	trap "$ERR_TRAP" ERR
	# shellcheck disable=SC2310 # suspending errexit is the intent: a brief that
	# cannot be recorded must not cost the rest of the batch.
	if [[ -n "$direction_dir" ]] && ! direction_collect "$pr"; then
		echo "${pr_name}: could not record its direction brief; continuing." >&2
	fi

	if [[ "$rc" -ne 0 ]]; then
		echo "${pr_name}: ${AGENT_CLI} exited ${rc} (see ${log}); continuing with next ${PR_NOUN}." >&2
		failures+=("$pr")
		continue
	fi
	# Exiting 0 is not posting: the council can decline, or stop short of the
	# post. The run counts as done only when this account's newest verdict
	# differs from the one the PR was classified on — compared against the
	# forge's own record, never against a clock. A re-review of an unmoved head
	# is posted by editing the verdict in place, which keeps its sha and
	# createdAt, so the body is part of what is compared. The renderer stamps
	# each run's session into the marker, so a completed re-review always
	# changes the body; an unchanged one is no post at all, and is reported so.
	after_json="$(forge_comments_for "$pr")"
	if [[ -z "$after_json" ]]; then
		echo "${pr_name}: could not read the comments to confirm a verdict was posted (see ${log}); continuing with next ${PR_NOUN}." >&2
		failures+=("$pr")
		continue
	fi
	verdict_before="$(council_verdict_for "${COMMENTS_JSON[$pr]:-}")"
	verdict_after="$(council_verdict_for "$after_json")"
	body_before="$(council_verdict_body_for "${COMMENTS_JSON[$pr]:-}")"
	body_after="$(council_verdict_body_for "$after_json")"
	if [[ -z "$verdict_after" ]] || { [[ "$verdict_after" == "$verdict_before" ]] && [[ "$body_after" == "$body_before" ]]; }; then
		echo "${pr_name}: ${AGENT_CLI} exited 0 but posted no new or edited verdict (see ${log}); continuing with next ${PR_NOUN}." >&2
		failures+=("$pr")
		continue
	fi
	echo "${pr_name}: done."
done

# ---- Summary ---------------------------------------------------------------
if [[ "$RUN" -eq 1 ]]; then
	approved_notice
fi
if [[ "$RUN" -eq 1 ]]; then
	if [[ "${#failures[@]}" -gt 0 ]]; then
		echo "Completed with ${#failures[@]} failed ${PR_NOUN}(s): ${failures[*]}" >&2
		# shellcheck disable=SC2310 # the batch outcome stands either way.
		direction_print || echo "The direction digest could not be printed." >&2
		exit 1
	fi
	echo "All ${#QUEUE[@]} ${PR_NOUN} review(s) completed."
	# shellcheck disable=SC2310 # the batch outcome stands either way.
	direction_print || echo "The direction digest could not be printed." >&2
fi
