#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/../skills/review-council/scripts/rc-prepare.sh"
# shellcheck source=module/tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

echo "Test 1: prepare emits review_root=. for local non-PR review"
work=$(mktemp -d)
setup_repo "$work" feature ""
result=$(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
assert_json_field "$result" "review_root" "." "review_root defaults to ."
rm -rf "$work"

echo "Test 2: prepare records post-comment intent flags"
work=$(mktemp -d)
setup_repo "$work" feature ""
result=$(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code --post-comment 2>/dev/null)
sess=$(echo "$result" | jq -r '.session_dir')
if grep -q "Post intent: yes" "$sess/tracking.md"; then
	echo "  PASS: post intent recorded in tracking"
	PASS=$((PASS + 1))
else
	echo "  FAIL: post intent not in tracking"
	FAIL=$((FAIL + 1))
fi
rm -rf "$work"

# The posters' intent gate (rc_post_intent_refusal) reads session.txt, never
# tracking.md, and opens only when the value's first token is exactly `yes`.
# The poster suites build session.txt by hand, so only this pins the producer.
for case in "--post-comment:yes" "--post-auto-send:yes" ":no"; do
	flag="${case%%:*}" want="${case##*:}"
	echo "Test 3: session.txt records Post intent '${want}' for '${flag:-no post flag}'"
	work=$(mktemp -d)
	setup_repo "$work" feature ""
	result=$(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code ${flag:+"$flag"} 2>/dev/null)
	sess=$(echo "$result" | jq -r '.session_dir')
	if grep -qE "^Post intent:[[:space:]]+${want}([[:space:]]|$)" "$sess/session.txt"; then
		echo "  PASS: session.txt Post intent starts with '${want}'"
		PASS=$((PASS + 1))
	else
		echo "  FAIL: session.txt Post intent does not start with '${want}'"
		FAIL=$((FAIL + 1))
	fi
	rm -rf "$work"
done

# A pull request that could not be materialized is reviewed from its diff, with
# weaker grounding. rc-clone-target.sh says why, but preparation used to keep
# only its review_root, so the user never learned it — nor, for a cap, which
# variable to raise. The ok message carries it as a warning SKILL.md relays.
echo "Test 4: a skipped materialization reaches the ok message"
work=$(mktemp -d)
bindir=$(mktemp -d)
cat >"$bindir/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
"pr view"*)
	printf '{"number":7,"title":"t","body":"","baseRefName":"main","headRefName":"feature","headRefOid":"1111111111111111111111111111111111111111","url":"https://github.com/acme/widgets/pull/7","state":"OPEN","statusCheckRollup":[]}\n'
	;;
"pr diff"*) printf 'diff --git a/a.go b/a.go\n--- /dev/null\n+++ b/a.go\n@@ -0,0 +1 @@\n+package a\n' ;;
"api --hostname github.com repos/acme/widgets --jq .size") echo 2048 ;;
"api "*) echo "[]" ;;
*) exit 1 ;;
esac
GH
chmod +x "$bindir/gh"
# Should the cap ever let this through, the clone fails here, not on github.com.
real_git=$(command -v git)
cat >"$bindir/git" <<GIT
#!/usr/bin/env bash
if printf '%s\n' "\$@" | grep -qxE 'clone|fetch'; then exit 1; fi
exec "$real_git" "\$@"
GIT
chmod +x "$bindir/git"
result=$(cd "$work" && PATH="$bindir:$PATH" XDG_CACHE_HOME="$bindir/cache" REVIEW_COUNCIL_CLONE_MAX_BYTES=1048576 \
	AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code \
	--scope url --scope-value https://github.com/acme/widgets/pull/7 2>/dev/null)
assert_json_field "$result" "status" "ok" "the review still prepares, from the diff"
assert_json_field "$result" "review_root" "." "review_root is ."
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "1" "the message warns that the diff alone is reviewed" \
	-F "Warning: the pull request was not materialized, so reviewers read the diff alone:"
assert_match_count "$message" "1" "the message carries the clone script's reason and remedy" \
	-F "Set REVIEW_COUNCIL_CLONE_MAX_BYTES to 2097152 or more and re-run the review to read it from a clone."
rm -rf "$work" "$bindir"

echo "Test 5: a local review carries no materialization warning"
work=$(mktemp -d)
setup_repo "$work" feature ""
result=$(cd "$work" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
message=$(jq -r '.message // empty' <<<"$result")
assert_match_count "$message" "0" "no warning when nothing was materialized" -F "not materialized"
rm -rf "$work"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
