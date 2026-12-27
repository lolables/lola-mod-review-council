# Deduplicate an array of verified findings.
#
# Input:  the `verified` array from rc-verify-evidence.sh.
# Output: the same array with exact duplicates merged.
#
# Two findings are duplicates when they cite the same file and the same
# evidence, carry the same description, and their lines are either both null or
# within +-5 of each other. The window exists because a citation may be slightly
# off and still verify; matching on the exact line would leave those unmerged.
#
# The description is part of the key because the quote alone is not the defect.
# On a one-line change every reviewer has the same line to quote, and matching on
# it folded unrelated defects together before the arbiter or the posted comment
# saw them (RC-354). Differently worded findings on one line may still be one
# defect; that is a judgement, and cross-agent consolidation (verify.md Step 3c)
# makes it.
#
# On merge the MOST SEVERE finding survives whole, so a HIGH citing the same
# line as a LOW is never silently downgraded, and the outcome does not depend
# on the order agents happened to be dispatched in. Whole, not just its
# severity: raising the first finding's severity alone shipped one reviewer's
# recommendation and impact under the other's severity (RC-068). On a tie the first occurrence survives.
#
# The loser is folded into the survivor's provenance.consolidated_from in the
# shape consolidate-clusters.jq writes, so the report's "Also flagged by" list
# covers both paths. Two reviewers converging on one line is the same event
# whether they quoted the same bytes (here) or were clustered as semantically
# equal (there); crediting it in one and dropping it in the other loses a
# reviewer's angle with nothing recording it was ever filed.
#
# Only a duplicate from a DIFFERENT agent is credited. The dedup key excludes
# the agent deliberately, so one reviewer listing the same finding twice merges
# here too — and folding that would publish "Also flagged by" naming the
# survivor's own author.
#
# A script finding (provenance.validator.result == "SCRIPT", set by
# rc-verify-evidence.sh as it gathers verdicts) is never merged: it is neither
# a survivor nor folded into one, and passes through where it stands. Folded
# under a more severe reviewer duplicate, it would live on only as a credit on
# a finding validation may retract. This program runs twice — at verification
# and again over the correction round's promotions — so the rule lives here,
# where both callers get it.

# Anything unlisted ranks 0, below every real severity, so a typo'd value can
# never displace a genuine CRITICAL.
def sevrank(s): {"CRITICAL": 4, "HIGH": 3, "MEDIUM": 2, "LOW": 1}[s] // 0;

# impact is optional (required only on HIGH/CRITICAL), so an absent one adds no
# key rather than a null the renderer would have to special-case.
def credit: {agent, severity, angle: .description, recommendation}
	+ (if .impact != null then {impact} else {} end);

def script: .provenance.validator.result == "SCRIPT";

reduce .[] as $x ([];
	if ($x | script) then . + [$x] else
	( [ range(0; length) as $j
	    | select((.[$j] | script | not) and .[$j].file == $x.file and .[$j].evidence == $x.evidence and
	        .[$j].description == $x.description and
	        ((.[$j].line == null and $x.line == null) or
	         (.[$j].line != null and $x.line != null and
	          ((.[$j].line - $x.line | if . < 0 then -. else . end) <= 5))))
	    | $j ] | first) as $idx
	| if $idx == null then . + [$x]
	  elif sevrank($x.severity) > sevrank(.[$idx].severity) then
	    # $x displaces the survivor: the old one becomes a credit, and credits it
	    # carried move across, minus any naming $x's own author.
	    .[$idx] as $old
	    | .[$idx] = ($x | .provenance.consolidated_from =
	        ([($x.provenance.consolidated_from // [])[],
	          ($old.provenance.consolidated_from // [])[],
	          ($old | credit)]
	         | map(select(.agent != $x.agent))))
	  elif $x.agent != .[$idx].agent then
	    .[$idx].provenance.consolidated_from =
	      ((.[$idx].provenance.consolidated_from // []) + [$x | credit])
	  else . end end)
