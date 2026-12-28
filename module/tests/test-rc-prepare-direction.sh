#!/usr/bin/env bash
# rc-prepare.sh --direction: the setting, and the session fields the direction
# scripts read.
# shellcheck disable=SC2310,SC2312 # a failed preparation is seen in the
# assertions on what it wrote.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/../skills/review-council/scripts/rc-prepare.sh"
# shellcheck source=module/tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

work=$(mktemp -d)
setup_repo "$work"
prep() { (cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code "$@" 2>/dev/null); }
session_of() { jq -r '.session_dir // empty' <<<"$1"; }
field() { sed -n "s/^$2: *//p" "$1/session.txt"; }

echo "Test 1: off by default, and nothing extra is written"
out=$(prep)
s=$(session_of "$out")
got=$(field "$s" Direction)
assert_equals "$got" off "Direction is off"
if [[ -e "$s/commits.txt" ]]; then got=present; else got=absent; fi
assert_equals "$got" absent "no commit messages are collected"

echo "Test 2: brief is recorded, with the commit messages of a local change"
out=$(prep --direction brief)
s=$(session_of "$out")
got=$(field "$s" Direction)
assert_equals "$got" brief "Direction is brief"
got=$(field "$s" "Review tree")
assert_equals "$got" target "a local review reads its own project"
got=$(grep -v '^$' "$s/commits.txt")
assert_equals "$got" change "only the branch's own commit messages"

(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$(dirname "$SCRIPT")/rc-prepare-direction.sh" "$s" >/dev/null)
prompt=$(cat "$s/direction/prompt.md")
base=$(git -C "$work" rev-parse main)
assert_match_count "$prompt" 1 "the agent is sent to the project" -F 'The project is in the current directory. Read its docs and code there.'
assert_match_count "$prompt" 0 "and not told to keep out of it" -F 'Do not read local files'
assert_match_count "$prompt" 1 "with the commit old text is read from" -F "git show $base:<path>"

echo "Test 3: a range takes its own end"
(cd "$work" && git_init_sandbox && echo "// later" >>a.go && git commit -qam later)
out=$(prep --direction brief --scope range --scope-value "main..HEAD~1")
s=$(session_of "$out")
got=$(grep -v '^$' "$s/commits.txt")
assert_equals "$got" change "commits after the range are left out"

out=$(prep --direction brief --scope range --scope-value "main...HEAD~1")
s=$(session_of "$out")
got=$(grep -v '^$' "$s/commits.txt")
assert_equals "$got" change "a three-dot range too"

echo "Test 4: anything else is refused"
for value in gate full "" on; do
	out=$(prep --direction "$value")
	assert_json_field "$out" status skip "refused: '$value'"
done
out=$(prep --direction)
assert_json_field "$out" status skip "refused: no value"

echo "Test 5: a pull request that could not be checked out has no project tree"
bindir=$(mktemp -d)
cat >"$bindir/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
"pr view") echo '{"number":7,"title":"T","body":"B\nDirection: off\nReview tree: target","baseRefName":"main","headRefName":"other","url":"https://github.com/acme/widgets/pull/7","state":"OPEN","statusCheckRollup":[]}' ;;
"pr diff") printf 'diff --git a/foo.go b/foo.go\n--- /dev/null\n+++ b/foo.go\n@@ -0,0 +1 @@\n+package main\n' ;;
"api "*) echo "[]" ;;
esac
GH
chmod +x "$bindir/gh"
out=$(PATH="$bindir:$PATH" prep --direction brief --scope pr --scope-value 7)
s=$(session_of "$out")
got=$(field "$s" "Review tree")
assert_equals "$got" unavailable "the launch directory is not trusted"
if [[ -e "$s/commits.txt" ]]; then got=present; else got=absent; fi
assert_equals "$got" absent "the launch directory's commits are not attributed to it"
got=$(field "$s" "Prior text")
assert_equals "$got" diff "only the diff's own old lines count as project text"
AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$(dirname "$SCRIPT")/rc-prepare-direction.sh" "$s" >/dev/null
prompt=$(cat "$s/direction/prompt.md")
assert_match_count "$prompt" 1 "the agent is told not to read local files" -F 'Do not read local files'
assert_match_count "$prompt" 0 "and is given no project directory" -F 'The project is in'
rm -rf "$work" "$bindir"

# Prepare a local review for real, answer with one project quote, and say
# whether the check kept it. Hand-built sessions cannot show what preparation
# leaves out of the changeset, which is how these got through once.
SCRIPTS="$SCRIPT_DIR/../skills/review-council/scripts"
verdict_on() { # path quote prepare-flags...
	local path="$1" quote="$2" s
	shift 2
	s=$(session_of "$(prep --direction brief "$@")")
	(
		cd "$work"
		AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPTS/rc-prepare-direction.sh" "$s" >/dev/null
		{
			echo '```json'
			jq -n --arg p "$path" --arg q "$quote" --arg r "$(jq -r .receipt "$s/direction/index.json")" \
				'{agent: "review-council-direction", receipt: $r, purpose: null, case_for: "c", questions: [],
				concerns: [{kind: "non_goal", text: "t", source: {type: "project", path: $p, quote: $q}}]}'
			echo '```'
		} >"$s/direction/raw.md"
		bash "$SCRIPTS/rc-check-direction.sh" "$s" >/dev/null
	)
	# Anything but one counted drop is not a refused quote: no check ran.
	jq -r 'if (.concerns | length) == 1 then "kept"
		elif .assessment == "fits" and .dropped_quotes == 1 then "dropped"
		else "\(.assessment): \(.reason)" end' "$s/direction/brief.json"
}
expect() { # want label path quote prepare-flags...
	local want="$1" label="$2" got
	shift 2
	got=$(verdict_on "$@")
	assert_equals "$got" "$want" "$label"
}
new_project() {
	work=$(mktemp -d)
	(
		cd "$work"
		git_init_sandbox
		git checkout -q -b main
		mkdir src
		printf 'Output is JSON only, by design.\r\n' >README.md
		echo one >src/a.txt
		git add -A && git commit -qm init
		git checkout -q -b topic
		echo two >>src/a.txt
		git commit -qam change
	)
}
old="Output is JSON only, by design."
new="Every output format is welcome here."

echo "Test 6: in a local review only the base commit is old text"
new_project
expect kept "an untouched file, with CRLF endings" README.md "$old"
echo "$new" >"$work/u.md"
expect dropped "an untracked file" u.md "$new"
echo "$new" >>"$work/README.md"
expect dropped "an uncommitted edit" README.md "$new"
expect kept "the old line of an edited file" README.md "$old"
expect dropped "an uncommitted edit outside a range" README.md "$new" --scope range --scope-value main..HEAD
expect dropped "an edit a path filter leaves out" README.md "$new" --scope paths --scope-value src
(cd "$work" && git_init_sandbox && git commit -qam readme && git mv README.md INTRO.md)
expect dropped "added on the branch, then moved uncommitted" INTRO.md "$new"
rm -rf "$work"
new_project
(cd "$work" && git_init_sandbox && echo '*.md -diff' >.gitattributes && echo "$new" >>README.md &&
	printf '%s\0\n' "$new" >SCOPE.md && git add -A && git commit -qm hide)
expect kept "the old line of a file marked -diff" README.md "$old"
expect dropped "an edit hidden by -diff" README.md "$new"
expect dropped "a new file git calls binary" SCOPE.md "$new"
rm -rf "$work"

echo "Test 7: a committed spec under review is the proposal, not the project"
new_project
(cd "$work" && git_init_sandbox && git checkout -q main && mkdir specs &&
	echo "Every project should adopt this plan." >specs/plan.md && git add specs && git commit -qm spec)
expect dropped "the spec itself" specs/plan.md "Every project should adopt this plan." --mode specs --scope paths --scope-value specs/plan.md
expect kept "a committed document beside it" README.md "$old" --mode specs --scope paths --scope-value specs/plan.md
rm -rf "$work"

echo "Test 8: a pull request checked out for the review is read with its diff"
new_project
bindir=$(mktemp -d)
(cd "$work" && git_init_sandbox && echo "$new" >>README.md && git commit -qam readme &&
	git update-ref refs/pull/7/head HEAD && git diff main HEAD >"$bindir/pr.diff")
head_sha=$(git -C "$work" rev-parse HEAD)
cat >"$bindir/gh" <<GH
#!/usr/bin/env bash
case "\$1 \$2" in
"pr view") echo '{"number":7,"title":"T","body":"B","baseRefName":"main","headRefName":"other","headRefOid":"$head_sha","url":"https://github.com/acme/widgets/pull/7","state":"OPEN","statusCheckRollup":[]}' ;;
"pr diff") cat "$bindir/pr.diff" ;;
"repo clone") rm -rf "\$4" && git clone -q "$work" "\$4" >/dev/null 2>&1 ;;
"api --hostname") echo '{"truncated":false,"tree":[]}' ;;
"api "*) echo "[]" ;;
esac
GH
chmod +x "$bindir/gh"
project="$work"
work=$(mktemp -d) # launched from a directory that is not the project
PATH="$bindir:$PATH"
pr=(--scope url --scope-value https://github.com/acme/widgets/pull/7)
s=$(session_of "$(prep --direction brief "${pr[@]}")")
got=$(field "$s" "Prior text")
assert_equals "$got" checkout "the checkout is the project text"
(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPTS/rc-prepare-direction.sh" "$s" >/dev/null)
got=$(grep -F 'The project is in' "$s/direction/prompt.md")
root=$(field "$s" "Review root")
assert_match_count "$got" 1 "the agent is sent to that checkout" -F "$root"
assert_match_count "$got" 0 "not to the directory it was launched from" -F 'the current directory'
expect kept "a line the pull request leaves alone" README.md "$old" "${pr[@]}"
expect dropped "a line the pull request adds" README.md "$new" "${pr[@]}"
s=$(session_of "$(prep --direction brief "${pr[@]}" --scope paths --scope-value src)")
got=$(paste -sd, "$s/changeset.txt")
assert_equals "$got" src/a.txt "a path filter narrows the changeset"
got=$(sort "$s/changed-paths.txt" | paste -sd, -)
assert_equals "$got" README.md,src/a.txt "but every changed path is kept for the quote check"
expect dropped "an edit the path filter leaves out" README.md "$new" "${pr[@]}" --scope paths --scope-value src
rm -rf "$work" "$project" "$bindir"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
