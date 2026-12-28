#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCHEMA="$SCRIPT_DIR/../skills/review-council/references/verdict-schema.json"
# shellcheck source=module/tests/helpers.sh
source "$SCRIPT_DIR/helpers.sh"

echo "Test 1: schema is valid JSON"
if jq -e . "$SCHEMA" >/dev/null 2>&1; then
	echo "  PASS: valid JSON"
	PASS=$((PASS + 1))
else
	echo "  FAIL: invalid JSON"
	FAIL=$((FAIL + 1))
fi

echo "Test 2: top-level required keys pinned"
req=$(jq -rc '.required' "$SCHEMA")
if [[ "$req" == '["agent","files_read","verdict","findings"]' ]]; then
	echo "  PASS: top required"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got $req"
	FAIL=$((FAIL + 1))
fi

echo "Test 3: finding required keys pinned"
freq=$(jq -rc '.properties.findings.items.required' "$SCHEMA")
if [[ "$freq" == '["severity","file","evidence","description","recommendation"]' ]]; then
	echo "  PASS: finding required"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got $freq"
	FAIL=$((FAIL + 1))
fi

echo "Test 4: reviewer verdict enum is binary (APPROVE WITH ADVISORIES is council-only)"
venum=$(jq -rc '.properties.verdict.enum' "$SCHEMA")
if [[ "$venum" == '["APPROVE","REQUEST CHANGES"]' ]]; then
	echo "  PASS: binary reviewer enum"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got $venum"
	FAIL=$((FAIL + 1))
fi

echo "Test 5: additionalProperties:false pinned at both levels"
# rc-extract-verdict.sh reimplements this keyword by hand in its jq fallback
# (RC_TOP_KEYS/RC_FINDING_KEYS); nothing else asserts the schema file itself
# still carries it, so dropping it here would silently widen every envelope a
# real validator accepts.
topap=$(jq -rc '.additionalProperties' "$SCHEMA")
itemap=$(jq -rc '.properties.findings.items.additionalProperties' "$SCHEMA")
if jq -e '.additionalProperties == false
          and .properties.findings.items.additionalProperties == false' "$SCHEMA" >/dev/null; then
	echo "  PASS: additionalProperties:false at top level and findings item"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got top=$topap item=$itemap"
	FAIL=$((FAIL + 1))
fi

echo "Test 6: finding severity enum pinned"
# Pins the schema end of the list. Test 8 pins the five external copies to it;
# without that pairing this assertion only proves the schema did not move, and a
# severity the schema accepts but a ranker scores 0 still sorts below LOW.
senum=$(jq -rc '.properties.findings.items.properties.severity.enum' "$SCHEMA")
if [[ "$senum" == '["CRITICAL","HIGH","MEDIUM","LOW"]' ]]; then
	echo "  PASS: severity enum"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got $senum"
	FAIL=$((FAIL + 1))
fi

echo "Test 7: finding line is a bounded integer"
# `integer` alone is defined BY VALUE in draft-07: 12.0 and 1e300 both satisfy
# it, and both reach shell arithmetic in rc-verify-evidence.sh as the literals
# "12.0" and "1E+300". The bounds are what make the type keyword reject the
# exponent form, along with zero and negative line numbers.
ltype=$(jq -rc '.properties.findings.items.properties.line.type' "$SCHEMA")
lmin=$(jq -rc '.properties.findings.items.properties.line.minimum' "$SCHEMA")
lmax=$(jq -rc '.properties.findings.items.properties.line.maximum' "$SCHEMA")
if [[ "$ltype" == '["integer","null"]' && "$lmin" == "1" && "$lmax" == "10000000" ]]; then
	echo "  PASS: line type and bounds"
	PASS=$((PASS + 1))
else
	echo "  FAIL: got type=$ltype minimum=$lmin maximum=$lmax"
	FAIL=$((FAIL + 1))
fi

echo "Test 8: every copy of the severity list outside the schema matches it"
# Six places re-declare the schema's severity names, and none reads the schema
# at runtime: the validator fallback in rc-extract-verdict.sh, the render loops
# in rc-render-report.sh and rc-render-comment.sh, and the two rankers that now
# live as standalone jq programs — jq/dedup-findings.jq and
# jq/consolidate-clusters.jq — plus the correction enum in
# jq/apply-validation.jq. Drift between any copy and the schema is silent in both
# directions — a name the schema drops still renders, and a name the schema adds
# ranks 0 and never gets a section — so each copy is compared here rather than
# merely pinned.
#
# Extraction takes every all-caps run off the declaring line, so a rename is
# caught as a changed list rather than slipping past a fixed alternation. The
# anchors are required to match: a declaration that is renamed away or deleted
# yields no line and fails, it does not vacuously pass.
SCRIPTS_DIR="$SCRIPT_DIR/../skills/review-council/scripts"
expected=$(jq -r '.properties.findings.items.properties.severity.enum | join(" ")' "$SCHEMA")

# check_severity_copy <label> <file> <anchor-ERE> <mode>
# mode "exact": every line matching <anchor> must declare exactly the schema
#               enum, in order.
# mode "prefix": every such line must START with the schema enum, in order.
#                consolidate-clusters.jq ranks a trailing council-only INFO below
#                LOW, which is a deliberate superset, not drift.
check_severity_copy() { # label file anchor mode
	local label="$1" file="$2" anchor="$3" mode="$4" lines line toks decl bad=""
	lines=$(grep -E "$anchor" "$file") || lines=""
	if [[ -z "$lines" ]]; then
		echo "  FAIL: $label — no line in $file matches /$anchor/"
		FAIL=$((FAIL + 1))
		return
	fi
	while IFS= read -r line; do
		toks=$(printf '%s\n' "$line" | grep -oE '[A-Z][A-Z]+' | tr '\n' ' ') || toks=""
		decl="${toks% }"
		case "$mode" in
		exact) [[ "$decl" == "$expected" ]] || bad="$bad '$decl'" ;;
		prefix) [[ "$decl" == "$expected" || "$decl" == "$expected "* ]] || bad="$bad '$decl'" ;;
		*)
			echo "  FAIL: $label — unknown comparison mode '$mode'"
			FAIL=$((FAIL + 1))
			return
			;;
		esac
	done <<<"$lines"
	if [[ -z "$bad" ]]; then
		echo "  PASS: $label"
		PASS=$((PASS + 1))
	else
		echo "  FAIL: $label — expected $mode of '$expected', got$bad"
		FAIL=$((FAIL + 1))
	fi
}

# rc-extract-verdict.sh holds TWO copies, because validate() and validate_error()
# are separate jq programs and neither can see the other's bindings: the accept/
# reject check, and the list the rejection message quotes back to the agent. The
# first anchor requires an inline literal (`oneof([`) so it selects the check and
# not validate_error()'s `oneof($sevs)`, whose literal lives on the --argjson line
# the second anchor covers. Both must match the schema — a message that offers a
# severity the validator refuses sends the agent round the loop again.
check_severity_copy "rc-extract-verdict.sh validator fallback" \
	"$SCRIPTS_DIR/rc-extract-verdict.sh" '[.]severity [|] oneof[(][[]' exact
check_severity_copy "rc-extract-verdict.sh rejection message" \
	"$SCRIPTS_DIR/rc-extract-verdict.sh" 'argjson sevs' exact
check_severity_copy "jq/dedup-findings.jq dedup ranker" \
	"$SCRIPTS_DIR/jq/dedup-findings.jq" 'def sevrank' exact
check_severity_copy "rc-render-report.sh severity sections" \
	"$SCRIPTS_DIR/rc-render-report.sh" '^[[:space:]]*for severity in ' exact
check_severity_copy "rc-render-comment.sh severity loops" \
	"$SCRIPTS_DIR/rc-render-comment.sh" '^[[:space:]]*for sev in ' exact
check_severity_copy "jq/consolidate-clusters.jq cluster ranker" \
	"$SCRIPTS_DIR/jq/consolidate-clusters.jq" 'def rank:' prefix
check_severity_copy "jq/apply-validation.jq correction enum" \
	"$SCRIPTS_DIR/jq/apply-validation.jq" 'def severities' exact
check_severity_copy "references/validation-schema.json correction enum" \
	"$SCRIPT_DIR/../skills/review-council/references/validation-schema.json" '"severity": [{]' exact

# The jq reducer's list of correctable fields and the validation schema's
# corrections.properties are two declarations of one set.
VSCHEMA="$SCRIPT_DIR/../skills/review-council/references/validation-schema.json"
schema_fields=$(jq -r '.properties.results.items.properties.corrections.properties | keys | join(" ")' "$VSCHEMA")
jq_fields=$(grep -E 'def correctable_fields' "$SCRIPTS_DIR/jq/apply-validation.jq" | grep -oE '"[a-z]+"' | tr -d '"' | sort | tr '\n' ' ')
if [[ -n "$schema_fields" && "${jq_fields% }" == "$schema_fields" ]]; then
	echo "  PASS: correctable_fields matches validation-schema.json corrections"
	PASS=$((PASS + 1))
else
	echo "  FAIL: correctable_fields '${jq_fields% }' vs schema '$schema_fields'"
	FAIL=$((FAIL + 1))
fi

# A correction that raises a finding to HIGH or CRITICAL must be able to supply
# the impact those severities require (RC-130), so impact is correctable, and
# the reducer's list of impact severities is a copy of this schema's `if` enum.
correction_impact=$(jq -c '.properties.results.items.properties.corrections.properties.impact' "$VSCHEMA")
assert_equals "$correction_impact" '{"type":["string","null"],"minLength":1}' "corrections.impact is a non-empty string, or null to clear it"
schema_isevs=$(jq -rc '(.properties.findings.items.if.properties.severity.enum // []) | sort' "$SCHEMA")
isevs_line=$(grep -E 'def impact_severities' "$SCRIPTS_DIR/jq/apply-validation.jq") || isevs_line=""
jq_isevs=$(grep -oE '[A-Z][A-Z]+' <<<"$isevs_line" | jq -Rsc 'split("\n") | map(select(. != "")) | sort') || jq_isevs="missing"
assert_equals "$jq_isevs" "$schema_isevs" "apply-validation.jq impact_severities matches the schema's if enum"

echo "Test: title is an optional finding property with no length bound"
# The renderers have always headlined findings with `.title // ...`, but the
# schema never had the property and sets additionalProperties:false — so every
# reviewer that supplied one had its whole verdict rejected, and the fallback
# was the only path ever taken. Making it real is what lets a reviewer write a
# headline instead of having one cut out of its prose.
# No maxLength: a bound here rejects the reviewer's data outright, and the only
# consumer (render-findings.sh rc_finding_block) puts the title in a markdown
# bullet headline, never a table cell, so nothing downstream needs it bounded.
# The sibling path that derives a headline from `description` is already
# deliberately uncapped; bounding only the supplied title was the inconsistency.
title_prop=$(jq -c '.properties.findings.items.properties.title' "$SCHEMA")
assert_equals "$title_prop" '{"type":"string","minLength":1}' \
	"title is an unbounded non-empty string"
# `description` is likewise unbounded in the schema: reviewer-protocol.md gives
# a ~1,200 character budget as guidance only, because a hard bound would reject
# the whole verdict over prose length, the failure the title bound caused.
description_prop=$(jq -c '.properties.findings.items.properties.description' "$SCHEMA")
assert_equals "$description_prop" '{"type":"string","minLength":1}' \
	"description is an unbounded non-empty string"
required=$(jq -c '.properties.findings.items.required' "$SCHEMA")
if grep -qF '"title"' <<<"$required"; then
	echo "  FAIL: title is required — every existing reviewer would break"
	FAIL=$((FAIL + 1))
else
	echo "  PASS: title is optional"
	PASS=$((PASS + 1))
fi

echo "Test: model is an optional, non-empty top-level string (#59)"
# A reviewer may name the model it ran as; the extractor records it as that
# role's self-report. Optional, because a reviewer that does not know its model
# must be able to leave it out rather than guess, and non-empty, because an
# empty claim is no claim.
model_prop=$(jq -c '.properties.model' "$SCHEMA")
assert_equals "$model_prop" '{"type":"string","minLength":1}' \
	"model is a non-empty string"
top_required=$(jq -c '.required' "$SCHEMA")
if grep -qF '"model"' <<<"$top_required"; then
	echo "  FAIL: model is required — every reviewer that does not know its model would break"
	FAIL=$((FAIL + 1))
else
	echo "  PASS: model is optional"
	PASS=$((PASS + 1))
fi

echo "Test: impact is an optional, non-empty finding string"
# `impact` says who is hurt, and how, if the change merges as-is. The property
# itself is optional: a MEDIUM or LOW finding may carry one and need not.
impact_prop=$(jq -c '.properties.findings.items.properties.impact' "$SCHEMA")
assert_equals "$impact_prop" '{"type":"string","minLength":1}' \
	"impact is a non-empty string"
impact_required=$(jq -c '.properties.findings.items.required' "$SCHEMA")
if grep -qF '"impact"' <<<"$impact_required"; then
	echo "  FAIL: impact is unconditionally required — every MEDIUM and LOW finding would need one"
	FAIL=$((FAIL + 1))
else
	echo "  PASS: impact is not in the unconditional required list"
	PASS=$((PASS + 1))
fi

echo "Test: impact is required on exactly HIGH and CRITICAL findings (RC-126)"
# A conditional, so MEDIUM and LOW stay free of it. `required: [severity]` in
# the `if` keeps a finding with no severity from matching vacuously.
impact_if=$(jq -c '.properties.findings.items.if' "$SCHEMA")
assert_equals "$impact_if" '{"properties":{"severity":{"enum":["CRITICAL","HIGH"]}},"required":["severity"]}' \
	"the conditional names exactly CRITICAL and HIGH"
impact_then=$(jq -c '.properties.findings.items.then' "$SCHEMA")
assert_equals "$impact_then" '{"required":["impact"]}' "the conditional requires impact"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
