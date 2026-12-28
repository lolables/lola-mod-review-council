#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/../skills/review-council/scripts/rc-prepare.sh"

# shellcheck source=module/tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"
# shellcheck source=module/skills/review-council/scripts/rc-lib.sh
source "$SCRIPT_DIR/../skills/review-council/scripts/rc-lib.sh"

# Commit <files> to main under <dir>'s setup_repo checkout and move the topic
# branch on top, so the configuration is in the base revision — the only place
# it is read from inside git (#75).
commit_config_to_base() { # dir files...
	local dir="$1" branch
	shift
	branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD)
	# The files are untracked, so they ride along across the checkout.
	git -C "$dir" checkout -q main
	git -C "$dir" add -- "$@"
	git -C "$dir" commit -qm "review config"
	git -C "$dir" checkout -q "$branch"
	git -C "$dir" rebase -q main
}

assert_json_status() {
	local json="$1" expected="$2" test_name="$3"
	assert_json_field "$json" "status" "$expected" "$test_name"
}

# Assert that <path> is listed (or not listed) in a changeset file.
#
# A missing changeset is reported, not silently tolerated: grep exits 2 on a
# file that does not exist, which reads as "absent" and would pass every
# absence assertion against a session that was never created at all.
# Usage: assert_changeset <changeset> <path> <present|absent> <test_name>
assert_changeset() {
	local changeset="$1" path="$2" expected="$3" test_name="$4" actual="absent"
	if [[ ! -f "$changeset" ]]; then
		echo "  FAIL: $test_name — changeset file missing: $changeset"
		FAIL=$((FAIL + 1))
		return
	fi
	if grep -qxF "$path" "$changeset"; then
		actual="present"
	fi
	assert_equals "$actual" "$expected" "$test_name"
}

assert_file_exists() {
	local path="$1" test_name="$2"
	if [[ -f "$path" ]]; then
		echo "  PASS: $test_name"
		PASS=$((PASS + 1))
	else
		echo "  FAIL: $test_name (file not found: $path)"
		FAIL=$((FAIL + 1))
	fi
}

# Test 1: Non-git directory
echo "Test 1: Non-git directory"
tmpdir=$(mktemp -d)
result=$(cd "$tmpdir" && AGENTS_DIR="$SCRIPT_DIR/../agents" GIT_CONFIG_NOSYSTEM=1 bash "$SCRIPT" 2>/dev/null)
assert_json_status "$result" "skip" "status is skip"
if echo "$result" | jq -r '.message' | grep -qi "git"; then
	echo "  PASS: message mentions git"
	PASS=$((PASS + 1))
else
	echo "  FAIL: message doesn't mention git"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

# Test 2: Git repo with no changes (empty changeset)
echo "Test 2: Empty changeset"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
assert_json_status "$result" "empty" "status is empty"
discard_fixture "$tmpdir"

# Test 3: Git repo with changes
echo "Test 3: Normal git repo with changes"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "package main" >main.go && git add main.go && git commit -m "add main" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
assert_json_status "$result" "ok" "status is ok"
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_file_exists "$session_dir/changeset.txt" "changeset.txt created"
assert_file_exists "$session_dir/diff.patch" "diff.patch created"
assert_file_exists "$session_dir/tracking.md" "tracking.md created"
assert_file_exists "$session_dir/session.txt" "session.txt created"
assert_json_field "$result" "language" "go" "detected Go language"
discard_fixture "$tmpdir"

# Test 4: Explicit mode override
echo "Test 4: Explicit mode override"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
mkdir -p specs && echo "# Spec" >specs/feature.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode specs 2>/dev/null)
assert_json_status "$result" "ok" "status is ok"
assert_json_field "$result" "mode" "spec" "mode is spec"
discard_fixture "$tmpdir"

# Test 5: Agent discovery
echo "Test 5: Agent discovery"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
agent_count=$(echo "$result" | jq '.agents | length')
if [[ "$agent_count" -gt 0 ]]; then
	echo "  PASS: discovered $agent_count agents"
	PASS=$((PASS + 1))
else
	echo "  FAIL: no agents discovered"
	FAIL=$((FAIL + 1))
fi
# RC-134: the arbiter ships in the same agents directory but is no reviewer.
# Discovery's divisor-*-{code,spec}.md glob must keep it out of the council.
assert_jq_str "$result" '.agents | sort | join(",")' \
	"divisor-adversary-code,divisor-curator-code,divisor-guard-code,divisor-sre-code,divisor-testing-code" \
	"discovery finds the five code reviewers and not the arbiter"
discard_fixture "$tmpdir"

# Test 6: Impossible session directory (mkdir failure)
echo "Test 6: Impossible session directory"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(XDG_CACHE_HOME="/dev/null/impossible" AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
assert_json_status "$result" "skip" "status is skip when mkdir fails"
if echo "$result" | jq -r '.message' | grep -qi "directory"; then
	echo "  PASS: message mentions directory"
	PASS=$((PASS + 1))
else
	echo "  FAIL: message doesn't mention directory"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

# Test 7: Verify stderr is clean on successful runs
echo "Test 7: Verify stderr is clean"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "package main" >main.go && git add main.go && git commit -m "add main" -q
stderr_file=$(mktemp)
AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>"$stderr_file" >/dev/null
if [[ ! -s "$stderr_file" ]]; then
	echo "  PASS: no stderr output"
	PASS=$((PASS + 1))
else
	stderr_content=$(cat "$stderr_file")
	echo "  FAIL: stderr output detected: ${stderr_content}"
	FAIL=$((FAIL + 1))
fi
rm -f "$stderr_file"
discard_fixture "$tmpdir"

# Test 8: Spec mode auto-detection
echo "Test 8: Spec mode auto-detection"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
mkdir -p specs && echo "# Feature spec" >specs/feature.md && git add specs/feature.md && git commit -m "add spec" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
assert_json_field "$result" "mode" "spec" "auto-detected spec mode"
discard_fixture "$tmpdir"

# Test 9: --effort flag with valid values
echo "Test 9: --effort flag (valid values)"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort quick 2>/dev/null)
assert_json_field "$result" "effort" "quick" "effort=quick in JSON"
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort standard 2>/dev/null)
assert_json_field "$result" "effort" "standard" "effort=standard in JSON"
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort deep 2>/dev/null)
assert_json_field "$result" "effort" "deep" "effort=deep in JSON"
discard_fixture "$tmpdir"

# Test 10: --effort flag with invalid value
echo "Test 10: --effort flag (invalid value)"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort banana 2>/dev/null)
assert_json_status "$result" "skip" "invalid effort value returns skip"
discard_fixture "$tmpdir"

# Test 11: --effort defaults to standard when omitted
echo "Test 11: --effort default"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" 2>/dev/null)
assert_json_field "$result" "effort" "standard" "effort defaults to standard"
discard_fixture "$tmpdir"

# Test 12: --effort value appears in session.txt
echo "Test 12: --effort in session.txt"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort deep 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
if grep -q "Effort:.*deep" "$session_dir/session.txt"; then
	echo "  PASS: effort=deep in session.txt"
	PASS=$((PASS + 1))
else
	echo "  FAIL: effort=deep not found in session.txt"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

# Test 13: --effort value appears in tracking.md
echo "Test 13: --effort in tracking.md"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -b feature -q
echo "x" >file.go && git add file.go && git commit -m "add" -q
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --effort quick 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
if grep -q "Effort: quick" "$session_dir/tracking.md"; then
	echo "  PASS: effort=quick in tracking.md"
	PASS=$((PASS + 1))
else
	echo "  FAIL: effort=quick not found in tracking.md"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

# Test 14: --scope all selects by rejecting binaries, not by allow-listing text
echo "Test 14: --scope all file selection"
tmpdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
mkdir -p src node_modules/pkg
printf '{"title":"schema"}\n' >schema.json
printf '# Readme\n' >src/readme.md
printf 'module.exports = {}\n' >node_modules/pkg/index.js
printf '{"lockfileVersion":3}\n' >package-lock.json
# Binary shapes a repo can plausibly carry outside the SMART_EXCLUDES
# directories, one per classifier arm. All are built from magic bytes so the
# suite does not depend on a toolchain: an ELF header (application/x-executable),
# a WebAssembly module, a DOS executable, a SQLite database, and a tar archive.
# `file` does not follow symlinks, so link-to-blob arrives as inode/symlink.
printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000' >src/blob.bin
printf '\000asm\001\000\000\000' >src/mod.wasm
{
	printf 'MZ'
	head -c 62 /dev/zero
} >src/app.exe
{
	printf 'SQLite format 3\000\020\000\001\001\000\100\040\040'
	head -c 4076 /dev/zero
} >src/store.db
tar cf src/fixture.tar src/readme.md 2>/dev/null
ln -s blob.bin src/link-to-blob
git add schema.json src package-lock.json
git commit -qm init
# PIE is the default link mode for current toolchains, and no header forged by
# hand reproduces it — `file` reads x-pie-executable off the interpreter and
# dynamic entries a real link produces. Gated: cc is not guaranteed in CI.
pie_built=no
if command -v cc >/dev/null 2>&1; then
	printf 'int main(void) { return 0; }\n' >pie.c
	if cc -pie -fPIE -o src/pie.out pie.c 2>/dev/null; then
		pie_built=yes
		git add src/pie.out
		git commit -qm pie
	fi
	rm -f pie.c
fi
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code --scope all 2>/dev/null)
assert_json_status "$result" "ok" "status is ok"
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_changeset "$session_dir/changeset.txt" "schema.json" "present" "JSON is reviewable"
assert_changeset "$session_dir/changeset.txt" "src/readme.md" "present" "markdown is reviewable"
assert_changeset "$session_dir/changeset.txt" "src/blob.bin" "absent" "ELF binary is excluded"
assert_changeset "$session_dir/changeset.txt" "src/mod.wasm" "absent" "wasm module is excluded"
assert_changeset "$session_dir/changeset.txt" "src/app.exe" "absent" "DOS executable is excluded"
assert_changeset "$session_dir/changeset.txt" "src/store.db" "absent" "SQLite database is excluded"
assert_changeset "$session_dir/changeset.txt" "src/fixture.tar" "absent" "tar archive is excluded"
assert_changeset "$session_dir/changeset.txt" "src/link-to-blob" "absent" "symlink is excluded"
if [[ "$pie_built" == "yes" ]]; then
	assert_changeset "$session_dir/changeset.txt" "src/pie.out" "absent" \
		"PIE executable is excluded"
else
	echo "  SKIP: PIE executable not covered (no cc on this host)"
fi
assert_changeset "$session_dir/changeset.txt" "node_modules/pkg/index.js" "absent" \
	"excluded directory is excluded"
assert_changeset "$session_dir/changeset.txt" "package-lock.json" "absent" \
	"excluded filename is excluded"
discard_fixture "$tmpdir"

# Test 15: --scope all on a host with no file(1)
# `file` is optional, so a host without it must still review the changeset.
# Rejecting every candidate would report a clean review of a changeset that was
# never inspected — the one direction a review tool must not be wrong in.
echo "Test 15: --scope all without file(1)"
tmpdir=$(mktemp -d)
maskdir=$(mktemp -d)
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
printf '{"title":"schema"}\n' >schema.json
printf '# Readme\n' >readme.md
git add schema.json readme.md
git commit -qm init
masked=$(path_without_command file "$maskdir")
result=$(PATH="$masked" AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code --scope all 2>/dev/null)
assert_json_status "$result" "ok" "status is ok without file(1)"
session_dir=$(echo "$result" | jq -r '.session_dir // empty')
if [[ -n "$session_dir" ]]; then
	assert_changeset "$session_dir/changeset.txt" "schema.json" "present" \
		"candidate admitted when the type cannot be checked"
fi
discard_fixture "$tmpdir" "$maskdir"

# Build an agents directory holding only the named personas, for the chosen
# suffix, so a partial install can be simulated without touching the shipped
# module/agents. Usage: partial_agents_dir <workdir> <suffix> <persona>...
partial_agents_dir() {
	local dir="$1" suffix="$2" p
	shift 2
	mkdir -p "$dir"
	for p in "$@"; do
		printf -- '---\ndescription: fixture persona\n---\n\nFixture.\n' \
			>"$dir/divisor-${p}-${suffix}.md"
	done
}

# Assert that tracking.md carries <line> verbatim. Matched whole-line rather
# than parsed back out: rc-render-report.sh reads these with rc_parse_kv, so a
# test that parsed too would agree with a formatting bug instead of catching it.
# Usage: assert_tracking_line <tracking.md> <line> <test_name>
assert_tracking_line() {
	local file="$1" line="$2" name="$3"
	if [[ ! -f "$file" ]]; then
		echo "  FAIL: $name — tracking file missing: $file"
		FAIL=$((FAIL + 1))
		return
	fi
	if grep -qxF -- "$line" "$file"; then
		echo "  PASS: $name"
		PASS=$((PASS + 1))
	else
		echo "  FAIL: $name — expected line not found: $line"
		local got
		got=$(grep -m1 -F -- "${line%%:*}:" "$file") || got="<no such key>"
		echo "        got: $got"
		FAIL=$((FAIL + 1))
	fi
}

echo "Test 21: a full roster reports no absent personas"
# "Agents absent" used to be the literal string "none" written by this script
# and updated by nothing, so a host missing half its council still published a
# report claiming complete coverage. The roster makes absence measurable; this
# case pins the negative so the field cannot become a constant again in the
# other direction.
tmpdir=$(mktemp -d)
agentdir=$(mktemp -d)
partial_agents_dir "$agentdir" code adversary curator guard sre testing
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$agentdir" bash "$SCRIPT" --mode code 2>/dev/null)
assert_json_status "$result" "ok" "status is ok on a full roster"
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_tracking_line "$session_dir/tracking.md" "- Agents absent: none" \
	"full roster reports absent: none"
assert_tracking_line "$session_dir/tracking.md" "- Agents discovered: 5" \
	"all five personas discovered"
discard_fixture "$tmpdir" "$agentdir"

echo "Test 22: a partial install names the personas that are missing"
tmpdir=$(mktemp -d)
agentdir=$(mktemp -d)
partial_agents_dir "$agentdir" code adversary guard testing
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$agentdir" bash "$SCRIPT" --mode code 2>/dev/null)
assert_json_status "$result" "ok" "status is ok on a partial roster"
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_tracking_line "$session_dir/tracking.md" \
	"- Agents absent: divisor-curator-code, divisor-sre-code" \
	"partial roster names both missing personas in roster order"
discard_fixture "$tmpdir" "$agentdir"

echo "Test 23: absence is reported against the spec suffix in spec mode"
# The roster is suffix-agnostic; absence is not. A host carrying every -code
# persona and no -spec ones must not read as a complete spec council.
tmpdir=$(mktemp -d)
agentdir=$(mktemp -d)
partial_agents_dir "$agentdir" spec adversary curator guard sre
cd "$tmpdir"
git_init_sandbox
git checkout -q -b main
git commit --allow-empty -qm init
git checkout -q -b feature
mkdir -p specs && echo "# Feature spec" >specs/feature.md
git add specs/feature.md && git commit -qm "add spec"
result=$(AGENTS_DIR="$agentdir" bash "$SCRIPT" --mode specs 2>/dev/null)
assert_json_status "$result" "ok" "status is ok in spec mode"
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_tracking_line "$session_dir/tracking.md" "- Agents absent: divisor-testing-spec" \
	"spec mode names the -spec persona"
discard_fixture "$tmpdir" "$agentdir"

echo "Test 24: the session manifest records the council that was dispatched"
# Discovery happens once, in this script, and every later phase has had to
# re-derive or assume it. The manifest writes it down so downstream steps can
# tell "this agent returned nothing" from "this agent was never in the council"
# — the two look identical from a verdicts/ glob, and only one is a problem.
tmpdir=$(mktemp -d)
agentdir=$(mktemp -d)
partial_agents_dir "$agentdir" code adversary guard testing
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$agentdir" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_file_exists "$session_dir/session-manifest.json" "session-manifest.json written"
assert_jq "$session_dir/session-manifest.json" '.mode' "code" "manifest records the mode"
assert_jq "$session_dir/session-manifest.json" '.suffix' "code" "manifest records the suffix"
assert_jq "$session_dir/session-manifest.json" '.agents | length' "3" "manifest lists the discovered agents"
assert_jq "$session_dir/session-manifest.json" '[.agents[]] | join(",")' \
	"divisor-adversary-code,divisor-guard-code,divisor-testing-code" \
	"agents are named in full, in discovery order"
assert_jq "$session_dir/session-manifest.json" '[.absent[]] | join(",")' \
	"divisor-curator-code,divisor-sre-code" "manifest lists the absent personas"
discard_fixture "$tmpdir" "$agentdir"

echo "Test 25: the session directory carries the verdicts/_meta split"
# Pipeline state the orchestrator writes between phases belongs in _meta/, away
# from anything that globs verdicts/ for agent verdicts (RC-4). Creating it here
# means no phase has to, and none can put it somewhere else.
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
if [[ -d "$session_dir/verdicts/_meta" ]]; then
	echo "  PASS: verdicts/_meta created with the session"
	PASS=$((PASS + 1))
else
	echo "  FAIL: verdicts/_meta not created"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

# --- Review Council Configuration block --------------------------------------
#
# The block used to be read for exactly one key, by a loop that stopped at the
# first file containing it. These assert that it now carries several keys out,
# and that the per-file precedence the Constitution lookup had is unchanged.

echo "Test: comment size policy is read from the configuration block"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
cat >"$tmpdir/AGENTS.md" <<'CFG'
# Widgets

## Review Council Configuration

- Constitution: ./GOVERNANCE.md
- Comment limit: 20000
- Max comments: 3

## Other Section

- Comment limit: 99
CFG
echo "Rules." >"$tmpdir/GOVERNANCE.md"
commit_config_to_base "$tmpdir" AGENTS.md GOVERNANCE.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Comment limit" "20000" "Comment limit reaches tracking.md"
assert_track "$session_dir" "Max comments" "3" "Max comments reaches tracking.md"
assert_track "$session_dir" "Constitution" "$session_dir/review-config/constitution.md (explicit: ./GOVERNANCE.md)" \
	"Constitution still resolves alongside the new keys"
discard_fixture "$tmpdir"

echo "Test: an unset or malformed size policy falls back rather than clamping"
# A limit that is not a positive integer is dropped, so the per-forge hook
# decides. Silently reading a typo as 1 would change what gets posted while
# looking like the configuration had been honoured.
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
cat >"$tmpdir/CLAUDE.md" <<'CFG'
# Widgets

## Review Council Configuration

- Comment limit: sixty-five thousand
- Max comments: 0
CFG
commit_config_to_base "$tmpdir" CLAUDE.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Comment limit" "forge default" \
	"a non-numeric limit defers to the forge"
assert_track "$session_dir" "Max comments" "3" \
	"a max-comments floor below 1 falls back to the default"
discard_fixture "$tmpdir"

echo "Test: the batching budgets are read from the configuration block"
# rc-plan-batches.sh runs in its own process and never sees AGENTS.md, so
# tracking.md is the only route these two take. Both are budgets, not switches:
# a project reviewing generated code may want a larger byte budget, and one
# whose reviewers run on a smaller context window a smaller one.
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
cat >"$tmpdir/AGENTS.md" <<'CFG'
# Widgets

## Review Council Configuration

- Batch bytes: 65536
- Batch size: 30
CFG
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Batch bytes" "65536" "Batch bytes reaches tracking.md"
assert_track "$session_dir" "Batch size" "30" "Batch size reaches tracking.md"
discard_fixture "$tmpdir"

echo "Test: unconfigured or malformed batching budgets fall back to the defaults"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Batch bytes: half a megabyte\n- Batch size: 0\n' \
	>"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Batch bytes" "131072" \
	"a non-numeric byte budget falls back to the default"
assert_track "$session_dir" "Batch size" "50" \
	"a file cap below 1 falls back to the default"
assert_track "$session_dir" "Max comments" "3" \
	"an unconfigured max-comments takes the default of 3"
discard_fixture "$tmpdir"

echo "Test: Context check lines reaches tracking.md; a value below 2 or a typo falls back to the default"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Context check lines: 4\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Context check lines" "4" "a configured value reaches tracking.md"
discard_fixture "$tmpdir"
for bad in 1 0 many; do
	tmpdir=$(mktemp -d)
	cd "$tmpdir"
	setup_repo "$tmpdir" >/dev/null
	printf '## Review Council Configuration\n\n- Context check lines: %s\n' "$bad" >"$tmpdir/AGENTS.md"
	commit_config_to_base "$tmpdir" AGENTS.md
	result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
	session_dir=$(echo "$result" | jq -r '.session_dir')
	assert_track "$session_dir" "Context check lines" "$RC_DEFAULT_CONTEXT_CHECK_LINES" "'$bad' falls back to the default"
	discard_fixture "$tmpdir"
done
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Context check lines" "$RC_DEFAULT_CONTEXT_CHECK_LINES" "an unconfigured key takes the default"
discard_fixture "$tmpdir"

echo "Test: AGENTS.md wins over CLAUDE.md key by key"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Max comments: 2\n' >"$tmpdir/AGENTS.md"
printf '## Review Council Configuration\n\n- Max comments: 5\n- Comment limit: 30000\n' >"$tmpdir/CLAUDE.md"
commit_config_to_base "$tmpdir" AGENTS.md CLAUDE.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Max comments" "2" "AGENTS.md wins where both define a key"
assert_track "$session_dir" "Comment limit" "30000" \
	"a key only CLAUDE.md defines is still read"
discard_fixture "$tmpdir"

# --- Council selection inputs (issue #20) ------------------------------------
#
# Preparation does not decide the council — rc-select-council.sh does, as a
# later stage in its own process. What preparation owes it is the three inputs
# it cannot read for itself, and a manifest whose council already holds the
# whole roster so that a host which never runs that stage still dispatches
# everyone.

echo "Test: council selection defaults reach tracking.md"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "on" "selection is on unless configured off"
assert_track "$session_dir" "Pin personas" "none" "no pins by default"
assert_track "$session_dir" "Review instructions" "none" "no instructions by default"
got=$(grep '^Instructions:' "$session_dir/session.txt") || got="(no line)"
assert_equals "$got" "Instructions: none" "session.txt records that none were given (RC-362)"
discard_fixture "$tmpdir"

echo "Test: the manifest seeds the council with the full discovered roster"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
manifest="$session_dir/session-manifest.json"
# Read into variables first: a command substitution nested inside another
# command has its exit status discarded, so a jq that failed on a truncated
# manifest would compare two empty strings and pass.
seed_council=$(jq -c '.council' "$manifest")
seed_agents=$(jq -c '.agents' "$manifest")
seed_deselected=$(jq -r '.deselected | length' "$manifest")
seed_applied=$(jq -r '.selection.applied' "$manifest")
seed_shape=$(jq -r '.selection.shape' "$manifest")
if [[ "$seed_council" == "$seed_agents" ]] &&
	[[ "$seed_deselected" == "0" ]] &&
	[[ "$seed_applied" == "false" ]] &&
	[[ "$seed_shape" == "unevaluated" ]]; then
	echo "  PASS: council seeded to the discovered roster, selection marked unevaluated"
	PASS=$((PASS + 1))
else
	echo "  FAIL: manifest does not fail open to the full council"
	jq -c '{agents, council, deselected, selection}' "$manifest"
	FAIL=$((FAIL + 1))
fi
discard_fixture "$tmpdir"

echo "Test: review instructions are recorded as a boolean, never as their text"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code \
	--review-instructions "focus on the auth path" 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Review instructions" "present" \
	"supplied instructions record as present"
got=$(grep '^Instructions:' "$session_dir/session.txt") || got="(no line)"
assert_equals "$got" "Instructions: present" "session.txt tells the verdict header they were given (RC-362)"
if grep -q 'focus on the auth path' "$session_dir/session.txt"; then got=yes; else got=no; fi
assert_equals "$got" "no" "session.txt does not hold the text (RC-362)"
got=$(<"$session_dir/review-instructions.txt") || got="(no file)"
assert_equals "$got" "focus on the auth path" "the text itself is kept in review-instructions.txt (RC-360)"
if grep -q 'focus on the auth path' "$session_dir/tracking.md"; then
	echo "  FAIL: instruction text leaked into tracking.md"
	FAIL=$((FAIL + 1))
else
	echo "  PASS: instruction text stays out of tracking.md"
	PASS=$((PASS + 1))
fi
discard_fixture "$tmpdir"

echo "Test: selection policy is read and normalised from the configuration block"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
cat >"$tmpdir/AGENTS.md" <<'CFG'
## Review Council Configuration

- Persona selection: OFF
- Pin personas: Adversary,  guard
CFG
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "off" "an uppercase off is honoured"
assert_track "$session_dir" "Pin personas" "adversary,guard" \
	"pins are lowercased and comma-joined"
discard_fixture "$tmpdir"

echo "Test: an unrecognised selection value falls back to on"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Persona selection: maybe\n- Pin personas: !!!\n' \
	>"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "on" \
	"only an explicit off disables selection"
assert_track "$session_dir" "Pin personas" "none" \
	"a pin list holding no usable name reads as none"
discard_fixture "$tmpdir"

# --- Council switch precedence: CLI > env > config > default ------------------
#
# Two switches, one resolver. Each layer is asserted where it must win and where
# it must yield, because a precedence chain that is wrong in one direction reads
# exactly like one that is wrong in the other: the value just looks configured.

echo "Test: built-in defaults apply when nobody has said anything"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "on" "shape selection is on by default"
assert_track "$session_dir" "Subsystem triage" "off" \
	"triage is off by default — it has no measured recall yet"
discard_fixture "$tmpdir"

echo "Test: the environment outranks the configuration block"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Persona selection: off\n- Subsystem triage: off\n' \
	>"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(REVIEW_COUNCIL_PERSONA_SELECTION=on REVIEW_COUNCIL_TRIAGE=on \
	AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "on" "env beats a configured off"
assert_track "$session_dir" "Subsystem triage" "on" "env beats a configured off"
discard_fixture "$tmpdir"

echo "Test: the flag outranks both"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Persona selection: on\n- Subsystem triage: on\n' \
	>"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(REVIEW_COUNCIL_PERSONA_SELECTION=on REVIEW_COUNCIL_TRIAGE=on \
	AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code \
	--no-persona-selection --no-triage 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Persona selection" "off" "--no-persona-selection wins"
assert_track "$session_dir" "Subsystem triage" "off" "--no-triage wins"
discard_fixture "$tmpdir"

echo "Test: the flag can also turn a switch on against every other layer"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Subsystem triage: off\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(REVIEW_COUNCIL_TRIAGE=off AGENTS_DIR="$SCRIPT_DIR/../agents" \
	bash "$SCRIPT" --mode code --triage 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Subsystem triage" "on" "--triage wins over env and config"
discard_fixture "$tmpdir"

echo "Test: an unusable value at one layer defers to the next, never to off"
# A typo that silently disabled selection would change what gets reviewed while
# reading as though the configuration had been honoured.
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Subsystem triage: on\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(REVIEW_COUNCIL_TRIAGE=yes AGENTS_DIR="$SCRIPT_DIR/../agents" \
	bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Subsystem triage" "on" \
	"a malformed env value falls through to the configured value"
discard_fixture "$tmpdir"

# Severity override (#121): `persona OP LEVEL` terms, each validated alone so a
# typo in one does not discard the rest. Normalised for the script that applies
# them; every rejection is recorded with its reason and reported on stderr.
echo "Test: Severity override terms are normalised"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Severity override: guard <= low,sre>=High , testing=MEDIUM\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Severity override" "guard<=LOW, sre>=HIGH, testing=MEDIUM" \
	"whitespace dropped and levels upper-cased"
tracking_text=$(<"$session_dir/tracking.md")
assert_match_count "$tracking_text" "0" "no term is rejected" -F "Severity override rejected:"
discard_fixture "$tmpdir"

echo "Test: each bad Severity override term is rejected by reason; the valid ones stand"
tmpdir=$(mktemp -d)
err_file=$(mktemp)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Severity override: guard<=LOW, wizard<=LOW, sre>=SEVERE, adversary HIGH, guard>=HIGH, curator=low\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>"$err_file")
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Severity override" "guard<=LOW, curator=LOW" "the valid terms survive"
tracking_text=$(<"$session_dir/tracking.md")
assert_match_count "$tracking_text" "1" "unknown persona" -xF -- "- Severity override rejected: wizard<=LOW (unknown persona)"
assert_match_count "$tracking_text" "1" "unknown level" -xF -- "- Severity override rejected: sre>=SEVERE (unknown level)"
assert_match_count "$tracking_text" "1" "malformed term" -xF -- "- Severity override rejected: adversary HIGH (malformed term)"
assert_match_count "$tracking_text" "1" "persona already set" -xF -- "- Severity override rejected: guard>=HIGH (persona already set)"
assert_match_count "$tracking_text" "4" "exactly four rejections" -F "Severity override rejected:"
err_text=$(<"$err_file")
assert_match_count "$err_text" "4" "each rejection is reported on stderr" -F "rc-prepare: Severity override term"
discard_fixture "$tmpdir"
rm -f "$err_file"

echo "Test: with no valid term, the override is none and the rejection is still recorded"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
printf '## Review Council Configuration\n\n- Severity override: guard=URGENT\n' >"$tmpdir/AGENTS.md"
commit_config_to_base "$tmpdir" AGENTS.md
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Severity override" "none" "nothing valid means none"
assert_track "$session_dir" "Severity override rejected" "guard=URGENT (unknown level)" "the rejection is recorded"
discard_fixture "$tmpdir"

echo "Test: an unconfigured Severity override is none"
tmpdir=$(mktemp -d)
cd "$tmpdir"
setup_repo "$tmpdir" >/dev/null
result=$(AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null)
session_dir=$(echo "$result" | jq -r '.session_dir')
assert_track "$session_dir" "Severity override" "none" "no key means none"
discard_fixture "$tmpdir"

# The orchestrator's shell state does not survive between commands, so the
# skill's ${SCRIPTS_DIR}-style notation must be filled in with real paths on
# every call. Prepare hands them back as absolute, symlink-resolved values to
# copy, whatever relative or linked paths the orchestrator invoked it with: a
# relative value is wrong from any other cwd, and a linked scripts directory
# would put phases/ and references/ beside the link instead of the skill.
echo "Test: prepare returns absolute skill directories from relative linked paths"
tmpdir=$(mktemp -d)
mkdir "$tmpdir/repo"
setup_repo "$tmpdir/repo" feature ""
ln -s "$SCRIPT_DIR/../skills/review-council/scripts" "$tmpdir/scripts-link"
ln -s "$SCRIPT_DIR/../agents" "$tmpdir/agents-link"
skill_real=$(cd -P "$SCRIPT_DIR/../skills/review-council" && pwd)
agents_real=$(cd -P "$SCRIPT_DIR/../agents" && pwd)
result=$(cd "$tmpdir/repo" && AGENTS_DIR="../agents-link" bash ../scripts-link/rc-prepare.sh --mode code 2>/dev/null)
assert_json_status "$result" "ok" "prepare succeeds through linked relative paths"
assert_json_field "$result" "scripts_dir" "$skill_real/scripts" "scripts_dir is the real scripts directory"
assert_json_field "$result" "phases_dir" "$skill_real/phases" "phases_dir sits beside the real scripts directory"
assert_json_field "$result" "references_dir" "$skill_real/references" "references_dir sits beside the real scripts directory"
assert_json_field "$result" "agents_dir" "$agents_real" "agents_dir is the real agents directory"
discard_fixture "$tmpdir"

# --- Test suite fact in tracking.md (#136) ---
#
# The arbiter calibrates "no tests for new code" differently when the repo has
# no suite at all, so preparation records what the whole review root holds —
# never the scoped changeset.

# A repo on a feature branch that changes src/app.go, with <files> committed
# alongside it. Each file is created empty.
make_suite_repo() { # dir files...
	local dir="$1" f
	shift
	setup_repo "$dir" feature ""
	(
		cd "$dir" || exit 1
		mkdir -p src
		echo "package src" >src/app.go
		for f in "$@"; do
			mkdir -p "$(dirname "$f")"
			: >"$f"
		done
		git add -A
		git commit -qm "add src and tests"
	)
}

suite_tracking() { # dir args... -> prints the Test suite value
	local dir="$1" sess
	shift
	sess=$(cd "$dir" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" "$@" 2>/dev/null | jq -r '.session_dir // empty')
	sed -nE '/^- Test suite:/{s/^- Test suite:[[:space:]]*//;p;q;}' "$sess/tracking.md"
}

echo "Test: a repo with no test files records none found"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir"
suite=$(suite_tracking "$tmpdir" --mode code)
assert_equals "$suite" "none found" "no test files reads none found"
discard_fixture "$tmpdir"

echo "Test: a repo with test files records their count, never their paths"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir" tests/foo.sh a_test.go
suite=$(suite_tracking "$tmpdir" --mode code)
assert_equals "$suite" "2 test files" \
	"both test files are counted"
discard_fixture "$tmpdir"

echo "Test: committed vendor and node_modules test files are not the project's suite"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir" vendor/dep/dep_test.go node_modules/pkg/index.test.js
suite=$(suite_tracking "$tmpdir" --mode code)
assert_equals "$suite" "none found" "third-party tests do not count"
(cd "$tmpdir" && : >real_test.go && git add real_test.go && git commit -qm "real test")
suite=$(suite_tracking "$tmpdir" --mode code)
assert_equals "$suite" "1 test files" "only the project's own test file counts"
discard_fixture "$tmpdir"

echo "Test: a scope with no tests still reports the repo's tests"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir" tests/foo.sh
suite=$(suite_tracking "$tmpdir" --mode code --scope paths --scope-value src)
assert_equals "$suite" "1 test files" \
	"the scope does not narrow the suite"
discard_fixture "$tmpdir"

echo "Test: an untracked test file counts"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir"
: >"$tmpdir/new_test.go"
suite=$(suite_tracking "$tmpdir" --mode code)
assert_equals "$suite" "1 test files" \
	"a file git has not seen yet is still a test"
discard_fixture "$tmpdir"

echo "Test: a filename with a newline cannot inject a tracking line"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir"
: >"$tmpdir/"$'x_test.go\n- Injected: yes'
sess=$(cd "$tmpdir" && AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null | jq -r '.session_dir // empty')
injected=$(grep -c '^- Injected:' "$sess/tracking.md" || true)
assert_equals "$injected" "0" "no injected line in tracking.md"
suite_lines=$(grep -c '^- Test suite:' "$sess/tracking.md" || true)
assert_equals "$suite_lines" "1" "exactly one Test suite line"
suite_lines=$(grep -cE '^- Test suite: [0-9]+ test files$' "$sess/tracking.md" || true)
assert_equals "$suite_lines" "1" "the Test suite line is a bare count"
discard_fixture "$tmpdir"

echo "Test: a failed file listing is reported, not read as no tests"
tmpdir=$(mktemp -d)
make_suite_repo "$tmpdir" tests/foo.sh
mkdir "$tmpdir/.bin"
real_git=$(command -v git)
cat >"$tmpdir/.bin/git" <<SHIM
#!/bin/sh
[ "\$1" = ls-files ] && exit 1
exec $real_git "\$@"
SHIM
chmod +x "$tmpdir/.bin/git"
sess=$(cd "$tmpdir" && PATH="$tmpdir/.bin:$PATH" AGENTS_DIR="$SCRIPT_DIR/../agents" bash "$SCRIPT" --mode code 2>/dev/null | jq -r '.session_dir // empty')
suite=$(sed -nE '/^- Test suite:/{s/^- Test suite:[[:space:]]*//;p;q;}' "$sess/tracking.md")
assert_equals "$suite" "unknown (listing failed)" \
	"a failing git ls-files is not none found"
discard_fixture "$tmpdir"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
