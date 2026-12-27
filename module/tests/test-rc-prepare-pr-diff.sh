#!/usr/bin/env bash
# A pull request's diff is taken from git when a local tree holds its commits,
# and asked of the forge only when none does; a diff neither can produce stops
# the review and says why — never "Changeset is empty".
#
# The commits the forge diffs are content-addressed, so any repository holding
# the merge-base and the head yields the forge's own diff: the pull request's
# clone does (the merge-base is an ancestor of the head it fetched), and so
# does an in-place checkout of the head. Taken there, the diff is pinned to the
# head the tree was checked out at; `gh pr diff` answers for whatever the head
# is when it runs, and a push in between handed reviewers one commit's diff and
# another's files. It also has no size limit: GitHub refuses the diff of a pull
# request changing more than 300 files (HTTP 406), which the adapter used to
# swallow, reporting a 353-file pull request as having no changes at all.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/../skills/review-council/scripts/rc-prepare.sh"
FORGE_DIR="$SCRIPT_DIR/../skills/review-council/scripts/lib/forge"
RC_SCRIPTS="$SCRIPT_DIR/../skills/review-council/scripts"
AGENTS="$SCRIPT_DIR/../agents"
# shellcheck source=module/tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

REFUSAL="HTTP 406: Sorry, the diff exceeded the maximum number of files (300). (https://api.github.com/repos/acme/widgets/pulls/7)"

# A fake `gh` answering from files beside it: head-sha and base-sha are the
# PR's headRefOid and baseRefOid, merge-base is the compare endpoint's
# merge_base_commit (absent, that call fails), diff is what `pr diff` prints
# (absent, it fails the way GitHub refuses a 300-file diff), and size is the
# repository's size in KB (absent, that call fails).
# `repo clone` is refused so rc-clone-target.sh falls back to plain git.
write_fake_gh() { # bindir
	cat >"$1/gh" <<GH
#!/usr/bin/env bash
here="\${0%/*}"
echo "\$*" >>"\$here/gh.log"
case "\$1 \$2" in
"pr view")
	printf '{"number":7,"title":"t","body":"","baseRefName":"main","baseRefOid":"%s","headRefName":"feature","headRefOid":"%s","url":"https://github.com/acme/widgets/pull/7","state":"OPEN","statusCheckRollup":[]}\n' \\
		"\$(cat "\$here/base-sha")" "\$(cat "\$here/head-sha")"
	;;
"pr diff")
	if [[ -f "\$here/diff" ]]; then cat "\$here/diff"; exit 0; fi
	echo "diff --git a/partial.go b/partial.go"
	echo "$REFUSAL" >&2
	exit 1
	;;
"api repos/acme/widgets/compare/"*)
	[[ -f "\$here/merge-base" ]] || exit 1
	printf '{"merge_base_commit":{"sha":"%s"}}\n' "\$(cat "\$here/merge-base")"
	;;
"api --hostname")
	if [[ "\$*" == *"/git/trees/"* ]]; then echo '{"truncated":false,"tree":[]}'; exit 0; fi
	[[ "\$*" == "api --hostname github.com repos/acme/widgets --jq .size" ]] || exit 1
	[[ -f "\$here/size" ]] || exit 1
	cat "\$here/size"
	;;
"repo clone") exit 1 ;;
"api "*) echo "[]" ;;
*) exit 0 ;;
esac
GH
	chmod +x "$1/gh"
}

# A repository standing in for acme/widgets: main, then a `feature` branch
# that edits one file and adds another, published as refs/pull/7/head. main
# moves on after the branch point, so the merge-base is not main's tip and a
# diff against the tip would show main's own change reverted.
make_widgets_repo() { # dir
	(
		cd "$1"
		git_init_sandbox
		git checkout -q -b main
		printf 'package main\n' >app.go
		git add app.go
		git commit -qm base
		git checkout -q -b feature
		printf 'package main\n\nfunc run() {}\n' >app.go
		printf 'package main\n' >extra.go
		git add app.go extra.go
		git commit -qm feature
		git checkout -q main
		printf 'later\n' >main-only.txt
		git add main-only.txt
		git commit -qm "main moves on"
		git update-ref refs/pull/7/head feature
		git config uploadpack.allowFilter true
		git config uploadpack.allowAnySHA1InWant true
	)
}

# Point the fake forge at <fixture>'s pull request, with <merge-base> as the
# compare endpoint's answer ("" for a failed call).
aim_gh() { # ghbin fixture merge-base
	git -C "$2" rev-parse feature >"$1/head-sha"
	git -C "$2" rev-parse main >"$1/base-sha"
	if [[ -n "$3" ]]; then printf '%s' "$3" >"$1/merge-base"; else rm -f "$1/merge-base"; fi
}

prepare_url() { # cwd ghbin gitbin
	(cd "$1" && PATH="$2:$3:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$2/cache" \
		bash "$SCRIPT" --scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
}

echo "Test 1: the diff is taken from the pull request's clone"
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
merge_base=$(git -C "$fixture" merge-base main feature)
aim_gh "$ghbin" "$fixture" "$merge_base"
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
sess=$(jq -r '.session_dir // empty' <<<"$result")
assert_json_field "$result" "status" "ok" "the review prepares"
changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
assert_equals "$changeset" "app.go
extra.go" "the changeset is the pull request's two files, not main's later change"
patch=$(cat "$sess/diff.patch" 2>/dev/null || true)
assert_match_count "$patch" "1" "the diff holds the edited file's section" -xF "diff --git a/app.go b/app.go"
assert_match_count "$patch" "0" "main's later commit is not shown reverted" -F "main-only.txt"
base_recorded=$(sed -nE 's/^Base SHA:[[:space:]]*//p' "$sess/session.txt" 2>/dev/null || true)
assert_equals "$base_recorded" "$merge_base" "the local diff's base is recorded"
gh_calls=$(cat "$ghbin/gh.log" 2>/dev/null || true)
assert_match_count "$gh_calls" "0" "the forge is not asked for a diff the clone produced" -E "^pr diff"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "0" "a cloned pull request carries no materialization warning" -F "not materialized"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" ${sess:+"$sess"}

echo "Test 2: the diff is taken from an in-place checkout of the head"
# rc-clone-target.sh reviews in place when origin names the PR's repository and
# HEAD is the head commit, so no clone (and no network) is involved.
work=$(mktemp -d)
ghbin=$(mktemp -d)
make_widgets_repo "$work"
git -C "$work" remote add origin https://github.com/acme/widgets.git
git -C "$work" checkout -q feature
# The operator's own diff settings apply in place; the patch must not follow them.
git -C "$work" config color.diff always
git -C "$work" config diff.noprefix true
write_fake_gh "$ghbin"
merge_base=$(git -C "$work" merge-base main feature)
aim_gh "$ghbin" "$work" "$merge_base"
result=$(cd "$work" && PATH="$ghbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
	bash "$SCRIPT" --scope pr --scope-value 7 --mode code 2>/dev/null)
sess=$(jq -r '.session_dir // empty' <<<"$result")
assert_json_field "$result" "status" "ok" "the in-place review prepares"
assert_track "$sess" "Review root" "." "the pull request is reviewed in place"
changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
assert_equals "$changeset" "app.go
extra.go" "the in-place changeset is the pull request's two files"
patch=$(cat "$sess/diff.patch" 2>/dev/null || true)
assert_match_count "$patch" "1" "the operator's diff settings do not reach the patch" -xF "diff --git a/app.go b/app.go"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "0" "an in-place review carries no materialization warning" -F "not materialized"
rm -rf "$work" "$ghbin" ${sess:+"$sess"}

echo "Test 3: with no merge-base and a refused diff, the review stops and names the refusal"
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
aim_gh "$ghbin" "$fixture" ""
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
assert_json_field "$result" "status" "skip" "a diff that cannot be had stops the review, not 'empty'"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "the message carries the forge's own refusal" -F "$REFUSAL"
assert_match_count "$message" "1" "the message says what the local rebuild lacked" -F "did not report the merge-base"
assert_match_count "$message" "0" "the message never calls the change empty" -iF "empty"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 4: a merge-base the review tree does not hold is not diffed against, and a refusal stops"
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
aim_gh "$ghbin" "$fixture" 2222222222222222222222222222222222222222
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
assert_json_field "$result" "status" "skip" "an unknown base stops the review"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "the message names the missing base" -F "222222222222"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 5: with no local tree, a forge's empty diff is still empty"
# Asked of the forge only because git could not answer (no merge-base), an
# empty answer is the forge saying there is nothing to review.
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
: >"$ghbin/diff"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
aim_gh "$ghbin" "$fixture" ""
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
assert_json_field "$result" "status" "empty" "an empty diff is reported as empty"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 7: a stale forge diff is not used when the clone holds the head"
# The forge's answer names a file the pull request's head does not touch, as
# `gh pr diff` does after a push lands between reading the head and the diff.
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
printf 'diff --git a/stale.go b/stale.go\n--- /dev/null\n+++ b/stale.go\n@@ -0,0 +1 @@\n+package stale\n' >"$ghbin/diff"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
merge_base=$(git -C "$fixture" merge-base main feature)
aim_gh "$ghbin" "$fixture" "$merge_base"
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
sess=$(jq -r '.session_dir // empty' <<<"$result")
changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
assert_equals "$changeset" "app.go
extra.go" "the changeset is the head's, not the forge's later answer"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" ${sess:+"$sess"}

echo "Test 8: with no local tree, the forge's diff is used"
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
printf 'diff --git a/served.go b/served.go\n--- /dev/null\n+++ b/served.go\n@@ -0,0 +1 @@\n+package served\n' >"$ghbin/diff"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
aim_gh "$ghbin" "$fixture" ""
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
sess=$(jq -r '.session_dir // empty' <<<"$result")
assert_json_field "$result" "status" "ok" "the review prepares from the forge's diff"
changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
assert_equals "$changeset" "served.go" "the changeset is the forge's"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" ${sess:+"$sess"}

echo "Test 9: a refused diff on a repository too large to clone names the cap to raise"
# The clone was refused by size, so git has no tree to diff in and the forge
# will not serve the diff either. The one thing the user can change is the
# clone cap, so the message must carry the clone's reason, not only "no local
# checkout".
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
echo 2048 >"$ghbin/size"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
merge_base=$(git -C "$fixture" merge-base main feature)
aim_gh "$ghbin" "$fixture" "$merge_base"
result=$(cd "$outside" && PATH="$ghbin:$gitbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
	REVIEW_COUNCIL_CLONE_MAX_BYTES=1048576 bash "$SCRIPT" \
	--scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
assert_json_field "$result" "status" "skip" "the review stops"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "the message carries the forge's refusal" -F "$REFUSAL"
assert_match_count "$message" "1" "the message says how to lift the clone cap" \
	-F "Set REVIEW_COUNCIL_CLONE_MAX_BYTES to 2097152 or more and re-run the review to read it from a clone."
assert_match_count "$message" "0" "a review that stopped does not claim to read the diff" -iF "reviewing from diff only"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 10: the pull request's own attributes and submodule settings hide nothing"
# Git reads .gitattributes and .gitmodules from the tree it runs in, which is
# the pull request's: `-diff` would reduce a file to "Binary files differ" with
# its removed lines gone, and `ignore = all` would drop a moved submodule from
# the diff and so from the changeset. Checked in a clone and in place.
for where in clone in_place; do
	fixture=$(mktemp -d)
	ghbin=$(mktemp -d)
	gitbin=$(mktemp -d)
	outside=$(mktemp -d)
	(
		cd "$fixture"
		git_init_sandbox
		git checkout -q -b main
		printf 'check()\nkeep()\n' >app.go
		printf '[submodule "sub"]\n\tpath = sub\n\turl = https://example.com/sub.git\n\tignore = all\n' >.gitmodules
		git add app.go .gitmodules
		git update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,sub"
		git commit -qm base
		git checkout -q -b feature
		printf 'keep()\n' >app.go
		printf 'app.go -diff\n' >.gitattributes
		printf 'a\0b' >real.bin
		git add app.go .gitattributes real.bin
		git update-index --cacheinfo "160000,2222222222222222222222222222222222222222,sub"
		git commit -qm feature
		git update-ref refs/pull/7/head feature
		git config uploadpack.allowFilter true
		git config uploadpack.allowAnySHA1InWant true
	)
	write_fake_gh "$ghbin"
	aim_gh "$ghbin" "$fixture" "$(git -C "$fixture" rev-parse main)"
	if [[ "$where" == "clone" ]]; then
		make_fixture_git "$gitbin" "$fixture"
		rm -f "$gitbin/gh"
		result=$(prepare_url "$outside" "$ghbin" "$gitbin")
	else
		git -C "$fixture" remote add origin https://github.com/acme/widgets.git
		# The operator's own submodule settings must not hide the move either.
		git -C "$fixture" config diff.submodule log
		git -C "$fixture" config diff.ignoreSubmodules all
		result=$(prepare_url "$fixture" "$ghbin" "$gitbin")
	fi
	sess=$(jq -r '.session_dir // empty' <<<"$result")
	assert_json_field "$result" "status" "ok" "$where: the review prepares"
	patch=$(cat "$sess/diff.patch" 2>/dev/null || true)
	assert_match_count "$patch" "1" "$where: a removed line in a file marked -diff is shown" -xF -- "-check()"
	assert_match_count "$patch" "1" "$where: a real binary is still not dumped" -xF "Binary files /dev/null and b/real.bin differ"
	assert_match_count "$patch" "1" "$where: a submodule marked ignore = all shows its new commit" \
		-xF "+Subproject commit 2222222222222222222222222222222222222222"
	changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
	assert_match_count "$changeset" "1" "$where: the submodule is in the changeset" -xF "sub"
	leftovers=$(find "$sess" -maxdepth 1 -name 'pr-diff-*' | wc -l | tr -d ' ')
	assert_equals "$leftovers" "0" "$where: no scratch file of the diff stays in the session"
	rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" ${sess:+"$sess"}
done

echo "Test 11: a git diff that fails says why, and its partial output is never reviewed"
# <label>|<what git does before failing>|<the reason reported>
while IFS='|' read -r tc_label tc_action tc_reason; do
	for served in yes no; do
		fixture=$(mktemp -d)
		ghbin=$(mktemp -d)
		gitbin=$(mktemp -d)
		outside=$(mktemp -d)
		make_widgets_repo "$fixture"
		write_fake_gh "$ghbin"
		[[ "$served" == "no" ]] ||
			printf 'diff --git a/served.go b/served.go\n--- /dev/null\n+++ b/served.go\n@@ -0,0 +1 @@\n+package served\n' >"$ghbin/diff"
		make_fixture_git "$gitbin" "$fixture"
		rm -f "$gitbin/gh"
		script=$(
			sed -n 1p "$gitbin/git"
			# shellcheck disable=SC2016 # wrapper source, expanded when it runs
			printf 'if printf "%%s\\n" "$@" | grep -qx -- --no-textconv; then ps -o comm= -p "$PPID" >"%s/diff-parent.log"; echo "diff --git a/partial.go b/partial.go"; %s; fi\n' "$gitbin" "$tc_action"
			sed 1d "$gitbin/git"
		)
		printf '%s\n' "$script" >"$gitbin/git"
		merge_base=$(git -C "$fixture" merge-base main feature)
		aim_gh "$ghbin" "$fixture" "$merge_base"
		result=$(cd "$outside" && PATH="$ghbin:$gitbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
			bash "$SCRIPT" --scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>"$outside/stderr")
		sess=$(jq -r '.session_dir // empty' <<<"$result")
		parent=$(sed 's/.*timeout$/timeout/' "$gitbin/diff-parent.log")
		assert_equals "$parent" "timeout" "$tc_label, served $served: the diff runs under a time limit"
		if [[ "$served" == "yes" ]]; then
			assert_json_field "$result" "status" "ok" "$tc_label, forge serves: the review prepares"
			changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
			assert_equals "$changeset" "served.go" "$tc_label, forge serves: the changeset is the forge's alone"
			warned=$(cat "$outside/stderr")
			assert_match_count "$warned" "1" "$tc_label, forge serves: stderr says why git was not used" -F "$tc_reason"
		else
			assert_json_field "$result" "status" "skip" "$tc_label, forge refuses: the review stops"
			message=$(jq -r '.message // empty' <<<"$result")
			assert_match_count "$message" "1" "$tc_label, forge refuses: the message carries git's reason" -F "$tc_reason"
		fi
		rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" ${sess:+"$sess"}
	done
done <<'CASES'
an error|echo "fatal: could not fetch blob" >&2; exit 128|in the review tree: fatal: could not fetch blob
a timeout|exit 124|in the review tree: timed out after 120 seconds
a silent failure|exit 3|in the review tree: git exited 3
CASES

echo "Test 12: a diff over the size cap stops the review, whoever made it"
# The pull request's author decides how large the diff is, and preparation
# holds it in memory. It is refused whole: a cut-off diff would hide changes.
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
merge_base=$(git -C "$fixture" merge-base main feature)
diff_bytes=$(git -C "$fixture" diff --no-color "$merge_base" feature | wc -c | tr -d ' ')
# <label>|<cap>|<merge-base, empty to make the forge serve the diff>|<status>
while IFS='|' read -r tc_label tc_cap tc_base tc_status; do
	rm -f "$ghbin/gh.log" "$ghbin/diff"
	[[ -n "$tc_base" ]] || git -C "$fixture" diff --no-color "$merge_base" feature >"$ghbin/diff"
	aim_gh "$ghbin" "$fixture" "$tc_base"
	result=$(cd "$outside" && PATH="$ghbin:$gitbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
		REVIEW_COUNCIL_DIFF_MAX_BYTES="$tc_cap" bash "$SCRIPT" \
		--scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
	assert_json_field "$result" "status" "$tc_status" "$tc_label: status is $tc_status"
	if [[ "$tc_status" == "skip" ]]; then
		assert_json_field "$result" "message" \
			"The diff of #7 is larger than REVIEW_COUNCIL_DIFF_MAX_BYTES (${tc_cap} bytes). Nothing was reviewed. Set REVIEW_COUNCIL_DIFF_MAX_BYTES above ${tc_cap} and re-run the review." \
			"$tc_label: the message names the cap to raise"
	fi
	if [[ -n "$tc_base" ]]; then
		gh_calls=$(cat "$ghbin/gh.log" 2>/dev/null || true)
		assert_match_count "$gh_calls" "0" "$tc_label: the forge is not asked for the diff instead" -E "^pr diff"
	fi
done <<CASES
git's diff, one byte over|$((diff_bytes - 1))|$merge_base|skip
git's diff, at the cap|$diff_bytes|$merge_base|ok
the forge's diff, one byte over|$((diff_bytes - 1))||skip
the forge's diff, at the cap|$diff_bytes||ok
a cap that is not a number|abc|$merge_base|ok
CASES
# The default, on a diff the forge serves: it is cut at the cap as it arrives,
# so it never fills the disk either.
write_fake_gh "$ghbin"
head -c 60000000 /dev/zero >"$ghbin/diff"
aim_gh "$ghbin" "$fixture" ""
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
assert_json_field "$result" "message" \
	"The diff of #7 is larger than REVIEW_COUNCIL_DIFF_MAX_BYTES (52428800 bytes). Nothing was reviewed. Set REVIEW_COUNCIL_DIFF_MAX_BYTES above 52428800 and re-run the review." \
	"a diff over the 50 MiB default is refused"
rm -f "$ghbin/diff"
# Past the pipe's buffer, `head` stops reading and git dies of a broken pipe.
# That is still the cap, not a failed diff to ask the forge about.
git -C "$fixture" checkout -q feature
awk 'BEGIN { for (i = 0; i < 60000; i++) print "line " i }' >"$fixture/big.txt"
git -C "$fixture" add big.txt
git -C "$fixture" commit -qm big
git -C "$fixture" update-ref refs/pull/7/head feature
rm -f "$ghbin/gh.log"
aim_gh "$ghbin" "$fixture" "$merge_base"
result=$(cd "$outside" && PATH="$ghbin:$gitbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
	REVIEW_COUNCIL_DIFF_MAX_BYTES=10 bash "$SCRIPT" \
	--scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
assert_json_field "$result" "message" \
	"The diff of #7 is larger than REVIEW_COUNCIL_DIFF_MAX_BYTES (10 bytes). Nothing was reviewed. Set REVIEW_COUNCIL_DIFF_MAX_BYTES above 10 and re-run the review." \
	"a diff cut off mid-write is reported as over the cap"
gh_calls=$(cat "$ghbin/gh.log" 2>/dev/null || true)
assert_match_count "$gh_calls" "0" "a diff cut off mid-write is not asked of the forge" -E "^pr diff"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 13: looking for the pull request's commits never fetches, prompts or hangs"
# After a skipped clone the test runs in the operator's own directory. In a
# partial clone, git answers a question about a commit it lacks by fetching it,
# and with it the history the clone cap refused to download.
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
echo 2048 >"$ghbin/size"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
# shellcheck disable=SC2016 # wrapper source, expanded when it runs
script=$(
	sed -n 1p "$gitbin/git"
	printf '%s\n' 'if printf "%s\n" "$@" | grep -qx -- --is-ancestor; then parent=$(ps -o comm= -p "$PPID"); echo "prompt=${GIT_TERMINAL_PROMPT:-} no-fetch=${GIT_NO_LAZY_FETCH:-} parent=${parent##*/}" >>"'"$gitbin"'/ancestor.log"; fi'
	sed 1d "$gitbin/git"
)
printf '%s\n' "$script" >"$gitbin/git"
merge_base=$(git -C "$fixture" merge-base main feature)
aim_gh "$ghbin" "$fixture" "$merge_base"
result=$(cd "$outside" && PATH="$ghbin:$gitbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
	REVIEW_COUNCIL_CLONE_MAX_BYTES=1048576 bash "$SCRIPT" \
	--scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
assert_json_field "$result" "status" "skip" "with no commits and no diff, the review stops"
asked=$(sed 's/parent=gtimeout$/parent=timeout/' "$gitbin/ancestor.log" 2>/dev/null || true)
assert_equals "$asked" "prompt=0 no-fetch=1 parent=timeout" \
	"the commits are looked for once, with fetches and prompts off and a time limit"
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside"

echo "Test 14: a stopped review ends with the clone script's next step"
# The clone script is replaced by one that answers with each message in turn,
# in a copy of the skill, since the real refusals need a forge to provoke them.
skill_copy=$(mktemp -d)
cp -R "$SCRIPT_DIR/../skills/review-council" "$skill_copy/"
cat >"$skill_copy/review-council/scripts/rc-clone-target.sh" <<'STUB'
#!/usr/bin/env bash
jq -n --arg m "$CLONE_MESSAGE" '{status: "skip", message: $m, review_root: "."}'
STUB
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
outside=$(mktemp -d)
make_widgets_repo "$fixture"
write_fake_gh "$ghbin"
merge_base=$(git -C "$fixture" merge-base main feature)
aim_gh "$ghbin" "$fixture" "$merge_base"
while IFS='|' read -r tc_message tc_tail; do
	result=$(cd "$outside" && PATH="$ghbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
		CLONE_MESSAGE="$tc_message" bash "$skill_copy/review-council/scripts/rc-prepare.sh" \
		--scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
	message=$(jq -r '.message // empty' <<<"$result")
	assert_equals "${message##*was not materialized: }" "$tc_tail" "'$tc_message' is relayed as cause, outcome, next step"
done <<'CASES'
Clone of acme/widgets failed; reviewing from diff only. Re-run the review.|Clone of acme/widgets failed. Nothing was reviewed. Re-run the review.
Too big; reviewing from diff only. Set CAP above 1.|Too big. Nothing was reviewed. Set CAP above 1.
gave no reason|gave no reason. Nothing was reviewed. Run 'gh pr checkout 7' in a clone of acme/widgets and re-run the review there.
CASES
rm -rf "$skill_copy" "$fixture" "$ghbin" "$outside"

echo "Test 15: a shallow tree without the merge-base says how to get the history"
# main is 60 commits past the merge-base and is itself the head, so a clone of
# depth 50 holds the head and not the base.
fixture=$(mktemp -d)
ghbin=$(mktemp -d)
gitbin=$(mktemp -d)
outside=$(mktemp -d)
(
	cd "$fixture"
	git_init_sandbox
	git checkout -q -b main
	for i in $(seq 0 60); do git commit -q --allow-empty -m "c$i"; done
	git branch feature
	git update-ref refs/pull/7/head feature
)
write_fake_gh "$ghbin"
make_fixture_git "$gitbin" "$fixture"
rm -f "$gitbin/gh"
# The blobless clones fail, which leaves the shallow fallback.
script=$(
	sed -n 1p "$gitbin/git"
	# shellcheck disable=SC2016 # wrapper source, expanded when it runs
	echo '[[ " $* " != *" clone --filter=blob:none "* ]] || exit 1'
	sed 1d "$gitbin/git"
)
printf '%s\n' "$script" >"$gitbin/git"
aim_gh "$ghbin" "$fixture" "$(git -C "$fixture" rev-parse main~60)"
result=$(prepare_url "$outside" "$ghbin" "$gitbin")
assert_json_field "$result" "status" "skip" "a shallow clone and a refused diff stop the review"
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "a shallow clone: the message names the cache entry to delete" \
	-F "as the cached clone is shallow. Nothing was reviewed. Delete $(cd "$ghbin" && pwd -P)/cache/review-council/clones/github.com+acme+widgets and re-run the review to clone its history."
shallow=$(mktemp -d)
git clone -q --depth 5 "file://$fixture" "$shallow/w"
git -C "$shallow/w" remote set-url origin https://github.com/acme/widgets.git
result=$(prepare_url "$shallow/w" "$ghbin" "$gitbin")
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "a shallow checkout reviewed in place: the message names the fetch to run" \
	-F "as this checkout is shallow. Nothing was reviewed. Run 'git fetch --unshallow' and re-run the review."
rm -rf "$fixture" "$ghbin" "$gitbin" "$outside" "$shallow"

echo "Test 16: a pull request that cannot be read stops the review, with the cause and the next step"
# Each of these was "No changes to review. Changeset is empty." The fake gh
# fails `pr view` with gh's own words for each.
ghbin=$(mktemp -d)
outside=$(mktemp -d)
cat >"$ghbin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >>"${0%/*}/gh.log"
[[ "$1 $2" == "pr view" ]] || exit 1
[[ "$FAIL_WITH" != "timeout" ]] || exit 124
[[ "$FAIL_WITH" != "silence" ]] || exit 7
printf '%b\n' "$FAIL_WITH" >&2
exit 1
GH
chmod +x "$ghbin/gh"
login="Run 'gh auth status' to see the login in use, renew it with 'gh auth login --hostname github.com' (or replace the token variable it names), then re-run the review."
check="Check the number and the repository. If it is private, the login that 'gh auth status' shows must have access to it."
network="Check your network connection, then re-run the review."
# <what gh prints>|<cause>|<next step>
while IFS='|' read -r tc_print tc_cause tc_next; do
	: >"$ghbin/gh.log"
	result=$(cd "$outside" && FAIL_WITH="$tc_print" PATH="$ghbin:$PATH" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
		bash "$SCRIPT" --scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
	assert_json_field "$result" "status" "skip" "$tc_cause: the review stops"
	assert_json_field "$result" "message" "Could not read pull request #7 of acme/widgets: ${tc_cause}. Nothing was reviewed. ${tc_next}" \
		"$tc_cause: the message gives the cause and the next step"
	calls=$(wc -l <"$ghbin/gh.log" | tr -d ' ')
	assert_equals "$calls" "1" "$tc_cause: nothing else is tried"
done <<CASES
GraphQL: Could not resolve to a PullRequest with the number of 7. (repository.pullRequest)|GraphQL: Could not resolve to a PullRequest with the number of 7. (repository.pullRequest)|$check
GraphQL: Could not resolve to a Repository with the name 'acme/widgets'. (repository)|GraphQL: Could not resolve to a Repository with the name 'acme/widgets'. (repository)|$check
HTTP 401: Bad credentials (https://api.github.com/graphql)\\nTry authenticating with:  gh auth login|HTTP 401: Bad credentials (https://api.github.com/graphql)|$login
To get started with GitHub CLI, please run:  gh auth login|To get started with GitHub CLI, please run:  gh auth login|$login
Post "https://api.github.com/graphql": dial tcp 127.0.0.1:9: connect: connection refused|Post "https://api.github.com/graphql": dial tcp 127.0.0.1:9: connect: connection refused|$network
HTTP 403: API rate limit exceeded for user ID 1.|HTTP 403: API rate limit exceeded for user ID 1|Wait a few minutes for the rate limit to reset, then re-run the review.
timeout|timed out after 30 seconds|$network
silence|gh pr view exited 7|Run 'gh pr view 7 -R acme/widgets' to see the problem in full, then re-run the review.
CASES
# No gh at all: a PATH holding everything else.
nogh=$(mktemp -d)
IFS=: read -ra path_dirs <<<"$PATH"
for ((k = ${#path_dirs[@]} - 1; k >= 0; k--)); do
	for tool in "${path_dirs[$k]}"/*; do
		[[ "${tool##*/}" == "gh" || ! -x "$tool" ]] || ln -sf "$tool" "$nogh/${tool##*/}"
	done
done
result=$(cd "$outside" && PATH="$nogh" AGENTS_DIR="$AGENTS" XDG_CACHE_HOME="$ghbin/cache" \
	bash "$SCRIPT" --scope url --scope-value https://github.com/acme/widgets/pull/7 --mode code 2>/dev/null)
assert_json_field "$result" "message" \
	"Reading pull request #7 of acme/widgets needs gh, which is not installed. Nothing was reviewed. Install it from https://cli.github.com, run 'gh auth login', then re-run the review." \
	"no gh: the message says to install it"
rm -rf "$ghbin" "$outside" "$nogh"

echo "Test 17: a local review lists a moved submodule whatever its settings"
work=$(mktemp -d)
(
	cd "$work"
	git_init_sandbox
	git checkout -q -b main
	printf '[submodule "sub"]\n\tpath = sub\n\turl = https://example.com/sub.git\n\tignore = all\n' >.gitmodules
	git add .gitmodules
	git update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,sub"
	git commit -qm base
	git checkout -q -b feature
	git update-index --cacheinfo "160000,2222222222222222222222222222222222222222,sub"
	git commit -qm move
	git config diff.ignoreSubmodules all
)
for scope in "" "--scope range --scope-value main..feature"; do
	# shellcheck disable=SC2086 # scope is a list of words, or none.
	result=$(cd "$work" && AGENTS_DIR="$AGENTS" bash "$SCRIPT" $scope --mode code 2>/dev/null)
	sess=$(jq -r '.session_dir // empty' <<<"$result")
	assert_json_field "$result" "status" "ok" "${scope:-changed}: a submodule-only change is reviewed"
	changeset=$(cat "$sess/changeset.txt" 2>/dev/null || true)
	assert_equals "$changeset" "sub" "${scope:-changed}: the changeset names the submodule"
	patch=$(cat "$sess/diff.patch" 2>/dev/null || true)
	assert_match_count "$patch" "1" "${scope:-changed}: the diff shows the move" -xF "+Subproject commit 2222222222222222222222222222222222222222"
	rm -rf ${sess:+"$sess"}
done
rm -rf "$work"

echo "Test 6: each adapter reports a refused diff by status and reason"
bindir=$(mktemp -d)
write_fake_gh "$bindir"
cat >"$bindir/glab" <<'GLAB'
#!/usr/bin/env bash
[[ "$1 $2" == "mr diff" ]] || exit 0
echo "diff --git a/partial.go b/partial.go"
echo "ERROR: 500 Internal Server Error" >&2
exit 1
GLAB
chmod +x "$bindir/glab"
for case_spec in "github|$REFUSAL" "gitlab|ERROR: 500 Internal Server Error"; do
	forge="${case_spec%%|*}"
	diff_out=$(mktemp)
	echo stale >"$diff_out"
	# The adapter's status is the subshell's last line: command substitution
	# runs without errexit, so a non-zero return does not end it.
	diff_status=$(
		# shellcheck disable=SC2030,SC2031 # PATH changes for this call alone.
		PATH="$bindir:$PATH"
		# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
		source "$RC_SCRIPTS/rc-lib.sh"
		rc_require_timeout
		# shellcheck source=/dev/null
		source "$FORGE_DIR/${forge}.sh"
		# shellcheck disable=SC2034 # read by gitlab.sh's rc_forge_fetch_diff
		forge_host=gitlab.com
		rc_forge_fetch_diff 7 acme widgets "$diff_out" >"${diff_out}.reason"
		echo "$?"
	)
	diff_left=$(cat "$diff_out")
	diff_reason=$(cat "${diff_out}.reason")
	assert_equals "$diff_status" "1" "$forge — a refused diff returns non-zero"
	assert_equals "$diff_left" "" "$forge — a refused diff leaves the out file empty"
	assert_equals "$diff_reason" "${case_spec#*|}" "$forge — the forge's reason is printed on one line"
	# A diff past <max_bytes> stops one byte over, and is not a refusal.
	cat >"$bindir/$([[ "$forge" == github ]] && echo gh || echo glab)" <<'BIG'
#!/usr/bin/env bash
head -c 500000 /dev/zero
BIG
	cut_status=$(
		# shellcheck disable=SC2030,SC2031 # PATH changes for this call alone.
		PATH="$bindir:$PATH"
		# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
		source "$RC_SCRIPTS/rc-lib.sh"
		rc_require_timeout
		# shellcheck source=/dev/null
		source "$FORGE_DIR/${forge}.sh"
		# shellcheck disable=SC2034 # read by gitlab.sh's rc_forge_fetch_diff
		forge_host=gitlab.com
		rc_forge_fetch_diff 7 acme widgets "$diff_out" 100 >/dev/null
		echo "$?"
	)
	cut_bytes=$(wc -c <"$diff_out" | tr -d ' ')
	assert_equals "$cut_status $cut_bytes" "0 101" "$forge — an oversized diff is cut one byte past the cap"
	rm -f "$diff_out" "${diff_out}.reason"
done
rm -rf "$bindir"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
